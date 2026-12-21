# SPDX-License-Identifier: MIT
"""rungic-link-mesh: SwiftWire mesh inbound for the phone gateway (docs/123 §3), a root service in
Linux (rungic-link-mesh.service, off by default). It does not change SwiftWire's own service.

Where the mesh meets Linux depends on how SwiftWire runs. Every few seconds the service looks again,
so it follows the agent when it restarts (a new PID, a new namespace):

  relay    `swiftwire-agent` runs in a network namespace of its own that has the mesh interface (sw0):
           a pasta of its own inside the container, as on the G100 of 2026-12-20. A relay process
           enters that namespace, listens on the gateway's port on all its addresses (only the mesh
           interface reaches the namespace from outside) and passes each connection's bytes to the
           namespace's gateway address, which that pasta maps to the container's loopback, where the
           gateway listens (in Linux's own network on all addresses, sharing Android's on 127.0.0.1).
           TLS stays end to end: the relay never reads what it passes.
  direct   the agent has the mesh interface in the container's own namespace: the gateway is reached
           there directly (with Linux's own network, where it listens on all addresses).
  absent   no agent in Linux: SwiftWire runs as an Android VPN app, whose inbound connections reach
           Linux through the local network's pasta (rungic-own-network) if at all.
  waiting  an agent without the mesh interface yet, or the gateway not listening: no relay.

The relay listens only while the gateway listens on its port in the container. Were the agent's
pasta to forward ports bound in its namespace back into the container (pasta's `-t auto`), the
gateway's port is then already taken and stays the gateway's.

The port is the gateway's own setting (the desktop user's ~/.config/rungic-link/config.json), read
by the same rule as the local network's forwarding (rungic-own-network's link_port), on every look.

  rungic-link-mesh [run]                       the service
  rungic-link-mesh check                       one look, as JSON
  rungic-link-mesh relay --port N --target A   the relay, already in the agent's namespace
"""
import argparse
import asyncio
import functools
import importlib.machinery
import importlib.util
import json
import logging
import os
import socket
import struct
import subprocess
import sys
import time
from dataclasses import asdict, dataclass
from pathlib import Path

from .gateway import relay, set_tcp_nodelay

log = logging.getLogger('rungic-link-mesh')

AGENT = 'swiftwire-agent'
MESH_INTERFACE = 'sw0'
# The address a pasta namespace reaches its host's loopback at: pasta's gateway (its default
# --map-host-loopback). Read from the agent namespace's default route; this when it has none.
PASTA_GATEWAY = '10.0.2.2'
PROC = Path('/proc')
CLONE_NEWNET = 0x40000000
INTERVAL_S = 2.0
RETRY_S = 30.0            # a relay that ended by itself (its port taken, say) is started again after this
NOBODY = 65534
PACKAGE_ROOT = Path(__file__).resolve().parents[1]
OWN_NETWORK = ('/usr/libexec/rungic-own-network', Path(__file__).resolve().parents[3] / 'shared/platform/own-network.py')


# ---- looking ------------------------------------------------------------------------------------
@dataclass(frozen=True)
class Plan:
    kind: str                 # relay, direct, absent, waiting
    pid: int = None
    netns: str = None         # 'net:[inode]'
    target: str = None        # relay: the address the gateway is reached at from the agent's namespace
    detail: str = ''


def read(path):
    try:
        with open(path, errors='replace') as stream:
            return stream.read()
    except OSError:
        return None


def netns(proc, pid):
    try:
        return os.readlink(Path(proc) / str(pid) / 'ns/net')
    except OSError:
        return None


def agents(proc=PROC, name=AGENT):
    """PIDs whose program is `name` (its comm, or argv[0]'s base name)."""
    found = []
    for entry in Path(proc).iterdir():
        if not entry.name.isdigit():
            continue
        comm = (read(entry / 'comm') or '').strip()
        argv0 = (read(entry / 'cmdline') or '').split('\0')[0]
        if comm == name or os.path.basename(argv0) == name:
            found.append(int(entry.name))
    return sorted(found)


def interfaces(proc, pid):
    """The interfaces of the namespace `pid` is in (/proc/PID/net is that namespace's)."""
    text = read(Path(proc) / str(pid) / 'net/dev') or ''
    return [line.split(':', 1)[0].strip() for line in text.splitlines()[2:] if ':' in line]


def default_gateway(proc, pid, skip=MESH_INTERFACE):
    """The IPv4 default route's gateway in `pid`'s namespace, not through `skip`; None if there is none."""
    text = read(Path(proc) / str(pid) / 'net/route') or ''
    for line in text.splitlines()[1:]:
        fields = line.split()
        if len(fields) > 3 and fields[0] != skip and fields[1] == '00000000' and int(fields[3], 16) & 0x2:
            gateway = socket.inet_ntoa(struct.pack('<I', int(fields[2], 16)))
            if gateway != '0.0.0.0':
                return gateway
    return None


def listening(port, proc=PROC):
    """Whether a TCP socket listens on `port` in this namespace (the gateway, in the container)."""
    for name in ('tcp', 'tcp6'):
        for line in (read(Path(proc) / 'self/net' / name) or '').splitlines()[1:]:
            fields = line.split()
            if len(fields) > 3 and fields[3] == '0A' and int(fields[1].rsplit(':', 1)[1], 16) == port:
                return True
    return False


def look(proc=PROC, name=AGENT, interface=MESH_INTERFACE):
    """Which of the module's cases this is now."""
    own = netns(proc, 'self')
    found = []
    for pid in agents(proc, name):
        ns = netns(proc, pid)
        if ns is not None:
            found.append((interface not in interfaces(proc, pid), pid, ns))
    if not found:
        return Plan('absent', detail=f'no {name} in Linux: SwiftWire is the Android VPN app or not running')
    missing, pid, ns = min(found)                        # one with the mesh interface first
    if missing:
        return Plan('waiting', pid, ns, detail=f'{name} ({pid}) has no {interface} yet')
    if ns == own:
        return Plan('direct', pid, ns, detail=f'{interface} is in the container\'s own network')
    return Plan('relay', pid, ns, default_gateway(proc, pid, interface) or PASTA_GATEWAY,
                detail=f'{interface} is in the network namespace of {name} ({pid})')


# ---- the port -----------------------------------------------------------------------------------
@functools.lru_cache(maxsize=1)
def own_network():
    """rungic-own-network (rungic-plasma-bridges, a dependency of this package) as a module."""
    for path in OWN_NETWORK:
        if Path(path).is_file():
            loader = importlib.machinery.SourceFileLoader('rungic_own_network', str(path))
            module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
            loader.exec_module(module)
            return module
    raise OSError('rungic-own-network is not installed')


def configured_port():
    """The gateway's port as the forwarders read it (the desktop user's config.json, else 47390)."""
    return own_network().link_port()


# ---- the service --------------------------------------------------------------------------------
def spawn_relay(plan, port, proc=PROC):
    """The relay process in the agent's namespace: entered between fork and exec, after checking
    that the PID still has the namespace that was looked at."""
    fd = os.open(Path(proc) / str(plan.pid) / 'ns/net', os.O_RDONLY | os.O_CLOEXEC)
    try:
        if f'net:[{os.fstat(fd).st_ino}]' != plan.netns:
            raise OSError(f'{plan.pid} changed its network namespace')
        env = {**os.environ, 'PYTHONPATH': str(PACKAGE_ROOT)}
        return subprocess.Popen([sys.executable, '-m', 'rungic_link.mesh', 'relay', '--port', str(port),
                                 '--target', plan.target], env=env, preexec_fn=lambda: os.setns(fd, CLONE_NEWNET))
    finally:
        os.close(fd)


class Supervisor:
    """Looks every `interval` seconds and keeps one relay running exactly while the look says relay
    and the gateway listens: a new agent PID, namespace, target or port replaces it."""

    def __init__(self, proc=PROC, port=configured_port, spawn=None, interval=INTERVAL_S, clock=time.monotonic):
        self.proc, self.port, self.interval, self.clock = proc, port, interval, clock
        self.spawn = spawn or (lambda plan, port_: spawn_relay(plan, port_, self.proc))
        self.child, self.running, self.shown = None, None, None
        self.failed, self.retry_at = None, 0.0       # the relay that ended by itself, and when to try again

    def tick(self):
        plan, port = look(self.proc), self.port()
        if plan.kind == 'relay' and not listening(port, self.proc):
            plan = Plan('waiting', plan.pid, plan.netns, plan.target, f'the gateway does not listen on {port}')
        want = (plan.pid, plan.netns, plan.target, port) if plan.kind == 'relay' else None
        if self.child is not None:
            ended = self.child.poll()
            if ended is not None or want != self.running:
                if ended is None:
                    self.stop()
                else:
                    log.warning('relay ended (%s); trying again in %d s', ended, RETRY_S)
                    self.failed, self.retry_at = self.running, self.clock() + RETRY_S
                self.child = self.running = None
        if want and self.child is None and (want != self.failed or self.clock() >= self.retry_at):
            try:
                self.child, self.running = self.spawn(plan, port), want
            except OSError as e:
                log.warning('relay not started: %s', e)
                self.failed, self.retry_at = want, self.clock() + RETRY_S
        shown = (plan.kind, plan.pid, plan.target, port)
        if shown != self.shown:
            log.info('%s: %s%s', plan.kind, plan.detail,
                     f'; relaying port {port} to {plan.target}:{port}' if plan.kind == 'relay' else '')
            self.shown = shown
        return plan

    def stop(self):
        if self.child is not None and self.child.poll() is None:
            self.child.terminate()
            try:
                self.child.wait(5)
            except subprocess.TimeoutExpired:
                self.child.kill()
                self.child.wait()

    def run(self):
        try:
            while True:
                self.tick()
                time.sleep(self.interval)
        finally:
            self.stop()


# ---- the relay ----------------------------------------------------------------------------------
async def relay_server(port, target, target_port=None, host=None):
    """Listens on `port` (all addresses: `host` None) and joins each connection to target:target_port."""
    target_port = target_port or port

    async def handle(reader, writer):
        set_tcp_nodelay(writer)
        try:
            upstream = await asyncio.wait_for(asyncio.open_connection(target, target_port), 5)
            set_tcp_nodelay(upstream[1])
        except (OSError, asyncio.TimeoutError) as e:
            log.info('connection from %s: the gateway at %s:%d does not answer (%s)',
                     (writer.get_extra_info('peername') or ('?',))[0], target, target_port, e.__class__.__name__)
            writer.close()
            return
        await relay(reader, writer, *upstream)
    try:
        return await asyncio.start_server(handle, host, port)
    except OSError:
        if host is not None:
            raise
        return await asyncio.start_server(handle, '0.0.0.0', port)      # a namespace without IPv6


def drop_privileges():
    """Nothing after listening needs root: the relay runs on as nobody."""
    if os.getuid() == 0:
        os.setgroups([])
        os.setgid(NOBODY)
        os.setuid(NOBODY)


async def serve_relay(port, target):
    server = await relay_server(port, target)
    drop_privileges()
    log.info('relay: listening on %s, to %s:%d', ', '.join(f'{s.getsockname()[0]}:{s.getsockname()[1]}'
                                                         for s in server.sockets), target, port)
    async with server:
        await server.serve_forever()


def main(argv=None):
    parser = argparse.ArgumentParser(prog='rungic-link-mesh', description=__doc__.split('\n')[0],
                                     formatter_class=argparse.RawDescriptionHelpFormatter, epilog=__doc__)
    commands = parser.add_subparsers(dest='command')
    commands.add_parser('run')
    commands.add_parser('check')
    relaying = commands.add_parser('relay')
    relaying.add_argument('--port', type=int, required=True)
    relaying.add_argument('--target', required=True)
    args = parser.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format='%(message)s')
    if args.command == 'check':
        plan, port = look(), configured_port()
        print(json.dumps({**asdict(plan), 'port': port, 'gatewayListening': listening(port)}))
        return 0
    if args.command == 'relay':
        try:
            asyncio.run(serve_relay(args.port, args.target))
        except OSError as e:          # its port taken in the agent's namespace
            log.error('relay: %s', e)
            return 1
        except KeyboardInterrupt:
            pass
        return 0
    try:
        Supervisor().run()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == '__main__':
    sys.exit(main())

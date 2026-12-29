# SPDX-License-Identifier: MIT
"""rungic-link-mesh, the SwiftWire mesh inbound for Rungic Link's gateway (docs/123-rungic-link.md),
offline: the three cases told apart on a fake /proc, the service following the agent and the gateway,
the relay passing bytes unchanged, the namespace checked before it is entered, how it is installed.
The gateway itself and its tests are in kevinzhow/rungic-link."""
import asyncio
import importlib.machinery
import importlib.util
import json
import os
import socket
import struct
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
PORT = 47390                    # the gateway's default port (rungic-link: protocol.PORT)


def load_mesh():
    loader = importlib.machinery.SourceFileLoader('rungic_link_mesh', str(ROOT / 'agent/workspace/rungic-link-mesh'))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    sys.modules[loader.name] = module
    loader.exec_module(module)
    return module


mesh = load_mesh()


# ---- the mesh helper (agent/workspace/rungic-link-mesh) ------------------------------------------
DEV = 'Inter-|   Receive\n face |bytes    packets\n'
ROUTE = 'Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\n'


def route_line(interface, gateway, flags='0003'):
    gateway = struct.pack('<I', 0) if gateway is None else socket.inet_aton(gateway)
    return f'{interface}\t00000000\t{struct.unpack("<I", gateway)[0]:08X}\t{flags}\t0\t0\t0\t00000000\t0\t0\t0\n'


def fake_proc(root, own='net:[100]', listening=(), processes=()):
    """A /proc: `self` in namespace `own` with TCP sockets listening on `listening`; `processes`:
    (pid, comm, argv0, netns, interfaces, default route (interface, gateway) or None)."""
    proc = root / 'proc'
    (proc / 'self/ns').mkdir(parents=True)
    (proc / 'self/ns/net').symlink_to(own)
    (proc / 'self/net').mkdir()
    lines = ''.join(f'   {i}: 00000000:{port:04X} 00000000:0000 0A 00000000:00000000 00:00000000 00000000\n'
                    for i, port in enumerate(listening))
    (proc / 'self/net/tcp').write_text('  sl  local_address rem_address   st\n' + lines)
    (proc / 'self/net/tcp6').write_text('  sl  local_address rem_address   st\n')
    for pid, comm, argv0, ns, names, default in processes:
        folder = proc / str(pid)
        (folder / 'ns').mkdir(parents=True)
        (folder / 'ns/net').symlink_to(ns)
        (folder / 'comm').write_text(comm + '\n')
        (folder / 'cmdline').write_text(argv0 + '\0--config\0x\0')
        (folder / 'net').mkdir()
        (folder / 'net/dev').write_text(DEV + ''.join(f'{n:>6}: 0 0 0\n' for n in names))
        (folder / 'net/route').write_text(ROUTE + (route_line(*default) if default else ''))
    (proc / 'uptime').write_text('1 1\n')
    return proc


# covers: desktop.rungic-link/E9
def test_the_mesh_helper_tells_the_three_cases_apart(tmp_path):
    def plan(name, **kwargs):
        return mesh.look(fake_proc(tmp_path / name, **kwargs))
    assert plan('none').kind == 'absent'
    assert plan('other', processes=[(7, 'sshd', '/usr/sbin/sshd', 'net:[100]', ['lo', 'eth0'], None)]).kind == 'absent'
    # The G100 of 2026-12-20: the agent in a pasta namespace of its own, with sw0.
    found = plan('relay', processes=[(40, 'swiftwire-agent', '/usr/bin/swiftwire-agent', 'net:[200]',
                                      ['lo', 'eth0', 'sw0'], ('eth0', '10.0.2.2'))])
    assert (found.kind, found.pid, found.netns, found.target) == ('relay', 40, 'net:[200]', '10.0.2.2')
    # The gateway address is the namespace's own (pasta's gateway), not the constant...
    found = plan('shared', processes=[(41, 'swiftwire-agent', 'swiftwire-agent', 'net:[201]',
                                       ['lo', 'wlan0', 'sw0'], ('wlan0', '192.168.5.1'))])
    assert found.target == '192.168.5.1'
    # ... never a route through the mesh, and the constant when there is no other default route.
    found = plan('nodefault', processes=[(42, 'swiftwire-agen', '/opt/sw/swiftwire-agent', 'net:[202]',
                                          ['lo', 'sw0'], ('sw0', '10.77.0.1'))])
    assert (found.kind, found.target) == ('relay', mesh.PASTA_GATEWAY)
    found = plan('direct', processes=[(43, 'swiftwire-agent', 'swiftwire-agent', 'net:[100]', ['lo', 'eth0', 'sw0'], None)])
    assert found.kind == 'direct' and found.target is None
    found = plan('early', processes=[(44, 'swiftwire-agent', 'swiftwire-agent', 'net:[203]', ['lo', 'eth0'], None)])
    assert found.kind == 'waiting'
    # Two agents: the one with the mesh interface.
    found = plan('two', processes=[(45, 'swiftwire-agent', 'swiftwire-agent', 'net:[204]', ['lo'], None),
                                   (46, 'swiftwire-agent', 'swiftwire-agent', 'net:[205]', ['lo', 'sw0'], ('eth0', '10.0.2.2'))])
    assert (found.kind, found.pid) == ('relay', 46)
    assert mesh.listening(47390, fake_proc(tmp_path / 'l', listening=[22, 47390]))
    assert not mesh.listening(47390, fake_proc(tmp_path / 'n', listening=[22]))


class FakeChild:
    def __init__(self, plan, port):
        self.plan, self.port, self.code, self.terminated = plan, port, None, False

    def poll(self):
        return self.code

    def terminate(self):
        self.terminated, self.code = True, -15

    def wait(self, timeout=None):
        return self.code


# covers: desktop.rungic-link/E9
def test_the_mesh_helper_follows_the_agent_and_the_gateway(tmp_path, caplog):
    children = []

    def spawn(plan, port):
        children.append(FakeChild(plan, port))
        return children[-1]
    agent = (40, 'swiftwire-agent', 'swiftwire-agent', 'net:[200]', ['lo', 'eth0', 'sw0'], ('eth0', '10.0.2.2'))
    states = {
        'down': fake_proc(tmp_path / 'down', processes=[agent]),
        'up': fake_proc(tmp_path / 'up', listening=[47390], processes=[agent]),
        'restarted': fake_proc(tmp_path / 'restarted', listening=[47390],
                               processes=[(90, *agent[1:3], 'net:[300]', *agent[4:])]),
        'gone': fake_proc(tmp_path / 'gone', listening=[47390]),
    }
    port, now = [47390], [0.0]
    supervisor = mesh.Supervisor(states['down'], port=lambda: port[0], spawn=spawn, clock=lambda: now[0])
    with caplog.at_level('INFO', logger='rungic-link-mesh'):
        assert supervisor.tick().kind == 'waiting' and children == []      # the gateway does not listen yet
        supervisor.proc = states['up']
        assert supervisor.tick().kind == 'relay' and len(children) == 1
        assert (children[0].plan.pid, children[0].plan.target, children[0].port) == (40, '10.0.2.2', 47390)
        supervisor.tick()
        assert len(children) == 1, 'nothing changed: the same relay'
        children[0].code = 1                                                 # the relay ended by itself
        supervisor.tick()
        assert len(children) == 1 and not children[0].terminated, 'not restarted at once'
        now[0] += mesh.RETRY_S
        supervisor.tick()
        assert len(children) == 2
        supervisor.proc = states['restarted']                                # the agent restarted
        supervisor.tick()
        assert children[1].terminated and len(children) == 3 and children[2].plan.netns == 'net:[300]'
        port[0] = 47391                                                      # the port changed
        supervisor.proc = fake_proc(tmp_path / 'port', listening=[47391], processes=[(90, *agent[1:3], 'net:[300]', *agent[4:])])
        supervisor.tick()
        assert children[2].terminated and children[3].port == 47391
        supervisor.proc = states['gone']                                     # no agent: SwiftWire is the VPN app
        assert supervisor.tick().kind == 'absent'
        assert children[3].terminated and len(children) == 4
        supervisor.tick()
    shown = [r.getMessage() for r in caplog.records]
    assert sum(m.startswith('absent:') for m in shown) == 1, 'each state is logged once'


# covers: desktop.rungic-link/E9
def test_the_mesh_relay_passes_bytes_unchanged(tmp_path):
    async def scenario():
        async def echo(reader, writer):
            while data := await reader.read(65536):
                writer.write(data)
                await writer.drain()
            writer.close()
        target = await asyncio.start_server(echo, '127.0.0.1', 0)
        target_port = target.sockets[0].getsockname()[1]
        server = await mesh.relay_server(0, '127.0.0.1', target_port, host='127.0.0.1')
        port = server.sockets[0].getsockname()[1]
        reader, writer = await asyncio.open_connection('127.0.0.1', port)
        payload = os.urandom(300000) + b'\x16\x03\x01'                      # bytes, not lines: TLS passes as is
        writer.write(payload)
        await writer.drain()
        received = await asyncio.wait_for(reader.readexactly(len(payload)), 5)
        writer.close()
        target.close()
        # No gateway behind it: the connection is closed, the relay goes on.
        reader, writer = await asyncio.open_connection('127.0.0.1', port)
        closed = await asyncio.wait_for(reader.read(), 10)
        writer.close()
        server.close()
        return received == payload, closed
    same, closed = asyncio.run(scenario())
    assert same and closed == b''


async def answers(address, port):
    try:
        _, writer = await asyncio.open_connection(address, port)
    except OSError:
        return False
    writer.close()
    return True


# covers: desktop.rungic-link/E9
def test_an_outgoing_connection_on_the_gateways_port_does_not_keep_the_relay_from_listening():
    """The G100 of 2026-12-29: the agent's own connection had been given 47390 as its local port."""
    async def scenario():
        far = await asyncio.start_server(lambda reader, writer: None, '127.0.0.1', 0)
        outgoing = socket.create_connection(far.sockets[0].getsockname(), source_address=('127.0.0.3', 0))
        port = outgoing.getsockname()[1]
        with pytest.raises(OSError):                                         # what the relay did before
            await mesh.relay_server(port, '127.0.0.1', host='0.0.0.0')
        listeners = mesh.Listeners(port, '127.0.0.1', addresses=lambda: ['127.0.0.2'])
        await listeners.follow()
        listening = await answers('127.0.0.2', port)
        outgoing.close()
        far.close()
        return listening
    assert asyncio.run(scenario())


# covers: desktop.rungic-link/E9
def test_the_relay_follows_the_mesh_addresses(caplog):
    async def scenario():
        now = []
        busy = await asyncio.start_server(lambda reader, writer: None, '127.0.0.3', 0)
        port = busy.sockets[0].getsockname()[1]
        listeners = mesh.Listeners(port, '127.0.0.1', 9, addresses=lambda: now)
        await listeners.follow()                                             # no address yet
        seen = [sorted(listeners.servers)]
        now[:] = ['127.0.0.2', '127.0.0.3']
        await listeners.follow()                                             # the second one's port is taken
        await listeners.follow()
        seen.append(sorted(listeners.servers))
        busy.close()
        await busy.wait_closed()
        now[:] = ['127.0.0.3']                                               # free again; the first went
        await listeners.follow()
        seen.append(sorted(listeners.servers))
        return seen, await answers('127.0.0.3', port), await answers('127.0.0.2', port)
    with caplog.at_level('INFO', logger='rungic-link-mesh'):
        seen, second, first = asyncio.run(scenario())
    assert seen == [[], ['127.0.0.2'], ['127.0.0.3']]
    assert second and not first
    assert sum(r.levelname == 'WARNING' for r in caplog.records) == 1, 'a taken port is logged once'


# covers: desktop.rungic-link/E9
def test_the_mesh_addresses_leave_out_link_local_ones_and_other_interfaces(tmp_path):
    (tmp_path / 'self/net').mkdir(parents=True)
    (tmp_path / 'self/net/if_inet6').write_text(
        'fe80000000000000dbd39ba082f3b56f 0d 40 20 80   mesh9\n'
        'fd77535777697265000000000a4d011a 0d 78 00 80   mesh9\n'
        'fd000000000000000000000000000001 02 40 00 80     eth0\n')
    assert mesh.mesh_addresses('mesh9', tmp_path) == ['fd77:5357:7769:7265::a4d:11a']
    assert mesh.mesh_addresses('lo')[0] == '127.0.0.1'


# covers: desktop.rungic-link/E9
def test_the_relay_enters_only_the_namespace_that_was_looked_at(tmp_path):
    proc = tmp_path / 'proc'
    (proc / '40/ns').mkdir(parents=True)
    (proc / '40/ns/net').write_text('')                    # a file standing for the namespace
    plan = mesh.Plan('relay', 40, 'net:[1]', '10.0.2.2')     # not that file's inode: the PID was reused
    with pytest.raises(OSError):
        mesh.spawn_relay(plan, 47390, proc)
    with pytest.raises(OSError):
        mesh.spawn_relay(mesh.Plan('relay', 41, 'net:[1]', '10.0.2.2'), 47390, proc)


# covers: desktop.rungic-link/E9
def test_the_mesh_helper_is_installed_off_by_default(monkeypatch):
    workspace = ROOT / 'agent/workspace'
    cmake = (workspace / 'CMakeLists.txt').read_text()
    assert 'install(PROGRAMS rungic-link-mesh DESTINATION libexec)' in cmake
    assert 'install(FILES rungic-link-mesh.service DESTINATION lib/systemd/system)' in cmake
    unit = (workspace / 'rungic-link-mesh.service').read_text()
    assert 'ExecStart=/usr/libexec/rungic-link-mesh run' in unit and 'WantedBy=multi-user.target' in unit
    package = json.loads((ROOT / 'packaging/rungic-agent-screen/package.json').read_text())
    assert 'rungic-link-mesh.service' not in json.dumps(package.get('units', {}))
    assert 'rungic-plasma-bridges' in package['depends'], 'mesh.py reads the port through rungic-own-network'
    monkeypatch.setattr(mesh.own_network(), 'LINK_USER', 4000000)       # no such user: the default
    assert mesh.configured_port() == PORT

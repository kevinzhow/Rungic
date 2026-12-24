#!/usr/bin/python3
# SPDX-License-Identifier: MIT
"""Linux's own network (docs/116, Settings -> Services: "Own network").

Linux (the container's systemd and everything below it) has a network namespace of its own. Its
connections are made by pasta in Android's network namespace under the Rungic app's Android uid, so
Android and VPN apps (SwiftWire, Clash) treat Linux as that app: per-app VPN rules, private DNS and
metered networks apply to it as to any app. Shared with Android, Linux traffic carried Linux uids
(0, 1000), system identities to Android that VPNs treat differently (2026-10-06: TLS through a Clash
TUN failed for root while apps worked).

  rungic-own-network host --app-uid UID   run from the Android side (system/rungic-plasma) after the
                                          container started in an empty network namespace: in the
                                          container's mount and PID namespaces, Android's network
                                          namespace, as root. Starts and supervises pasta, and relays
                                          the abstract sockets Linux uses to reach Android services
                                          (abstract sockets belong to a network namespace).
  rungic-own-network status               in Linux: whether its own network is up (the switch's unit).
  rungic-own-network mode                 in Linux: writes the switch to the file the Android side
                                          reads at the next start (/var/lib/rungic-host/network-mode).
  rungic-own-network wait-online          in Linux, before network-online.target: returns when eth0
                                          has pasta's address and default route, or at once when
                                          Linux shares Android's network.

The switch is the unit rungic-own-network.service, enabled or not; it takes effect when Linux next
starts (a namespace is chosen before systemd runs).
"""
import json
import os
import pwd
import shutil
import socket
import stat
import struct
import subprocess
import sys
import threading
import time

MODE_FILE = '/var/lib/rungic-host/network-mode'
# Written when the own network could not be set up: the Android side starts Linux on the shared
# network once (recovery first), then tries again.
FAILED_FILE = MODE_FILE + '.failed'
SWITCH_UNIT = 'rungic-own-network.service'
RUN = '/run/rungic-own-network'
LOG = '/var/log/plasma/own-network.log'
NETNS = RUN + '/netns'
STATUS = RUN + '/status.json'
# Linux's side of the link: pasta's addresses (as user-mode networking commonly uses).
ADDRESS, PREFIX, GATEWAY, INTERFACE = '10.0.2.15', '24', '10.0.2.2', 'eth0'
# Android services Linux reaches on abstract sockets (rungic_platform_transport, cellular_audio,
# clipboard, the Android screen's scrcpy server of docs/124): relayed from Linux's namespace to
# Android's, each with the uid its clients check the service has (DeviceDaemon and CallDaemon run as
# root, ClipboardDaemon and the screen server as shell; AndroidScreen.SOCKET).
# The screen server's entry is interim: the AF_UNIX channel over /var/lib/rungic-host (Rungic task #112)
# replaces it.
RELAYED = {'com.rungic.device.v1': 0, 'com.rungic.calls.v1': 0, 'com.rungic.clipboard.v1': 2000,
           'scrcpy_72756e67': 2000}
# The Android services accept these client uids (DeviceDaemon, CallDaemon, ClipboardDaemon: root,
# Android system, the app); the relay connects as root, so it passes on only these.
CLIENT_UIDS = (0, 1000)
CLONE_NEWNET = 0x40000000
# Rungic Link's gateway (docs/123 §3) listens in Linux on the port its desktop user (uid 1000, as in
# system/rungic-plasma) set in ~/.config/rungic-link/config.json (`port`); pasta forwards that port
# from the local network as well. Read at each start of pasta: its forwards are fixed while it runs.
# The rule is the gateway's (kevinzhow/rungic-link gateway/rungic_link/gateway.py config_port, which
# this package cannot import; that repository's gateway tests check the two agree), except that a missing,
# unreadable or invalid setting is the default here rather than an error.
LINK_PORT = 47390
LINK_USER = 1000
LINK_CONFIG = '.config/rungic-link/config.json'
RESTART_MAX_S = 30
# network-online.target (rungic-network-wait-online.service): how long to wait for pasta's link.
# The Android side starts pasta after lxc-start returns, while Linux's systemd already starts units.
WAIT_ONLINE_S = 60


def log(*parts):
    line = time.strftime('%Y-%m-%d %H:%M:%S ') + ' '.join(str(p) for p in parts)
    print(line, flush=True)


def read_user_json(path, limit=65536):
    """A small JSON object from a file its user owns, read as root: not through a link at the end,
    never blocking on a FIFO, only a regular file. {} for anything else. Only `port` is used, so a
    link higher up the path can at most choose which port is forwarded."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    except OSError:
        return {}
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return {}
        data = os.read(fd, limit + 1)
    except OSError:
        return {}
    finally:
        os.close(fd)
    try:
        value = json.loads(data) if len(data) <= limit else None
    except ValueError:
        return {}
    return value if isinstance(value, dict) else {}


def link_port(path=None):
    """The Rungic Link gateway's port: its config's `port` from 1024 to 65535, else 47390."""
    if path is None:
        try:
            path = os.path.join(pwd.getpwuid(LINK_USER).pw_dir, LINK_CONFIG)
        except KeyError:
            return LINK_PORT
    port = read_user_json(path).get('port', LINK_PORT)
    if isinstance(port, int) and not isinstance(port, bool) and 1024 <= port <= 65535:
        return port
    return LINK_PORT


def link_for_start(previous, quick, read=link_port):
    """The Rungic Link port to forward at a start of pasta (None: none). Read again at every start,
    so a changed port applies at the next one. When pasta ended at start (`quick`) while forwarding
    it (`previous`), the port may be what failed (taken on Android's side): the next start goes
    without it, so SSH and Linux's network do not depend on it; the one after that tries it again."""
    if previous is not None and quick:
        return None
    return read()


def pasta_argv(app_uid, netns=NETNS, link=LINK_PORT):
    """pasta as the app's uid with only the capabilities it needs: to enter Linux's namespace and set
    up its interface (sys_admin, net_admin) and to forward SSH's port 22 (net_bind_service). Not
    pasta's --runas: it drops to the uid before entering the namespace, and then cannot.

    In: 22 and Rungic Link's port `link` (None: 22 only). The link port is forwarded whether or not
    the gateway runs (it is off by default): a connection then ends at once, and turning the gateway
    on needs no restart. Whether pasta goes on when one port of a spec cannot be bound depends on its
    version (passt's newer fwd.c fails the whole spec): see link_for_start."""
    caps = '+sys_admin,+net_admin,+net_bind_service'
    return ['setpriv', f'--reuid={app_uid}', f'--regid={app_uid}', '--clear-groups',
            f'--inh-caps={caps}', f'--ambient-caps={caps}',
            'pasta', '--foreground', '--quiet', '--netns', netns, '--config-net',
            '-I', INTERFACE, '-a', ADDRESS, '-n', PREFIX, '-g', GATEWAY,
            # In: SSH from the local network (as when Linux shared Android's network), and the
            # Rungic Link gateway (docs/123 §3: phones are found by NSD, registered by the app).
            '-t', '22' if link is None else f'22,{link}', '-u', 'none',
            # Out: Linux's 127.0.0.1 ports that Android's side listens on (PulseAudio's TCP and
            # the like) reach Android's loopback.
            '-T', 'auto', '-U', 'auto']


def peer_uid(conn):
    _pid, uid, _gid = struct.unpack('3i', conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
    return uid


def pump(source, target):
    try:
        while True:
            data = source.recv(65536)
            if not data:
                break
            target.sendall(data)
    except OSError:
        pass
    finally:
        try:
            target.shutdown(socket.SHUT_WR)
        except OSError:
            pass


def relay_connection(client, name, connect=None):
    """One connection: checked, then joined to the Android service of `name` both ways."""
    try:
        if peer_uid(client) not in CLIENT_UIDS:
            raise PermissionError(name)
        upstream = (connect or abstract_connect)(name)
    except OSError:
        client.close()
        return
    up = threading.Thread(target=pump, args=(client, upstream), daemon=True)
    up.start()
    pump(upstream, client)
    up.join(5)
    for s in (client, upstream):
        try:
            s.close()
        except OSError:
            pass


def abstract_connect(name):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(5)
    s.connect('\0' + name)
    s.settimeout(None)
    return s


def listen_in(netns_fd, android_fd, name, uid=0):
    """An abstract socket `name` in Linux's namespace (a socket keeps the namespace it was made in),
    listening as `uid`: the identity its clients see (SO_PEERCRED is taken at listen). Before any
    thread starts: the effective uid is the whole process's."""
    os.setns(netns_fd, CLONE_NEWNET)
    try:
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        server.bind('\0' + name)
        os.seteuid(uid)
        try:
            server.listen(16)
        finally:
            os.seteuid(0)
    finally:
        os.setns(android_fd, CLONE_NEWNET)
    return server


def serve_relay(server, name):
    while True:
        client, _ = server.accept()
        threading.Thread(target=relay_connection, args=(client, name), daemon=True).start()


def bind_netns():
    """Linux's namespace (that of its PID 1) as a path pasta can open: pasta runs as the app's uid,
    which may not open another user's /proc/PID/ns, and closes the files it inherits. The directory
    is searchable whatever umask started us: Android's side starts Linux at boot from rungic-runtime
    with umask 077, and a 0700 directory left pasta unable to open the path (2026-10-08, docs/121)."""
    os.makedirs(RUN, exist_ok=True)
    os.chmod(RUN, 0o755)
    if not os.path.exists(NETNS):
        open(NETNS, 'w').close()
    if subprocess.run(['mountpoint', '-q', NETNS]).returncode != 0:
        subprocess.run(['mount', '--bind', '/proc/1/ns/net', NETNS], check=True)


def write_status(status):
    try:
        temporary = STATUS + '.tmp'
        with open(temporary, 'w') as stream:
            json.dump(status, stream)
        os.replace(temporary, STATUS)
    except OSError:
        pass


def mark_failed(reason):
    log('own network not set up:', reason)
    try:
        with open(FAILED_FILE, 'w') as stream:
            stream.write(str(reason) + '\n')
    except OSError:
        pass


def host(app_uid):
    """The Android side's daemon: relays, then pasta, restarted when it ends (recovery first)."""
    if os.readlink('/proc/self/ns/net') == os.readlink('/proc/1/ns/net'):
        raise SystemExit('Linux shares this network namespace: nothing to do')
    try:
        bind_netns()
        argv = pasta_argv(app_uid)
        for program in (argv[0], 'pasta'):
            if not shutil.which(program):
                raise OSError(f'{program} is not installed')
    except (OSError, subprocess.SubprocessError) as error:
        mark_failed(error)
        raise SystemExit(1)
    status = {'appUid': app_uid, 'started': time.time(), 'pasta': None, 'restarts': 0, 'relays': [],
              'linkPort': None}
    android_fd = os.open('/proc/self/ns/net', os.O_RDONLY)
    netns_fd = os.open(NETNS, os.O_RDONLY)
    servers = {}
    for name, uid in RELAYED.items():
        try:
            servers[name] = listen_in(netns_fd, android_fd, name, uid)
        except OSError as error:
            log('relay', name, 'not set up:', error)
    for name, server in servers.items():
        threading.Thread(target=serve_relay, args=(server, name), daemon=True).start()
        status['relays'].append(name)
    # pasta opens /dev/net/tun in Linux's /dev, which its systemd may still be populating.
    for _ in range(50):
        if os.path.exists('/dev/net/tun'):
            break
        time.sleep(0.2)
    delay, port, quick = 1, None, False
    while os.path.exists('/proc/1'):
        started = time.monotonic()
        status['linkPort'] = port = link_for_start(port, quick)
        argv = pasta_argv(app_uid, link=port)
        process = subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        status['pasta'] = process.pid
        write_status(status)
        log('pasta started as uid', app_uid, 'pid', process.pid, 'forwarding 22' + (f' and {port}' if port else ' only'))
        _out, err = process.communicate()
        log('pasta ended', process.returncode, (err or '').strip()[-500:])
        status['restarts'] += 1
        status['pasta'] = None
        write_status(status)
        if time.monotonic() - started < 10 and status['restarts'] == 3 and not status.get('up'):
            mark_failed('pasta ends at start: ' + (err or '').strip()[-200:])
        quick = time.monotonic() - started < 10
        status['up'] = status.get('up') or not quick
        delay = 1 if time.monotonic() - started > 60 else min(RESTART_MAX_S, delay * 2)
        time.sleep(delay)


def default_route_via_gateway(routes=None):
    if routes is None:
        try:
            with open('/proc/net/route') as stream:
                routes = stream.read()
        except OSError:
            return False
    for line in routes.splitlines()[1:]:
        fields = line.split()
        if len(fields) > 2 and fields[0] == INTERFACE and fields[1] == '00000000':
            gateway = socket.inet_ntoa(struct.pack('<I', int(fields[2], 16)))
            return gateway == GATEWAY
    return False


def status():
    """In Linux: up (0) when it has its own namespace with pasta's link and default route."""
    own = os.path.exists(f'/sys/class/net/{INTERFACE}') and default_route_via_gateway()
    print('Linux has its own network (as the Rungic app)' if own else
          'Linux shares Android\'s network now; the switch takes effect when Linux next starts')
    return 0


def global_ipv4(text):
    """(interface, address/prefix) of each global IPv4 address in `ip -j -4 addr show scope global`."""
    try:
        links = json.loads(text or '[]')
    except ValueError:
        return []
    return [(link.get('ifname'), f"{info.get('local')}/{info.get('prefixlen')}")
            for link in links for info in link.get('addr_info', [])
            if info.get('family') == 'inet' and info.get('scope') == 'global']


def network_state(addresses, routes, mode):
    """'own' when eth0 has pasta's address and default route; 'shared' when Linux shares Android's
    network: the switch was off at this start, or an address that pasta never gives is present (the
    Android side fell back to the shared network after a failure). None: not online yet. Android
    manages a shared network, so Linux has nothing to wait for then."""
    if mode != 'own':
        return 'shared'
    link = (INTERFACE, f'{ADDRESS}/{PREFIX}')
    if link in addresses and default_route_via_gateway(routes):
        return 'own'
    if any(address != link for address in addresses):
        return 'shared'
    return None


def read_addresses():
    try:
        result = subprocess.run(['ip', '-j', '-4', 'addr', 'show', 'scope', 'global'],
                                capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return []
    return global_ipv4(result.stdout) if result.returncode == 0 else []


def read_mode():
    try:
        with open(MODE_FILE) as stream:
            return stream.read().strip()
    except OSError:
        return 'shared'   # the Android side uses its own network only when this file says own


def wait_online(timeout=WAIT_ONLINE_S, poll=0.25):
    """network-online.target's condition: pasta configures eth0 from Android's side after the
    container started, so a unit that reads the network at its start (binds the address, copies it
    into a nested namespace, resolves a name) must start after it. Fails after `timeout`, as
    systemd-networkd-wait-online does; network-online.target is reached all the same."""
    mode = read_mode()
    deadline = time.monotonic() + timeout
    while True:
        state = network_state(read_addresses(), None, mode)   # None: /proc/net/route
        if state:
            print(f'{INTERFACE} {ADDRESS}/{PREFIX} via {GATEWAY}' if state == 'own' else
                  'Linux shares Android\'s network: Android configures it')
            return 0
        if time.monotonic() >= deadline:
            print(f'{INTERFACE} has no {ADDRESS}/{PREFIX} with a default route via {GATEWAY} after '
                  f'{timeout} s', file=sys.stderr)
            return 1
        time.sleep(poll)


def mode(enabled=None):
    """Write the switch where the Android side reads it at the next start."""
    if enabled is None:
        enabled = subprocess.run(['systemctl', 'is-enabled', '--quiet', SWITCH_UNIT]).returncode == 0
    value = 'own' if enabled else 'shared'
    folder = os.path.dirname(MODE_FILE)
    os.makedirs(folder, exist_ok=True)
    temporary = MODE_FILE + '.tmp'
    with open(temporary, 'w') as stream:
        stream.write(value + '\n')
    os.replace(temporary, MODE_FILE)
    print(f'{MODE_FILE}: {value}')
    return 0


def main(argv):
    if len(argv) >= 2 and argv[1] == 'host':
        if '--app-uid' not in argv:
            raise SystemExit('host needs --app-uid UID')
        uid = int(argv[argv.index('--app-uid') + 1])
        if uid < 10000:
            raise SystemExit('the app uid must be an Android app uid')
        host(uid)
        return 0
    if len(argv) >= 2 and argv[1] == 'status':
        return status()
    if len(argv) >= 2 and argv[1] == 'mode':
        return mode()
    if len(argv) >= 2 and argv[1] == 'wait-online':
        return wait_online()
    print(__doc__)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))

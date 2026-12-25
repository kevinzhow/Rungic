# SPDX-License-Identifier: MIT
"""Linux's own network (shared/platform/own-network.py, docs/116): pasta runs as the app's uid with
only the capabilities it needs, the relays pass on only Linux's root and user, the status reads
pasta's route, and the switch is written where the Android side reads it."""
import importlib.machinery
import json
import os
import importlib.util
import socket
import struct
import threading
from pathlib import Path

import pq

ROOT = Path(__file__).resolve().parents[2]


def load():
    path = ROOT / 'shared/platform/own-network.py'
    loader = importlib.machinery.SourceFileLoader('own_network', str(path))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader('own_network', loader))
    loader.exec_module(module)
    return module


# covers: desktop.network/E9
def test_pasta_runs_as_the_app_with_its_link_and_ports():
    argv = load().pasta_argv(10353, '/run/x/netns')
    assert argv[:4] == ['setpriv', '--reuid=10353', '--regid=10353', '--clear-groups']
    caps = '+sys_admin,+net_admin,+net_bind_service'
    assert f'--inh-caps={caps}' in argv and f'--ambient-caps={caps}' in argv
    assert '--runas' not in argv, 'pasta drops to the uid before entering the namespace and then cannot'
    tail = argv[argv.index('pasta'):]
    assert tail[tail.index('--netns') + 1] == '/run/x/netns'
    for flag, value in (('-I', 'eth0'), ('-a', '10.0.2.15'), ('-g', '10.0.2.2'), ('-t', '22,47390'), ('-T', 'auto')):
        assert tail[tail.index(flag) + 1] == value
    # Rungic Link's gateway port as configured (docs/123 §3), in the same spec as SSH's.
    tail = load().pasta_argv(10353, '/run/x/netns', link=50000)
    assert tail[tail.index('-t') + 1] == '22,50000' and tail.count('-t') == 1
    tail = load().pasta_argv(10353, '/run/x/netns', link=None)
    assert tail[tail.index('-t') + 1] == '22'


# covers: desktop.rungic-link/E8
def test_a_pasta_that_ends_at_start_with_the_link_port_starts_once_without_it():
    module = load()
    read = lambda: 50000                                              # noqa: E731
    assert module.link_for_start(None, False, read) == 50000          # the first start
    assert module.link_for_start(50000, False, read) == 50000         # after a long run: read again
    assert module.link_for_start(50000, True, read) is None           # ended at start: without it once
    assert module.link_for_start(None, True, read) == 50000           # still ending: not the port, try it again


# covers: desktop.rungic-link/E8
def test_the_forwarded_link_port_is_the_gateways_setting_read_safely(tmp_path):
    module = load()
    config = tmp_path / 'config.json'
    assert module.link_port(str(config)) == 47390                       # no setting: the default
    for value, port in ((50000, 50000), (1024, 1024), (65535, 65535), (22, 47390), (80, 47390), (0, 47390),
                        (70000, 47390), ('50000', 47390), (True, 47390), (None, 47390)):
        config.write_text(json.dumps({'port': value}))
        assert module.link_port(str(config)) == port, value
    for text in ('not json', '[50000]', '{"port": 50000' + ' ' * 70000 + '}'):
        config.write_text(text)
        assert module.link_port(str(config)) == 47390
    # Read as root from the user's home: never through a final link, never blocking on a FIFO.
    target = tmp_path / 'elsewhere.json'
    target.write_text(json.dumps({'port': 50001}))
    config.unlink()
    config.symlink_to(target)
    assert module.link_port(str(config)) == 47390
    config.unlink()
    os.mkfifo(config)
    assert module.link_port(str(config)) == 47390
    # The desktop user's (uid 1000) home; no such user: the default.
    os.unlink(config)
    config.write_text(json.dumps({'port': 50002}))
    (tmp_path / '.config/rungic-link').mkdir(parents=True)
    os.replace(config, tmp_path / '.config/rungic-link/config.json')
    module.pwd = type('pwd', (), {'getpwuid': staticmethod(lambda uid: type('e', (), {'pw_dir': str(tmp_path)}) if uid == 1000 else None)})
    assert module.link_port() == 50002

    def nobody(uid):
        raise KeyError(uid)
    module.pwd = type('pwd', (), {'getpwuid': staticmethod(nobody)})
    assert module.link_port() == 47390


# covers: desktop.network/E9
def test_a_relay_passes_on_root_and_the_user_and_refuses_others(monkeypatch):
    module = load()
    for uid, relayed in ((0, True), (1000, True), (1001, False)):
        client, peer = socket.socketpair()
        upstream, service = socket.socketpair()
        monkeypatch.setattr(module, 'peer_uid', lambda _conn, uid=uid: uid)
        connected = []
        thread = threading.Thread(target=module.relay_connection,
                                  args=(client, 'com.rungic.device.v1', lambda name: connected.append(name) or upstream))
        thread.start()
        if relayed:
            peer.sendall(b'ping')
            assert service.recv(4) == b'ping'
            service.sendall(b'pong')
            assert peer.recv(4) == b'pong'
            peer.close()
            service.close()
        thread.join(5)
        assert not thread.is_alive()
        assert connected == (['com.rungic.device.v1'] if relayed else [])
        for s in (peer, upstream, service):
            s.close()


# covers: desktop.network/E9
def test_each_relay_has_the_identity_its_clients_check():
    relayed = load().RELAYED
    assert relayed == {'com.rungic.device.v1': 0, 'com.rungic.calls.v1': 0, 'com.rungic.clipboard.v1': 2000,
                       'scrcpy_72756e67': 2000}
    # The clients' uid checks (root 授权) are rungic_services.connect's `uid` (docs/126 §3).
    link = pq.pinned('rungic-link')
    for path, expected in ((link / 'gateway/platform/rungic_services.py', 'if peer != uid'),
                           (link / 'gateway/platform/rungic_platform_transport.py', 'uid=0,'),
                           (link / 'gateway/platform/cellular_audio.py', 'uid=0,'),
                           (ROOT / 'shared/platform/clipboard.py', 'uid=2000,'),
                           # the screen server is the one Android's device backend starts as shell
                           (link / 'services/src/com/rungic/plasma/AndroidScreen.java', 'RootShell.su(),"2000"')):
        assert expected in path.read_text(), path


# covers: desktop.network/E9
def test_status_reads_pastas_default_route():
    module = load()
    gateway = format(struct.unpack('<I', socket.inet_aton('10.0.2.2'))[0], '08X')
    header = 'Iface\tDestination\tGateway\tFlags\n'
    assert module.default_route_via_gateway(header + f'eth0\t00000000\t{gateway}\t0003\n')
    assert not module.default_route_via_gateway(header + 'wlan0\t00000000\t011FA8C0\t0003\n')
    assert not module.default_route_via_gateway(header)


# covers: desktop.network/E9
def test_the_switch_is_written_for_the_next_start(monkeypatch, tmp_path):
    module = load()
    monkeypatch.setattr(module, 'MODE_FILE', str(tmp_path / 'host' / 'network-mode'))
    module.mode(True)
    assert (tmp_path / 'host' / 'network-mode').read_text() == 'own\n'
    module.mode(False)
    assert (tmp_path / 'host' / 'network-mode').read_text() == 'shared\n'


# covers: desktop.network/E9
def test_the_netns_path_is_reachable_for_the_app_uid_under_a_private_umask(monkeypatch, tmp_path):
    module = load()
    monkeypatch.setattr(module, 'RUN', str(tmp_path / 'run'))
    monkeypatch.setattr(module, 'NETNS', str(tmp_path / 'run/netns'))
    mounted = []
    monkeypatch.setattr(module.subprocess, 'run', lambda argv, check=False: mounted.append(argv) or
                        type('Result', (), {'returncode': 1 if argv[0] == 'mountpoint' else 0})())
    previous = os.umask(0o077)   # rungic-runtime's, which starts Linux at boot
    try:
        module.bind_netns()
    finally:
        os.umask(previous)
    assert (tmp_path / 'run').stat().st_mode & 0o777 == 0o755
    assert mounted[-1] == ['mount', '--bind', '/proc/1/ns/net', str(tmp_path / 'run/netns')]


def test_the_host_daemon_needs_an_app_uid():
    module = load()
    for argv in (['x', 'host'], ['x', 'host', '--app-uid', '0']):
        try:
            module.main(argv)
        except SystemExit as stop:
            assert stop.code
        else:
            raise AssertionError(argv)


# What `ip -j -4 addr show scope global` lists while pasta sets up eth0, and with a shared network.
PASTA_ETH0 = '[{"ifname": "eth0", "addr_info": [{"family": "inet", "local": "10.0.2.15", "prefixlen": 24, "scope": "global"}]}]'
ANDROID_WLAN = '[{"ifname": "lo", "addr_info": []}, {"ifname": "wlan0", "addr_info": [{"family": "inet", "local": "192.168.5.20", "prefixlen": 24, "scope": "global"}]}]'


def routes(gateway=None):
    header = 'Iface\tDestination\tGateway\tFlags\n'
    if gateway is None:
        return header + 'eth0\t0002000A\t00000000\t0001\n'
    return header + f"eth0\t00000000\t{format(struct.unpack('<I', socket.inet_aton(gateway))[0], '08X')}\t0003\n"


# covers: desktop.network/E10
def test_network_online_needs_pastas_address_and_default_route():
    module = load()
    own = module.global_ipv4(PASTA_ETH0)
    assert own == [('eth0', '10.0.2.15/24')]
    # Before pasta: no global address. pasta's link-local fallback when it found no address to copy
    # is not global either.
    assert module.global_ipv4('[]') == [] and module.global_ipv4('not json') == []
    assert module.global_ipv4('[{"ifname": "eth0", "addr_info": [{"family": "inet", "local": "169.254.2.1", '
                              '"prefixlen": 16, "scope": "link"}]}]') == []
    assert module.network_state([], routes('10.0.2.2'), 'own') is None
    assert module.network_state(own, routes(), 'own') is None, 'the address alone is not online'
    assert module.network_state(own, routes('10.0.2.2'), 'own') == 'own'
    # A shared network is Android's to configure: nothing to wait for.
    assert module.network_state([], routes(), 'shared') == 'shared'
    # The switch is on, but the Android side fell back to the shared network for this start: Android's
    # addresses are there, which pasta never gives.
    assert module.network_state(module.global_ipv4(ANDROID_WLAN), routes(), 'own') == 'shared'


# covers: desktop.network/E10
def test_wait_online_returns_once_pasta_configured_eth0_and_fails_after_the_timeout(monkeypatch, tmp_path, capsys):
    module = load()
    monkeypatch.setattr(module, 'MODE_FILE', str(tmp_path / 'network-mode'))
    (tmp_path / 'network-mode').write_text('own\n')
    polls = iter([[], [], [('eth0', '10.0.2.15/24')], [('eth0', '10.0.2.15/24')]])
    route = iter([False, True])   # asked only once eth0 has the address
    monkeypatch.setattr(module, 'read_addresses', lambda: next(polls))
    monkeypatch.setattr(module, 'default_route_via_gateway', lambda _routes=None: next(route))
    monkeypatch.setattr(module.time, 'sleep', lambda _s: None)
    assert module.wait_online(timeout=60) == 0
    assert 'eth0 10.0.2.15/24 via 10.0.2.2' in capsys.readouterr().out
    # Never configured: fails (network-online.target is reached all the same, as with
    # systemd-networkd-wait-online).
    monkeypatch.setattr(module, 'read_addresses', lambda: [])
    assert module.wait_online(timeout=0) == 1
    # No switch file: the Android side started Linux on the shared network.
    (tmp_path / 'network-mode').unlink()
    assert module.wait_online(timeout=0) == 0


# covers: desktop.network/E10
def test_the_wait_is_part_of_network_online_target_and_installed():
    import configparser
    import json
    unit = configparser.ConfigParser(interpolation=None, strict=False)
    unit.read(ROOT / 'desktop/rungic-network-wait-online.service')
    assert unit['Unit']['DefaultDependencies'] == 'no'
    assert 'network-online.target' in unit['Unit']['Before'].split()
    assert unit['Install']['WantedBy'] == 'network-online.target'
    assert unit['Service']['Type'] == 'oneshot' and unit['Service']['RemainAfterExit'] == 'yes'
    assert unit['Service']['ExecStart'] == '/usr/libexec/rungic-own-network wait-online'
    package = json.loads((ROOT / 'packaging/rungic-plasma-bridges/package.json').read_text())
    assert 'desktop/rungic-network-wait-online.service' in package['paths']
    assert 'rungic-network-wait-online.service' in package['units']['system'], 'enabled when installed'
    build = (ROOT / 'packaging/rungic-plasma-bridges/build.sh').read_text()
    assert 'rungic-network-wait-online; do' in build
    assert 'own-network.py" "$DESTDIR/usr/libexec/rungic-own-network"' in build

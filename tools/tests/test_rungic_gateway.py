# SPDX-License-Identifier: MIT
"""rungic-gateway (tools/rungic_gateway.py): the gateway on another computer. Step 0 (docs/126 §11): an
instance's own folders and environment, the adb forwards and the token copy (with a stand-in adb), the
services reached through them, and the LXC gateway's behaviour unchanged when none of the instance's
variables is set. 网关模式 (docs/129): which gateway it runs, install, serve, uninstall, the cable and the
Android screen.

The gateway is kevinzhow/rungic-link's. What needs it (its modules, or the real thing started) runs with
RUNGIC_LINK_SRC=<a kevinzhow/rungic-link checkout> and is skipped without; the rest uses a stand-in tree.
The gateway's own side of 网关模式 (登记, the phone link, pairing through the phone) is tested there."""
import hashlib
import json
import os
import secrets
import shutil
import signal
import socket
import stat
import ssl
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import uuid
from pathlib import Path
from unittest import mock

import pytest

ROOT = Path(__file__).resolve().parents[2]
for folder in ('shared/platform', 'agent/assistant', 'tools'):
    sys.path.insert(0, str(ROOT / folder))
import rungic_gateway as gw  # noqa: E402
import rungic_platform_transport as transport  # noqa: E402
import rungic_services as services  # noqa: E402

LINK_SRC = os.environ.get(gw.LINK_SRC_ENV)       # read once: tests below set a stand-in of their own
if LINK_SRC:
    sys.path.insert(0, str(Path(LINK_SRC) / 'gateway'))
    from rungic_link import backends, pairing, protocol  # noqa: E402
    from rungic_link.identity import Paths  # noqa: E402
needs_link = pytest.mark.skipif(not LINK_SRC, reason='needs the gateway: RUNGIC_LINK_SRC=<a kevinzhow/rungic-link checkout>')

TOKEN = b'Xq3v-0123456789abcdefghijklmnopqrstuvwxyzAB'      # 43 characters of base64url, as Token.java makes
SERIAL = 'X70TEST'
INSTANCE_VARIABLES = ('RUNGIC_SERVICES_TOKEN_FILE', 'RUNGIC_PLATFORM_SOCKET', 'RUNGIC_DEVICE_SOCKET', 'RUNGIC_PHONE_LINK',
                      'RUNGIC_SERVICES_LINK')
PHONE_VARIABLES = INSTANCE_VARIABLES
ADB = '/opt/android-sdk/platform-tools/adb'      # the adb install records, in a test


def stand_in_link(folder):
    """A kevinzhow/rungic-link checkout as RUNGIC_LINK_SRC names it: gateway/ with the launcher and the
    package (and what install leaves out: caches, tests, install.sh)."""
    gateway = folder / 'gateway'
    for name, text in {'bin/rungic-link': '#!/usr/bin/env python3\nprint("stand-in rungic-link")\n',
                       'rungic_link/__init__.py': '', 'rungic_link/gateway.py': '# the gateway\n',
                       'rungic_link/__pycache__/gateway.cpython-312.pyc': 'x', 'tests/test_x.py': '',
                       'install.sh': '#!/bin/sh\n'}.items():
        (gateway / name).parent.mkdir(parents=True, exist_ok=True)
        (gateway / name).write_text(text)
    (gateway / 'bin/rungic-link').chmod(0o755)
    return folder


@pytest.fixture
def link_src(tmp_path, monkeypatch):
    """RUNGIC_LINK_SRC on a stand-in tree: commands find a gateway without the network or the real one."""
    folder = stand_in_link(tmp_path / 'rungic-link')
    monkeypatch.setenv(gw.LINK_SRC_ENV, str(folder))
    return folder / 'gateway'


@pytest.fixture
def home(tmp_path, monkeypatch):
    monkeypatch.setenv('HOME', str(tmp_path / 'home'))
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(tmp_path / 'run'))
    for name in ('XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_CONFIG_HOME', *INSTANCE_VARIABLES):
        monkeypatch.delenv(name, raising=False)
    (tmp_path / 'home').mkdir()
    (tmp_path / 'run').mkdir()
    return tmp_path


class FakeAdb:
    """adb as the host's would answer, keeping its forward list."""

    def __init__(self, token=TOKEN, listed=None, state='device', model='X70 Air Pro'):
        self.token, self.state, self.model = token, state, model
        self.listed = dict(listed or {})
        self.calls = []

    def __call__(self, args, timeout=30):
        self.calls.append(list(args))

        def done(out=b'', code=0, err=b''):
            return subprocess.CompletedProcess(args, code, out, err)
        if args == ['forward', '--list']:
            return done(''.join(f'{s} {local} {remote}\n' for local, (s, remote) in self.listed.items()).encode())
        verb = args[2:]
        if verb == ['get-state']:
            return done(self.state.encode() + b'\n')
        if verb == ['exec-out', 'cat', gw.REMOTE_TOKEN]:
            return done(self.token + b'\n', 0) if self.token else done(b'', 1, b'cat: No such file or directory')
        if verb[:2] == ['forward', '--no-rebind']:
            self.listed[verb[2]] = (args[1], verb[3])
            return done()
        if verb[:2] == ['forward', '--remove']:
            del self.listed[verb[2]]
            return done()
        if verb == ['shell', 'getprop', 'ro.product.model']:
            return done(self.model.encode() + b'\n')
        raise AssertionError(f'unexpected adb {args}')

    def forwarded(self):
        return [c[4] for c in self.calls if c[2:4] == ['forward', '--no-rebind']]


OURS = {f'tcp:{p}': (SERIAL, f'tcp:{p}') for p in services.PORTS.values()}


# covers: desktop.rungic-link-nonroot/E6
def test_an_instance_has_its_own_folders_and_never_the_lxc_gateways(home):
    instance = gw.Instance.of(47390)
    env = instance.environment()
    data = home / 'home/.local/share/rungic-gateway/47390'
    assert env['XDG_CONFIG_HOME'] == str(data / 'config') and instance.settings == data / 'config/rungic-link/config.json'
    assert env['XDG_STATE_HOME'] == str(home / 'home/.local/state/rungic-gateway/47390')
    assert env['XDG_RUNTIME_DIR'] == str(home / 'run/rungic-gateway-47390')
    assert env['RUNGIC_SERVICES_TOKEN_FILE'] == str(data / 'phone/token')
    assert env['RUNGIC_PLATFORM_SOCKET'] == 'device-backend'
    assert str(ROOT / 'shared/platform') in env['PYTHONPATH'].split(os.pathsep)
    # Only the processes it starts get them: this process's environment is untouched.
    assert not any(name in os.environ for name in INSTANCE_VARIABLES)
    other = gw.Instance.of(47391)
    assert {other.data, other.state, other.runtime}.isdisjoint({instance.data, instance.state, instance.runtime})
    with mock.patch.dict(os.environ, {'RUNGIC_DEVICE_SOCKET': '/somewhere'}):
        assert 'RUNGIC_DEVICE_SOCKET' not in gw.Instance.of(47390).environment()
    with pytest.raises(gw.GatewayError):
        gw.Instance.of(80)


# covers: desktop.rungic-link-nonroot/E6
@needs_link
def test_rungic_link_finds_the_instances_folders_and_never_the_lxc_gateways(home):
    instance = gw.Instance.of(47390)
    with mock.patch.dict(os.environ, instance.environment(), clear=True):
        paths = Paths.from_env()
    data = home / 'home/.local/share/rungic-gateway/47390'
    assert paths.config == data / 'config/rungic-link'
    assert paths.settings == instance.settings
    assert paths.state == home / 'home/.local/state/rungic-gateway/47390/rungic-link'
    assert paths.control == home / 'run/rungic-gateway-47390/rungic-link.sock'


# covers: desktop.rungic-link-nonroot/E6
def test_forward_takes_the_four_ports_and_keeps_the_token_private(home, capsys):
    instance, adb = gw.Instance.of(47390), FakeAdb()
    assert gw.forward(instance, adb, SERIAL, free=lambda port: True) == 0
    assert adb.forwarded() == [f'tcp:{p}' for p in (24860, 24861, 24862, 24863)]
    assert all(c[:2] == ['-s', SERIAL] for c in adb.calls if c != ['forward', '--list'])
    assert instance.token.read_bytes() == TOKEN + b'\n'
    assert stat.S_IMODE(instance.token.stat().st_mode) == 0o600
    for folder in (instance.data, instance.token.parent, instance.settings.parent, instance.runtime):
        assert stat.S_IMODE(folder.stat().st_mode) == 0o700
    assert json.loads(instance.settings.read_text()) == {'listen': '0.0.0.0', 'port': 47390, 'name': 'X70 Air Pro'}
    assert json.loads(instance.forwarded.read_text()) == {"serial": SERIAL, "model": "X70 Air Pro"}
    out = capsys.readouterr()
    assert TOKEN.decode() not in out.out + out.err and '4 new' in out.out
    assert not (home / 'home/.config/rungic-link').exists()

    # Again: nothing new, and an edited config.json keeps its values (the name is not replaced).
    instance.settings.write_text(json.dumps({'listen': '192.0.2.5', 'port': 47390, 'name': 'X70'}))
    again = FakeAdb(listed=adb.listed)
    assert gw.forward(instance, again, SERIAL, name='other', free=lambda port: True) == 0
    assert again.forwarded() == []
    assert json.loads(instance.settings.read_text()) == {'listen': '192.0.2.5', 'port': 47390, 'name': 'X70'}


# covers: desktop.rungic-link-nonroot/E6
def test_forward_refuses_ports_it_does_not_own_before_anything_changes(home):
    instance = gw.Instance.of(47390)
    taken = FakeAdb(listed={'tcp:24861': ('G100', 'tcp:24861')})
    with pytest.raises(gw.GatewayError, match='already forwarded to G100'):
        gw.forward(instance, taken, SERIAL, free=lambda port: True)
    busy = FakeAdb()
    with pytest.raises(gw.GatewayError, match='24862 is in use'):
        gw.forward(instance, busy, SERIAL, free=lambda port: port != 24862)
    elsewhere = FakeAdb(listed={'tcp:24860': (SERIAL, 'tcp:9999')})
    with pytest.raises(gw.GatewayError, match='already forwarded'):
        gw.forward(instance, elsewhere, SERIAL, free=lambda port: True)
    assert taken.forwarded() == busy.forwarded() == elsewhere.forwarded() == []
    assert not instance.token.exists()


# covers: desktop.rungic-link-nonroot/E6
def test_forward_needs_the_phone_and_its_token_and_never_echoes_the_file(home):
    instance = gw.Instance.of(47390)
    with pytest.raises(gw.GatewayError, match='unauthorized'):
        gw.forward(instance, FakeAdb(state='unauthorized'), SERIAL, free=lambda port: True)
    with pytest.raises(gw.GatewayError, match='start the 本机服务 first'):
        gw.forward(instance, FakeAdb(token=b''), SERIAL, free=lambda port: True)
    odd = b'not a token, but something secret'
    with pytest.raises(gw.GatewayError) as failure:
        gw.forward(instance, FakeAdb(token=odd), SERIAL, free=lambda port: True)
    assert 'secret' not in str(failure.value)
    assert not instance.token.exists()


# covers: desktop.rungic-link-nonroot/E6
def test_unforward_removes_only_its_own_forwards_and_deletes_the_token(home):
    instance = gw.Instance.of(47390)
    adb = FakeAdb(listed={**OURS, 'tcp:27183': ('G100', 'localabstract:scrcpy')})
    gw.forward(instance, adb, SERIAL, free=lambda port: True)
    assert gw.unforward(instance, adb, SERIAL) == 0
    assert adb.listed == {'tcp:27183': ('G100', 'localabstract:scrcpy')}
    assert not instance.token.exists() and instance.settings.exists()      # identity and pairings stay


# covers: desktop.rungic-link-nonroot/E6
def test_the_hosts_adb_server_is_checked_and_never_started(monkeypatch):
    import rungic_device
    monkeypatch.setattr(rungic_device, 'adb_server', lambda: ['/fake/adb'])
    monkeypatch.setattr(rungic_device, 'config', lambda: {'RUNGIC_ADB_PORT': '15037'})
    ran = []

    def run(argv, **kwargs):
        ran.append(argv)
        return subprocess.CompletedProcess(argv, 0, b'Android Debug Bridge version 1.0.41\n', b'')
    monkeypatch.setattr(gw.subprocess, 'run', run)
    asked = []
    monkeypatch.setattr(gw, 'server_version', lambda port: asked.append(port) or None)
    with pytest.raises(gw.GatewayError, match='does not start one'):
        gw.system_adb()
    assert asked == [15037] and ran == []
    monkeypatch.setattr(gw, 'server_version', lambda port: 39)
    with pytest.raises(gw.GatewayError, match='would kill the server'):
        gw.system_adb()
    assert ran == [['/fake/adb', 'version']]
    monkeypatch.setattr(gw, 'server_version', lambda port: 41)
    adb = gw.system_adb()
    adb(['forward', '--list'])
    assert ran[-1] == ['/fake/adb', 'forward', '--list']


def test_a_listener_takes_a_port_but_time_wait_does_not():
    server = socket.create_server(("127.0.0.1", 0))
    port = server.getsockname()[1]
    client = socket.create_connection(("127.0.0.1", port))
    accepted, _ = server.accept()
    try:
        assert not gw.port_free(port)
    finally:
        server.close()
    accepted.close()                   # the server side closes first: its socket stays in TIME_WAIT
    client.close()
    assert gw.port_free(port)


def test_server_version_reads_host_version_only():
    server = socket.create_server(('127.0.0.1', 0))
    got = []

    def answer():
        conn, _ = server.accept()
        with conn:
            got.append(conn.recv(64))
            conn.sendall(b'OKAY00040029')
    thread = threading.Thread(target=answer)
    thread.start()
    try:
        assert gw.server_version(server.getsockname()[1]) == 0x29
    finally:
        thread.join(5)
        server.close()
    assert got == [b'000chost:version']


def exactly(conn, n):
    data = b''
    while len(data) < n and (part := conn.recv(n - len(data))):
        data += part
    return data


class Services:
    """The phone's 本机服务 as the forwards make them look: 127.0.0.1 ports, the token's handshake, one
    request line answered by `answer(name, request)` per connection."""

    def __init__(self, monkeypatch, secret, answer, wrong=()):
        self.secret, self.answer, self.wrong = secret, answer, set(wrong)
        self.servers, self.requests = {}, []
        for name in services.PORTS:
            server = socket.create_server(('127.0.0.1', 0))
            self.servers[name] = server
            threading.Thread(target=self.serve, args=(name, server), daemon=True).start()
        monkeypatch.setattr(services, 'PORTS', {n: s.getsockname()[1] for n, s in self.servers.items()})

    def serve(self, name, server):
        secret = secrets.token_bytes(32) if name in self.wrong else self.secret
        while True:
            try:
                conn, _ = server.accept()
            except OSError:
                return
            with conn:
                nc = exactly(conn, 32)
                ns = secrets.token_bytes(32)
                conn.sendall(ns + services.proof(secret, b'service', name, nc, ns))
                if exactly(conn, 32) != services.proof(secret, b'client', name, nc, ns):
                    continue
                request = json.loads(conn.makefile('rb').readline())
                if request.get('op') == 'watch':
                    # a host_watch thread another test left running (it never stops) gets here too while
                    # RUNGIC_SERVICES_TOKEN_FILE is set: not a request under test, and no answer
                    continue
                self.requests.append((name, request))
                conn.sendall(json.dumps(self.answer(name, request)).encode() + b'\n')

    def close(self):
        for server in self.servers.values():
            server.close()


# covers: desktop.rungic-link-nonroot/E6
def test_check_asks_each_service_through_the_token(home, monkeypatch, capsys):
    instance = gw.Instance.of(47390)
    instance.prepare()
    gw.write_private(instance.token, TOKEN + b'\n')
    phone = Services(monkeypatch, TOKEN, lambda name, request: {'ok': True})
    try:
        assert gw.check(instance) == 0
    finally:
        phone.close()
    assert sorted(phone.requests) == sorted(gw.CHECKS.items())
    assert capsys.readouterr().out.count('answers') == 3
    assert services.TOKEN_FILE_ENV not in os.environ

    stale = Services(monkeypatch, TOKEN, lambda name, request: {'ok': True}, wrong={'com.rungic.device.v1'})
    try:
        assert gw.check(instance) == 1
    finally:
        stale.close()
    assert 'did not prove the token' in capsys.readouterr().out


# covers: desktop.rungic-link-nonroot/E6
@needs_link
def test_the_instances_device_status_comes_from_the_device_backend(home, monkeypatch):
    """`status` (battery, network) has no platform bridge on the host: device-backend sends it to the
    device service, the same as telephony."""
    instance = gw.Instance.of(47390)
    instance.prepare()
    gw.write_private(instance.token, TOKEN + b'\n')

    def answer(name, request):
        if request == {'op': 'status'}:
            return {'battery': {'percent': 97, 'plugged': 2}, 'network': {'connected': True, 'transport': 'Wi-Fi'}}
        return {'modem': True, 'sim': 'ready', 'level': 3}
    phone = Services(monkeypatch, TOKEN, answer)
    env = instance.environment()
    for name in INSTANCE_VARIABLES:
        if name in env:
            monkeypatch.setenv(name, env[name])
    try:
        status = backends.DeviceBackend(module=transport).status()
    finally:
        phone.close()
    assert status == {'battery': 97, 'charging': True, 'network': 'wifi', 'signal': 3}
    assert [n for n, _ in phone.requests] == ['com.rungic.device.v1'] * 2


# covers: desktop.rungic-link-nonroot/E6
def test_lxc_mode_is_unchanged_without_the_instance_variables(monkeypatch):
    """Without RUNGIC_SERVICES_TOKEN_FILE, RUNGIC_PLATFORM_SOCKET, RUNGIC_DEVICE_SOCKET (the LXC gateway's
    unit sets none): the services' connect path and the endpoint routing are what they were."""
    for name in INSTANCE_VARIABLES:
        monkeypatch.delenv(name, raising=False)
    name = 'rungic-test-' + uuid.uuid4().hex                   # the abstract socket, as under root 授权
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind('\0' + name)
    server.listen(1)
    try:
        services.connect(name, 5, uid=os.getuid()).close()
    finally:
        server.close()

    assert transport.endpoint({'op': 'status'}) == transport.UI_DEFAULT
    assert transport.endpoint({'op': 'nsd-register'}) == transport.UI_DEFAULT
    assert transport.endpoint({'op': 'device-status'}) == transport.DEVICE_DEFAULT
    assert transport.endpoint({'op': 'watch', 'topics': ['display']}) == transport.DEVICE_DEFAULT
    monkeypatch.setenv('RUNGIC_PLATFORM_SOCKET', '/run/bridge.sock')           # the legacy/test override
    assert transport.endpoint({'op': 'status'}) == transport.endpoint({'op': 'sms'}) == '/run/bridge.sock'


# covers: desktop.rungic-link-nonroot/E6
@needs_link
def test_the_lxc_gateways_unit_alpns_and_pairing_digits_are_unchanged():
    """The LXC gateway's unit (kevinzhow/rungic-link gateway/systemd) sets none of the instance's variables
    (its comments may name them); the ALPN list and the pairing digits are what they were. What a TLS
    handshake negotiates without RUNGIC_PHONE_LINK is the gateway's own test (gateway/tests there)."""
    unit = (Path(LINK_SRC) / 'gateway/systemd/rungic-link.service').read_text()
    settings = [line for line in unit.splitlines() if line.strip() and not line.lstrip().startswith(('#', ';'))]
    assert settings
    assert not any(name in line for line in settings for name in (*INSTANCE_VARIABLES, 'XDG_'))
    assert protocol.ALPNS == ('rl-pair/1', 'rl-ctl/1', 'rl-audio/1', 'rl-rdp/1', 'rl-file/1')
    phone, mac = hashlib.sha256(b'phone').digest(), hashlib.sha256(b'mac').digest()
    assert pairing.LABEL == b'rungic-link-pair-v1'
    assert pairing.pair_code(bytes(32), bytes(32), bytes(32), bytes(32)) == '335678'     # test_rungic_link.py:42-44
    assert pairing.pair_code(phone, mac, bytes(range(32)), bytes(range(32, 64))) == '821944'


# covers: desktop.rungic-link-nonroot/E6
def test_device_backend_sends_every_request_to_the_device_service(monkeypatch):
    monkeypatch.setenv('RUNGIC_PLATFORM_SOCKET', 'device-backend')
    monkeypatch.delenv('RUNGIC_DEVICE_SOCKET', raising=False)
    for op in ('status', 'nsd-register', 'display-get', 'device-status', 'sms'):
        assert transport.endpoint({'op': op}) == transport.DEVICE_DEFAULT
    assert transport.endpoint({'op': 'watch', 'topics': ['capture']}) == transport.DEVICE_DEFAULT
    monkeypatch.setenv('RUNGIC_DEVICE_SOCKET', '/run/device.sock')
    assert transport.endpoint({'op': 'status'}) == '/run/device.sock'


# covers: desktop.rungic-link-nonroot/E6
def test_run_and_link_start_rungic_link_with_the_instance(home, link_src, monkeypatch, capsys):
    started = []
    monkeypatch.setattr(gw.os, 'execve', lambda path, argv, env: started.append((argv, env)))
    gw.main(['--port', '47391', 'run'])            # no token yet: it runs (pairing), the services wait
    assert 'after `forward SERIAL`' in capsys.readouterr().err
    instance = gw.Instance.of(47391)
    gw.write_private(instance.token, TOKEN + b'\n')
    gw.main(['--port', '47391', 'run', '--verbose'])
    assert capsys.readouterr().err == ''
    gw.main(['--port', '47391', 'link', 'forget', 'abcd'])
    (first, _), (run, env), (link, _) = started
    launcher = str(link_src / 'bin/rungic-link')
    assert first == [sys.executable, launcher, 'run']
    assert run == [sys.executable, launcher, 'run', '--verbose'] and link[2:] == ['forget', 'abcd']
    assert env['XDG_CONFIG_HOME'] == str(instance.data / 'config') and env['RUNGIC_PLATFORM_SOCKET'] == 'device-backend'
    assert env['PYTHONPATH'].split(os.pathsep)[:2] == [str(link_src), str(ROOT / 'shared/platform')]
    assert 'RUNGIC_PHONE_LINK' not in env and 'RUNGIC_SERVICES_LINK' not in env       # step 0: not 网关模式
    assert json.loads(instance.settings.read_text()) == {'listen': '0.0.0.0', 'port': 47391}
    gw.main(['--port', '47391', 'run', '--name', 'X70'])
    assert json.loads(instance.settings.read_text())['name'] == 'X70'
    instance.settings.write_text(json.dumps({'port': 47390}))
    assert gw.main(['--port', '47391', 'run']) == 1                             # not this instance's config


def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


# covers: desktop.rungic-link-nonroot/E6
@needs_link
def test_the_gateway_runs_as_an_instance(home):
    """The real rungic-link started by `run`: its identity and control socket in the instance's folders,
    `link status` reaching it, nothing in the LXC gateway's .config/rungic-link. Loopback only in a test."""
    port = free_port()
    runtime = tempfile.mkdtemp(prefix='gw-')         # a unix socket path has to stay under 108 bytes
    env = {k: v for k, v in os.environ.items() if k not in ('XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_CONFIG_HOME')}
    env['XDG_RUNTIME_DIR'] = runtime
    instance = gw.Instance.of(port, env)
    instance.prepare()
    gw.write_private(instance.token, TOKEN + b'\n')
    gw.write_private(instance.settings, json.dumps({'listen': '127.0.0.1', 'port': port, 'name': 'X70'}).encode())
    tool = [sys.executable, str(ROOT / 'tools/rungic_gateway.py'), '--port', str(port)]
    process = subprocess.Popen([*tool, 'run'], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        control = instance.runtime / 'rungic-link.sock'
        deadline = time.time() + 30
        while not control.exists() and time.time() < deadline and process.poll() is None:
            time.sleep(0.05)
        assert control.exists(), process.communicate(timeout=5)[0] if process.poll() is not None else 'no socket'
        status = subprocess.run([*tool, 'link', 'status'], env=env, capture_output=True, text=True, timeout=30)
        assert status.returncode == 0, status.stderr
        assert str(port) in status.stdout
        process.send_signal(signal.SIGTERM)
        output = process.communicate(timeout=15)[0]
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
        shutil.rmtree(runtime, ignore_errors=True)
    assert process.returncode == 0, output
    assert (instance.data / 'config/rungic-link/identity/cert.pem').exists()
    assert not (home / 'home/.config/rungic-link').exists()
    assert TOKEN.decode() not in output


# ---------------------------------------------------------------- 网关模式: install, serve, the cable (docs/129)

@pytest.fixture
def host(tmp_path, monkeypatch):
    """A home of its own for the rungic-gateway command."""
    monkeypatch.setenv('HOME', str(tmp_path / 'home'))
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(tmp_path / 'run'))
    for name in ('XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_CONFIG_HOME', *PHONE_VARIABLES):
        monkeypatch.delenv(name, raising=False)
    (tmp_path / 'home').mkdir()
    (tmp_path / 'run').mkdir()
    monkeypatch.setattr(gw, 'LIB', tmp_path / 'home/.local/lib/rungic-gateway')
    monkeypatch.setattr(gw, 'BIN', tmp_path / 'home/.local/bin/rungic-gateway')
    return tmp_path


class FakeLinger(gw.Linger):
    """loginctl on a folder of its own: enable-linger works unless `refuse` says why not."""

    def __init__(self, root, refuse=None):
        self.calls, self.refuse = [], refuse

        def run(argv, **kwargs):
            self.calls.append(argv[1])
            if self.refuse:
                return subprocess.CompletedProcess(argv, 1, '', self.refuse)
            (root / 'k').touch() if argv[1] == 'enable-linger' else (root / 'k').unlink(missing_ok=True)
            return subprocess.CompletedProcess(argv, 0, '', '')
        root.mkdir(parents=True, exist_ok=True)
        super().__init__('k', run, root)


def found_adb():
    def adb(args, timeout=30):
        raise AssertionError('install only records the adb')
    adb.prefix, adb.port = [ADB], 5037
    return adb


# covers: desktop.rungic-link-gateway-mode/E7
def test_install_copies_the_code_enables_and_starts_the_unit_and_turns_linger_on(host, link_src):
    """Kevin 2026-12-23 11:08Z: the gateway always runs, from boot, without a login."""
    calls, said = [], []
    instance = gw.Instance.of(47390)
    linger = FakeLinger(host / 'linger')
    result = gw.install(instance, ctl=lambda *a: calls.append(a), out=said.append, pair=lambda i: 0,
                        find=lambda: ('192.0.2.14', '198.51.100.3'), ready=lambda i: True, linger=linger, adb=found_adb)
    assert result == 0
    service = f'rungic-gateway@{instance.port}.service'
    assert calls == [('daemon-reload',), ('enable', service), ('restart', service)]
    assert linger.calls == ['enable-linger'] and linger.on() and instance.linger_mark.exists()
    assert json.loads(instance.adb_file.read_text()) == {'adb': [ADB], 'port': 5037}
    assert stat.S_IMODE(instance.adb_file.stat().st_mode) == 0o600
    for part in gw.CODE:
        assert (gw.LIB / part).exists(), part
    # the gateway in its own layout (its launcher finds the package beside bin/), and nothing else of it
    assert sorted(str(p.relative_to(gw.LIB / 'rungic-link')) for p in (gw.LIB / 'rungic-link').rglob('*')) == \
        ['bin', 'bin/rungic-link', 'rungic_link', 'rungic_link/__init__.py', 'rungic_link/gateway.py']
    assert os.access(gw.LIB / 'rungic-link/bin/rungic-link', os.X_OK)
    assert gw.gateway_tree(environ={}, root=gw.LIB) == gw.LIB / 'rungic-link'        # what the copy runs
    assert not list(gw.LIB.rglob('__pycache__'))
    unit = (host / 'home/.config/systemd/user/rungic-gateway@.service').read_text()
    assert f'ExecStart={sys.executable} %h/.local/lib/rungic-gateway/tools/rungic_gateway.py --port %i serve' in unit
    assert 'WantedBy=default.target' in unit and os.access(gw.BIN, os.X_OK)
    assert json.loads(instance.settings.read_text()) == {'listen': '0.0.0.0', 'port': 47390}
    assert any('192.0.2.14' in line and 'Rungic 助手' in line for line in said)
    assert any('198.51.100.3' in line and 'Rungic Link' in line for line in said)
    assert any('一直运行' in line and 'linger 开着' in line for line in said)
    assert any('自动走数据线' in line and ADB in line for line in said)
    # a second port is a second instance with its own folders and the same unit template; linger is on already
    calls.clear()

    def no_adb():
        raise gw.GatewayError('adb not found (set RUNGIC_ADB)')
    other = gw.Instance.of(47391)
    gw.install(other, ctl=lambda *a: calls.append(a), out=said.append, pair=lambda i: 0,
               find=lambda: ('192.0.2.14', '198.51.100.3'), ready=lambda i: True, linger=linger, adb=no_adb)
    assert calls[-1] == ('restart', f'rungic-gateway@{other.port}.service') and linger.calls == ['enable-linger']
    assert not other.linger_mark.exists() and not other.adb_file.exists()
    assert any('192.0.2.14:47391' in line for line in said)
    assert any('没有能用的 adb' in line and '只走 Wi-Fi' in line for line in said)


def test_install_says_so_when_linger_needs_an_administrator(host, link_src):
    said = []
    linger = FakeLinger(host / 'linger', refuse='Interactive authentication required.')
    gw.install(gw.Instance.of(47390), ctl=lambda *a: None, out=said.append, pair=lambda i: 0, find=lambda: (None, None),
               ready=lambda i: True, linger=linger, adb=found_adb)
    assert not gw.Instance.of(47390).linger_mark.exists()
    assert any('Interactive authentication required.' in line and 'sudo loginctl enable-linger k' in line for line in said)


# covers: desktop.rungic-link-gateway-mode/E7
def test_serve_runs_rungic_link_with_the_phone_link_and_the_instance(host, link_src, monkeypatch):
    started, forked = [], []
    monkeypatch.setattr(gw.os, 'execve', lambda path, argv, env: started.append((argv, env)))
    monkeypatch.setattr(gw, 'start_cable_follower', forked.append)
    gw.main(['--port', '47390', 'serve'])
    (argv, env), = started
    instance = gw.Instance.of(47390)
    assert forked == [instance]
    assert argv == [sys.executable, str(link_src / 'bin/rungic-link'), 'run']
    assert env['PYTHONPATH'].split(os.pathsep)[0] == str(link_src)
    assert env['RUNGIC_PHONE_LINK'] == str(instance.data / 'phone')
    assert env['RUNGIC_SERVICES_LINK'] == str(instance.runtime / 'phone-link.sock')
    assert env['RUNGIC_SERVICES_TOKEN_FILE'] == str(instance.data / 'phone/token')
    assert env['RUNGIC_PLATFORM_SOCKET'] == 'device-backend' and env['XDG_CONFIG_HOME'] == str(instance.data / 'config')
    assert json.loads(instance.settings.read_text())['listen'] == '0.0.0.0'


# covers: desktop.rungic-link-gateway-mode/E7
def test_uninstall_disables_turns_off_the_linger_it_turned_on_and_keeps_the_instances_unless_purged(host, link_src):
    instance = gw.Instance.of(47390)
    linger = FakeLinger(host / 'linger')
    gw.install(instance, ctl=lambda *a: None, out=lambda line: None, pair=lambda i: 0, find=lambda: (None, None),
               ready=lambda i: True, linger=linger, adb=found_adb)
    calls = []
    gw.uninstall(ctl=lambda *a: calls.append(a), out=lambda line: None, linger=linger)
    assert ('disable', '--now', f'rungic-gateway@{instance.port}.service') in calls
    assert linger.calls == ['enable-linger', 'disable-linger'] and not linger.on() and not instance.linger_mark.exists()
    assert not gw.LIB.exists() and not gw.BIN.exists()
    assert not (host / 'home/.config/systemd/user/rungic-gateway@.service').exists()
    assert instance.settings.exists()
    gw.uninstall(purge=True, ctl=lambda *a: None, out=lambda line: None, linger=linger)
    assert not instance.data.exists()
    # linger that was on before install stays on
    (host / 'linger/k').touch()
    gw.install(instance, ctl=lambda *a: None, out=lambda line: None, pair=lambda i: 0, find=lambda: (None, None),
               ready=lambda i: True, linger=linger, adb=found_adb)
    gw.uninstall(purge=True, ctl=lambda *a: None, out=lambda line: None, linger=linger)
    assert linger.on() and linger.calls == ['enable-linger', 'disable-linger']


def test_the_addresses_are_the_default_routes_and_the_meshs():
    class Done:
        def __init__(self, stdout):
            self.stdout = stdout
    mesh = ['5: sw0    inet 198.51.100.3/24 scope global sw0\n']
    asked = []

    def run(argv, **kwargs):
        asked.append(argv)
        if argv[:3] == ['ip', '-4', 'route']:
            return Done('192.0.2.1 via 192.0.2.254 dev eth0 src 192.0.2.14 uid 1000\n')
        assert argv == ['ip', '-4', '-o', 'addr', 'show', 'dev', gw.MESH_INTERFACE]
        return Done(mesh[0])
    assert gw.addresses(run) == ('192.0.2.14', '198.51.100.3')
    mesh[0] = ''                                                     # no mesh here: the phone's address
    assert gw.addresses(run) == ('192.0.2.14', '192.0.2.14')
    assert asked[0] == ['ip', '-4', 'route', 'get', '192.0.2.1']


class CableAdb:
    """This host's adb with phones plugged in: each with the helper id it reports and its reverse list."""

    def __init__(self, phones, sizes=None):
        self.phones = phones                       # serial -> helper id (None: no helper / not registered)
        self.reversed = {serial: {} for serial in phones}
        self.sizes = dict(sizes or {})             # serial -> what `wm size` prints
        self.forwarded, self.next_port = {}, 41000  # local -> (serial, remote); `forward tcp:0` takes the next port
        self.calls, self.prefix, self.port = [], [ADB], 5037

    def unplug(self, serial):
        """As adb does: the device and its forwards go."""
        self.phones.pop(serial)
        self.forwarded = {local: to for local, to in self.forwarded.items() if to[0] != serial}

    def __call__(self, args, timeout=30):
        self.calls.append(list(args))

        def done(out=b'', code=0):
            return subprocess.CompletedProcess(args, code, out, b'')
        if args == ['devices']:
            return done(('List of devices attached\n' + ''.join(f'{s}\tdevice\n' for s in self.phones)).encode())
        if args == ['forward', '--list']:
            return done(''.join(f'{s} {local} {remote}\n' for local, (s, remote) in self.forwarded.items()).encode())
        serial, verb = args[1], args[2:]
        if serial not in self.phones:
            return done(b'', 1)
        if verb == ['get-state']:
            return done(b'device\n')
        if tuple(verb) == gw.HELPER_ID:
            found = self.phones[serial]
            return done((f'Result: Bundle[{{id={found}}}]\n' if found else 'Result: Bundle[{}]\n').encode())
        if verb == ['reverse', '--list']:
            return done(''.join(f'{serial} {r} {l}\n' for r, l in self.reversed[serial].items()).encode())
        if verb[:2] == ['reverse', '--remove']:
            self.reversed[serial].pop(verb[2], None)
            return done()
        if verb[:1] == ['reverse']:
            remote, local = verb[-2:]
            if '--no-rebind' in verb and remote in self.reversed[serial]:
                return done(b'', 1)
            self.reversed[serial][remote] = local
            return done()
        if verb == ['shell', 'wm', 'size']:
            return done(self.sizes.get(serial, '').encode())
        if verb[:2] == ['forward', '--remove']:
            self.forwarded.pop(verb[2], None)
            return done()
        if verb[:1] == ['forward'] and len(verb) == 3:
            local, remote = verb[1:]
            if local == 'tcp:0':
                self.next_port += 1
                local = f'tcp:{self.next_port}'
            self.forwarded[local] = (serial, remote)
            return done(f'{local[4:]}\n'.encode() if verb[1] == 'tcp:0' else b'')
        raise AssertionError(f'unexpected adb {args}')

    def asked(self, serial):
        return sum(1 for c in self.calls if c[:2] == ['-s', serial] and tuple(c[2:]) == gw.HELPER_ID)

    def touched(self, serial):
        return [c[2:] for c in self.calls if c[:2] == ['-s', serial] and tuple(c[2:]) != gw.HELPER_ID]


# covers: desktop.rungic-link-gateway-mode/E7
def test_the_cable_asks_only_the_phone_it_knows_and_never_any_other_device(host, monkeypatch):
    """Kevin 2026-12-23 approved 自动切到数据线 with no command; the coordinator the same day: only serials the
    gateway knows (learned at 登记 or listed by hand) are asked; the G100 and any other device here are
    never asked or changed."""
    instance = gw.Instance.of(47390)
    instance.prepare()
    phone, other = 'a' * 64, 'b' * 64
    adb = CableAdb({'X70TEST': phone, 'G100TEST': None, 'ELSETEST': other})
    gw.write_private(instance.phone, json.dumps({'id': phone, 'name': 'X70', 'cert': 'x'}).encode())
    up = [True]
    monkeypatch.setattr(gw, 'server_version', lambda port: 41 if up[0] else None)
    now = [0.0]
    said = []
    follower = gw.CableFollower(instance, adb, clock=lambda: now[0], log=said.append)

    def follow(rounds):
        for _ in range(rounds):
            follower.step()
    # nothing known: no adb call at all, and status says why the cable is not used
    follow(3)
    assert adb.calls == []
    lines = []
    gw.status_cable(instance, lines.append)
    assert lines[0].startswith('数据线：不走，不知道这台手机是哪个 adb 设备') and str(instance.cable_allow) in lines[0]
    # listed by hand: only that serial is asked, and it gets the reverse
    instance.cable_allow.write_text(json.dumps({'serials': ['X70TEST', '-s; rm', 7]}))
    assert gw.known_serials(instance) == ['X70TEST']
    follow(3)
    assert adb.reversed['X70TEST'] == {'tcp:47398': 'tcp:47390'} and adb.asked('X70TEST') == 1
    assert adb.asked('G100TEST') == adb.asked('ELSETEST') == 0
    assert adb.touched('G100TEST') == adb.touched('ELSETEST') == []
    assert json.loads(instance.cable_state.read_text()) == {'adb': ADB, 'serial': 'X70TEST', 'screen': {'port': 41001}}
    lines = []
    gw.status_cable(instance, lines.append)
    assert lines == ['数据线：X70TEST 插在这台主机上，127.0.0.1:47398 接到网关']
    # re-plugged: the reverse comes back without asking again
    adb.reversed['X70TEST'].clear()
    follow(1)
    assert adb.reversed['X70TEST'] == {'tcp:47398': 'tcp:47390'} and adb.asked('X70TEST') == 1
    # another gateway's reverse on that port is not taken over
    adb.reversed['X70TEST'] = {'tcp:47398': 'tcp:47391'}
    follow(1)
    assert adb.reversed['X70TEST'] == {'tcp:47398': 'tcp:47391'}
    # a known serial whose helper reports another phone is left alone, and asked again after 10 minutes
    instance.cable_allow.write_text(json.dumps({'serials': ['ELSETEST']}))
    follow(2)
    assert adb.asked('ELSETEST') == 1 and adb.touched('ELSETEST') == []
    now[0] += gw.CABLE_RECHECK_S
    follow(1)
    assert adb.asked('ELSETEST') == 2 and adb.touched('ELSETEST') == []
    assert json.loads(instance.cable_state.read_text())['serial'] is None
    # no adb server: nothing is asked (this never starts one); nothing registered: nothing known
    up[0] = False
    calls = len(adb.calls)
    follow(2)
    assert len(adb.calls) == calls
    up[0] = True
    instance.phone.unlink()
    assert gw.known_serials(instance) == []
    follow(2)
    assert len(adb.calls) == calls and adb.asked('G100TEST') == 0


# covers: desktop.rungic-link-gateway-mode/E7
def test_registration_learns_which_adb_device_the_phone_is_and_forgetting_it_forgets_the_serial(host, monkeypatch):
    instance = gw.Instance.of(47390)
    instance.prepare()
    phone = 'a' * 64
    adb = CableAdb({'X70TEST': phone, 'G100TEST': None})
    monkeypatch.setattr(gw, 'server_version', lambda port: 41)
    said = []
    assert gw.learn_serial(instance, adb, said.append) is None and adb.calls == []        # nothing registered
    gw.write_private(instance.phone, json.dumps({'id': phone, 'name': 'X70', 'cert': 'x'}).encode())
    assert gw.learn_serial(instance, adb, said.append) == 'X70TEST'
    assert said[-1] == '数据线：X70TEST 就是这台手机，以后插在这台主机上就走数据线。'
    assert json.loads(instance.cable_serial.read_text()) == {'id': phone, 'serial': 'X70TEST'}
    assert gw.known_serials(instance) == ['X70TEST']
    assert adb.touched('G100TEST') == []                    # asked while registering, never changed
    # another phone registered: the learned serial is not that phone's
    gw.write_private(instance.phone, json.dumps({'id': 'c' * 64, 'name': 'Other', 'cert': 'x'}).encode())
    assert gw.known_serials(instance) == []
    # unplugged at 登记: said so, nothing written
    instance.cable_serial.unlink()
    adb.phones.clear()
    assert gw.learn_serial(instance, adb, said.append) is None and not instance.cable_serial.exists()
    assert said[-1].startswith('数据线：这台手机没插在这台主机上')


def test_uninstall_removes_the_cable_only_on_the_phone_it_knows(host, monkeypatch):
    instance = gw.Instance.of(47390)
    instance.prepare()
    phone = 'a' * 64
    adb = CableAdb({'X70TEST': phone, 'G100TEST': None})
    adb.reversed['X70TEST'] = {'tcp:47398': 'tcp:47390'}
    adb.reversed['G100TEST'] = {'tcp:47398': 'tcp:47390'}
    gw.write_private(instance.phone, json.dumps({'id': phone, 'name': 'X70', 'cert': 'x'}).encode())
    gw.write_private(instance.cable_serial, json.dumps({'id': phone, 'serial': 'X70TEST'}).encode())
    monkeypatch.setattr(gw, 'server_version', lambda port: 41)
    gw.uninstall(ctl=lambda *a: None, out=lambda line: None, adb=adb, linger=FakeLinger(host / 'linger'))
    assert adb.reversed['X70TEST'] == {} and adb.reversed['G100TEST'] == {'tcp:47398': 'tcp:47390'}
    assert adb.touched('G100TEST') == []


# ---- the Android screen over the cable (docs/129 §6) -----------------------------------------------

def installed_host():
    """A RemoteSurface Host where install-host puts it (an executable stand-in)."""
    exe = gw.host_root() / 'current' / gw.HOST_EXE
    exe.parent.mkdir(parents=True, exist_ok=True)
    exe.write_text('#!/bin/sh\necho "RemoteSurface Host 1.4.3"\n')
    exe.chmod(0o755)
    return exe


# covers: desktop.rungic-link-gateway-mode/E8
def test_the_cable_forwards_the_registered_phones_screen_port_and_reads_its_size(host, monkeypatch):
    """While the registered phone is plugged in, its screen port (24863) is forwarded to a free port here
    and its display's size read once per plug-in, both in cable.json for the gateway; unplugged, or no
    longer the registered phone, cable.json says so and the forward goes. Another device (the G100) is
    never forwarded or asked its size."""
    instance = gw.Instance.of(47390)
    instance.prepare()
    phone = 'a' * 64
    adb = CableAdb({'X70TEST': phone, 'G100TEST': None},
                   sizes={'X70TEST': 'Physical size: 1264x2780\n', 'G100TEST': 'Physical size: 1080x2400\n'})
    gw.write_private(instance.phone, json.dumps({'id': phone, 'name': 'X70', 'cert': 'x'}).encode())
    gw.write_private(instance.cable_serial, json.dumps({'id': phone, 'serial': 'X70TEST'}).encode())
    monkeypatch.setattr(gw, 'server_version', lambda port: 41)
    said = []
    follower = gw.CableFollower(instance, adb, clock=lambda: 0.0, log=said.append)
    follower.step()
    screen = {'port': 41001, 'width': 1264, 'height': 2780}
    assert adb.forwarded == {'tcp:41001': ('X70TEST', 'tcp:24863')}
    assert json.loads(instance.cable_state.read_text()) == {'adb': ADB, 'serial': 'X70TEST', 'screen': screen}
    if LINK_SRC:
        assert backends.cable_screen(instance.cable_state) == screen             # what the gateway reads
    assert said[-1] == 'rungic-gateway: its screen port is on 127.0.0.1:41001 (1264x2780)'
    lines = []
    gw.status_screen(instance, lines.append)
    assert lines == ['Android 画面：没装 RemoteSurface Host（rungic-gateway install-host 包.tar.gz）']
    installed_host()
    lines = []
    gw.status_screen(instance, lines.append)
    assert lines == ['Android 画面：经数据线（127.0.0.1:41001 接到手机的画面端口，屏幕 1264x2780），Host 在 127.0.0.1:47391']
    # the next rounds keep that forward and do not read the size again
    follower.step()
    follower.step()
    assert len(adb.forwarded) == 1
    assert [c for c in adb.calls if c[2:] == ['shell', 'wm', 'size']] == [['-s', 'X70TEST', 'shell', 'wm', 'size']]
    # unplugged: adb drops the forward, the gateway refuses the screen
    adb.unplug('X70TEST')
    follower.step()
    assert json.loads(instance.cable_state.read_text()) == {'adb': ADB, 'serial': None, 'screen': None}
    if LINK_SRC:
        assert backends.cable_screen(instance.cable_state) is None
    lines = []
    gw.status_screen(instance, lines.append)
    assert lines == ['Android 画面：只走数据线，手机插在这台主机上时才能看']
    # plugged in again, with a display size override: a new forward, the size read again
    adb.phones['X70TEST'] = phone
    adb.sizes['X70TEST'] = 'Physical size: 1264x2780\nOverride size: 1080x2376\n'
    follower.step()
    assert json.loads(instance.cable_state.read_text())['screen'] == {'port': 41002, 'width': 1080, 'height': 2376}
    # another phone registered: this one's screen forward goes
    gw.write_private(instance.phone, json.dumps({'id': 'c' * 64, 'name': 'Other', 'cert': 'x'}).encode())
    follower.step()
    assert adb.forwarded == {} and json.loads(instance.cable_state.read_text())['screen'] is None
    assert adb.asked('G100TEST') == 0 and adb.touched('G100TEST') == []


def test_the_screen_forward_reuses_the_phones_own_and_the_size_is_the_override_when_set(host):
    adb = CableAdb({'X70TEST': 'a' * 64, 'G100TEST': None})
    adb.forwarded = {'tcp:24863': ('X70TEST', 'tcp:24863'), 'tcp:5000': ('G100TEST', 'tcp:24863')}
    assert gw.screen_forward(adb, 'X70TEST') == 24863 and len(adb.forwarded) == 2        # 第 0 步's forward
    gw.unforward_screen(adb, 'X70TEST')
    assert 'tcp:24863' in adb.forwarded                                                   # `unforward` owns it
    del adb.forwarded['tcp:24863']
    assert gw.screen_forward(adb, 'X70TEST') == 41001
    gw.unforward_screen(adb, 'X70TEST')
    assert adb.forwarded == {'tcp:5000': ('G100TEST', 'tcp:24863')}                        # another device's stays
    assert gw.screen_forward(adb, 'GONETEST') is None                                     # adb refused
    for said, size in [('Physical size: 1264x2780\n', {'width': 1264, 'height': 2780}),
                       ('Physical size: 1264x2780\nOverride size: 1080x2376\n', {'width': 1080, 'height': 2376}),
                       ('', None), ('error: closed\n', None), ('Physical size: 0x0\n', None)]:
        adb.sizes['X70TEST'] = said
        assert gw.display_size(adb, 'X70TEST') == size, said


# covers: desktop.rungic-link-gateway-mode/E8
def test_install_writes_the_screen_unit_and_the_screen_hosts_own_login_once(host, link_src):
    """The screen's Host has its own login and certificate (never printed), on the port after the
    gateway's; its unit is started by the gateway, not at boot, and goes with it."""
    said = []
    instance = gw.Instance.of(47390)
    linger = FakeLinger(host / 'linger')

    def install():
        gw.install(instance, ctl=lambda *a: None, out=said.append, pair=lambda i: 0, find=lambda: (None, None),
                   ready=lambda i: True, linger=linger, adb=found_adb)
    install()
    unit = (host / 'home/.config/systemd/user/rungic-gateway-screen@.service').read_text()
    assert f'ExecStart={sys.executable} %h/.local/lib/rungic-gateway/tools/rungic_gateway.py --port %i screen-host' in unit
    assert 'PartOf=rungic-gateway@%i.service' in unit and 'WantedBy' not in unit
    login = json.loads(instance.screen_config.read_text())
    assert login['username'] == 'rungic' and len(login['password']) >= 24
    assert (login['address'], login['port']) == ('127.0.0.1', 47391)
    for path in (instance.screen_config, Path(login['certificate']), Path(login['privateKey'])):
        assert stat.S_IMODE(path.stat().st_mode) == 0o600, path
    assert stat.S_IMODE(instance.screen_dir.stat().st_mode) == 0o700
    assert not any(login['password'] in line for line in said)
    assert any(line.startswith('Android 画面：没装 RemoteSurface Host') for line in said)
    if LINK_SRC:
        # what the gateway gives a computer allowed android: this login, this certificate, this Host
        desktop = backends.DesktopBackend(environ=instance.phone_environment())
        assert (desktop.android_config, desktop.android_host) == (instance.screen_config, ('127.0.0.1', 47391))
        assert desktop.android_unit == f'rungic-gateway-screen@{instance.port}.service'
        assert desktop.cable == instance.cable_state
        assert desktop.user_runtime == str(host / 'run')
        der = ssl.PEM_cert_to_DER_cert(Path(login['certificate']).read_text())
        assert backends.certificate_sha256(login['certificate']) == hashlib.sha256(der).hexdigest()
    # installed again: the same login and certificate
    cert = Path(login['certificate']).read_bytes()
    install()
    assert json.loads(instance.screen_config.read_text()) == login and Path(login['certificate']).read_bytes() == cert


def bundle(folder, files, sums=None, extra=()):
    """A host/dist bundle as RemoteSurface's host/build.sh makes it, packed as install-host takes it."""
    dist = folder / 'dist'
    for name, data in files.items():
        (dist / name).parent.mkdir(parents=True, exist_ok=True)
        (dist / name).write_bytes(data)
        if name == gw.HOST_EXE:
            (dist / name).chmod(0o755)
    (dist / 'SHA256SUMS').write_text(sums if sums is not None else
                                     ''.join(f'{hashlib.sha256(d).hexdigest()}  {n}\n' for n, d in files.items()))
    archive = folder / 'host.tar.gz'
    with tarfile.open(archive, 'w:gz') as tar:
        tar.add(dist, arcname='dist')
        for member, data in extra:
            info = tarfile.TarInfo(member)
            info.size = len(data)
            tar.addfile(info, __import__('io').BytesIO(data))
    return archive


# covers: desktop.rungic-link-gateway-mode/E8
def test_install_host_checks_the_bundle_and_switches_current_and_leaves_another_hosts_install_alone(host, tmp_path):
    files = {gw.HOST_EXE: b'#!/bin/sh\necho "RemoteSurface Host 1.4.3"\n', 'lib/libfreerdp3.so.3': os.urandom(64)}
    theirs = host / 'home/.local/share/remote-surface-host/current'           # the computer's own Host
    theirs.mkdir(parents=True)
    (theirs / 'kept').write_text('x')
    said = []
    release = gw.install_host(bundle(tmp_path / 'a', files), out=said.append)
    root = gw.host_root()
    sums = (release / 'SHA256SUMS').read_bytes()
    assert release == root / 'releases' / hashlib.sha256(sums).hexdigest()[:16]
    assert os.readlink(root / 'current') == f'releases/{release.name}'
    assert (root / 'current' / gw.HOST_EXE).read_bytes() == files[gw.HOST_EXE]
    assert said == [f'RemoteSurface Host：RemoteSurface Host 1.4.3，装在 {release}（current 指向它）']
    assert [p.name for p in (root / 'releases').iterdir()] == [release.name]   # no staging left
    assert gw.install_host(bundle(tmp_path / 'b', files), out=said.append) == release      # again: checked, kept
    broken = {gw.HOST_EXE: b'#!/bin/sh\necho "libfreerdp3.so.3: cannot open shared object file" >&2\nexit 127\n'}
    for name, archive in [
            ('a file differs from SHA256SUMS', bundle(tmp_path / 'c', {**files, 'lib/libfreerdp3.so.3': b'other'},
                                                     sums=sums.decode())),
            ('no Host in it', bundle(tmp_path / 'd', {'lib/libx.so': b'x'})),
            ('a path out of it', bundle(tmp_path / 'e', files, extra=[('../outside', b'x')])),
            ('a Host that does not run here', bundle(tmp_path / 'f', broken)),
            ('not an archive', tmp_path / 'a/dist/SHA256SUMS')]:
        with pytest.raises(gw.GatewayError):
            gw.install_host(archive, out=said.append)
        assert os.readlink(root / 'current') == f'releases/{release.name}', name
        assert [p.name for p in (root / 'releases').iterdir()] == [release.name], name
    assert not (root / 'outside').exists() and not (root / 'releases/outside').exists()
    assert (theirs / 'kept').exists() and len(said) == 2


# covers: desktop.rungic-link-gateway-mode/E8
def test_screen_host_runs_rungic_android_host_with_the_instance_and_the_cable_and_never_the_phone_link(host, monkeypatch,
                                                                                                         capsys):
    started = []
    monkeypatch.setattr(gw.os, 'execve', lambda path, argv, env: started.append((argv, env)))
    instance = gw.Instance.of(47390)
    assert gw.main(['--port', '47390', 'screen-host']) == 1
    assert 'install-host' in capsys.readouterr().err and started == []
    exe = installed_host()
    assert gw.main(['--port', '47390', 'screen-host']) == 1
    assert 'rungic-gateway install' in capsys.readouterr().err and started == []
    instance.prepare()
    gw.write_private(instance.screen_config, b'{}')
    gw.main(['--port', '47390', 'screen-host'])
    (argv, env), = started
    assert argv == [sys.executable, str(gw.ANDROID_HOST), '--port', '47391']
    assert env['RUNGIC_REMOTE_HOST'] == str(exe) and env['RUNGIC_ANDROID_HOST_CONFIG'] == str(instance.screen_config)
    assert env['RUNGIC_SCREEN_CABLE'] == str(instance.cable_state) and env['RUNGIC_SERVICES_TOKEN_FILE'] == str(instance.token)
    assert env['XDG_RUNTIME_DIR'] == str(instance.runtime)            # its control socket where the gateway looks
    assert 'RUNGIC_SERVICES_LINK' not in env and 'RUNGIC_PHONE_LINK' not in env
    # and the gateway (serve) is told where that Host, its unit and the cable are
    env = instance.phone_environment()
    assert env['RUNGIC_ANDROID_HOST_PORT'] == '47391' and env['RUNGIC_ANDROID_HOST_UNIT'] == f'rungic-gateway-screen@{instance.port}.service'
    assert env['RUNGIC_ANDROID_HOST_CONFIG'] == str(instance.screen_config)
    assert env['RUNGIC_SCREEN_CABLE'] == str(instance.cable_state) and env['RUNGIC_USER_RUNTIME_DIR'] == str(host / 'run')
    assert env['XDG_RUNTIME_DIR'] == str(instance.runtime)


# covers: desktop.rungic-link-gateway-mode/E8
def test_uninstall_stops_the_screen_and_removes_its_unit_and_forward_and_with_purge_the_host(host, link_src, monkeypatch):
    instance = gw.Instance.of(47390)
    linger = FakeLinger(host / 'linger')
    gw.install(instance, ctl=lambda *a: None, out=lambda line: None, pair=lambda i: 0, find=lambda: (None, None),
               ready=lambda i: True, linger=linger, adb=found_adb)
    phone = 'a' * 64
    adb = CableAdb({'X70TEST': phone, 'G100TEST': None})
    adb.forwarded = {'tcp:41001': ('X70TEST', 'tcp:24863'), 'tcp:41002': ('G100TEST', 'tcp:24863')}
    gw.write_private(instance.phone, json.dumps({'id': phone, 'name': 'X70', 'cert': 'x'}).encode())
    gw.write_private(instance.cable_serial, json.dumps({'id': phone, 'serial': 'X70TEST'}).encode())
    monkeypatch.setattr(gw, 'server_version', lambda port: 41)
    exe = installed_host()
    calls = []
    gw.uninstall(ctl=lambda *a: calls.append(a), out=lambda line: None, adb=adb, linger=linger)
    port = instance.port
    assert calls[:2] == [('stop', f'rungic-gateway-screen@{port}.service'), ('disable', '--now', f'rungic-gateway@{port}.service')]
    assert not (host / 'home/.config/systemd/user/rungic-gateway-screen@.service').exists()
    assert adb.forwarded == {'tcp:41002': ('G100TEST', 'tcp:24863')}
    assert exe.exists() and instance.screen_config.exists()                   # kept unless purged
    gw.uninstall(purge=True, ctl=lambda *a: None, out=lambda line: None, linger=linger)
    assert not gw.host_root().exists() and not instance.screen_config.exists()


def test_the_adb_runner_talks_only_to_the_server_it_checked(host, monkeypatch):
    """A recorded port other than 5037: adb itself would go to 5037 (and start a server there)."""
    ran = []
    monkeypatch.setattr(gw, 'server_version', lambda port: 41)

    def run(argv, **kwargs):
        ran.append(kwargs.get('env', {}).get('ANDROID_ADB_SERVER_PORT'))
        return subprocess.CompletedProcess(argv, 0, b'Android Debug Bridge version 1.0.41\n', b'')
    monkeypatch.setattr(gw.subprocess, 'run', run)
    adb = gw.system_adb([ADB], 15037)
    adb(['devices'])
    assert adb.port == 15037 and ran == ['15037', '15037']


def test_serve_looks_at_the_cable_only_with_the_adb_install_recorded(host, monkeypatch):
    instance = gw.Instance.of(47390)
    instance.prepare()
    with pytest.raises(gw.GatewayError):
        gw.cable_adb(instance)                     # a serve without install never reaches for an adb
    seen = []
    monkeypatch.setattr(gw, 'system_adb', lambda prefix=None, port=None: seen.append((prefix, port)) or 'adb')
    gw.write_private(instance.adb_file, json.dumps({'adb': [ADB], 'port': 5037}).encode())
    assert gw.cable_adb(instance) == 'adb' and seen == [([ADB], 5037)]


def test_the_cable_waits_for_an_adb_server_that_comes_up_after_the_gateway(host, monkeypatch):
    """At boot the unit can start before anything has started the adb server: the cable is looked at
    once one is up, not never."""
    instance = gw.Instance.of(47390)
    instance.prepare()
    answers = [gw.GatewayError('no adb server on port 5037'), gw.GatewayError('no adb server on port 5037'), 'adb']

    def cable_adb(_instance):
        answer = answers.pop(0)
        if isinstance(answer, Exception):
            raise answer
        return answer
    monkeypatch.setattr(gw, 'cable_adb', cable_adb)
    slept, logged = [], []
    assert gw.cable_adb_when_up(instance, sleep=slept.append, log=logged.append) == 'adb'
    assert slept == [gw.CABLE_EVERY_S, gw.CABLE_EVERY_S]
    assert len(logged) == 1 and 'no adb server on port 5037' in logged[0]
    assert json.loads(instance.cable_state.read_text())['why'] == 'no adb server on port 5037'


def test_a_firewall_that_drops_by_default_gets_a_hint_with_the_lan_and_port():
    files = {'/etc/ufw/ufw.conf': 'ENABLED=yes\nLOGLEVEL=low\n', '/etc/default/ufw': 'IPV6=yes\nDEFAULT_INPUT_POLICY="DROP"\n'}
    hint = gw.firewall_hint('192.0.2.14', 47390, files.__getitem__)
    assert 'sudo ufw allow from 192.0.2.0/24 to any port 47390 proto tcp' in hint
    files['/etc/ufw/ufw.conf'] = 'ENABLED=no\n'
    assert gw.firewall_hint('192.0.2.14', 47390, files.__getitem__) is None

    def missing(path):
        raise FileNotFoundError(path)
    assert gw.firewall_hint('192.0.2.14', 47390, missing) is None


# ---- which gateway: RUNGIC_LINK_SRC, an install's own copy, the one packages/rungic-link pins ----------

# covers: desktop.rungic-link-gateway-mode/E7
def test_the_gateway_is_rungic_link_src_then_the_installs_copy_then_the_pinned_one(tmp_path):
    src = stand_in_link(tmp_path / 'checkout') / 'gateway'
    lib = tmp_path / 'lib'
    shutil.copytree(src, lib / 'rungic-link')
    pinned = stand_in_link(tmp_path / 'pinned') / 'gateway'
    unpacked = []

    def unpack(root):
        unpacked.append(root)
        return pinned
    env = {gw.LINK_SRC_ENV: str(tmp_path / 'checkout')}
    assert gw.gateway_tree(env, lib, unpack) == src                       # development: always that one
    assert gw.gateway_tree({}, lib, unpack) == lib / 'rungic-link'        # an install runs its own copy
    assert gw.gateway_tree({}, tmp_path / 'rungic', unpack) == pinned and unpacked == [tmp_path / 'rungic']
    with pytest.raises(gw.GatewayError, match='names a kevinzhow/rungic-link checkout'):
        gw.gateway_tree({gw.LINK_SRC_ENV: str(tmp_path)}, lib, unpack)       # no gateway/ there
    (pinned / 'rungic_link/__init__.py').unlink()
    shutil.rmtree(pinned / 'rungic_link')
    with pytest.raises(gw.GatewayError, match='no rungic_link'):
        gw.gateway_tree({}, tmp_path / 'rungic', unpack)


# covers: desktop.rungic-link-gateway-mode/E7
def test_the_pinned_gateway_is_what_tools_pq_source_makes_once_per_commit(tmp_path, monkeypatch):
    """The same source rungic-agent-screen ships: tools/pq.py source rungic-link (here a stand-in that
    makes the tree it would), into a folder of the pinned commit, made once."""
    sys.path.insert(0, str(ROOT / 'tools'))
    import pq
    root = tmp_path / 'rungic'
    (root / 'packages/rungic-link').mkdir(parents=True)
    shutil.copy(ROOT / 'packages/rungic-link/recipe.json', root / 'packages/rungic-link/recipe.json')
    made = []

    def source(name, output):
        made.append((name, Path(output)))
        shutil.copytree(stand_in_link(tmp_path / f'made{len(made)}') / 'gateway', output)
        return output
    monkeypatch.setattr(pq, 'source', source)
    commit = json.loads((ROOT / 'packages/rungic-link/recipe.json').read_text())['commit']
    tree = gw.pinned_gateway(root)
    assert tree == root / '.work/build/rungic-gateway' / f'rungic-link-{commit[:12]}'
    assert made == [('rungic-link', tree)] and (tree / 'bin/rungic-link').is_file()
    assert gw.pinned_gateway(root) == tree and len(made) == 1                 # a pin does not change
    assert gw.gateway_tree({}, root) == tree and len(made) == 1

    def fails(name, output):
        raise SystemExit('rungic-link: commit 0000 has tree 1111, recipe says 2222')
    monkeypatch.setattr(pq, 'source', fails)
    shutil.rmtree(tree)
    with pytest.raises(gw.GatewayError, match='recipe says'):
        gw.pinned_gateway(root)
    with pytest.raises(gw.GatewayError, match='RUNGIC_LINK_SRC'):
        gw.pinned_gateway(tmp_path / 'not-rungic')                             # no packages/rungic-link


# covers: desktop.rungic-link-gateway-mode/E7
@needs_link
def test_the_installed_copy_runs_the_gateway_without_the_checkout(host, monkeypatch):
    """install from RUNGIC_LINK_SRC, then the installed tool (as the unit and rungic-gateway run it, without
    RUNGIC_LINK_SRC) starts the copied gateway: rungic-link's own `pair --help`."""
    gw.install(gw.Instance.of(47390), ctl=lambda *a: None, out=lambda line: None, pair=lambda i: 0,
               find=lambda: (None, None), ready=lambda i: True, linger=FakeLinger(host / 'linger'), adb=found_adb)
    env = {k: v for k, v in os.environ.items() if k not in (gw.LINK_SRC_ENV, 'PYTHONPATH')}
    done = subprocess.run([sys.executable, str(gw.LIB / 'tools/rungic_gateway.py'), '--port', '47390', 'link', 'pair',
                           '--help'], capture_output=True, text=True, timeout=60, env=env)
    assert done.returncode == 0, done.stderr
    assert 'usage' in done.stdout.lower()

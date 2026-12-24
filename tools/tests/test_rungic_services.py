"""The gateway's side of the 本机服务 transport (shared/platform/rungic_services.py, docs/126 §3): under
有线/无线授权 a client and a service on 127.0.0.1 each prove they know the token before anything usable
is sent; under root 授权 the abstract socket and its uid check stay. The Android side is Token.java
(android/app/tests/TokenTest.java has the same proof vector)."""
import json
import os
import re
import secrets
import socket
import sys
import threading
import uuid
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'shared/platform'))
sys.path.insert(0, str(ROOT / 'agent/assistant'))
import rungic_services as services  # noqa: E402

TOKEN = b'test-token-0123456789abcdefghijklmnopqrstuvw'
NAME = 'com.rungic.calls.v1'


def exactly(conn, n):
    data = b''
    while len(data) < n:
        part = conn.recv(n - len(data))
        if not part:
            break
        data += part
    return data


def everything(conn):
    data = b''
    while True:
        try:
            part = conn.recv(65536)
        except OSError:
            break
        if not part:
            break
        data += part
    return data


def real_service(secret, name, reply=b'{"ok": true}\n'):
    """A service as Token.admits does it, then one request line and `reply`."""
    def run(conn):
        nc = exactly(conn, 32)
        if len(nc) != 32:
            return {'admitted': False}
        ns = secrets.token_bytes(32)
        conn.sendall(ns + services.proof(secret, b'service', name, nc, ns))
        theirs = exactly(conn, 32)
        if theirs != services.proof(secret, b'client', name, nc, ns):
            return {'admitted': False, 'after_nonce': theirs}
        line = b''
        while not line.endswith(b'\n'):
            part = conn.recv(1)
            if not part:
                break
            line += part
        conn.sendall(reply)
        return {'admitted': True, 'request': line}
    return run


def squatter(conn):
    """Something else on the port, without the token: it answers anything and keeps what it gets."""
    got = exactly(conn, 32)
    conn.sendall(secrets.token_bytes(64))
    return {'got': got + everything(conn)}


class Port:
    """One connection's worth of `behaviour` on a 127.0.0.1 port of the system's choosing."""
    def __init__(self, behaviour):
        self.server = socket.create_server(('127.0.0.1', 0))
        self.port = self.server.getsockname()[1]
        self.result = {}
        self.thread = threading.Thread(target=self.run, args=(behaviour,), daemon=True)
        self.thread.start()

    def run(self, behaviour):
        conn, _ = self.server.accept()
        with conn:
            conn.settimeout(5)
            self.result = behaviour(conn)
        self.server.close()

    def done(self):
        self.thread.join(5)
        return self.result


@pytest.fixture
def token_file(tmp_path, monkeypatch):
    path = tmp_path / 'token'
    path.write_bytes(TOKEN + b'\n')
    monkeypatch.setenv(services.TOKEN_FILE_ENV, str(path))
    return path


def on(monkeypatch, name, port):
    monkeypatch.setitem(services.PORTS, name, port.port)


# covers: desktop.rungic-link-nonroot/E5
def test_the_proofs_are_the_android_sides():
    nc, ns = bytes(range(32)), bytes(range(32, 64))
    assert services.proof(TOKEN, b'service', NAME, nc, ns).hex() == \
        '7d759d9411fb802e6ceee6a271aa6f17497de0eeb9ee0b94d62d7c35fafc8415'
    assert services.proof(TOKEN, b'client', NAME, nc, ns).hex() == \
        '77dfc9edb6adde005e892760d0e69dfdc4cc9ad65def955ffe5282e6414395fb'


# covers: desktop.rungic-link-nonroot/E5
def test_a_squatter_on_the_port_gets_a_random_nonce_and_nothing_else(token_file, monkeypatch):
    nonces = []
    for _ in range(2):
        port = Port(squatter)
        on(monkeypatch, NAME, port)
        with pytest.raises(PermissionError):
            services.connect(NAME, 5)
        got = port.done()['got']
        assert len(got) == 32, 'only the nonce: no proof, no request'
        nonces.append(got)
    assert nonces[0] != nonces[1]


# covers: desktop.rungic-link-nonroot/E5
def test_the_real_service_admits_the_client_and_its_request_follows(token_file, monkeypatch):
    port = Port(real_service(TOKEN, NAME))
    on(monkeypatch, NAME, port)
    with services.connect(NAME, 5) as sock:
        sock.sendall(b'{"op": "status"}\n')
        assert exactly(sock, 13) == b'{"ok": true}\n'
    assert port.done() == {'admitted': True, 'request': b'{"op": "status"}\n'}


# covers: desktop.rungic-link-nonroot/E5
def test_another_token_or_another_service_is_refused_before_the_client_proves_anything(token_file, monkeypatch):
    for service in (real_service(b'another-token', NAME), real_service(TOKEN, 'com.rungic.device.v1')):
        port = Port(service)
        on(monkeypatch, NAME, port)
        with pytest.raises(PermissionError):
            services.connect(NAME, 5)
        assert port.done() == {'admitted': False, 'after_nonce': b''}


# covers: desktop.rungic-link-gateway-mode/E8
def test_the_screen_over_the_cable_is_the_forwarded_port_with_the_same_handshake(token_file, monkeypatch, tmp_path):
    """docs/129 §6: connect(..., port=N) is 127.0.0.1:N (an adb forward to the phone's screen port), never
    the service's own port or the phone link, and usable only after the service proved the token."""
    name = 'scrcpy_72756e67'
    monkeypatch.setenv(services.LINK_ENV, str(tmp_path / 'no-phone-link.sock'))
    monkeypatch.setitem(services.PORTS, name, 1)
    port = Port(real_service(TOKEN, name))
    with services.connect(name, 5, port=port.port) as sock:
        sock.sendall(b'video\n')
        assert exactly(sock, 13) == b'{"ok": true}\n'
    assert port.done() == {'admitted': True, 'request': b'video\n'}
    port = Port(squatter)
    with pytest.raises(PermissionError):
        services.connect(name, 5, port=port.port)
    assert len(port.done()['got']) == 32
    monkeypatch.delenv(services.TOKEN_FILE_ENV)
    closed = socket.create_server(('127.0.0.1', 0))
    nobody = closed.getsockname()[1]
    closed.close()
    with pytest.raises(PermissionError, match='no services token'):          # before any connect
        services.connect(name, 5, port=nobody)


def test_an_empty_token_file_is_refused(tmp_path, monkeypatch):
    (tmp_path / 'token').write_bytes(b'\n')
    monkeypatch.setenv(services.TOKEN_FILE_ENV, str(tmp_path / 'token'))
    with pytest.raises(PermissionError):
        services.connect(NAME, 5)


def test_without_a_token_it_is_the_abstract_socket_and_its_uid(monkeypatch):
    monkeypatch.delenv(services.TOKEN_FILE_ENV, raising=False)
    name = 'rungic-test-' + uuid.uuid4().hex
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind('\0' + name)
    server.listen(4)
    try:
        if os.getuid() != 0:
            with pytest.raises(PermissionError, match='untrusted'):
                services.connect(name, 5, uid=0, refused='untrusted')
        services.connect(name, 5, uid=os.getuid()).close()
        services.connect(name, 5).close()
    finally:
        server.close()


# covers: desktop.rungic-link-nonroot/E5
def test_without_a_token_the_clients_are_mains_and_need_no_rungic_services(monkeypatch):
    """Under root 授权 (no token variable) the call client and the screen client take main's abstract
    socket and its checks, and never import rungic_services (a rungic-plasma-bridges without it)."""
    import importlib.machinery
    import importlib.util
    monkeypatch.delenv(services.TOKEN_FILE_ENV, raising=False)
    monkeypatch.setitem(sys.modules, 'rungic_services', None)
    import cellular_audio
    loader = importlib.machinery.SourceFileLoader('rungic_android_host_root', str(ROOT / 'agent/workspace/rungic-android-host'))
    host = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(host)
    name = 'rungic-test-' + uuid.uuid4().hex
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind('\0' + name)
    server.listen(4)
    try:
        monkeypatch.setattr(cellular_audio, 'ADDRESS', '\0' + name)
        if os.getuid() != 0:            # main's SO_PEERCRED check: the call backend runs as root
            with pytest.raises(PermissionError, match='untrusted cellular backend'):
                cellular_audio.connect()
        monkeypatch.setattr(host, 'SOCKET', name)
        sock = host.Scrcpy.connect()
        assert sock.family == socket.AF_UNIX and sock.gettimeout() == 15
        sock.close()
    finally:
        server.close()
    for connect in (cellular_audio.connect, host.Scrcpy.connect):   # no backend: main's error, not an import's
        with pytest.raises(ConnectionRefusedError):
            connect()


# covers: desktop.rungic-link-nonroot/E5
def test_the_gateways_clients_go_through_it(token_file, monkeypatch):
    """The device transport and the call client reach a service on 127.0.0.1 only after its proof."""
    import cellular_audio
    import rungic_platform_transport as transport
    monkeypatch.delenv('RUNGIC_DEVICE_SOCKET', raising=False)
    monkeypatch.delenv('RUNGIC_PLATFORM_SOCKET', raising=False)
    port = Port(real_service(TOKEN, 'com.rungic.device.v1', b'{"model": "X70"}\n'))
    on(monkeypatch, 'com.rungic.device.v1', port)
    assert transport.request({'op': 'device-status'}, timeout=5) == {'model': 'X70'}
    assert json.loads(port.done()['request']) == {'op': 'device-status'}

    port = Port(real_service(TOKEN, NAME, b'{"calls": []}\n'))
    on(monkeypatch, NAME, port)
    assert cellular_audio.request('status') == {'calls': []}
    assert json.loads(port.done()['request']) == {'op': 'status'}

    port = Port(squatter)
    on(monkeypatch, NAME, port)
    with pytest.raises(PermissionError):
        cellular_audio.request('status')
    assert len(port.done()['got']) == 32


def test_the_ports_and_names_are_the_android_sides():
    java = (ROOT / 'android/app/src/com/rungic/services/Endpoint.java').read_text()
    table = {name: int(port) for name, port in re.findall(r'case "([^"]+)": return (\d+);', java)}
    assert table == services.PORTS
    src = ROOT / 'android/app/src/com/rungic'
    assert 'CONTROL="com.rungic.calls.v1"' in (src / 'telephony/CallProtocol.java').read_text()
    assert 'SOCKET="com.rungic.device.v1"' in (src / 'plasma/DeviceDaemon.java').read_text()
    assert 'SOCKET="com.rungic.clipboard.v1"' in (src / 'clipboard/ClipboardDaemon.java').read_text()
    screen = (src / 'plasma/AndroidScreen.java').read_text()
    assert 'SCID=0x72756e67' in screen and 'String.format("scrcpy_%08x",SCID)' in screen
    assert "SOCKET = 'scrcpy_72756e67'" in (ROOT / 'agent/workspace/rungic-android-host').read_text()

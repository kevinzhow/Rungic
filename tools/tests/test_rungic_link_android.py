# SPDX-License-Identifier: MIT
"""Android's screen beyond its picture (docs/124 §7, docs/123 §7a), offline: rungic-android-host's
keys, typing, scrcpy messages and control socket against a fake scrcpy session; the gateway's
android.rotate / android.clipboard(.set) for the viewing computer only, android.files.list and the
rl-file/1 stream against a stand-in device backend, over real TLS on 127.0.0.1."""
import asyncio
import importlib.machinery
import importlib.util
import json
import os
import socket
import struct
import sys
import tempfile
import threading
import time
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tools/tests'))
sys.path.insert(0, str(ROOT / 'agent/workspace'))
sys.path.insert(0, str(ROOT / 'shared/platform'))
import rungic_platform_transport  # noqa: E402
from rungic_link import backends, pairing, protocol  # noqa: E402
from rungic_link.client import Client, LinkFailure  # noqa: E402
from rungic_link.gateway import Backends  # noqa: E402
from test_rungic_link import AndroidPhone, Running, home, make_gateway  # noqa: E402,F401


def load_host():
    loader = importlib.machinery.SourceFileLoader('rungic_android_host_input',
                                                  str(ROOT / 'agent/workspace/rungic-android-host'))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


host = load_host()


class Session:
    """A scrcpy session as the host drives it: records the calls."""

    def __init__(self):
        self.calls, self.meta = [], 0

    def key(self, action, keycode, repeat=0):
        self.calls.append(('key', action, keycode, repeat))

    def text(self, value):
        self.calls.append(('text', value))

    def set_clipboard(self, value, paste=False, sequence=0):
        if len(value.encode()) > host.CLIPBOARD_MAX:
            raise ValueError('clipboard text too large')
        self.calls.append(('clipboard', value, paste))

    def rotate(self):
        self.calls.append(('rotate',))


def android_host(session=None):
    """An AndroidHost without its RDP server: what the key, text and control paths use."""
    h = object.__new__(host.AndroidHost)
    h.session, h.buttons, h.held = session, 0, {}
    h.typing = host.Typing(h.type_text, settle=0.01)
    h.watchers, h.watch_lock = set(), threading.Lock()
    h.inputs = host.InputCounts()
    return h


# ---- rungic-android-host ---------------------------------------------------------------------------
# covers: desktop.rungic-link-android/E4
def test_the_toolbar_keys_are_pc_multimedia_scancodes_for_the_android_keys_of_the_same_name():
    ext = {code: key for (extended, code), key in host.KEYS.items() if extended}
    assert {ext[0x6A], ext[0x32], ext[0x5D], ext[0x30], ext[0x2E], ext[0x20], ext[0x5E]} == {4, 3, 82, 24, 25, 164, 26}
    assert (ext[0x6A], ext[0x32], ext[0x5D], ext[0x5E]) == (4, 3, 82, 26)          # Back, Home, Menu, Power
    assert (ext[0x30], ext[0x2E], ext[0x20]) == (24, 25, 164)                        # Volume up, down, mute
    assert host.KEYS[(0, 0x3D)] == 187, 'F3 stays recent apps'


# covers: desktop.rungic-link-android/E5
def test_a_mac_keyboard_has_every_key_mapped():
    """docs/124 §7.2: what a Mac keyboard (and a full one with a keypad) sends, by RDP scancode."""
    keys = host.KEYS
    punctuation = {0x0C: 69, 0x0D: 70, 0x1A: 71, 0x1B: 72, 0x2B: 73, 0x27: 74, 0x28: 75, 0x29: 68,
                   0x33: 55, 0x34: 56, 0x35: 76}
    assert all(keys[(0, c)] == k for c, k in punctuation.items())
    assert keys[(1, 0x53)] == 112, 'Fn+Delete is forward delete'
    assert [keys[(0, c)] for c in (0x3E, 0x3F, 0x40, 0x41, 0x42, 0x43, 0x44, 0x57, 0x58)] == list(range(134, 143))
    assert keys[(0, 0x3A)] == 115 and keys[(1, 0x52)] == 124                         # Caps Lock, Insert
    keypad = [keys[(0, c)] for c in (0x52, 0x4F, 0x50, 0x51, 0x4B, 0x4C, 0x4D, 0x47, 0x48, 0x49)]
    assert keypad == list(range(144, 154))
    assert (keys[(1, 0x35)], keys[(0, 0x37)], keys[(0, 0x4A)], keys[(0, 0x4E)], keys[(0, 0x53)]) == (154, 155, 156, 157, 158)
    assert keys[(1, 0x48)] == 19 and keys[(1, 0x4B)] == 21                           # arrows still extended
    assert keys[(1, 0x47)] == 122 and keys[(0, 0x47)] == 151, 'Home and keypad 7 differ by the extended flag'


# covers: desktop.rungic-link-android/E5
def test_a_held_key_repeats_with_a_count_and_starts_again_after_release():
    session = Session()
    h = android_host(session)
    for flags in (0, 0, 0, host.KBD_RELEASE, 0):
        h.keyboard(flags | host.KBD_EXTENDED, 0x6A)                                # held Back, released, again
    assert session.calls == [('key', 0, 4, 0), ('key', 0, 4, 1), ('key', 0, 4, 2), ('key', 1, 4, 0), ('key', 0, 4, 0)]


def type_units(h, text):
    for unit in struct.unpack(f'<{len(text.encode("utf-16-le")) // 2}H', text.encode('utf-16-le')):
        h.handle(host.Event(0, 4, 0, unit, 0, 0))


def wait_for(predicate, timeout=2.0):
    deadline = time.monotonic() + timeout
    while not predicate():
        assert time.monotonic() < deadline
        time.sleep(0.01)


# covers: desktop.rungic-link-android/E5
def test_typed_ascii_is_scrcpy_text_and_anything_else_is_pasted_through_the_clipboard():
    session = Session()
    h = android_host(session)
    h.generation = 0
    type_units(h, 'hi there')
    wait_for(lambda: session.calls)
    assert session.calls == [('text', 'hi there')], 'one burst, one message'
    session.calls.clear()
    type_units(h, '你好👍')                         # an IME commit and an emoji (a surrogate pair)
    wait_for(lambda: session.calls)
    assert session.calls == [('clipboard', '你好👍', True)]
    session.calls.clear()
    h.type_text('x' * 700)
    assert [c[1] for c in session.calls] == ['x' * 300, 'x' * 300, 'x' * 100]


# covers: desktop.rungic-link-android/E6
def test_scrcpy_messages_on_the_wire():
    a, b = socket.socketpair()
    s = object.__new__(host.Scrcpy)
    s.control, s.video, s.lock, s.meta = a, None, threading.Lock(), 0
    s.set_clipboard('é', paste=True)
    s.rotate()
    s.key(0, 4, 3)
    got = b.recv(100)
    assert got == (struct.pack('>BqBI', 9, 0, 1, 2) + 'é'.encode() + b'\x0b'
                   + struct.pack('>BBiii', 0, 0, 4, 3, 0))
    with pytest.raises(ValueError):
        s.set_clipboard('x' * (host.CLIPBOARD_MAX + 1))
    # Device messages: an acknowledgement, a UHID output and two clipboards, then the end.
    seen = []
    b.sendall(struct.pack('>Bq', 1, 7) + struct.pack('>BHH', 2, 1, 3) + b'abc'
              + struct.pack('>BI', 0, 6) + '复制'.encode() + struct.pack('>BI', 0, 2) + b'ok')
    b.shutdown(socket.SHUT_WR)
    s.device_messages(seen.append)
    assert seen == ['复制', 'ok']
    a.close()
    b.close()


class Rsh:
    """The RDP server's C ABI as the host calls it outside its loop: records disconnects."""

    def __init__(self):
        self.disconnected = []

    def rsh_server_disconnect(self, server, generation):
        self.disconnected.append(generation)


def wired_session():
    """A Scrcpy session on a socket pair, as AndroidHost drives it; -> (session, scrcpy's end)."""
    a, b = socket.socketpair()
    s = object.__new__(host.Scrcpy)
    s.control, s.video, s.lock, s.meta, s.width, s.height = a, socket.socket(socket.AF_UNIX), threading.Lock(), 0, 864, 1920
    return s, b


# covers: desktop.rungic-link-android/E8
def test_a_control_stream_that_fails_disconnects_the_viewer_instead_of_freezing_it():
    """G100 2026-12-22: a picture that stays while input goes nowhere looks like a hung app. Input
    that cannot be written to scrcpy (gone, or a 15 s send timeout that may have written half a
    message) ends that viewer: the computer says the remote desktop closed and can open it again."""
    s, b = wired_session()
    h = android_host(s)
    h.rsh, h.server, h.generation = Rsh(), None, 7
    h.handle(host.Event(7, 5, host.PTR_BUTTON1 | host.PTR_DOWN, 0, 10, 20))
    assert len(b.recv(100)) == 32 and (s.sent, s.failed) == (1, 0)
    b.close()                                          # scrcpy went away
    with pytest.raises(OSError):
        for _ in range(64):                            # the first writes may still be buffered
            h.handle(host.Event(7, 5, host.PTR_MOVE, 0, 11, 21))
    h.input_failed(OSError('broken'))
    assert h.rsh.disconnected == [7] and h.session is None and s.failed == 1
    # The loop goes on: the next event finds no session and is only counted.
    h.handle(host.Event(7, 5, host.PTR_MOVE, 0, 11, 21))
    assert h.inputs.take() == {'pointer': 2 + _, 'dropped': 1}


# covers: desktop.rungic-link-android/E8
def test_the_stats_line_shows_each_hop_even_when_nothing_moved():
    """Every 10 s while a viewer is connected: frames, acknowledgements, the RDP server's input count,
    the input this host handed on by kind and the control messages written to scrcpy, with zeros when
    a hop went quiet (G100 2026-12-22: no line at all after the picture stopped). No content."""
    snap = host.ServerStats()
    snap.connected, snap.queued_frames, snap.unacknowledged_frames = 1, 0, 2
    s, b = wired_session()
    s.sent, s.failed = 40, 0
    line = host.stats_line(10, [], [], [], snap, 0, {}, s)
    assert line == ('stats: 0 frames (0.0/s) ack p50 0.0 p95 0.0 ms; queue p50 0.0 p95 0.0 ms; send p50 0.0 ms; '
                    'queued 0 unacked 2; input rdp 0, host none, scrcpy sent 40 failed 0')
    counts = host.InputCounts()
    for kind in (5, 5, 3, 4, 6, 'dropped'):
        counts.count(kind)
    line = host.stats_line(10, [8.0, 12.0], [1.0], [2.0], snap, 6, counts.take(), s)
    assert line.startswith('stats: 1 frames (0.1/s) ack p50 12.0 p95 12.0 ms;')
    assert line.endswith('input rdp 6, host dropped 1 key 1 pointer 2 text 1 xpointer 1, scrcpy sent 40 failed 0')
    assert counts.take() == {}
    snap.connected = 0
    assert host.stats_line(10, [], [], [], snap, 0, {}, None) is None             # no viewer, nothing moved
    b.close()
    s.close()


# covers: desktop.rungic-link-android/E8
def test_scrcpy_ending_under_a_viewer_disconnects_it():
    """The picture's end (scrcpy exited) is the viewer's end too; a viewer that went first is not."""
    video, phone = socket.socketpair()
    s = object.__new__(host.Scrcpy)
    s.video, s.control, s.lock = video, None, threading.Lock()
    h = android_host(s)
    h.rsh, h.server, h.generation = Rsh(), None, 3
    phone.close()
    h.pump(s, 3)
    assert h.rsh.disconnected == [3]
    h.session = None                                  # the viewer had gone (stop): nothing more to end
    h.pump(s, 3)
    assert h.rsh.disconnected == [3]
    video.close()


# covers: desktop.rungic-link-android/E6
def test_the_control_socket_serves_the_viewer_session_and_pushes_the_phone_clipboard(tmp_path):
    session = Session()
    h = android_host(None)
    path = Path(tempfile.mkdtemp(prefix='rah-')) / 'c.sock'
    server = host.ControlServer(h, path)
    try:
        assert os.stat(path).st_mode & 0o777 == 0o600
        android = backends.AndroidBackend(control=path)
        with pytest.raises(protocol.LinkError) as caught:
            android.rotate()
        assert caught.value.code == 'unavailable' and caught.value.message == backends.NO_VIEW
        h.session = session
        android.rotate()
        android.clipboard_set('from the Mac', paste=True)
        assert session.calls == [('rotate',), ('clipboard', 'from the Mac', True)]

        async def follow():
            got = []
            async for text in android.watch():
                got.append(text)
                if len(got) == 2:
                    return got
        loop = asyncio.new_event_loop()
        task = loop.create_task(follow())

        def phone():
            wait_for(lambda: h.watchers)
            h.clipboard_changed('first')
            h.clipboard_changed('第二')
        threading.Thread(target=phone, daemon=True).start()
        assert loop.run_until_complete(asyncio.wait_for(task, 5)) == ['first', '第二']
        loop.run_until_complete(loop.shutdown_asyncgens())          # closes the watch connection
        loop.close()
        wait_for(lambda: not h.watchers)
    finally:
        server.close()


# ---- the gateway -----------------------------------------------------------------------------------
class Device:
    """rungic_platform_transport with the device backend's files (docs/124 §7.4): files-list answers
    `listing`; files-read sends `content` after its header; files-write keeps what it receives and
    answers `written`. Requests are recorded."""

    def __init__(self, listing=None, content=b'', written=None, header=None):
        self.listing, self.content, self.written, self.header = listing, content, written, header
        self.requests, self.received = [], bytearray()
        self.done = threading.Event()

    def request(self, data, timeout, **kwargs):
        self.requests.append(data)
        return self.listing if data['op'] == 'files-list' else AndroidPhone().request(data, timeout)

    def open_device(self, data, timeout=30):
        self.requests.append(data)
        ours, theirs = socket.socketpair()

        def serve():
            try:
                answer()
            except OSError:
                pass                                  # the gateway hung up first (an error header)
            self.done.set()

        def answer():
            with theirs:
                if data['op'] == 'files-read':
                    theirs.sendall(json.dumps(self.header or {'ok': True, 'name': data['path'].rsplit('/', 1)[-1],
                                                              'size': len(self.content)}).encode() + b'\n')
                    theirs.sendall(self.content)
                else:
                    while len(self.received) < data['size']:
                        chunk = theirs.recv(65536)
                        if not chunk:
                            return                    # cut short: the backend deletes its partial file
                        self.received += chunk
                    theirs.sendall(json.dumps(self.written).encode() + b'\n')
        threading.Thread(target=serve, daemon=True).start()
        return ours


def file_stream(client, where, header, body=b''):
    connection, reply = client.stream(where, protocol.ALPN_FILE, header)
    return connection, reply


def read_all(connection, size):
    data = bytearray(connection.take_rest())
    while len(data) < size:
        chunk = connection.sock.recv(65536)
        if not chunk:
            break
        data += chunk
    return bytes(data)


# covers: desktop.rungic-link-android/E6
def test_clipboard_and_rotation_belong_to_the_computer_viewing_android_only(home):
    root, paths = home
    echo = socket.create_server(('127.0.0.1', 0))

    def serve():
        while True:
            try:
                conn, _ = echo.accept()
            except OSError:
                return
            threading.Thread(target=lambda c=conn: [c.sendall(d) for d in iter(lambda: c.recv(65536), b'')], daemon=True).start()
    threading.Thread(target=serve, daemon=True).start()
    session = Session()
    h = android_host(session)
    control = Path(tempfile.mkdtemp(prefix='rah-')) / 'c.sock'
    server = host.ControlServer(h, control)
    android = backends.AndroidBackend(control=control)
    phone = AndroidPhone()
    gateway = make_gateway(paths, Backends(desktop=backends.DesktopBackend(module=phone), android=android),
                           confirmer=pairing.AutoConfirmer(), android_rdp=echo.getsockname())
    try:
        with Running(gateway) as running:
            viewer, other = Client(root / 'viewer'), Client(root / 'other')
            viewer.pair(running.where, 'viewer')
            other.pair(running.where, 'other')
            v_ctl, _ = viewer.control(running.where)
            o_ctl, _ = other.control(running.where)
            with pytest.raises(LinkFailure) as caught:
                viewer.request(v_ctl, 1, 'android.rotate')
            assert caught.value.code == 'unavailable', 'nobody views Android yet'
            stream, reply = viewer.stream(running.where, protocol.ALPN_RDP, {'screen': 'android'})
            assert reply == {'ok': True}
            viewer.request(v_ctl, 2, 'android.rotate')
            viewer.request(v_ctl, 3, 'android.clipboard.set', text='copied on the Mac', paste=True)
            assert session.calls == [('rotate',), ('clipboard', 'copied on the Mac', True)]
            with pytest.raises(LinkFailure) as caught:
                other.request(o_ctl, 1, 'android.clipboard.set', text='not yours')
            assert caught.value.code == 'unavailable'
            with pytest.raises(LinkFailure) as caught:
                viewer.request(v_ctl, 4, 'android.clipboard.set', text='x' * (1 << 18))
            assert caught.value.code == 'invalid'
            wait_for(lambda: h.watchers, 5)
            h.clipboard_changed('copied on the phone')
            event = v_ctl.receive()
            assert event == {'event': 'android.clipboard', 'text': 'copied on the phone'}
            # The other computer got nothing: its next frame is the answer to its next request.
            other.request(o_ctl, 2, 'desktop.screens')
            stream.close()
            wait_for(lambda: gateway.android_viewer is None, 5)
            wait_for(lambda: not h.watchers, 5)
            with pytest.raises(LinkFailure) as caught:
                viewer.request(v_ctl, 5, 'android.rotate')
            assert caught.value.code == 'unavailable', 'the picture closed: no more clipboard or rotation'
            assert session.calls == [('rotate',), ('clipboard', 'copied on the Mac', True)]
            v_ctl.close()
            o_ctl.close()
            log = (paths.actions).read_text()
            assert 'copied' not in log, 'clipboard text is never logged'
    finally:
        server.close()
        echo.close()


# covers: desktop.rungic-link-android/E7
def test_listing_the_shared_storage_stays_inside_it(home):
    root, paths = home
    listing = {'path': 'DCIM', 'entries': [{'name': 'Camera', 'dir': True, 'size': 0, 'mtime': 1}], 'truncated': False}
    device = Device(listing=listing)
    gateway = make_gateway(paths, Backends(android=backends.AndroidBackend(module=device)),
                           confirmer=pairing.AutoConfirmer())
    with Running(gateway) as running:
        client = Client(root / 'c')
        client.pair(running.where, 'mac')
        ctl, _ = client.control(running.where)
        reply = client.request(ctl, 1, 'android.files.list', path='/DCIM/')
        assert {k: reply[k] for k in ('path', 'entries', 'truncated')} == listing
        assert device.requests == [{'op': 'files-list', 'path': 'DCIM'}]
        for bad in ('../etc', 'a/./b', 'Android/data/x', 'android/OBB', 'a\0b', 7):
            with pytest.raises(LinkFailure) as caught:
                client.request(ctl, 2, 'android.files.list', path=bad)
            assert caught.value.code == 'invalid', bad
        device.listing = {'error': 'not_found: DCIM/Nope'}
        with pytest.raises(LinkFailure) as caught:
            client.request(ctl, 3, 'android.files.list', path='DCIM/Nope')
        assert caught.value.code == 'not_found'
        ctl.close()


# covers: desktop.rungic-link-android/E7
def test_a_dropped_file_goes_to_the_device_backend_and_its_result_comes_back(home):
    root, paths = home
    device = Device(written={'ok': True, 'path': 'Download/report (1).pdf'})
    gateway = make_gateway(paths, Backends(android=backends.AndroidBackend(module=device)),
                           confirmer=pairing.AutoConfirmer())
    with Running(gateway) as running:
        client = Client(root / 'c')
        client.pair(running.where, 'mac')
        body = os.urandom(300000)
        connection, reply = client.stream(running.where, protocol.ALPN_FILE,
                                          {'op': 'push', 'name': 'report.pdf', 'size': len(body), 'target': 'download'})
        assert reply == {'ok': True}
        connection.sock.sendall(body)
        assert connection.receive() == {'ok': True, 'target': 'download', 'path': 'Download/report (1).pdf'}
        connection.close()
        assert bytes(device.received) == body
        assert device.requests == [{'op': 'files-write', 'name': 'report.pdf', 'size': len(body), 'target': 'download'}]
        # An APK to install: the device's refusal comes back as `failed` with pm's reason.
        device.received, device.written = bytearray(), {'error': 'Failure [INSTALL_FAILED_VERSION_DOWNGRADE]'}
        connection, _ = client.stream(running.where, protocol.ALPN_FILE,
                                      {'op': 'push', 'name': 'app.APK', 'size': 3, 'target': 'install'})
        connection.sock.sendall(b'PK\x03')
        answer = connection.receive()
        assert answer['ok'] is False and answer['error']['code'] == 'failed'
        assert 'INSTALL_FAILED_VERSION_DOWNGRADE' in answer['error']['message']
        connection.close()
        for header, code in (({'op': 'push', 'name': 'a.txt', 'size': 1, 'target': 'install'}, 'invalid'),
                             ({'op': 'push', 'name': '', 'size': 1}, 'invalid'),
                             ({'op': 'push', 'name': 'a', 'size': -1}, 'invalid'),
                             ({'op': 'push', 'name': 'a', 'size': 1, 'target': 'system'}, 'invalid'),
                             ({'op': 'delete', 'path': 'a'}, 'invalid')):
            with pytest.raises(LinkFailure) as caught:
                client.stream(running.where, protocol.ALPN_FILE, header)
            assert caught.value.code == code, header
        # Cut short: the device backend sees the end before the size and drops the file.
        device.done.clear()
        connection, _ = client.stream(running.where, protocol.ALPN_FILE, {'op': 'push', 'name': 'big', 'size': 1000})
        connection.sock.sendall(b'x' * 10)
        connection.close()
        assert device.done.wait(5)
        actions = paths.actions.read_text()
        assert 'android.push' in actions and 'report' not in actions, 'sizes and targets only, no file names'


# covers: desktop.rungic-link-android/E7
def test_a_file_is_pulled_whole_and_the_stream_needs_the_android_grant(home):
    root, paths = home
    content = os.urandom(250000)
    device = Device(content=content)
    gateway = make_gateway(paths, Backends(android=backends.AndroidBackend(module=device)),
                           confirmer=pairing.AutoConfirmer())
    with Running(gateway) as running:
        client = Client(root / 'c')
        client.pair(running.where, 'mac')
        connection, reply = client.stream(running.where, protocol.ALPN_FILE, {'op': 'pull', 'path': 'DCIM/a.jpg'})
        assert reply == {'ok': True, 'name': 'a.jpg', 'size': len(content)}
        assert read_all(connection, len(content)) == content
        connection.close()
        for path in ('', '../x', 'Android/obb/game.obb'):
            with pytest.raises(LinkFailure) as caught:
                client.stream(running.where, protocol.ALPN_FILE, {'op': 'pull', 'path': path})
            assert caught.value.code == 'invalid', path
        device.header = {'error': 'not_found: DCIM/b.jpg'}
        with pytest.raises(LinkFailure) as caught:
            client.stream(running.where, protocol.ALPN_FILE, {'op': 'pull', 'path': 'DCIM/b.jpg'})
        assert caught.value.code == 'not_found'
        gateway.confirmer = pairing.AutoConfirmer(grants=['desktop'])
        linux_only = Client(root / 'linux-only')
        linux_only.pair(running.where, 'linux only')
        with pytest.raises(LinkFailure) as caught:
            linux_only.stream(running.where, protocol.ALPN_FILE, {'op': 'pull', 'path': 'DCIM/a.jpg'})
        assert caught.value.code == 'not_granted'


# covers: desktop.rungic-link-android/E7
def test_streaming_device_requests_go_to_the_device_backend_only():
    assert rungic_platform_transport.STREAM_OPS <= rungic_platform_transport.DEVICE_OPS
    assert rungic_platform_transport.endpoint({'op': 'files-read'}) == rungic_platform_transport.DEVICE_DEFAULT
    with pytest.raises(ValueError):
        rungic_platform_transport.open_device({'op': 'files-list'})
    path = Path(tempfile.mkdtemp(prefix='rdv-')) / 'device.sock'
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(str(path))
    server.listen(1)
    os.environ['RUNGIC_DEVICE_SOCKET'] = str(path)
    try:
        sock = rungic_platform_transport.open_device({'op': 'files-write', 'name': 'a', 'size': 1, 'target': 'download'})
        conn, _ = server.accept()
        assert json.loads(conn.makefile('rb').readline()) == {'op': 'files-write', 'name': 'a', 'size': 1, 'target': 'download'}
        sock.close()
        conn.close()
    finally:
        del os.environ['RUNGIC_DEVICE_SOCKET']
        server.close()

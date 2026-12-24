# SPDX-License-Identifier: MIT
"""rungic-android-host, Android's screen for a computer (docs/124 §7), offline: its keys, typing,
scrcpy messages, the viewer's control stream and the scrcpy handshake against a fake scrcpy session.
Rungic Link's gateway talking to its control socket is tested with the gateway (kevinzhow/rungic-link,
gateway/tests/test_rungic_link_android.py)."""
import importlib.machinery
import importlib.util
import json
import os
import secrets
import socket
import struct
import sys
import threading
import time
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'shared/platform'))     # rungic_services, which the host imports in gateway mode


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


# covers: desktop.rungic-link-android/E2
def test_the_android_host_opens_control_only_after_scrcpys_first_byte(monkeypatch):
    """docs/124: through a relay a connect succeeds before scrcpy accepts it, so the control socket is
    opened only once the video socket has read scrcpy's first byte; a relay with nobody behind it
    (closed at once) is retried."""
    import importlib.machinery
    import importlib.util
    loader = importlib.machinery.SourceFileLoader('rungic_android_host_handshake',
                                                  str(ROOT / 'agent/workspace/rungic-android-host'))
    host = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(host)
    name = f'rungic-test-scrcpy-{os.getpid()}-{time.monotonic_ns()}'
    monkeypatch.setattr(host, 'SOCKET', name)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind('\0' + name)
    server.listen(4)
    events = []

    def scrcpy():
        dead, _ = server.accept()   # a relay with nobody behind it yet
        dead.close()
        video, _ = server.accept()
        events.append('video')
        time.sleep(0.2)             # scrcpy writes its byte a while after the relayed connect
        events.append('byte')
        video.sendall(b'\0')
        control, _ = server.accept()
        events.append('control')
        video.sendall(b'h264' + struct.pack('>III', 0x80000000, 864, 1920))
        time.sleep(0.5)
        video.close()
        control.close()

    thread = threading.Thread(target=scrcpy, daemon=True)
    thread.start()
    try:
        session = host.Scrcpy(wait=3)
        assert (session.width, session.height) == (864, 1920)
        assert events == ['video', 'byte', 'control']
        session.video.close()
        session.control.close()
    finally:
        thread.join(2)
        server.close()


# The X70's own SPS and PPS (scrcpy 5.1, 872x1920, 2026-12-23 03:51Z): the config packet scrcpy sends first.
X70_CONFIG = bytes.fromhex('000000016764002aacb406e078f2f3506060506d0a1350' '0000000168ee06f2c0')


class Submitted:
    """The RDP server's C ABI as pump calls it: every frame submitted, with its size and key flag."""

    def __init__(self):
        self.frames, self.disconnected = [], []

    def rsh_server_snapshot(self, server, snap):
        pass                                           # nothing queued

    def rsh_server_submit(self, server, generation, data, size, width, height, key):
        self.frames.append((bytes(data[:size]), width, height, key))
        return 1

    def rsh_server_disconnect(self, server, generation):
        self.disconnected.append(generation)


def services_scrcpy(token, frames, width=872, height=1920):
    """The phone's 本机服务 behind an adb forward of its screen port: each connection proves the token
    (Token.admits) before scrcpy's bytes; the video one gets the first byte, the codec, the session
    and `frames` [(flags, data)]. -> (the listening socket, the thread, what it saw)."""
    import rungic_services
    server = socket.create_server(('127.0.0.1', 0))
    seen = {'admitted': 0}

    def run():
        conns = []
        try:
            for _ in range(2):
                conn, _ = server.accept()
                conn.settimeout(5)
                nc = host.exactly(conn, 32)
                ns = secrets.token_bytes(32)
                conn.sendall(ns + rungic_services.proof(token, b'service', host.SOCKET, nc, ns))
                if host.exactly(conn, 32) != rungic_services.proof(token, b'client', host.SOCKET, nc, ns):
                    conn.close()
                    return
                seen['admitted'] += 1
                conns.append(conn)
                if len(conns) == 1:
                    conn.sendall(b'\0')                      # send_dummy_byte, then the control socket
            video, control = conns
            video.sendall(b'h264' + struct.pack('>III', 0x80000000, width, height))
            for flags, data in frames:
                video.sendall(struct.pack('>QI', flags, len(data)) + data)
        except (EOFError, OSError):
            pass                                               # the client gave up (another token)
        finally:
            for conn in conns:
                conn.close()
            server.close()
    thread = threading.Thread(target=run, daemon=True)
    thread.start()
    return server, thread, seen


# covers: desktop.rungic-link-gateway-mode/E8
def test_in_gateway_mode_the_host_takes_the_picture_only_through_the_cable_and_the_token(tmp_path, monkeypatch):
    """docs/129 §6, as `rungic-gateway screen-host` runs it: its own RemoteSurface Host and login, and
    scrcpy reached on the port cable.json names (the adb forward to the phone's screen port) after the
    本机服务 proved the token; not at all while the phone is not plugged in here. Its frames go to the
    RDP server at the session's size, the config packet ahead of the keyframe."""
    token = b'Xq3v-0123456789abcdefghijklmnopqrstuvwxyzAB'
    (tmp_path / 'token').write_bytes(token)
    cable = tmp_path / 'cable.json'
    monkeypatch.setenv('RUNGIC_SERVICES_TOKEN_FILE', str(tmp_path / 'token'))
    monkeypatch.setenv('RUNGIC_SCREEN_CABLE', str(cable))
    monkeypatch.setenv('RUNGIC_REMOTE_HOST', str(tmp_path / 'rsh/current/bin/remote-surface-host'))
    monkeypatch.setenv('RUNGIC_ANDROID_HOST_CONFIG', str(tmp_path / 'screen/host.json'))
    monkeypatch.setenv('RUNGIC_SERVICES_LINK', str(tmp_path / 'no-phone-link.sock'))   # never the phone link
    cabled = load_host()
    assert cabled.HOST == tmp_path / 'rsh/current' and cabled.CONFIG == tmp_path / 'screen/host.json'
    for found in (None, {'adb': 'adb', 'serial': None, 'screen': None}, {'adb': 'adb', 'serial': 'PHONE0000A', 'screen': None},
                  {'adb': 'adb', 'serial': 'PHONE0000A', 'screen': {'port': 0}}):
        cable.unlink(missing_ok=True)
        if found:
            cable.write_text(json.dumps(found))
        with pytest.raises(OSError, match='not plugged in'):
            cabled.Scrcpy.connect()
    key, delta = b'\0\0\0\1\x65' + os.urandom(3000), b'\0\0\0\1\x41' + os.urandom(300)
    frames = [(1 << 62, X70_CONFIG), ((1 << 61) | 1000, key), (34000, delta), (68000, delta)]
    server, thread, seen = services_scrcpy(token, frames)
    cable.write_text(json.dumps({'adb': 'adb', 'serial': 'PHONE0000A', 'screen': {'port': server.getsockname()[1],
                                                                            'width': 1264, 'height': 2780}}))
    session = cabled.Scrcpy(wait=3)
    assert (session.width, session.height) == (872, 1920) and seen['admitted'] == 2
    h = android_host(session)
    h.rsh, h.server, h.generation = Submitted(), None, 4
    h.pump(session, 4)
    thread.join(5)
    assert h.rsh.frames == [(cabled.normalize_annexb_sps(X70_CONFIG) + key, 872, 1920, 1),
                            (delta, 872, 1920, 0), (delta, 872, 1920, 0)]
    assert h.rsh.disconnected == [4]                    # the picture ended: so does the viewer
    session.close()
    # another token behind the port: nothing usable is sent, scrcpy is never reached
    server, thread, seen = services_scrcpy(b'another-token-0123456789abcdefghijklmnopqrs', frames)
    cable.write_text(json.dumps({'adb': 'adb', 'serial': 'PHONE0000A', 'screen': {'port': server.getsockname()[1]}}))
    with pytest.raises(PermissionError):
        cabled.Scrcpy.connect()
    thread.join(5)
    assert seen['admitted'] == 0

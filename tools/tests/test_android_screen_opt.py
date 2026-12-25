# SPDX-License-Identifier: MIT
"""Unit tests for Android screen latency optimizations (docs/124, #112):
- AndroidScreen.arguments() profile options (operating-rate=240, color-standard=4, 90 Hz lan lock)
- scrcpy-server patch queue registration for 04-mirror-refresh-rate.patch
- rungic-android-host SPS VUI normalizer (0/6/0 -> 6/6/6, stripped VUI -> zero-reorder, B-frame preservation)
"""
import importlib.machinery
import importlib.util
from pathlib import Path
import re

import pq

LINK = pq.pinned('rungic-link')          # the Host, AndroidScreen.java and scrcpy's patches (docs/123)


def _load_android_host():
    path = LINK / 'gateway/platform/rungic-android-host'
    loader = importlib.machinery.SourceFileLoader('rungic_android_host_mod', str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


# covers: desktop.rungic-link-android/E2
def test_android_screen_arguments_profiles():
    src = (LINK / 'services/src/com/rungic/plasma/AndroidScreen.java').read_text()
    assert 'case "lan": size="1920";fps="90";rate="8000000";mirrorRate=" mirror_refresh_rate=90";break;' in src
    assert 'case "mesh": size="1600";fps="30";rate="4000000";mirrorRate="";break;' in src
    assert 'video_codec_options=operating-rate:int=240,color-standard:int=4' in src
    assert 'send_dummy_byte=true' in src


# covers: desktop.rungic-link-android/E2
def test_scrcpy_patch_series_registers_mirror_refresh_rate():
    series = (LINK / 'services/scrcpy-server/debian/patches/series').read_text().splitlines()
    assert 'rungic/04-mirror-refresh-rate.patch' in series
    patch_file = LINK / 'services/scrcpy-server/debian/patches/rungic/04-mirror-refresh-rate.patch'
    assert patch_file.is_file()
    text = patch_file.read_text()
    assert 'mirror_refresh_rate' in text
    assert 'peak_refresh_rate' in text
    assert 'min_refresh_rate' in text


# covers: desktop.rungic-link-android/E2
def test_android_host_sps_normalizer_fixes_qualcomm_zero_colour_and_is_idempotent():
    mod = _load_android_host()
    # Real Moto G100 c2.qti.avc.encoder SPS (0/6/0 colour, brf=1, reorder=0, buffering=1) + PPS
    raw = bytes.fromhex('000000016764002aacb406c078d3500060006d0a13500000000168ee06f2c0')
    out = mod.normalize_annexb_sps(raw)
    assert out != raw
    # Already compliant BT.601 SPS (from color-standard:int=4) is untouched
    expected_666 = bytes.fromhex('000000016764002aacb406c078d3506060606d0a13500000000168ee06f2c0')
    assert out == expected_666
    assert mod.normalize_annexb_sps(out) is out


# covers: desktop.rungic-link-android/E2
def test_android_host_sps_normalizer_injects_zero_reorder_when_missing_vui():
    mod = _load_android_host()
    w = mod._Writer()
    w.u(100, 8); w.u(0, 8); w.u(42, 8); w.ue(0)
    w.ue(1); w.ue(0); w.ue(0); w.u(0, 1); w.u(0, 1)
    w.ue(4); w.ue(2); w.ue(1); w.u(0, 1)
    w.ue(53); w.ue(119); w.u(1, 1); w.u(1, 1); w.u(0, 1)
    w.u(0, 1)  # vui_parameters_present_flag = 0
    w.trailing()
    au = b'\x00\x00\x00\x01\x67' + mod._escape(bytes(w.data)) + b'\x00\x00\x00\x01\x68\xee\x3c\x80'
    out = mod.normalize_annexb_sps(au)
    assert out != au
    assert out.endswith(b'\x00\x00\x00\x01\x68\xee\x3c\x80')
    assert mod.normalize_annexb_sps(out) is out


# covers: desktop.rungic-link-android/E2
def test_android_host_sps_normalizer_preserves_explicit_bframe_reorder():
    mod = _load_android_host()
    w = mod._Writer()
    w.u(100, 8); w.u(0, 8); w.u(42, 8); w.ue(0)
    w.ue(1); w.ue(0); w.ue(0); w.u(0, 1); w.u(0, 1)
    w.ue(4); w.ue(0); w.ue(4); w.ue(4); w.u(0, 1)
    w.ue(53); w.ue(119); w.u(1, 1); w.u(1, 1); w.u(0, 1)
    w.u(1, 1)  # vui
    w.u(0, 1); w.u(0, 1)  # aspect, overscan
    w.u(1, 1); w.u(5, 3); w.u(0, 1); w.u(1, 1)  # video_signal + colour_desc
    w.u(0, 8); w.u(1, 8); w.u(0, 8)  # 0/1/0 -> should normalize to 1/1/1 (BT.709)
    w.u(0, 1); w.u(0, 1); w.u(0, 1); w.u(0, 1); w.u(0, 1)
    w.u(1, 1); w.u(1, 1); w.ue(0); w.ue(0); w.ue(16); w.ue(16)
    w.ue(2); w.ue(4)  # explicit reorder=2, buffering=4
    w.trailing()
    au = b'\x00\x00\x00\x01\x67' + mod._escape(bytes(w.data))
    out = mod.normalize_annexb_sps(au)
    assert out != au
    # Verify colour normalized to 1/1/1 while reorder=2 & buffering=4 stayed intact
    assert mod.normalize_annexb_sps(out) is out
    r = mod._Reader(mod._unescape(out[5:]))
    r.u(24); r.ue()
    r.ue(); r.ue(); r.ue(); r.u(1); r.u(1)
    r.ue(); r.ue(); r.ue(); r.ue(); r.u(1)
    r.ue(); r.ue(); r.u(1); r.u(1); r.u(1)
    assert r.u(1) == 1  # vui
    r.u(2); assert r.u(1) == 1; r.u(4); assert r.u(1) == 1
    assert (r.u(8), r.u(8), r.u(8)) == (1, 1, 1)
    r.u(5)
    assert r.u(1) == 1; r.u(1); r.ue(); r.ue(); r.ue(); r.ue()
    assert (r.ue(), r.ue()) == (2, 4)


# covers: desktop.rungic-link-android/E2
def test_android_host_sps_normalizer_handles_corrupt_inputs():
    mod = _load_android_host()
    sample = bytes.fromhex('000000016764002aacb406c078d3500060006d0a1350')
    for cut in range(len(sample)):
        assert isinstance(mod.normalize_annexb_sps(sample[:cut]), bytes)
    for i in range(len(sample)):
        mut = bytearray(sample)
        mut[i] ^= 0xA5
        assert isinstance(mod.normalize_annexb_sps(bytes(mut)), bytes)


# covers: desktop.rungic-link-android/E2
def test_android_host_pump_avoids_keyframe_storm_under_sustained_congestion(monkeypatch):
    """Sustained queued_frames >= MAX_QUEUED_FRAMES across 20 delta/key frames must not spam
    reset_video() on every frame, and must resume normal submission once the queue drains and a
    clean keyframe arrives."""
    import ctypes as C
    import struct

    mod = _load_android_host()

    # Build a synthetic scrcpy video byte stream:
    # 1 config packet, 20 congested frames (alternating delta and keyframe), then 1 clean keyframe + 2 deltas.
    def pkt(flags, payload):
        return struct.pack('>QI', flags, len(payload)) + payload

    CONFIG_FLAG = 1 << 62
    KEY_FLAG = 1 << 61
    stream = bytearray()
    stream += pkt(CONFIG_FLAG, b'\x00\x00\x00\x01\x67\x42\x00\x1e\x00\x00\x00\x01\x68\xee\x3c\x80')
    # 20 congested frames: mix of deltas and keyframes
    for i in range(20):
        stream += pkt(KEY_FLAG if i % 2 == 1 else 0, bytes([0xAA, i]))
    # Queue drains before these 3 recovery frames:
    stream += pkt(KEY_FLAG, b'\xBB\x01')
    stream += pkt(0, b'\xCC\x02')
    stream += pkt(0, b'\xCC\x03')

    class FakeSock:
        def __init__(self, data):
            self.buf = memoryview(data)
            self.pos = 0

        def recv(self, n):
            if self.pos >= len(self.buf):
                return b''
            chunk = self.buf[self.pos:self.pos + n].tobytes()
            self.pos += len(chunk)
            return chunk

    class FakeSession:
        def __init__(self, data):
            self.video = FakeSock(data)
            self.width = 864
            self.height = 1920
            self.resets = []

        def reset_video(self):
            self.resets.append(now[0])

    # Advance fake monotonic clock by 20 ms per frame (~50 fps); queue is congested for the first 20
    # non-config frames (0.00 s .. 0.38 s), then drains to 0 for the recovery frames.
    now = [100.0]
    frame_idx = [0]
    submitted = []

    class FakeRsh:
        def rsh_server_snapshot(self, server, snap_ptr):
            snap = C.cast(snap_ptr, C.POINTER(mod.ServerStats)).contents
            snap.queued_frames = 5 if frame_idx[0] <= 20 else 0

        def rsh_server_submit(self, server, gen, data, length, w, h, key):
            submitted.append((key, bytes(data)))
            return 1

    orig_exactly = mod.exactly

    def counting_exactly(sock, n):
        out = orig_exactly(sock, n)
        if n == 12:
            pts_flags, _ = struct.unpack('>QI', out)
            if not (pts_flags >> 63) and not (pts_flags >> 62 & 1):
                now[0] += 0.02
                frame_idx[0] += 1
        return out

    monkeypatch.setattr(mod, 'exactly', counting_exactly)
    monkeypatch.setattr(mod.time, 'monotonic', lambda: now[0])

    host = object.__new__(mod.AndroidHost)
    host.rsh = FakeRsh()
    host.server = C.c_void_p(1)
    host.session, host.generation = None, 1                # a viewer that has gone: the end is not ours to report
    session = FakeSession(bytes(stream))
    host.pump(session, generation=1)

    # All 20 congested frames occurred within 0.40 s (< MIN_RESET_INTERVAL_S = 1.0 s):
    # reset_video() must fire at most once during the cooldown, not on every frame!
    assert len(session.resets) == 1, f'expected 1 reset during 0.4s congestion, got {len(session.resets)}: {session.resets}'
    # After queue drains, the recovery keyframe and both following deltas must be submitted:
    assert len(submitted) == 3, f'expected 3 recovery frames submitted, got {len(submitted)}'
    assert submitted[0][0] == 1 and submitted[0][1].endswith(b'\xBB\x01')
    assert submitted[1] == (0, b'\xCC\x02')
    assert submitted[2] == (0, b'\xCC\x03')

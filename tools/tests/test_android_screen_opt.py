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

ROOT = Path(__file__).resolve().parents[2]


def _load_android_host():
    path = ROOT / 'agent/workspace/rungic-android-host'
    loader = importlib.machinery.SourceFileLoader('rungic_android_host_mod', str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def test_android_screen_arguments_profiles():
    src = (ROOT / 'android/app/src/com/rungic/plasma/AndroidScreen.java').read_text()
    assert 'case "lan": size="1920";fps="90";rate="8000000";mirrorRate=" mirror_refresh_rate=90";break;' in src
    assert 'case "mesh": size="1600";fps="30";rate="4000000";mirrorRate="";break;' in src
    assert 'video_codec_options=operating-rate:int=240,color-standard:int=4' in src


def test_scrcpy_patch_series_registers_mirror_refresh_rate():
    series = (ROOT / 'packages/scrcpy-server/debian/patches/series').read_text().splitlines()
    assert 'rungic/04-mirror-refresh-rate.patch' in series
    patch_file = ROOT / 'packages/scrcpy-server/debian/patches/rungic/04-mirror-refresh-rate.patch'
    assert patch_file.is_file()
    text = patch_file.read_text()
    assert 'mirror_refresh_rate' in text
    assert 'peak_refresh_rate' in text
    assert 'min_refresh_rate' in text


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


def test_android_host_sps_normalizer_handles_corrupt_inputs():
    mod = _load_android_host()
    sample = bytes.fromhex('000000016764002aacb406c078d3500060006d0a1350')
    for cut in range(len(sample)):
        assert isinstance(mod.normalize_annexb_sps(sample[:cut]), bytes)
    for i in range(len(sample)):
        mut = bytearray(sample)
        mut[i] ^= 0xA5
        assert isinstance(mod.normalize_annexb_sps(bytes(mut)), bytes)

#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Telephony's binder stub keeps only a WeakReference to a PhoneStateListener (AOSP
PhoneStateListener.IPhoneStateListenerStub; TelephonyCallback is held to the same rule here): one
handed over inline and held nowhere else is collected and its callbacks stop while it stays
registered. The X70's call backend listed no call that way from 2026-12-23 12:02Z on (ShellCalls,
docs/126 §5; the gateway's log at 12:53Z and 12:59Z)."""
import re
from pathlib import Path

import pq

ROOT = Path(__file__).resolve().parents[2]
INLINE = re.compile(r'\.(?:listen|registerTelephonyCallback)\s*\([^;]*?\bnew\s+(?:PhoneStateListener|TelephonyCallback)\b',
                    re.S)


def test_no_telephony_listener_is_handed_over_without_a_reference_kept():
    # The app's own classes, and the phone services compiled into the APK with them.
    sources = [path for folder in (ROOT / 'android/app/src', pq.pinned('rungic-link') / 'services/src')
               for path in sorted(folder.rglob('*.java'))]
    assert any(path.name == 'ShellCalls.java' for path in sources)
    found = [str(path) for path in sources if INLINE.search(path.read_text(encoding='utf-8'))]
    assert found == []


def test_the_pattern_catches_the_old_shell_calls():
    old = 'manager.listen(new PhoneStateListener(context.getMainExecutor()) {\n public void x() {}\n},LISTEN_PRECISE_CALL_STATE);'
    kept = 'listeners.add(listener);\nmanager.listen(listener,LISTEN_PRECISE_CALL_STATE);'
    assert INLINE.search(old) and not INLINE.search(kept)

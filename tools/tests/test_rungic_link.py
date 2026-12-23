# SPDX-License-Identifier: MIT
"""Rungic Link's phone gateway (docs/123), offline: the pairing math on fixed vectors, the protocol
layer, SMS threads, call mapping and the interim pollers against fakes; then the real gateway over
real TLS 1.3 on 127.0.0.1 with throwaway openssl identities, driven by the reference client
(rungic_link/client.py), its platform bridge and call daemon being the contracts' stand-ins
(tools/contracts.py). Nothing here reaches a phone, a modem or a real RDP host."""
import asyncio
import base64
import hashlib
import json
import logging
import os
import signal
import socket
import ssl
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tools'))
sys.path.insert(0, str(ROOT / 'agent/workspace'))
import contracts  # noqa: E402
from rungic_link import backends, cli, discovery, events, mesh, pairing, pairing_page, protocol  # noqa: E402
from rungic_link import gateway as gateway_module  # noqa: E402
from rungic_link.client import Client, LinkFailure  # noqa: E402
from rungic_link.gateway import Backends, Gateway, default_listen, from_settings  # noqa: E402
from rungic_link.identity import Paths, PeerStore, cert_id, ensure_identity  # noqa: E402


# ---- pairing math ---------------------------------------------------------------------------------
# covers: desktop.rungic-link/E1
def test_the_pairing_code_follows_the_formula_on_fixed_vectors():
    # 821944 was computed independently: printf + xxd + `openssl dgst -sha256` of the concatenation.
    phone, mac = hashlib.sha256(b'phone').digest(), hashlib.sha256(b'mac').digest()
    assert pairing.pair_code(phone, mac, bytes(range(32)), bytes(range(32, 64))) == '821944'
    assert pairing.pair_code(bytes(32), bytes(32), bytes(32), bytes(32)) == '335678'
    assert pairing.pair_code(bytes(32), bytes(32), bytes([3]) * 32, bytes(32)) == '041035'    # zero-padded
    # The order of the parts matters: swapping the ids or the nonces gives another code.
    assert pairing.pair_code(mac, phone, bytes(range(32)), bytes(range(32, 64))) != '821944'
    assert pairing.commitment(bytes(32)) == hashlib.sha256(bytes(32)).hexdigest()


# covers: desktop.rungic-link/E1
def test_three_failures_from_one_source_pause_it_for_ten_minutes():
    now = [1000.0]
    lockout = pairing.Lockout(clock=lambda: now[0])
    lockout.fail('10.0.0.2')
    now[0] += 700                          # outside the 10-minute window: forgotten
    lockout.fail('10.0.0.2')
    lockout.fail('10.0.0.2')
    assert lockout.remaining('10.0.0.2') == 0
    lockout.fail('10.0.0.2')
    assert 599 < lockout.remaining('10.0.0.2') <= 600
    assert lockout.remaining('10.0.0.3') == 0           # another source is not paused
    now[0] += 601
    assert lockout.remaining('10.0.0.2') == 0


# ---- protocol layer -------------------------------------------------------------------------------
# covers: desktop.rungic-link/E3
def test_framing_rejects_bad_lines_and_requests():
    async def frames(data, limit=protocol.MAX_LINE + 2):
        reader = asyncio.StreamReader(limit=limit)
        reader.feed_data(data)
        reader.feed_eof()
        out = []
        while True:
            try:
                frame = await protocol.read_frame(reader)
            except protocol.FramingError as e:
                out.append(('error', e.fatal))
                if e.fatal:
                    return out
                continue
            if frame is None:
                return out
            out.append(frame)
    assert asyncio.run(frames(b'{"id":1,"op":"x"}\nnot json\n[1]\n')) == [{'id': 1, 'op': 'x'}, ('error', False), ('error', False)]
    assert asyncio.run(frames(b'{"id":1}' + b' ' * 64 + b'\n', limit=32)) == [('error', True)]
    assert asyncio.run(frames(b'{"id":1')) == [('error', True)]
    for bad in ({'op': 'x'}, {'id': '1', 'op': 'x'}, {'id': True, 'op': 'x'}, {'id': 1}, {'id': 1, 'op': ''}):
        with pytest.raises(protocol.LinkError) as caught:
            protocol.check_request(bad)
        assert caught.value.code == 'invalid'
    assert protocol.grant_for('sms.send') == 'sms' and protocol.grant_for('call.mute') == 'calls'
    assert protocol.grant_for('desktop.session') == 'desktop' and protocol.grant_for('device.status') is None


# ---- SMS ------------------------------------------------------------------------------------------
def row(id_, address, date, box='inbox', read=True, text='x'):
    return {'id': id_, 'address': address, 'text': text, 'date': date, 'box': box, 'read': read}


# covers: desktop.rungic-link/E4
def test_threads_group_numbers_as_the_bridge_matches_them():
    rows = [row(6, '+8613912345678', 600, read=False), row(5, '10000', 500, 'sent'),
            row(4, '13912345678', 400, 'sent'), row(3, '13912310000', 300, read=False),
            row(2, '10000', 200, read=False), row(1, 'BANK', 100), row(9, '10086', 650, 'other')]
    threads = backends.group_threads(rows)
    assert [(t['address'], t['count'], t['unread'], t['last']['id']) for t in threads] == [
        ('+8613912345678', 2, 1, 6), ('10000', 2, 1, 5), ('13912310000', 1, 1, 3), ('BANK', 1, 0, 1)]
    assert [t['address'] for t in backends.group_threads(rows, limit=2)] == ['+8613912345678', '10000']
    assert [t['address'] for t in backends.group_threads(rows, before=500)] == ['13912310000', 'BANK']
    assert backends.same_number('+86 139-1234-5678', '13912345678')
    assert not backends.same_number('10000', '13912310000')


# covers: desktop.rungic-link/E4
def test_a_message_says_which_sim_it_came_in_on():
    """§5.2: Android's sub_id per message as `subscription`; none when the bridge says -1 (Android
    recorded none) or nothing (an APK before it)."""
    assert backends.message({**row(1, '10000', 1), 'subscription': 3})['subscription'] == 3
    for unknown in (-1, None, True, '3'):
        assert 'subscription' not in backends.message({**row(1, '10000', 1), 'subscription': unknown})
    assert 'subscription' not in backends.message(row(1, '10000', 1))
    threads = backends.group_threads([{**row(2, '10000', 200), 'subscription': 1}, {**row(1, '10000', 100), 'subscription': 3}])
    assert threads[0]['last']['subscription'] == 1


# covers: desktop.rungic-link/E4
def test_a_message_and_its_conversation_carry_the_contacts_name():
    """§5.2: the phone's contact name for the address as `contact`; none when the bridge gives none,
    an empty one or something else (an APK before it). A conversation's is its newest message's that
    has one (+86 and local forms are one conversation)."""
    assert backends.message({**row(1, '13800138000', 1), 'contact': ' 张三 '})['contact'] == '张三'
    for none in (None, '', '  ', 3):
        assert 'contact' not in backends.message({**row(1, '13800138000', 1), 'contact': none})
    threads = backends.group_threads([row(3, '+8613800138000', 300), {**row(2, '13800138000', 200), 'contact': '张三'},
                                      {**row(1, '13800138000', 100), 'contact': '张三（旧）'}, row(0, '10000', 50)])
    assert [(t['address'], t.get('contact')) for t in threads] == [('+8613800138000', '张三'), ('10000', None)]


# covers: desktop.rungic-link/E4
def test_marking_read_asks_the_bridge_and_never_pretends(monkeypatch):
    """sms.read: the ids go to the bridge's `read`; an APK without it is `unavailable`, a write
    Android dropped is `failed`, so the computer keeps them unread."""
    sms = backends.SmsBackend()
    answers, asked = [{'read': 2}, {'error': 'Unknown sms action'}, {'error': 'Android did not mark 1 messages read'}], []

    def bridge(data, timeout):
        asked.append(data)
        return answers.pop(0)
    monkeypatch.setattr(sms, 'request', bridge)
    assert sms.read([7, 9]) == {'read': 2}
    assert asked == [{'op': 'sms', 'action': 'read', 'ids': [7, 9]}]
    for code in ('unavailable', 'failed'):
        with pytest.raises(protocol.LinkError) as caught:
            sms.read([7])
        assert caught.value.code == code


class FakeSms:
    """The SMS backend's bridge calls, answered from a list of rows (newest first)."""

    def __init__(self, rows=()):
        self.rows, self.calls = list(rows), []

    def list(self, box='all', address=None, since=None, limit=100):
        self.calls.append({'box': box, 'address': address, 'since': since, 'limit': limit})
        found = sorted((r for r in self.rows if since is None or r['date'] >= since), key=lambda r: -r['date'])
        return {'messages': found[:limit], 'truncated': len(found) > limit}


# covers: desktop.rungic-link/E4
def test_a_conversation_pages_within_what_the_bridge_returns(monkeypatch):
    sms = backends.SmsBackend()
    asked = []

    def bridge(data, timeout):
        asked.append(data)
        rows = [row(i, '10000' if i % 2 else 'BANK', i * 100, 'other' if i == 7 else 'inbox') for i in range(9, 0, -1)]
        if 'from' in data:
            rows = [r for r in rows if r['address'] == data['from']]
        return {'messages': rows[:data['limit']], 'truncated': False}
    monkeypatch.setattr(sms, 'request', bridge)
    first = sms.conversation('10000', limit=2)
    assert [m['id'] for m in first['messages']] == [9, 5] and first['truncated'] and asked[-1] == {'op': 'sms', 'action': 'list', 'box': 'all', 'limit': 100, 'from': '10000'}
    older = sms.conversation('10000', before=500, limit=50)
    assert [m['id'] for m in older['messages']] == [3, 1] and asked[-1]['limit'] == 100 and not older['truncated']
    named = sms.conversation('BANK', limit=1)       # not a number: listed without `from`, matched exactly
    assert [m['id'] for m in named['messages']] == [8] and 'from' not in asked[-1] and named['truncated']


# covers: desktop.rungic-link/E5
def test_the_sms_poller_keeps_a_watermark_and_reports_each_message_once():
    clock = [10_000]
    sms = FakeSms([row(1, '10000', 9_000)])
    poller = events.SmsPoller(sms, clock=lambda: clock[0], lookback_ms=5_000)
    assert poller.poll() == []                           # the first poll only sets the watermark
    assert poller.watermark == 10_000 and sms.calls[-1]['since'] == 5_000
    sms.rows.insert(0, {**row(2, '10086', 10_500, read=False, text='hello'), 'subscription': 3})
    sms.rows.insert(0, row(3, '10000', 10_600, 'other'))                     # outbox: not yet sent
    got = poller.poll()
    assert [(e['event'], e['message']['id']) for e in got] == [('sms.received', 2)]
    assert got[0]['message']['subscription'] == 3                          # the SIM it came in on
    assert poller.watermark == 10_500 and sms.calls[-1]['since'] == 5_000
    sms.rows[0] = row(3, '10000', 10_600, 'sent')        # the radio reported it: now in the sent box
    assert [(e['event'], e['message']['id']) for e in poller.poll()] == [('sms.sent', 3)]
    assert poller.poll() == [] and sms.calls[-1]['since'] == 10_600 - 5_000
    poller.reset()                                       # nobody connected for a while: no backlog
    sms.rows.insert(0, row(4, '10000', 20_000))
    clock[0] = 30_000
    assert poller.poll() == [] and poller.watermark == 30_000


# ---- calls ----------------------------------------------------------------------------------------
class FakeCellular:
    """cellular_audio's request() for CallDaemon, with Android's call list."""

    def __init__(self):
        self.calls, self.requests, self.fail = [], [], {}

    def request(self, op, **fields):
        self.requests.append({'op': op, **fields})
        if op in self.fail:
            raise RuntimeError('cellular: ' + self.fail[op])
        if op == 'status':
            return {'protocol': 1, 'phoneState': 0, 'audioCapable': True, 'calls': list(self.calls),
                    'accounts': [{'id': '1', 'label': '中国电信'}]}
        if op == 'dial':
            self.calls.append({'id': 'c-out', 'state': 1, 'number': fields['number'], 'emergency': False})
            return {'accepted': True, 'requestId': fields['requestId']}
        return {'accepted': True}


# covers: desktop.rungic-link/E5
def test_calls_map_android_states_and_report_changes_once():
    clock = [1000]
    tracker = backends.CallTracker(clock=lambda: clock[0])
    calls, got = tracker.update([{'id': 'a', 'state': 2, 'number': '10086'}])
    assert calls == [{'id': 'a', 'number': '10086', 'direction': 'in', 'state': 'ringing', 'since': 1000}]
    assert got == [{'event': 'call.state', 'calls': calls}]
    assert tracker.update([{'id': 'a', 'state': 2, 'number': '10086'}])[1] == []          # no change, no event
    clock[0] = 2000
    calls, got = tracker.update([{'id': 'a', 'state': 4, 'number': '10086'}, {'id': 'b', 'state': 3, 'number': '1'}])
    assert [(c['state'], c['since'], c.get('direction')) for c in calls] == [('active', 2000, 'in'), ('holding', 2000, None)]
    clock[0] = 3000
    calls, got = tracker.update([])
    assert calls == [] and [(c['id'], c['state']) for c in got[0]['calls']] == [('a', 'ended'), ('b', 'ended')]
    assert {s: backends.CALL_STATES[s] for s in (1, 2, 3, 4, 7, 9, 10)} == {
        1: 'dialing', 2: 'ringing', 3: 'holding', 4: 'active', 7: 'ended', 9: 'dialing', 10: 'ended'}


# covers: desktop.rungic-link/E5
def test_call_ops_map_to_call_daemon_requests_and_errors():
    fake = FakeCellular()
    calls = backends.CallBackend(module=fake, sleep=lambda s: None)
    result, got = calls.dial('10000', account='1')
    dial = next(r for r in fake.requests if r['op'] == 'dial')
    assert dial['number'] == '10000' and dial['account'] == '1' and len(dial['requestId']) == 32
    assert result['call'] == {'id': 'c-out', 'number': '10000', 'direction': 'out', 'state': 'dialing', 'since': result['call']['since']}
    assert got and got[0]['event'] == 'call.state'
    assert calls.act('dtmf', 'c-out', digit='5') == {} and fake.requests[-1] == {'op': 'dtmf', 'id': 'c-out', 'digit': '5'}
    calls.act('hangup', 'c-out')
    assert fake.requests[-1] == {'op': 'hangup', 'id': 'c-out'}
    for reason, code in (('use-system-emergency-dialer', 'emergency'), ('stale-call', 'not_found'),
                         ('call-already-pending-or-active', 'busy'), ('not-ringing', 'invalid'), ('radio', 'failed')):
        fake.fail = {'dial': reason, 'answer': reason}
        with pytest.raises(protocol.LinkError) as caught:
            calls.dial('112' if code == 'emergency' else '10000')
        assert caught.value.code == code
    assert calls.tracker.outgoing == []                  # a refused dial leaves no expectation behind


# covers: desktop.rungic-link/E5
def test_device_status_keeps_only_what_the_bridges_give():
    status = {'battery': {'percent': 76, 'plugged': 0, 'status': 3}, 'network': {'connected': True, 'transport': 'Wi-Fi'}}
    telephony = {'modem': True, 'sim': 'ready', 'level': 3}
    assert backends.device_status(status, telephony) == {'battery': 76, 'charging': False, 'network': 'wifi', 'signal': 3}
    assert backends.device_status({'network': {'connected': True, 'transport': '以太网'}}, {'modem': False}) == {}
    assert backends.device_status({'network': {'connected': False}}, {}) == {'network': 'none'}
    # The SIMs as the telephony state lists them; an APK without the list gives no `sims`.
    listed = {**telephony, 'sims': [
        {'subscription': 1, 'slot': 0, 'label': '中国电信', 'carrier': 'CHN-CT', 'defaultSms': False, 'defaultVoice': True},
        {'subscription': 3, 'slot': 1, 'label': '中国移动', 'carrier': 'CMCC', 'defaultSms': True, 'defaultVoice': False},
        {'subscription': -1, 'label': 'bad'}, {'subscription': True, 'label': 'bad'}, 'bad']}
    assert backends.device_status({}, listed)['sims'] == [
        {'subscription': 1, 'label': '中国电信', 'defaultSms': False, 'defaultVoice': True},
        {'subscription': 3, 'label': '中国移动', 'defaultSms': True, 'defaultVoice': False}]
    assert backends.device_status({}, {**telephony, 'sims': []})['sims'] == []
    assert 'sims' not in backends.device_status({}, telephony)
    clock = [0]

    class Device:
        value = {'battery': 50}

        def status(self):
            return dict(self.value)
    device = Device()
    poller = events.DevicePoller(device, gap_ms=30000, clock=lambda: clock[0])
    assert poller.poll() == []
    device.value = {'battery': 49}
    clock[0] = 10000
    assert poller.poll() == []                           # changed, but within 30 s of the last one
    clock[0] = 31000
    assert poller.poll() == [{'event': 'device.status', 'device': {'battery': 49}}]


class Phone:
    """rungic_platform_transport against the phone: `desktop-show` (the device backend) answers
    `shown`, and `status` (the Rungic app) says foreground as `foreground` lists it, one per ask (the
    last one repeats). Records what was asked, in order, into `asked` (shared with the run log)."""

    def __init__(self, asked, shown=None, foreground=(True,)):
        self.asked, self.shown, self.foreground = asked, shown, list(foreground)

    def request(self, data, timeout, **kwargs):
        self.asked.append(data['op'])
        if data['op'] == 'desktop-show':
            if isinstance(self.shown, Exception):
                raise self.shown
            return self.shown or {'ok': True, 'woke': True, 'secure': False, 'locked': False}
        assert data == {'op': 'status'}
        value = self.foreground.pop(0) if len(self.foreground) > 1 else self.foreground[0]
        if isinstance(value, Exception):
            raise value
        return {'version': 1, 'foreground': value}


class Clock:
    def __init__(self):
        self.now = 0.0

    def __call__(self):
        return self.now

    def sleep(self, seconds):
        self.now += seconds


def desktop_config(tmp_path):
    config = tmp_path / 'rungic-remote'
    config.mkdir()
    der = ensure_identity(tmp_path / 'rdp').der
    (config / 'server-cert.pem').write_text(ssl.DER_cert_to_PEM_cert(der))
    (config / 'host.json').write_text(json.dumps({'username': 'rungic', 'password': 'secret-pw', 'port': 3390,
                                                  'certificate': str(config / 'server-cert.pem')}))
    return config, der


class Ran:
    """subprocess.run for rungic-remote and systemctl: records argv into `asked`."""
    class Done:
        def __init__(self, code, stdout='', stderr=''):
            self.returncode, self.stdout, self.stderr = code, stdout, stderr

    def __init__(self, asked, release=None):
        self.asked = asked
        self.release = release or self.Done(0, '{"released": true}\n')

    def __call__(self, argv, **kwargs):
        self.asked.append(argv)
        if argv == ['rungic-remote', 'geometry']:
            return self.Done(0, '{"width": 1080, "height": 2400, "scalePercent": 300}\n')
        if argv == ['rungic-remote', 'release-touch']:
            return self.release
        return self.Done(3 if argv[0] == 'systemctl' else 0, '{"password": "secret-pw"}')


def desktop_backend(tmp_path, asked, release=None, **phone):
    config, der = desktop_config(tmp_path)
    clock = Clock()
    desktop = backends.DesktopBackend(config=config, run=Ran(asked, release), module=Phone(asked, **phone),
                                      sleep=clock.sleep, clock=clock)
    return desktop, der


# covers: desktop.rungic-link/E6
def test_a_session_brings_the_phone_desktop_to_the_front_then_releases_touches_before_the_viewer(tmp_path):
    asked = []
    # Rungic comes to the front on the third look (the wake and the activity start take a moment).
    desktop, _ = desktop_backend(tmp_path, asked, foreground=(False, OSError('frozen'), True))
    desktop.session()
    assert asked == ['desktop-show', 'status', 'status', 'status',
                     ['systemctl', '--user', 'is-active', '--quiet', 'rungic-remote.service'], ['rungic-remote', 'on'],
                     ['rungic-remote', 'release-touch'], ['rungic-remote', 'geometry']]


# covers: desktop.rungic-link/E6
@pytest.mark.parametrize('shown', [
    {'ok': True, 'woke': False, 'secure': False, 'locked': False},
    {'error': 'Unsupported device operation'},                             # an APK from before desktop-show
], ids=['stays-behind', 'old-device-backend'])
def test_a_desktop_that_does_not_come_to_the_front_is_refused_with_why_not_a_frozen_frame(tmp_path, shown):
    asked = []
    desktop, _ = desktop_backend(tmp_path, asked, shown=shown, foreground=(False,))
    with pytest.raises(protocol.LinkError) as caught:
        desktop.session()
    assert (caught.value.code, caught.value.message, caught.value.reason) == ('unavailable', backends.BACKGROUND, 'background')
    # Asked until the deadline; the Host neither started nor given a touch-cancel.
    assert asked[0] == 'desktop-show' and set(asked[1:]) == {'status'} and len(asked) > 10


# covers: desktop.rungic-link/E6
def test_a_secure_lock_screen_is_reported_at_once_for_the_computer_to_type_the_pin(tmp_path):
    asked = []
    desktop, _ = desktop_backend(tmp_path, asked, shown={'ok': True, 'woke': True, 'secure': True, 'locked': True},
                                 foreground=(False,))
    with pytest.raises(protocol.LinkError) as caught:
        desktop.session()
    assert (caught.value.code, caught.value.message, caught.value.reason) == ('unavailable', backends.LOCKED, 'locked')
    assert asked == ['desktop-show']
    assert protocol.error(7, 'unavailable', backends.LOCKED, 'locked') == \
        {'id': 7, 'ok': False, 'error': {'code': 'unavailable', 'message': backends.LOCKED, 'reason': 'locked'}}


class Keyguard:
    """The device backend's keyguard-key: records the keys (to check them), answers locked until
    the PIN's enter."""
    def __init__(self, pin='2468'):
        self.pin, self.typed, self.requests = pin, '', []

    def request(self, data, timeout, **kwargs):
        self.requests.append(dict(data))
        key = data['key']
        if key == 'enter':
            locked = self.typed != self.pin
            self.typed = ''
            return {'locked': locked}
        self.typed = self.typed[:-1] if key == 'backspace' else self.typed + key
        return {'locked': True}


# covers: desktop.rungic-link/E6
def test_pin_keys_typed_on_the_computer_reach_the_lock_screen_and_are_never_logged(home, caplog):
    root, paths = home
    keyguard = Keyguard()
    gateway = make_gateway(paths, Backends(desktop=backends.DesktopBackend(module=keyguard)),
                           confirmer=pairing.AutoConfirmer())
    caplog.set_level('DEBUG')
    with Running(gateway) as running:
        client = Client(root / 'computer')
        client.pair(running.where, 'laptop')
        connection, _ = client.control(running.where)
        keys = ['2', '4', '9', 'backspace', '6', '8', 'enter']
        replies = [client.request(connection, n, 'desktop.unlock', key=k) for n, k in enumerate(keys, 1)]
        with pytest.raises(LinkFailure) as caught:
            client.request(connection, 99, 'desktop.unlock', key='a')
        connection.close()
    assert [r.get('locked') for r in replies] == [True] * 6 + [False]
    assert [r['key'] for r in keyguard.requests] == keys
    assert {r['op'] for r in keyguard.requests} == {'keyguard-key'}
    assert caught.value.code == 'invalid'
    # Neither the gateway's log nor actions.log mentions the keys or the PIN.
    actions = paths.actions.read_text() if paths.actions.exists() else ''
    assert 'unlock' not in caplog.text and 'unlock' not in actions and 'key' not in actions
    assert '2468' not in caplog.text + actions and '249' not in caplog.text + actions


# covers: desktop.rungic-link/E6
def test_touches_not_released_leave_the_session_going_and_say_why(tmp_path, caplog):
    asked = []
    failed = Ran.Done(1, '', '{"error": "touch-cancel: error unknown command: touch-cancel"}')
    desktop, _ = desktop_backend(tmp_path, asked, release=failed)
    caplog.set_level('INFO', logger='rungic-link')
    assert desktop.session()['password'] == 'secret-pw'
    assert 'unknown command: touch-cancel' in caplog.text and 'secret-pw' not in caplog.text


# covers: desktop.rungic-link/E6
def test_the_desktop_session_starts_the_host_once_and_reads_its_credentials(tmp_path):
    config = tmp_path / 'rungic-remote'
    config.mkdir()
    der = ensure_identity(tmp_path / 'rdp').der
    (config / 'server-cert.pem').write_text(ssl.DER_cert_to_PEM_cert(der))
    (config / 'host.json').write_text(json.dumps({'username': 'rungic', 'password': 'secret-pw', 'port': 3390,
                                                  'certificate': str(config / 'server-cert.pem')}))
    ran = []

    class Done:
        def __init__(self, code, stdout='{"password": "secret-pw"}', stderr=''):
            self.returncode, self.stdout, self.stderr = code, stdout, stderr

    def run(argv, **kwargs):
        ran.append(argv)
        if argv == ['rungic-remote', 'geometry']:
            return geometry
        return Done(3 if argv[0] == 'systemctl' else 0)
    geometry = Done(0, '{"width": 1080, "height": 2400, "scalePercent": 300}\n')
    desktop = backends.DesktopBackend(config=config, run=run, module=Phone([]))
    session = desktop.session()
    # The phone's own geometry, read after `on`: a viewer asking for any other size or scale makes
    # the Host resize the phone's real output (Host 1.4.3, G100 2026-12-21).
    assert session == {'username': 'rungic', 'password': 'secret-pw', 'certSha256': hashlib.sha256(der).hexdigest(),
                       'width': 1080, 'height': 2400, 'scalePercent': 300}
    assert ran[-3:] == [['rungic-remote', 'on'], ['rungic-remote', 'release-touch'], ['rungic-remote', 'geometry']]
    with pytest.raises(protocol.LinkError) as caught:
        desktop.session('ws-1')
    assert caught.value.code == 'not_found'


class AndroidPhone:
    """The device backend for Android's own screen (docs/124): display-state answers `state` (an
    exception is raised), screen-start and display-wake `started` / `woke`. Records each request."""

    def __init__(self, state=None, started=None, woke=None):
        self.state = state if state is not None else {'interactive': True, 'locked': False, 'secure': True, 'serving': False}
        self.started = started or {'ok': True, 'started': True, 'socket': 'scrcpy_72756e67'}
        self.woke = woke
        self.requests = []

    def request(self, data, timeout, **kwargs):
        self.requests.append(data)
        if data['op'] == 'display-wake':
            answer = self.woke or {**self.state, 'woke': True}
        else:
            answer = {'display-state': self.state, 'screen-start': self.started}[data['op']]
        if isinstance(answer, Exception):
            raise answer
        return answer


# covers: desktop.rungic-link-android/E2
def test_the_android_screen_starts_its_host_unit_and_gives_the_same_login_its_size_and_state(tmp_path, monkeypatch):
    """docs/124: rungic-android-host.service on 3391, started when it does not answer; no desktop-show
    (the phone's front app is shown as it is), the Linux Host's login and certificate, the profile's
    picture size at scale 100 and the screen's state."""
    asked = []
    config, der = desktop_config(tmp_path)
    clock = Clock()
    phone = AndroidPhone()
    desktop = backends.DesktopBackend(config=config, run=Ran(asked), module=phone, sleep=clock.sleep, clock=clock)
    answers = iter([False, False, True])
    monkeypatch.setattr(backends.DesktopBackend, 'answers', staticmethod(lambda address: next(answers)))
    login = {'username': 'rungic', 'password': 'secret-pw', 'certSha256': hashlib.sha256(der).hexdigest()}
    assert desktop.session('android') == {**login, 'width': 864, 'height': 1920, 'scalePercent': 100, 'state': 'awake'}
    assert asked == [['systemctl', '--user', 'start', 'rungic-android-host.service']]
    assert [r['op'] for r in phone.requests] == ['display-state']        # the server starts per viewer, not here
    monkeypatch.setattr(backends.DesktopBackend, 'answers', staticmethod(lambda address: True))
    assert desktop.session('android', 'mesh') == {**login, 'width': 720, 'height': 1600, 'scalePercent': 100, 'state': 'awake'}
    with pytest.raises(protocol.LinkError) as caught:
        desktop.session('android', 'wan')
    assert caught.value.code == 'invalid'
    monkeypatch.setattr(backends.DesktopBackend, 'answers', staticmethod(lambda address: False))
    with pytest.raises(protocol.LinkError) as caught:
        desktop.session('android')
    assert caught.value.code == 'unavailable'


# covers: desktop.rungic-link-android/E1 desktop.rungic-link-android/E3
@pytest.mark.parametrize('state, expected', [
    ({'interactive': True, 'locked': False, 'secure': True}, 'awake'),
    ({'interactive': False, 'locked': True, 'secure': True}, 'asleep'),
    ({'interactive': True, 'locked': True, 'secure': True}, 'locked'),
    ({'interactive': True, 'locked': True, 'secure': False}, 'awake'),          # a swipe lock screen asks for nothing
    ({'interactive': True, 'locked': False, 'secure': True, 'displayOn': False}, 'asleep'),   # awake, display 0 off
    ({'interactive': True, 'locked': False, 'secure': True, 'displayOn': True}, 'awake'),
    ({'error': 'Unsupported device operation'}, 'unavailable'),                 # an APK from before docs/124
    (OSError('no device backend'), 'unavailable'),
], ids=['awake', 'asleep', 'locked', 'swipe', 'display-off', 'display-on', 'old-apk', 'no-backend'])
def test_android_is_listed_with_its_state_only_for_a_computer_granted_it(state, expected):
    desktop = backends.DesktopBackend(module=AndroidPhone(state=state))
    assert desktop.screens(['sms', 'desktop'])['screens'] == [{'id': 'desktop', 'name': '我的桌面', 'kind': 'linux'}]
    assert desktop.screens(['desktop', 'android'])['screens'][1] == {'id': 'android', 'name': 'Android', 'kind': 'android',
                                                                     'state': expected}


# covers: desktop.rungic-link-android/E3
def test_waking_android_answers_its_state_and_a_backend_that_cannot_is_unavailable():
    phone = AndroidPhone(woke={'interactive': True, 'locked': True, 'secure': True, 'woke': True})
    assert backends.DesktopBackend(module=phone).android_wake() == {'state': 'locked'}
    assert phone.requests == [{'op': 'display-wake'}]
    with pytest.raises(protocol.LinkError) as caught:
        backends.DesktopBackend(module=AndroidPhone(woke={'error': 'Unsupported device operation'})).android_wake()
    assert caught.value.code == 'unavailable'


# covers: desktop.rungic-link-android/E3
def test_screen_state_is_pushed_when_the_display_topic_moves_and_only_when_it_changed():
    states = iter(['awake', 'awake', 'asleep', 'locked'])
    watched = []

    class Desktop:
        def android_state(self):
            return next(states)

        def watch_display(self, epoch=None, seen=None):
            watched.append((epoch, seen))
            if len(watched) == 4:
                raise asyncio.CancelledError
            return 'e1', {'display': len(watched)}
    emitted = []
    with pytest.raises(asyncio.CancelledError):
        asyncio.run(events.ScreenWatcher(Desktop()).run(emitted.append))
    assert emitted == [{'event': 'screens.state', 'screens': [{'id': 'android', 'state': 'asleep'}]},
                       {'event': 'screens.state', 'screens': [{'id': 'android', 'state': 'locked'}]}]
    assert watched[0] == (None, None) and watched[1] == ('e1', {'display': 1})


# covers: desktop.rungic-link/E6
@pytest.mark.parametrize('code, stdout, stderr, why', [
    (1, '', '{"error": "kscreen-doctor has no output WL-0"}', 'kscreen-doctor has no output WL-0'),
    (0, '{"width": 1080, "height": "2400", "scalePercent": 300}', '', 'height'),
    (0, 'not json', '', 'not json'),
], ids=['geometry-fails', 'not-a-number', 'not-json'])
def test_a_session_without_known_geometry_leaves_it_out_and_says_why(tmp_path, caplog, code, stdout, stderr, why):
    config = tmp_path / 'rungic-remote'
    config.mkdir()
    (config / 'server-cert.pem').write_text(ssl.DER_cert_to_PEM_cert(ensure_identity(tmp_path / 'rdp').der))
    (config / 'host.json').write_text(json.dumps({'username': 'rungic', 'password': 'secret-pw',
                                                  'certificate': str(config / 'server-cert.pem')}))

    class Done:
        def __init__(self, code, stdout='', stderr=''):
            self.returncode, self.stdout, self.stderr = code, stdout, stderr

    def run(argv, **kwargs):
        return Done(code, stdout, stderr) if argv == ['rungic-remote', 'geometry'] else Done(0)
    caplog.set_level('INFO', logger='rungic-link')
    session = backends.DesktopBackend(config=config, run=run, module=Phone([])).session()
    assert set(session) == {'username', 'password', 'certSha256'}, 'never a guessed size'
    assert why in caplog.text and 'secret-pw' not in caplog.text


# covers: desktop.rungic-link/E2
def test_the_gateway_listens_only_on_loopback_unless_linux_has_its_own_network(tmp_path):
    mode = tmp_path / 'network-mode'
    assert default_listen(str(mode)) == '127.0.0.1'
    mode.write_text('shared\n')
    assert default_listen(str(mode)) == '127.0.0.1'
    mode.write_text('own\n')
    assert default_listen(str(mode)) == '0.0.0.0'


# ---- the real gateway over TLS --------------------------------------------------------------------
class Running:
    """A Gateway on 127.0.0.1 (a free port) in a thread of its own, with its control socket."""

    def __init__(self, gateway):
        self.gateway = gateway
        self.loop = asyncio.new_event_loop()
        self.thread = threading.Thread(target=self.loop.run_forever, daemon=True)

    def __enter__(self):
        self.thread.start()
        self.run(self.gateway.start())
        return self

    def run(self, coroutine, timeout=20):
        return asyncio.run_coroutine_threadsafe(coroutine, self.loop).result(timeout)

    def call(self, function, *args):
        async def inside():
            return function(*args)
        return self.run(inside())

    def __exit__(self, *exc):
        async def finish():
            await self.gateway.close()
            others = [t for t in asyncio.all_tasks() if t is not asyncio.current_task()]
            for task in others:
                task.cancel()
            await asyncio.gather(*others, return_exceptions=True)
        self.run(finish())
        self.loop.call_soon_threadsafe(self.loop.stop)
        self.thread.join(5)
        self.loop.close()

    @property
    def where(self):
        return ('127.0.0.1', self.gateway.port)


@pytest.fixture
def home():
    # Short paths: the control socket's path must fit sockaddr_un.
    with tempfile.TemporaryDirectory(prefix='rl-') as folder:
        root = Path(folder)
        yield root, Paths(root / 'config', root / 'state', root / 'run')


def make_gateway(paths, backends_=None, confirmer=None, **kwargs):
    kwargs.setdefault('sources', [])
    gateway = Gateway(paths, backends_ or Backends(), name='G100', host='127.0.0.1', port=0, **kwargs)
    gateway.confirmer = confirmer
    return gateway


def control(paths, *frames):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.connect(str(paths.control))
        stream = sock.makefile('rb')
        replies = []
        for frame in frames:
            sock.sendall(json.dumps(frame).encode() + b'\n')
            replies.append(json.loads(stream.readline()))
        return replies


def raw_pair(client, where, commit=None, reveal=None):
    """pair.begin and pair.reveal by hand (a commitment the reveal does not keep)."""
    connection = client.connect(where, protocol.ALPN_PAIR, certificate=False)
    n_m = os.urandom(32)
    connection.send({'id': 2, 'op': 'pair.begin', 'name': 'Mallory', 'platform': 'linux',
                     'cert': base64.b64encode(client.identity.der).decode(), 'commit': commit or pairing.commitment(n_m)})
    begun = connection.receive()
    if not begun.get('ok'):
        connection.close()
        return begun
    connection.send({'id': 3, 'op': 'pair.reveal', 'nonce': (reveal or n_m).hex()})
    revealed = connection.receive()
    connection.close()
    return revealed


# covers: desktop.rungic-link/E1 desktop.rungic-link/E2
# covers[consumer]: iface:platform-bridge iface:telephony iface:device-backend
def test_pair_then_control_with_the_paired_certificate(home, monkeypatch):
    root, paths = home
    reply = {'version': 1, 'model': 'XT2537-4', 'android': '16', 'orientation': 'portrait', 'foreground': True,
             'keepAwake': False, 'battery': {'percent': 76, 'temperature': 30.5, 'status': 2, 'plugged': 2},
             'network': {'connected': True, 'transport': 'Wi-Fi'}}
    sms = {'messages': [{'id': 7, 'address': '10000', 'text': '余额 12.3 元', 'date': 1700000000000, 'box': 'inbox', 'read': False,
                         'subscription': 3}],
           'truncated': False}
    confirmer = pairing.AutoConfirmer(grants=['sms', 'desktop'])
    with contracts.StandIn(['platform-bridge', 'telephony'], {'status': reply, 'sms-list': sms}) as bridge:
        monkeypatch.setenv('RUNGIC_PLATFORM_SOCKET', bridge.path)
        with Running(make_gateway(paths, confirmer=confirmer)) as running:
            client = Client(root / 'computer')
            info = client.info(running.where)
            assert info['ok'] and info['product'] == 'rungic-link' and info['v'] == 1 and info['pairing'] is True
            assert info['phoneId'] == running.gateway.identity.id == cert_id(running.gateway.identity.der)
            paired = client.pair(running.where, 'Kevin 的 MacBook', 'macos')
            assert paired['grants'] == ['sms', 'desktop'] and paired['phoneId'] == info['phoneId']
            request = confirmer.requests[0]
            assert (request.name, request.platform, request.code, request.computer_id) == \
                ('Kevin 的 MacBook', 'macos', paired['code'], client.id)
            assert request.grants == ('sms', 'calls', 'desktop', 'android')       # all offered (android opt-in: cli)

            stored = json.loads(paths.peers.read_text())['peers'][0]
            assert (stored['id'], stored['name'], stored['platform'], stored['grants']) == (client.id, 'Kevin 的 MacBook', 'macos', ['sms', 'desktop'])
            assert stat.S_IMODE(paths.peers.stat().st_mode) == 0o600
            for name in ('key.pem', 'cert.pem'):
                assert stat.S_IMODE((paths.identity / name).stat().st_mode) == 0o600
            assert stat.S_IMODE(paths.control.stat().st_mode) == 0o600

            connection, hello = client.control(running.where)
            assert hello == {'event': 'hello', 'v': 1, 'name': 'G100', 'port': running.gateway.port, 'grants': ['sms', 'desktop'],
                             'device': {'battery': 76, 'charging': True, 'network': 'wifi', 'signal': 3,
                                        'sims': [{'subscription': 1, 'label': '中国联通', 'defaultSms': True, 'defaultVoice': True}]}}
            assert client.request(connection, 1, 'device.status')['network'] == 'wifi'
            listed = client.request(connection, 2, 'sms.list', address='10000')
            assert listed['messages'] == sms['messages'] and listed['truncated'] is False
            threads = client.request(connection, 3, 'sms.threads')
            assert threads['threads'][0]['address'] == '10000' and threads['threads'][0]['unread'] == 1
            assert threads['threads'][0]['last']['subscription'] == 3                  # the SIM it came in on
            with pytest.raises(LinkFailure) as caught:
                client.request(connection, 4, 'call.status')         # calls not granted
            assert caught.value.code == 'not_granted'
            connection.close()
            assert json.loads(paths.peers.read_text())['peers'][0]['lastPath'] == '127.0.0.1'
        # sms.threads lists every sender: AndroidSmsBridge.list takes `from` as optional, but the
        # contract's typed request (written for rungic-sms, which always filters) names it. Only that.
        assert bridge.problems == ['sms-list: request.from: missing']
        assert {'op': 'sms', 'action': 'list', 'box': 'all', 'limit': 100, 'from': '10000'} in bridge.requests
        assert {'op': 'sms', 'action': 'list', 'box': 'all', 'limit': 100} in bridge.requests
    log = paths.actions.read_text()
    assert '"action": "pair"' in log and '余额' not in log


# covers: desktop.rungic-link/E2
def test_unpaired_and_missing_certificates_are_refused(home, caplog):
    root, paths = home
    caplog.set_level('INFO', logger='rungic-link')
    with Running(make_gateway(paths, confirmer=pairing.AutoConfirmer())) as running:
        paired, stranger = Client(root / 'paired'), Client(root / 'stranger')
        paired.pair(running.where, 'paired', 'linux')
        # An unpaired certificate is not a trust anchor: the server ends the TLS 1.3 handshake, which
        # the client sees on its first read.
        with pytest.raises((ssl.SSLError, ConnectionError, LinkFailure)):
            connection = stranger.connect(running.where, protocol.ALPN_CTL)
            connection.receive()
        deadline = time.monotonic() + 5
        while 'handshake from 127.0.0.1 refused' not in caplog.text and time.monotonic() < deadline:
            time.sleep(0.02)
        assert 'handshake from 127.0.0.1 refused' in caplog.text      # refused by TLS, not after it
        # No certificate at all: the handshake passes (pairing needs that), the stream does not.
        connection = paired.connect(running.where, protocol.ALPN_CTL, certificate=False)
        assert connection.receive()['error']['code'] == 'not_paired'
        connection.close()
        # The paired computer is let in, and the context follows a newly paired one.
        connection, hello = paired.control(running.where)
        connection.close()
        stranger.pair(running.where, 'stranger', 'linux')
        connection, hello = stranger.control(running.where)
        connection.close()


# covers: desktop.rungic-link/E1
def test_pairing_refusals(home):
    root, paths = home
    gateway = make_gateway(paths, confirmer=None)
    with Running(gateway) as running:
        client = Client(root / 'computer')
        with pytest.raises(LinkFailure) as caught:
            client.pair(running.where, 'laptop')
        assert caught.value.code == 'not_pairing'                     # the phone is not in pairing mode
        gateway.confirmer = pairing.AutoConfirmer(answer=False)
        for _ in range(2):
            with pytest.raises(LinkFailure) as caught:
                client.pair(running.where, 'laptop')
            assert caught.value.code == 'rejected'                    # “不一致” on the phone
        gateway.confirmer = pairing.AutoConfirmer()
        assert raw_pair(client, running.where, reveal=os.urandom(32))['error']['code'] == 'bad_commit'
        # Two rejections and a bad commitment from 127.0.0.1: pairing from it is paused.
        reply = raw_pair(client, running.where)
        assert reply['error']['code'] == 'busy' and 'try again' in reply['error']['message']
        assert PeerStore(paths.peers).all() == []


# covers: desktop.rungic-link/E1
def test_an_unconfirmed_pairing_times_out(home):
    root, paths = home

    class Never(pairing.Confirmer):
        async def confirm(self, request):
            await asyncio.sleep(3600)
    with Running(make_gateway(paths, confirmer=Never(), pair_timeout=0.5)) as running:
        started = time.monotonic()
        with pytest.raises(LinkFailure) as caught:
            Client(root / 'computer').pair(running.where, 'laptop')
        assert caught.value.code == 'rejected' and time.monotonic() - started < 5
        assert PeerStore(paths.peers).all() == []


class Waiting(pairing.Confirmer):
    """The person has not answered yet: request i waits for answers[i]; how each ended is recorded."""

    def __init__(self):
        self.requests, self.answers, self.ended, self.reasons = [], [], [], []

    async def confirm(self, request):
        self.requests.append(request)
        self.answers.append(asyncio.get_running_loop().create_future())
        return await self.answers[-1]

    def finished(self, request, paired, reason=None):
        self.ended.append((request.code, paired))
        self.reasons.append(reason)


def wait_until(condition, seconds=5):
    deadline = time.monotonic() + seconds
    while not condition() and time.monotonic() < deadline:
        time.sleep(0.02)
    assert condition()


def begin_pairing(client, where, name='laptop'):
    """pair.begin and pair.reveal on a connection left open: (connection, code), or (None, the error)."""
    connection = client.connect(where, protocol.ALPN_PAIR, certificate=False)
    n_m = os.urandom(32)
    connection.send({'id': 2, 'op': 'pair.begin', 'name': name, 'platform': 'linux',
                     'cert': base64.b64encode(client.identity.der).decode(), 'commit': pairing.commitment(n_m)})
    begun = connection.receive()
    if not begun.get('ok'):
        connection.close()
        return None, begun
    connection.send({'id': 3, 'op': 'pair.reveal', 'nonce': n_m.hex()})
    assert connection.receive() == {'id': 3, 'ok': True}
    n_p = bytes.fromhex(begun['nonce'])
    return connection, pairing.pair_code(bytes.fromhex(connection.phone_id), bytes.fromhex(client.id), n_p, n_m)


# covers: desktop.rungic-link/E1
@pytest.mark.parametrize('confirmed_on_the_computer', [False, True])
def test_a_newer_attempt_from_the_same_computer_supersedes_the_older(home, confirmed_on_the_computer):
    root, paths = home
    confirmer = Waiting()
    with Running(make_gateway(paths, confirmer=confirmer)) as running:
        client = Client(root / 'computer')
        first, first_code = begin_pairing(client, running.where)
        wait_until(lambda: len(confirmer.requests) == 1)
        if confirmed_on_the_computer:
            first.send({'id': 4, 'op': 'pair.confirm'})            # waiting for the phone
            time.sleep(0.3)
        # The person read the digits and switched apps; the computer gave that attempt up without the
        # phone noticing, and starts again: the newer attempt takes over, it is not told `busy`.
        second, second_code = begin_pairing(client, running.where)
        assert second is not None, second_code
        superseded = first.receive()
        assert superseded['ok'] is False and superseded['error']['code'] == 'superseded'
        assert superseded['id'] == (4 if confirmed_on_the_computer else None)
        with pytest.raises((LinkFailure, ConnectionError, ssl.SSLError)):
            first.receive()                                          # and the older connection is closed
        wait_until(lambda: len(confirmer.requests) == 2 and confirmer.ended == [(first_code, False)])
        assert confirmer.requests[1].code == second_code and running.call(confirmer.answers[0].cancelled)
        assert not running.gateway.lockout.history.get('127.0.0.1'), 'superseded is not a failed pairing'
        running.call(confirmer.answers[1].set_result, ['sms'])
        second.send({'id': 4, 'op': 'pair.confirm'})
        assert second.receive() == {'id': 4, 'ok': True, 'grants': ['sms']}
        second.close()
        wait_until(lambda: confirmer.ended == [(first_code, False), (second_code, True)])
        assert confirmer.reasons == ['superseded', None]
        assert [(p['id'], p['grants']) for p in PeerStore(paths.peers).all()] == [(client.id, ['sms'])]


# covers: desktop.rungic-link/E1
def test_another_computer_is_told_busy_while_one_is_pairing(home):
    root, paths = home
    confirmer = Waiting()
    with Running(make_gateway(paths, confirmer=confirmer)) as running:
        one, two = Client(root / 'one'), Client(root / 'two')
        first, _ = begin_pairing(one, running.where)
        wait_until(lambda: len(confirmer.requests) == 1)
        other, refused = begin_pairing(two, running.where)
        assert other is None and refused['error']['code'] == 'busy' and 'another computer' in refused['error']['message']
        running.call(confirmer.answers[0].set_result, ['sms'])
        first.send({'id': 4, 'op': 'pair.confirm'})
        assert first.receive() == {'id': 4, 'ok': True, 'grants': ['sms']}
        first.close()
        assert [p['id'] for p in PeerStore(paths.peers).all()] == [one.id]


# covers: desktop.rungic-link/E1
def test_control_events_name_their_request_and_a_late_answer_is_told_it_is_gone(home):
    root, paths = home
    with Running(make_gateway(paths)) as running, socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(10)
        sock.connect(str(paths.control))
        stream = sock.makefile('rb')

        def say(frame):
            sock.sendall(json.dumps(frame).encode() + b'\n')

        def heard():
            return json.loads(stream.readline())
        say({'id': 1, 'op': 'pair'})
        assert heard()['ok']
        client = Client(root / 'computer')
        first, first_code = begin_pairing(client, running.where)
        asked = heard()
        assert (asked['event'], asked['request'], asked['code']) == ('confirm', 1, first_code)
        second, second_code = begin_pairing(client, running.where)
        events = [heard(), heard()]
        assert {'event': 'failed', 'request': 1, 'name': 'laptop', 'computerId': client.id, 'reason': 'superseded'} in events
        newer = next(e for e in events if e['event'] == 'confirm')
        assert (newer['request'], newer['code']) == (2, second_code)
        say({'op': 'confirm', 'request': 1, 'accept': True, 'grants': ['sms']})       # the person answered late
        assert heard() == {'event': 'gone', 'request': 1}
        say({'op': 'confirm', 'request': 2, 'accept': True, 'grants': ['sms']})
        second.send({'id': 4, 'op': 'pair.confirm'})
        assert second.receive()['grants'] == ['sms']
        assert heard() == {'event': 'paired', 'request': 2, 'name': 'laptop', 'computerId': client.id}
        first.close()
        second.close()


# covers: desktop.rungic-link/E3
def test_control_framing_errors_and_heartbeat(home):
    root, paths = home
    with Running(make_gateway(paths, confirmer=pairing.AutoConfirmer(), ping_after=0.3, dead_after=1.2)) as running:
        client = Client(root / 'computer')
        client.pair(running.where, 'laptop')
        connection, _ = client.control(running.where)
        connection.sock.sendall(b'not json\n')
        assert connection.receive() == {'id': None, 'ok': False, 'error': {'code': 'invalid', 'message': 'not JSON: JSONDecodeError'}}
        connection.send({'op': 'device.status'})
        assert connection.receive()['error']['code'] == 'invalid'
        connection.send({'id': 5, 'op': 'nope'})
        assert connection.receive() == {'id': 5, 'ok': False, 'error': {'code': 'invalid', 'message': "unknown op 'nope'"}}
        connection.send({'op': 'ping'})
        assert connection.receive() == {'op': 'pong'}
        assert connection.receive() == {'op': 'ping'}                # quiet for ping_after: the gateway pings
        connection.send({'op': 'pong'})
        started = time.monotonic()
        with pytest.raises(LinkFailure):
            while True:
                connection.receive()                                 # no more data: dropped after dead_after
        assert time.monotonic() - started < 3
        connection.close()
        connection, _ = client.control(running.where)
        connection.sock.sendall(b'{"id":1,"op":"' + b'x' * (protocol.MAX_LINE + 10) + b'"}\n')
        assert connection.receive()['error']['code'] == 'invalid'
        with pytest.raises((LinkFailure, ConnectionError)):
            connection.receive()                                     # a line over 1 MiB ends the connection
        connection.close()


# covers: desktop.rungic-link/E4 desktop.rungic-link/E5
def test_events_reach_only_granted_computers_and_forgetting_disconnects(home):
    root, paths = home
    fake = FakeCellular()
    calls = backends.CallBackend(module=fake)

    class Source(events.EventSource):
        def __init__(self):
            self.emit = None

        async def run(self, emit):
            self.emit = emit
            await asyncio.sleep(3600)
    source = Source()

    class Device:
        def status(self):
            return {'battery': 50}
    gateway = make_gateway(paths, Backends(device=Device(), calls=calls), confirmer=pairing.AutoConfirmer(),
                           sources=[source, events.CallPoller(calls, interval=0.05)])
    with Running(gateway) as running:
        everything, texts = Client(root / 'all'), Client(root / 'sms')
        everything.pair(running.where, 'all')
        gateway.confirmer = pairing.AutoConfirmer(grants=['sms'])
        texts.pair(running.where, 'sms only')
        first, _ = everything.control(running.where)
        second, _ = texts.control(running.where)
        fake.calls.append({'id': 'x', 'state': 2, 'number': '10086'})
        assert first.receive() == {'event': 'call.state', 'calls': [{'id': 'x', 'number': '10086', 'direction': 'in',
                                                                     'state': 'ringing', 'since': first_since(gateway)}]}
        message = {'id': 1, 'address': '10000', 'text': 't', 'date': 1, 'box': 'inbox', 'read': False}
        running.call(source.emit, {'event': 'sms.received', 'message': message})
        assert second.receive() == {'event': 'sms.received', 'message': message}     # its first event: no call.state
        assert first.receive()['event'] == 'sms.received'
        # The phone forgets the second computer: its connection is cut at once.
        prefix = texts.id[:12]
        assert control(paths, {'id': 1, 'op': 'forget', 'peer': prefix})[0]['forgot']['name'] == 'sms only'
        with pytest.raises((LinkFailure, ConnectionError, ssl.SSLError)):
            second.receive()
        assert [p['name'] for p in control(paths, {'id': 2, 'op': 'peers'})[0]['peers']] == ['all']
        # The computer forgets itself (§4 移除): answered, then cut.
        assert everything.request(first, 9, 'peer.forget')['ok']
        with pytest.raises((LinkFailure, ConnectionError, ssl.SSLError)):
            while True:
                first.receive()
        assert PeerStore(paths.peers).all() == []
    assert '"action": "forget"' in paths.actions.read_text()


def first_since(gateway):
    return gateway.backends.calls.tracker.known['x']['since']


# covers: desktop.rungic-link/E4 desktop.rungic-link/E5
# covers[consumer]: iface:telephony
def test_send_and_dial_are_logged_without_text_and_follow_the_call_contract(home, monkeypatch):
    root, paths = home
    sent = {'status': 'sent', 'parts': 1, 'submittedAt': 1, 'sentParts': 1, 'subscription': 1, 'delivery': 'unconfirmed', 'delivered': False}
    with contracts.StandIn('telephony', {'sms-send': sent}) as bridge, \
            contracts.StandIn('telephony', socket_name='calls') as daemon:
        monkeypatch.setenv('RUNGIC_PLATFORM_SOCKET', bridge.path)
        contracts.route(monkeypatch, daemon)
        with Running(make_gateway(paths, Backends(calls=backends.CallBackend(dial_wait=0.3)),
                                  confirmer=pairing.AutoConfirmer())) as running:
            client = Client(root / 'computer')
            client.pair(running.where, 'laptop')
            connection, _ = client.control(running.where)
            result = client.request(connection, 1, 'sms.send', to='10000', text='查询话费 secret')
            assert result['status'] == 'sent' and result['delivery'] == 'unconfirmed'
            dialed = client.request(connection, 2, 'call.dial', number='100-00')
            assert dialed['call'] is None                    # the stand-in's call list never shows it
            assert client.request(connection, 3, 'call.hangup', call='call-1')['ok']
            assert client.request(connection, 4, 'call.dtmf', call='call-1', digit='#')['ok']
            assert client.request(connection, 5, 'call.answer', call='call-1')['ok']
            with pytest.raises(LinkFailure) as caught:
                client.request(connection, 6, 'call.mute', call='call-1', muted=True)
            assert caught.value.code == 'unavailable'
            with pytest.raises(LinkFailure) as caught:
                client.request(connection, 7, 'call.dtmf', call='call-1', digit='A')
            assert caught.value.code == 'invalid'
            status = client.request(connection, 8, 'call.status')
            assert status['calls'][0]['id'] == 'call-1' and status['calls'][0]['state'] == 'active'
            connection.close()
        assert bridge.problems == [] and daemon.problems == []
        ops = [r['op'] for r in daemon.requests]
        assert ops.count('dial') == 1 and {'hangup', 'dtmf', 'answer'} <= set(ops) and 'mute' not in ops
        assert next(r for r in daemon.requests if r['op'] == 'dial')['number'] == '10000'
    log = [json.loads(line) for line in paths.actions.read_text().splitlines()]
    assert [(e['action'], e.get('to') or e.get('number')) for e in log if e['action'] != 'pair'] == \
        [('sms.send', '10000'), ('call.dial', '10000')]
    assert '查询' not in paths.actions.read_text() and 'secret' not in paths.actions.read_text()


# covers: desktop.rungic-link/E4
# covers[consumer]: iface:telephony
def test_sms_read_reaches_the_bridge_with_checked_ids(home, monkeypatch):
    root, paths = home
    with contracts.StandIn('telephony', {'sms-read': {'read': 1}}) as bridge:
        monkeypatch.setenv('RUNGIC_PLATFORM_SOCKET', bridge.path)
        with Running(make_gateway(paths, confirmer=pairing.AutoConfirmer(grants=['sms']))) as running:
            client = Client(root / 'computer')
            client.pair(running.where, 'laptop')
            connection, _ = client.control(running.where)
            assert client.request(connection, 1, 'sms.read', ids=[7, 9])['read'] == 1
            for n, bad in enumerate(([], [-1], ['7'], [True], list(range(101)), 7), start=2):
                with pytest.raises(LinkFailure) as caught:
                    client.request(connection, n, 'sms.read', ids=bad)
                assert caught.value.code == 'invalid'
            connection.close()
        assert bridge.problems == []
        assert [r for r in bridge.requests if r['op'] == 'sms'] == [{'op': 'sms', 'action': 'read', 'ids': [7, 9]}]


# covers: desktop.rungic-link/E6 desktop.rungic-link-android/E1 desktop.rungic-link-android/E2
def test_rdp_bytes_reach_the_host_and_need_the_desktop_grant(home, caplog):
    root, paths = home
    caplog.set_level(logging.INFO)
    echo = socket.create_server(('127.0.0.1', 0))

    def serve():
        conn, _ = echo.accept()
        with conn:
            while data := conn.recv(65536):
                conn.sendall(data)
    threading.Thread(target=serve, daemon=True).start()
    leases = []

    class Lease:
        """The phone's screen held on (a ScreenSaver inhibition on the phone) while a viewer is connected."""
        def __init__(self):
            self.released = threading.Event()
            leases.append(self)

        def release(self):
            self.released.set()
    closed = socket.create_server(('127.0.0.1', 0))
    nobody = closed.getsockname()
    closed.close()
    phone = AndroidPhone()
    gateway = make_gateway(paths, Backends(desktop=backends.DesktopBackend(inhibit=Lease, module=phone)),
                           confirmer=pairing.AutoConfirmer(), rdp=echo.getsockname(), android_rdp=nobody)
    gateway.rdp_log_every = 0.05
    with Running(gateway) as running, echo:
        client, viewer = Client(root / 'computer'), Client(root / 'viewer')
        client.pair(running.where, 'laptop')
        stream, reply = client.stream(running.where, protocol.ALPN_RDP, {'screen': 'desktop'})
        assert reply == {'ok': True}
        payload = os.urandom(200000)
        threading.Thread(target=stream.sock.sendall, args=(payload,), daemon=True).start()
        got = bytearray(stream.take_rest())
        while len(got) < len(payload):
            got += stream.sock.recv(65536)
        assert bytes(got) == payload
        assert len(leases) == 1 and not leases[0].released.is_set(), 'the screen held on while the viewer is there'
        time.sleep(0.15)                                      # a quiet stretch: its lines say 0 B both ways
        stream.close()
        assert leases[0].released.wait(5), 'and let go when the viewer leaves'
        # Per-hop byte counts (G100 2026-12-22: which direction stopped): every rdp_log_every while the
        # stream lasts, zeros included, and the totals at its end. Counts only, never the bytes.
        lines = [r.getMessage() for r in caplog.records if r.getMessage().startswith('rl-rdp desktop')]
        assert 'rl-rdp desktop: up 0 B, down 0 B in 0 s' in lines
        assert lines[-1] == f'rl-rdp desktop ended: up {len(payload)} B, down {len(payload)} B'
        with pytest.raises(LinkFailure) as caught:
            client.stream(running.where, protocol.ALPN_RDP, {'screen': 'ws-1'})
        assert caught.value.code == 'not_found'
        # Android's own screen (docs/124): a scrcpy server started for the stream (its profile), then its
        # own Host, here nobody listening, so `unavailable`; no screen lease (Android counts the input).
        with pytest.raises(LinkFailure) as caught:
            client.stream(running.where, protocol.ALPN_RDP, {'screen': 'android', 'profile': 'mesh'})
        assert caught.value.code == 'unavailable' and str(gateway.android_rdp[1]) in str(caught.value)
        assert phone.requests == [{'op': 'screen-start', 'profile': 'mesh'}] and len(leases) == 1
        phone.started = {'error': 'Screen server did not start'}
        with pytest.raises(LinkFailure) as caught:
            client.stream(running.where, protocol.ALPN_RDP, {'screen': 'android'})
        assert caught.value.code == 'unavailable' and 'Android' in str(caught.value)
        gateway.confirmer = pairing.AutoConfirmer(grants=['sms'])
        viewer.pair(running.where, 'no desktop')
        with pytest.raises(LinkFailure) as caught:
            viewer.stream(running.where, protocol.ALPN_RDP, {'screen': 'desktop'})
        assert caught.value.code == 'not_granted'
        gateway.confirmer = pairing.AutoConfirmer(grants=['desktop'])
        linux_only = Client(root / 'linux-only')
        linux_only.pair(running.where, 'linux only')
        with pytest.raises(LinkFailure) as caught:
            linux_only.stream(running.where, protocol.ALPN_RDP, {'screen': 'android'})
        assert caught.value.code == 'not_granted' and len(phone.requests) == 2


# covers: desktop.rungic-link/E6 desktop.rungic-link/E10
# covers[consumer]: iface:telephony
def test_call_audio_is_relayed_to_the_call_daemon(home, monkeypatch, capsys):
    root, paths = home
    uplink = bytearray()
    done, checked = threading.Event(), threading.Event()

    def audio(conn, stream, request):
        # CallDaemon's side after its ok line: 20 ms of the remote party, then what the computer said.
        conn.sendall(b'\x01\x02' * 480)
        while len(uplink) < 1920:
            data = stream.read1(4096) if hasattr(stream, 'read1') else stream.read(1)
            if not data:
                break
            uplink.extend(data)
        done.set()
        checked.wait(5)                     # the relay stays up while its counters are read
    with contracts.StandIn('telephony', socket_name='calls', streams={'call-audio': audio}) as daemon:
        contracts.route(monkeypatch, daemon)
        with Running(make_gateway(paths, Backends(calls=backends.CallBackend()), confirmer=pairing.AutoConfirmer())) as running:
            client = Client(root / 'computer')
            client.pair(running.where, 'laptop')
            stream, reply = client.stream(running.where, protocol.ALPN_AUDIO, {'call': 'call-1', **protocol.AUDIO_FORMAT})
            assert reply == {'ok': True, 'format': 's16le', 'rate': 24000, 'channels': 1}
            downlink = bytearray(stream.take_rest())
            while len(downlink) < 960:
                downlink += stream.sock.recv(4096)
            assert bytes(downlink) == b'\x01\x02' * 480
            stream.sock.sendall(b'\x03\x04' * 960)
            assert done.wait(5) and bytes(uplink[:1920]) == b'\x03\x04' * 960
            # docs/123 通话延迟: `rungic-link status` shows each running relay's bytes and queues.
            [status] = control(paths, {'id': 1, 'op': 'status'})
            [relayed] = status['audio']
            assert relayed['call'] == 'call-1' and relayed['upBytes'] == 1920 and relayed['downBytes'] == 960
            assert relayed['upBuffered'] == 0 and relayed['downBuffered'] == 0
            assert relayed['upTcpUnread'] == 0 and relayed['downSocketUnread'] == 0
            # `rungic-link audio`: the same counters with CallDaemon's, a JSON line per sample.
            capsys.readouterr()
            assert cli.audio(cli.Control(paths), 0, 1, phone=lambda: {'audioDiagnostics': {'droppedBytes': 0}}) == 0
            sample = json.loads(capsys.readouterr().out)
            assert sample['gateway'][0]['upBytes'] == 1920 and sample['phone'] == {'droppedBytes': 0}
            checked.set()
            stream.close()
            with pytest.raises(LinkFailure) as caught:
                client.stream(running.where, protocol.ALPN_AUDIO, {'call': 'call-1', 'format': 'opus', 'rate': 48000, 'channels': 1})
            assert caught.value.code == 'invalid'
        assert daemon.problems == [] and {'op': 'audio', 'id': 'call-1'} in daemon.requests


# covers: desktop.rungic-link/E3
def test_the_port_is_a_setting_and_hello_reports_it(home):
    root, paths = home
    assert from_settings(paths, host='127.0.0.1').port == protocol.PORT == 47390     # the default
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', 0))
        free = probe.getsockname()[1]
    paths.config.mkdir(parents=True, exist_ok=True)
    paths.settings.write_text(json.dumps({'port': free, 'listen': '127.0.0.1', 'name': 'G100'}))
    gateway = from_settings(paths, sources=[])
    gateway.confirmer = pairing.AutoConfirmer()
    with Running(gateway) as running:
        assert running.where == ('127.0.0.1', free) and gateway.host == '127.0.0.1'
        client = Client(root / 'computer')
        client.pair(running.where, 'laptop')
        connection, hello = client.control(running.where)
        assert hello['port'] == free and hello['name'] == 'G100'
        connection.close()
    assert from_settings(paths, port=47391).port == 47391           # the command line wins
    paths.settings.write_text(json.dumps({'port': 'x'}))
    with pytest.raises(ValueError):
        from_settings(paths)


# covers: desktop.rungic-link/E1 desktop.rungic-link/E2 desktop.rungic-link-android/E1
def test_the_command_line_pairs_lists_and_forgets(home, monkeypatch, capsys):
    root, paths = home
    monkeypatch.setattr(Paths, 'from_env', classmethod(lambda cls: paths))
    with Running(make_gateway(paths)) as running:
        asked = []
        outcome = {}

        def ask(prompt):
            asked.append(prompt)
            return 'y' if len(asked) == 1 else ''          # the code matches; Android's screen not allowed
        thread = threading.Thread(target=lambda: outcome.setdefault('code', cli.pair(paths, ask)))
        thread.start()
        deadline = time.monotonic() + 5
        while running.gateway.confirmer is None and time.monotonic() < deadline:
            time.sleep(0.02)
        client = Client(root / 'computer')
        assert client.info(running.where)['pairing'] is True
        paired = client.pair(running.where, 'Kevin 的 MacBook', 'macos')
        thread.join(5)
        assert outcome['code'] == 0 and len(asked) == 2 and 'Android' in asked[1]
        assert paired['grants'] == ['sms', 'calls', 'desktop'], 'Android is not ticked by default (docs/124 D4)'
        shown = capsys.readouterr().out
        assert f'配对码：{paired["code"][:3]} {paired["code"][3:]}' in shown and 'Kevin 的 MacBook' in shown
        assert f'已配对：Kevin 的 MacBook（{client.id[:16]}）' in shown
        deadline = time.monotonic() + 5
        while running.gateway.confirmer is not None and time.monotonic() < deadline:
            time.sleep(0.02)
        assert client.info(running.where)['pairing'] is False          # the command ended: pairing mode ends
        assert cli.main(['peers']) == 0 and client.id[:16] in capsys.readouterr().out
        assert cli.main(['allow', client.id[:8], 'android']) == 0
        assert PeerStore(paths.peers).get(client.id)['grants'] == ['sms', 'calls', 'desktop', 'android']
        connection, hello = client.control(running.where)
        assert hello['grants'] == ['sms', 'calls', 'desktop', 'android']
        assert cli.main(['deny', client.id[:8], 'android']) == 0, 'stopping a grant cuts the computer off'
        with pytest.raises((LinkFailure, ConnectionError, ssl.SSLError)):
            connection.receive()
        assert PeerStore(paths.peers).get(client.id)['grants'] == ['sms', 'calls', 'desktop']
        assert cli.main(['allow', client.id[:8], 'photos']) == 1
        connection, _ = client.control(running.where)
        assert cli.main(['forget', client.id[:8]]) == 0
        with pytest.raises((LinkFailure, ConnectionError, ssl.SSLError)):
            connection.receive()
        assert cli.main(['forget', client.id[:8]]) == 1
    assert PeerStore(paths.peers).all() == []


# ---- the phone's 连接电脑 page (pairing_page.py) -----------------------------------------------------
class Page:
    """pairing_page.PairingMode as the voice service holds it for the Agent app's page: its events
    collected."""

    def __init__(self, paths, **kwargs):
        self.events = []
        self.mode = pairing_page.PairingMode(paths, self.events.append, **kwargs)

    def wait(self, kind, **match):
        def found():
            return [e for e in self.events if e.get('event') == kind and all(e.get(k) == v for k, v in match.items())]
        wait_until(found)
        return found()[-1]


def started_by_systemctl(running, asked):
    """A systemctl that starts `running` (the gateway) the way `enable --now` starts the unit."""
    def run(*args):
        asked.append(args)
        running.__enter__()
        return subprocess.CompletedProcess(args, 0, '', '')
    return run


# covers: desktop.rungic-link/E11
def test_the_page_turns_rungic_link_on_and_pairs_through_the_gateways_confirmer(home):
    root, paths = home
    asked = []
    running = Running(make_gateway(paths))
    try:
        page = Page(paths, run=started_by_systemctl(running, asked))
        opened = page.mode.open()
        assert asked == [('enable', '--now', 'rungic-link.service')], 'Rungic Link is off by default: the page enables it'
        assert opened['started'] is True and opened['name'] == 'G100' and opened['shownName'] == 'G100'
        assert opened['grants'] == list(protocol.GRANTS) and opened['optIn'] == ['android'] and opened['peers'] == []
        assert opened['addresses'] == [], 'listening on loopback (shared network): not reachable from the LAN'
        assert running.gateway.confirmer is not None
        client = Client(root / 'computer')
        assert client.info(running.where)['pairing'] is True
        outcome = {}
        thread = threading.Thread(target=lambda: outcome.setdefault('paired', client.pair(running.where, 'Kevin 的 MacBook', 'macos')))
        thread.start()
        asked_event = page.wait('confirm')
        assert (asked_event['name'], asked_event['grants']) == ('Kevin 的 MacBook', list(protocol.GRANTS))
        assert page.mode.answer(asked_event['request'], True, ['android', 'sms', 'photos', 'desktop']) == {'answered': asked_event['request']}
        thread.join(10)
        assert outcome['paired']['code'] == asked_event['code'] and outcome['paired']['grants'] == ['sms', 'desktop', 'android']
        page.wait('paired', request=asked_event['request'])
        [peer] = pairing_page.overview(paths)['peers']
        assert (peer['id'], peer['grants'], peer['online']) == (client.id, ['sms', 'desktop', 'android'], False)
        assert 'cert' not in peer
        control_connection, _ = client.control(running.where)
        wait_until(lambda: pairing_page.overview(paths)['peers'][0]['online'] is True)
        # Leaving the page ends pairing mode; a page opened again while the gateway runs starts nothing.
        page.mode.close()
        wait_until(lambda: running.gateway.confirmer is None)
        assert client.info(running.where)['pairing'] is False
        again = Page(paths, run=lambda *a: pytest.fail('the gateway runs already'))
        assert again.mode.open()['started'] is False
        again.mode.close()
        control_connection.close()
    finally:
        if running.thread.is_alive():
            running.__exit__(None, None, None)


# covers: desktop.rungic-link/E11
@pytest.mark.parametrize('ending', ['rejected', 'timeout', 'left'])
def test_the_page_is_told_why_a_request_ended(home, ending):
    root, paths = home
    with Running(make_gateway(paths, pair_timeout=1.0 if ending == 'timeout' else 30)) as running:
        page = Page(paths)
        page.mode.open()
        client = Client(root / 'computer')
        connection, _ = begin_pairing(client, running.where)
        number = page.wait('confirm')['request']
        if ending == 'rejected':
            page.mode.answer(number, False, ['sms'])
        elif ending == 'left':
            connection.close()                          # the computer's own 不一致: it hangs up
        page.wait('failed', request=number, reason=ending)
        assert PeerStore(paths.peers).all() == []
        if ending != 'left':
            assert connection.receive()['error']['code'] == 'rejected'
            connection.close()
        page.mode.close()


# covers: desktop.rungic-link/E11
def test_the_page_never_takes_pairing_mode_from_someone_else(home):
    root, paths = home
    with Running(make_gateway(paths)) as running:
        holder = cli.Control(paths)
        assert holder.request('pair')['ok']                 # `rungic-link pair` in a terminal
        with pytest.raises(pairing_page.PageError) as refused:
            Page(paths, busy_wait=0.3).mode.open()
        assert refused.value.code == 'busy'
        assert running.gateway.confirmer is not None
        holder.sock.close()
        wait_until(lambda: running.gateway.confirmer is None)
        page = Page(paths)
        page.mode.open()
        assert running.gateway.confirmer is not None
    page.wait('closed')                                     # the gateway stopped under the open page
    with pytest.raises(pairing_page.PageError) as late:
        page.mode.answer(1, True, [])
    assert late.value.code == 'closed'


# covers: desktop.rungic-link/E11
def test_a_service_that_does_not_start_is_said_not_waited_for_forever(home):
    root, paths = home
    failed = lambda *a: subprocess.CompletedProcess(a, 1, '', 'Failed to enable unit: Unit file rungic-link.service does not exist.')
    with pytest.raises(pairing_page.PageError) as caught:
        Page(paths, run=failed).mode.open()
    assert caught.value.code == 'not_started' and 'does not exist' in caught.value.message
    silent = lambda *a: subprocess.CompletedProcess(a, 0, '', '')
    started = time.monotonic()
    with pytest.raises(pairing_page.PageError) as caught:
        Page(paths, run=silent, wait=0.5).mode.open()
    assert caught.value.code == 'not_started' and time.monotonic() - started < 3


# covers: desktop.rungic-link/E11
def test_the_list_forget_and_grants_from_the_page(home):
    root, paths = home
    computer = Client(root / 'computer')
    with Running(make_gateway(paths, confirmer=pairing.AutoConfirmer(grants=['sms']))) as running:
        computer.pair(running.where, 'OPPO', 'android')
        assert pairing_page.grant(paths, computer.id, 'calls', True)['peer']['grants'] == ['sms', 'calls']
        with pytest.raises(pairing_page.PageError) as caught:
            pairing_page.grant(paths, computer.id, 'photos', True)
        assert caught.value.code == 'invalid'
    stopped = pairing_page.overview(paths)
    assert stopped['running'] is False, 'listing does not start Rungic Link'
    assert [(p['name'], p['grants'], p['online']) for p in stopped['peers']] == [('OPPO', ['sms', 'calls'], False)]
    assert 'cert' not in stopped['peers'][0]
    with pytest.raises(pairing_page.PageError) as caught:
        pairing_page.forget(paths, computer.id)
    assert caught.value.code == 'closed'
    with Running(make_gateway(paths)) as running:
        assert pairing_page.forget(paths, computer.id)['forgot']['name'] == 'OPPO'
        with pytest.raises(pairing_page.PageError) as caught:
            pairing_page.forget(paths, computer.id)
        assert caught.value.code == 'not_found'
    assert PeerStore(paths.peers).all() == []


def test_the_page_names_the_phone_as_the_computers_do():
    """pairing_page.shown_name keeps phoneName()'s rule (apps/rungic_link_desktop/lib/src/app/phones.dart)."""
    dart = (ROOT / 'apps/rungic_link_desktop/lib/src/app/phones.dart').read_text()
    assert "n.isEmpty || n == 'localhost' || RegExp(r'^[0-9a-fA-F]{8,64}$').hasMatch(n)) return '我的手机'" in dart
    for name, shown in (('875835dc9f84', '我的手机'), ('', '我的手机'), (None, '我的手机'), ('localhost', '我的手机'),
                        ('abc1234', 'abc1234'), ('G100', 'G100'), (' G100 ', 'G100'), ('f' * 65, 'f' * 65)):
        assert pairing_page.shown_name(name) == shown


def test_the_page_offers_the_phones_lan_addresses_only_when_the_gateway_is_reachable_there():
    status = {'network': {'connected': True, 'transport': 'Wi-Fi',
                          'addresses': ['fe80::1c2b:3a4d/64', '192.168.31.86/24', '240e::1/64', '127.0.0.1/8', '169.254.3.4/16']}}
    assert pairing_page.phone_addresses('0.0.0.0', status) == ['192.168.31.86']
    assert pairing_page.phone_addresses('127.0.0.1', status) == []
    assert pairing_page.phone_addresses('0.0.0.0', {}) == []
    assert pairing_page.phone_addresses('0.0.0.0', {'network': {'addresses': ['junk', 7]}}) == []


class FakeControl:
    """The gateway's control socket, scripted: `pair` is answered together with the events in
    `at_start`; a `confirm` for request n is answered with `on_answer[n]`. What the command line
    sent is in `received`."""

    def __init__(self, path, at_start=(), on_answer=None):
        path.parent.mkdir(parents=True, exist_ok=True)
        self.server = socket.socket(socket.AF_UNIX)
        self.server.bind(str(path))
        self.server.listen(1)
        self.at_start, self.on_answer, self.received, self.peer = list(at_start), on_answer or {}, [], None
        threading.Thread(target=self.serve, daemon=True).start()

    def send(self, *frames):
        self.peer.sendall(b''.join(json.dumps(f, ensure_ascii=False).encode() + b'\n' for f in frames))

    def serve(self):
        self.peer, _ = self.server.accept()
        with self.peer, self.server:
            for line in self.peer.makefile('rb'):
                frame = json.loads(line)
                self.received.append(frame)
                if frame.get('op') == 'pair':
                    self.send({'id': frame['id'], 'ok': True, 'name': 'G100', 'phoneId': 'ab' * 32, 'port': 47390}, *self.at_start)
                elif frame.get('op') == 'confirm':
                    self.send(*self.on_answer.get(frame['request'], ()))


def confirm_event(number, code, computer='cd' * 32):
    return {'event': 'confirm', 'request': number, 'name': 'laptop', 'platform': 'linux', 'computerId': computer,
            'code': code, 'grants': ['sms', 'calls', 'desktop', 'android']}


def ended(kind, number, computer='cd' * 32):
    return {'event': kind, 'request': number, 'name': 'laptop', 'computerId': computer}


def run_pair(paths, ask):
    outcome = {}
    thread = threading.Thread(target=lambda: outcome.setdefault('code', cli.pair(paths, ask)), daemon=True)
    thread.start()
    thread.join(10)
    return outcome.get('code')


def answers(asked, *replies):
    def ask(prompt):
        asked.append(prompt)
        return replies[len(asked) - 1]
    return ask


# covers: desktop.rungic-link/E1
def test_the_command_line_asks_only_about_the_newest_attempt(home, capsys):
    root, paths = home
    # Waiting when it looks: an attempt whose connection already died, and the computer's newer one.
    fake = FakeControl(paths.control, at_start=[confirm_event(1, '166029'), ended('failed', 1), confirm_event(2, '063859')],
                       on_answer={2: [ended('paired', 2)]})
    asked = []
    assert run_pair(paths, answers(asked, 'y', '')) == 0
    assert len(asked) == 2 and 'Android' in asked[1]                   # the code once, then Android's screen
    shown = capsys.readouterr().out
    assert '063 859' in shown and '166 029' not in shown and '未配对' not in shown
    assert [f['request'] for f in fake.received if f.get('op') == 'confirm'] == [2]


# covers: desktop.rungic-link/E1
def test_the_command_line_shows_only_the_latest_code_of_one_computer(home, capsys):
    root, paths = home
    # A newer attempt from the same computer is waiting, its older one's end not reported yet.
    fake = FakeControl(paths.control, at_start=[confirm_event(1, '166029'), confirm_event(2, '063859')],
                       on_answer={2: [ended('failed', 1), ended('paired', 2)]})
    asked = []
    assert run_pair(paths, answers(asked, 'y', '')) == 0
    shown = capsys.readouterr().out
    assert len(asked) == 2 and '063 859' in shown and '166 029' not in shown and '未配对' not in shown
    assert [f['request'] for f in fake.received if f.get('op') == 'confirm'] == [2]


# covers: desktop.rungic-link/E1
@pytest.mark.parametrize('gone_before_answer', [True, False])
def test_an_answer_to_an_attempt_that_died_meanwhile_is_not_counted(home, capsys, gone_before_answer):
    root, paths = home
    later = [ended('failed', 1), confirm_event(2, '063859')]
    fake = FakeControl(paths.control, at_start=[confirm_event(1, '166029')],
                       on_answer={1: [{'event': 'gone', 'request': 1}, *later], 2: [ended('paired', 2)]})
    asked = []

    def ask(prompt):
        if not asked and gone_before_answer:
            fake.send(*later)                  # the connection died while the person was reading
        asked.append(prompt)
        return ['y', 'y', ''][len(asked) - 1]
    assert run_pair(paths, ask) == 0
    shown = capsys.readouterr().out
    assert shown.count('这次配对已经断开，不用回答；等电脑重新发起。') == 1 and '未配对' not in shown
    assert '063 859' in shown and len(asked) == 3
    sent = [f['request'] for f in fake.received if f.get('op') == 'confirm']
    assert sent == ([2] if gone_before_answer else [1, 2])


# ---- slice 2: the port the forwarders read, discovery, the mesh helper ----------------------------
def own_network():
    import importlib.machinery
    import importlib.util
    loader = importlib.machinery.SourceFileLoader('own_network_for_link', str(ROOT / 'shared/platform/own-network.py'))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


# covers: desktop.rungic-link/E8
def test_the_forwarders_read_the_gateways_port_by_its_own_rule(tmp_path):
    """rungic-own-network (pasta) and rungic-link-mesh forward what the gateway listens on: the same
    setting under the same rule; where the gateway refuses a setting, they forward the default."""
    module = own_network()
    config = tmp_path / 'config.json'
    assert module.LINK_PORT == protocol.PORT
    for value in (None, 1024, 47390, 50000, 65535, 22, 0, 65536, '50000', True):
        setting = {} if value is None else {'port': value}
        config.write_text(json.dumps(setting))
        try:
            expected = gateway_module.config_port(setting)
        except ValueError:
            expected = protocol.PORT
        assert module.link_port(str(config)) == expected, value


# covers: desktop.rungic-link/E8
def test_registration_carries_the_txt_of_section_2():
    phone_id = hashlib.sha256(b'phone').hexdigest()
    data = discovery.registration('G100', 47390, phone_id)
    assert data == {'op': 'nsd-register', 'type': '_rungic-link._tcp', 'name': 'G100', 'port': 47390,
                    'txt': {'v': '1', 'id': phone_id[:16], 'name': 'G100'}}
    long = '凯文的手机' * 10                                      # 150 UTF-8 bytes
    data = discovery.registration(long, 47390, phone_id)
    assert len(data['name'].encode()) <= 63 and long.startswith(data['name'])
    assert len(f'name={data["txt"]["name"]}'.encode()) <= 255
    for host, reachable in (('0.0.0.0', True), ('::', True), ('10.0.2.15', True), ('127.0.0.1', False),
                            ('::1', False), ('localhost', False)):
        assert discovery.lan_reachable(host) is reachable, host


# covers: desktop.rungic-link/E8
# covers[consumer]: iface:platform-bridge
def test_the_advertiser_registers_through_the_bridge_and_withdraws(monkeypatch):
    phone_id = hashlib.sha256(b'phone').hexdigest()
    with contracts.StandIn('platform-bridge') as bridge:
        monkeypatch.setenv('RUNGIC_PLATFORM_SOCKET', bridge.path)

        async def scenario():
            advertiser = discovery.Advertiser(refresh=0.05)
            advertiser.start('G100', 47390, phone_id, '0.0.0.0')
            for _ in range(100):
                await asyncio.sleep(0.02)
                if len(bridge.requests) >= 2:
                    break
            state = advertiser.state
            await advertiser.stop()
            return state
        assert asyncio.run(scenario()) == 'registering'
    ops = [r['op'] for r in bridge.requests]
    assert ops[:2] == ['nsd-register', 'nsd-register'], 'registered again while it runs'
    assert ops[-1] == 'nsd-unregister' and set(ops) == {'nsd-register', 'nsd-unregister'}
    assert bridge.requests[0] == discovery.registration('G100', 47390, phone_id)
    assert bridge.problems == []


# covers: desktop.rungic-link/E8
def test_without_a_bridge_or_on_loopback_nothing_is_advertised(monkeypatch, tmp_path, caplog):
    monkeypatch.setenv('RUNGIC_PLATFORM_SOCKET', str(tmp_path / 'absent.sock'))

    async def absent():
        advertiser = discovery.Advertiser(refresh=0.02)
        advertiser.start('G100', 47390, 'ab' * 32, '0.0.0.0')
        await asyncio.sleep(0.1)
        state = advertiser.state
        await advertiser.stop()                  # harmless: the unregistration finds no bridge either
        return state
    with caplog.at_level('INFO', logger='rungic-link'):
        assert asyncio.run(absent()) == 'absent'
    assert sum('no platform bridge' in r.getMessage() for r in caplog.records) == 1, 'logged once, not every refresh'
    asked = []

    async def loopback():
        advertiser = discovery.Advertiser(request=asked.append)
        advertiser.start('G100', 47390, 'ab' * 32, '127.0.0.1')
        await asyncio.sleep(0.05)
        await advertiser.stop()
    asyncio.run(loopback())
    assert asked == [], 'sharing Android\'s network the gateway is on loopback: no registration, no withdrawal'


# covers: desktop.rungic-link/E8
def test_the_gateway_advertises_while_it_listens(home):
    root, paths = home
    calls = []

    class Recorder:
        def start(self, *args):
            calls.append(('start', *args))

        async def stop(self):
            calls.append(('stop',))
    gateway = make_gateway(paths, advertiser=Recorder())
    with Running(gateway) as running:
        assert calls == [('start', 'G100', running.gateway.port, gateway.phone_id, '127.0.0.1')]
    assert calls[-1] == ('stop',)



# covers: desktop.rungic-link/E8
def test_a_service_stopped_by_sigterm_withdraws_its_registration(home):
    """systemd stops rungic-link.service with SIGTERM. Python's default for it ends the process with no
    cleanup, and on the G100 (2026-12-21) Android went on advertising the stopped gateway."""
    root, _ = home
    (root / 'run').mkdir()
    # Listening on loopback (a test), counted as reachable so that it registers as on the phone.
    program = ('import sys; sys.path.insert(0, sys.argv[1]); from rungic_link import cli, discovery; '
               'discovery.lan_reachable = lambda host: True; '
               'sys.exit(cli.main(["run", "--listen", "127.0.0.1", "--port", "0"]))')
    with contracts.StandIn('platform-bridge') as bridge:
        env = {**os.environ, 'RUNGIC_PLATFORM_SOCKET': bridge.path, 'XDG_CONFIG_HOME': str(root / 'config'),
               'XDG_STATE_HOME': str(root / 'state'), 'XDG_RUNTIME_DIR': str(root / 'run')}
        process = subprocess.Popen([sys.executable, '-c', program, str(ROOT / 'agent/workspace')], env=env,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        try:
            deadline = time.time() + 20
            while not bridge.requests and time.time() < deadline and process.poll() is None:
                time.sleep(0.05)
            assert [r['op'] for r in bridge.requests] == ['nsd-register'], 'registered once it listens'
            process.send_signal(signal.SIGTERM)
            output = process.communicate(timeout=10)[0]
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
    assert process.returncode == 0, output
    assert [r['op'] for r in bridge.requests] == ['nsd-register', 'nsd-unregister'], output
    assert 'withdrawn' in output and bridge.problems == []

# ---- the mesh helper (rungic_link/mesh.py) -------------------------------------------------------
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
    assert mesh.configured_port() == protocol.PORT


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


def test_gateway_sets_tcp_nodelay_on_tcp_sockets():
    async def check():
        got = {}
        async def handle(reader, writer):
            gateway_module.set_tcp_nodelay(writer)
            sock = writer.get_extra_info('socket')
            got['server'] = sock.getsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY)
            writer.close()
        server = await asyncio.start_server(handle, '127.0.0.1', 0)
        port = server.sockets[0].getsockname()[1]
        _, writer = await asyncio.open_connection('127.0.0.1', port)
        gateway_module.set_tcp_nodelay(writer)
        got['client'] = writer.get_extra_info('socket').getsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY)
        writer.close()
        await asyncio.sleep(0.05)
        server.close()
        return got
    res = asyncio.run(check())
    assert res['server'] != 0 and res['client'] != 0

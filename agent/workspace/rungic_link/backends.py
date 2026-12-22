# SPDX-License-Identifier: MIT
"""The phone's existing interfaces behind rl-ctl/1 (docs/123 §5), reused rather than rewritten:

  device   the platform bridge's `status` (battery, network) and the device backend's `telephony
           state` (signal), through rungic_platform_transport
  sms      AndroidSmsBridge (`op: sms`, docs/107) through rungic_platform_transport, as rungic-sms does
  calls    CallDaemon (`\\0com.rungic.calls.v1`, docs/63) through the voice agent's cellular_audio
  desktop  rungic-remote (the RemoteSurface Host on 127.0.0.1:3390) and its host.json
  android  Android's screen beyond its picture (docs/124 §7): rungic-android-host's control socket
           (clipboard, rotation) and the device backend's shared-storage files

Each raises protocol.LinkError with §5's codes. Blocking calls: the gateway runs them in threads.
"""
import asyncio
import hashlib
import importlib
import json
import logging
import os
import re
import socket
import ssl
import subprocess
import sys
import threading
import time
import uuid
from pathlib import Path

from .identity import now_ms
from .protocol import AUDIO_FORMAT, LinkError

REPO = Path(__file__).resolve().parents[3]
log = logging.getLogger('rungic-link')


def load_module(name, candidates):
    """An installed module, or one from the places it is installed to / lives in the source tree."""
    try:
        return importlib.import_module(name)
    except ImportError:
        pass
    for folder in candidates:
        if (Path(folder) / f'{name}.py').is_file():
            if str(folder) not in sys.path:
                sys.path.append(str(folder))
            return importlib.import_module(name)
    return None


def transport():
    return load_module('rungic_platform_transport', [REPO / 'shared/platform'])


def cellular():
    return load_module('cellular_audio', ['/usr/lib/rungic-voice-agent', REPO / 'agent/assistant'])


# ---- device ---------------------------------------------------------------------------------------
TRANSPORTS = {'Wi-Fi': 'wifi', '移动网络': 'cellular'}     # PlatformBridge.status()'s network.transport


def sims(telephony):
    """§5.1 sims from the telephony state's (AndroidTelephonyBridge, APK with the SIM list), or None
    when the bridge gives none (an older APK, no modem)."""
    raw = telephony.get('sims') if isinstance(telephony, dict) else None
    if not isinstance(raw, list):
        return None
    out = []
    for sim in raw:
        if isinstance(sim, dict) and isinstance(sim.get('subscription'), int) and not isinstance(sim['subscription'], bool) \
                and sim['subscription'] >= 0:
            out.append({'subscription': sim['subscription'], 'label': str(sim.get('label') or ''),
                        'defaultSms': sim.get('defaultSms') is True, 'defaultVoice': sim.get('defaultVoice') is True})
    return out


def device_status(status, telephony):
    """§5.1 from what the bridges give; fields they cannot give are left out (sims from an APK that
    does not list them)."""
    out = {}
    battery = status.get('battery') if isinstance(status, dict) else None
    if isinstance(battery, dict) and isinstance(battery.get('percent'), (int, float)):
        out['battery'] = max(0, min(100, int(battery['percent'])))
        if isinstance(battery.get('plugged'), int):
            out['charging'] = battery['plugged'] != 0          # on external power (BatteryManager.EXTRA_PLUGGED)
    network = status.get('network') if isinstance(status, dict) else None
    if isinstance(network, dict):
        if network.get('connected') is False:
            out['network'] = 'none'
        elif network.get('transport') in TRANSPORTS:
            out['network'] = TRANSPORTS[network['transport']]
    if isinstance(telephony, dict) and telephony.get('modem') and telephony.get('sim') == 'ready' \
            and isinstance(telephony.get('level'), int):
        out['signal'] = max(0, min(4, telephony['level']))
    if (found := sims(telephony)) is not None:
        out['sims'] = found
    return out


class DeviceBackend:
    def __init__(self, module=None):
        self.module = module

    def request(self, data):
        module = self.module or transport()
        if module is None:
            raise LinkError('unavailable', 'rungic_platform_transport is not installed')
        result = module.request(data, 4, limit=1 << 20)
        if 'error' in result:
            raise ValueError(result['error'])
        return result

    def status(self):
        answers = []
        for data in ({'op': 'status'}, {'op': 'telephony', 'action': 'state'}):
            try:
                answers.append(self.request(data))
            except (OSError, ValueError):
                answers.append({})
        out = device_status(*answers)
        if not out:
            raise LinkError('unavailable', 'the platform bridge does not answer')
        return out


# ---- SMS ------------------------------------------------------------------------------------------
NUMBER = re.compile(r'\+?[0-9]{3,20}')
BRIDGE_LIMIT = 100        # AndroidSmsBridge.list caps limit at 100, newest first, no `before`


def number(value):
    """SmsState.number's normal form, or None for an address that is not a phone number (a sender
    name such as a bank's)."""
    value = re.sub(r'[\s-]', '', value or '')
    return value if NUMBER.fullmatch(value) else None


def same_number(a, b):
    """SmsState.sameNumber: equal, or for subscriber numbers (7+ digits) one ends with the other, so
    +8613912345678 and 13912345678 are one thread but 10000 never matches 13912310000."""
    x, y = number(a), number(b)
    if x is None or y is None:
        return a == b
    x, y = x.replace('+', ''), y.replace('+', '')
    return x == y or (min(len(x), len(y)) >= 7 and (x.endswith(y) or y.endswith(x)))


def message(raw):
    """§5.2's message from the bridge's row; drafts, outbox and failed rows (box "other") are not
    messages of the protocol: None."""
    if raw.get('box') not in ('inbox', 'sent'):
        return None
    out = {'id': raw.get('id'), 'address': raw.get('address') or '', 'text': raw.get('text') or '',
           'date': raw.get('date') or 0, 'box': raw['box'], 'read': bool(raw.get('read'))}
    # The SIM it came in or went out on (Android's sub_id); the bridge says -1 when Android has none,
    # an older APK says nothing: then the message has no subscription.
    subscription = raw.get('subscription')
    if isinstance(subscription, int) and not isinstance(subscription, bool) and subscription >= 0:
        out['subscription'] = subscription
    # The name the phone's contacts give the address (the bridge's PhoneLookup); none from an older APK.
    contact = raw.get('contact')
    if isinstance(contact, str) and contact.strip():
        out['contact'] = contact.strip()
    return out


def group_threads(rows, limit=50, before=None):
    """§5.2 sms.threads from the newest-first rows of one bridge list: a thread per address
    (same_number), newest last message first; count and unread are within the rows given; contact
    is that of its newest message that has one."""
    threads = []
    for raw in rows:
        m = message(raw)
        if m is None:
            continue
        thread = next((t for t in threads if same_number(t['address'], m['address'])), None)
        if thread is None:
            thread = {'address': m['address'], 'last': m, 'count': 0, 'unread': 0}
            threads.append(thread)
        elif m['date'] > thread['last']['date']:
            thread['last'], thread['address'] = m, m['address']
        thread['count'] += 1
        thread['unread'] += m['box'] == 'inbox' and not m['read']
        if 'contact' in m and 'contact' not in thread:          # rows are newest first
            thread['contact'] = m['contact']
    threads.sort(key=lambda t: t['last']['date'], reverse=True)
    if before is not None:
        threads = [t for t in threads if t['last']['date'] < before]
    return threads[:limit]


def bridge_error(text):
    return LinkError('invalid' if text.startswith(('Invalid', 'Unknown', 'Text must')) else 'failed', text)


class SmsBackend:
    def __init__(self, module=None):
        self.module = module

    def request(self, data, timeout):
        module = self.module or transport()
        if module is None:
            raise LinkError('unavailable', 'rungic_platform_transport is not installed')
        try:
            return module.request(data, timeout)
        except TimeoutError as e:
            raise LinkError('failed', str(e)) from None
        except (OSError, ValueError) as e:
            raise LinkError('unavailable', f'SMS backend: {e.__class__.__name__}') from None

    def list(self, box='all', address=None, since=None, limit=BRIDGE_LIMIT):
        data = {'op': 'sms', 'action': 'list', 'box': box, 'limit': limit}
        if address:
            data['from'] = address
        if since is not None:
            data['since'] = max(0, int(since))
        result = self.request(data, 15)
        if 'error' in result:
            raise bridge_error(str(result['error']))
        if not isinstance(result.get('messages'), list):
            raise LinkError('failed', 'invalid SMS list response')
        return result

    def threads(self, limit=50, before=None):
        result = self.list('all', limit=BRIDGE_LIMIT)
        return {'threads': group_threads(result['messages'], limit, before), 'truncated': bool(result.get('truncated'))}

    def conversation(self, address, before=None, limit=50):
        """§5.2 sms.list. The bridge has no `before` and counts drafts and outbox rows in its limit:
        the newest 100 rows of the address are asked for and paged here, and `truncated` says when
        more may exist (older pages beyond those 100 need a bridge `before`)."""
        wanted = number(address)
        result = self.list('all', address=wanted, limit=BRIDGE_LIMIT)
        rows = [m for m in map(message, result['messages']) if m is not None]
        if wanted is None:
            rows = [m for m in rows if m['address'] == address]
        if before is not None:
            rows = [m for m in rows if m['date'] < before]
        return {'messages': rows[:limit], 'truncated': len(rows) > limit or bool(result.get('truncated'))}

    def read(self, ids):
        """§5.2 sms.read: the bridge's `read` marks those received messages read on the phone. An APK
        without it, or a write Android dropped, is an error: the computer then keeps them unread."""
        result = self.request({'op': 'sms', 'action': 'read', 'ids': ids}, 15)
        if 'error' in result:
            if result['error'] == 'Unknown sms action':
                raise LinkError('unavailable', "the phone's Rungic app cannot mark messages read yet (update it)")
            raise bridge_error(str(result['error']))
        if not isinstance(result.get('read'), int):
            raise LinkError('failed', 'invalid SMS read response')
        return {'read': result['read']}

    def send(self, to, text, subscription=None):
        data = {'op': 'sms', 'action': 'send', 'to': to, 'text': text}
        if subscription is not None:
            data['subscription'] = subscription
        result = self.request(data, 75)       # the bridge waits up to 45 s for the radio, 15 s for delivery
        if 'error' in result and result.get('status') not in ('failed', 'pending'):
            raise bridge_error(str(result['error']))
        if result.get('status') not in ('sent', 'failed', 'pending'):
            raise LinkError('failed', 'invalid SMS send status')
        return {k: result[k] for k in ('status', 'parts', 'sentParts', 'subscription', 'submittedAt', 'delivery',
                                       'delivered', 'error') if k in result}


# ---- calls ----------------------------------------------------------------------------------------
# android.telecom.Call states (InCallBridge reports getState()).
CALL_STATES = {0: 'dialing', 1: 'dialing', 8: 'dialing', 9: 'dialing', 2: 'ringing', 13: 'ringing', 3: 'holding',
               4: 'active', 11: 'active', 12: 'active', 7: 'ended', 10: 'ended'}
CALL_ERRORS = {'use-system-emergency-dialer': 'emergency', 'stale-call': 'not_found',
               'call-already-pending-or-active': 'busy', 'audio-already-owned': 'busy',
               'requires-single-active-call': 'busy', 'audio-lease-unavailable': 'busy',
               'invalid-dial-request': 'invalid', 'invalid-dtmf': 'invalid', 'not-ringing': 'invalid',
               'select-voice-sim': 'invalid', 'unknown-operation': 'invalid'}


def call_error(text):
    """CallDaemon's reason (cellular_audio raises 'cellular: <reason>') as a §5 error."""
    reason = text.split('cellular: ', 1)[-1]
    return LinkError(CALL_ERRORS.get(reason, 'failed'), reason)


class CallTracker:
    """Android gives a call's id, state and number. Its direction and since are what the gateway saw:
    'in' when first seen ringing, 'out' when first seen dialing or dialed from here (absent when the
    gateway first saw it connected), since = when the gateway saw the state begin. A call gone from
    Android's list is reported once as ended. update() returns the protocol's calls and the events."""

    def __init__(self, clock=now_ms):
        self.clock, self.known, self.lock = clock, {}, threading.Lock()
        self.outgoing = []        # numbers dialed from a computer, until their call appears

    def dialed(self, number_):
        with self.lock:
            self.outgoing.append(number_)

    def forget_dialed(self, number_):
        with self.lock:
            if number_ in self.outgoing:
                self.outgoing.remove(number_)

    @staticmethod
    def public(call):
        return {k: call[k] for k in ('id', 'number', 'direction', 'state', 'since') if call.get(k) is not None}

    def update(self, raw_calls):
        now = self.clock()
        with self.lock:
            calls, changed, present = [], False, set()
            for raw in raw_calls:
                if not isinstance(raw, dict) or not raw.get('id'):
                    continue
                state = CALL_STATES.get(raw.get('state'), 'active')
                call = self.known.get(raw['id'])
                if call is None:
                    number_ = raw.get('number') or ''
                    direction = {'ringing': 'in', 'dialing': 'out'}.get(state)
                    mine = next((n for n in self.outgoing if same_number(n, number_)), None)
                    if mine is not None:
                        self.outgoing.remove(mine)
                        direction = 'out'
                    call = self.known[raw['id']] = {'id': raw['id'], 'number': number_, 'direction': direction,
                                                    'state': state, 'since': now}
                    changed = True
                elif call['state'] != state:
                    call['state'], call['since'] = state, now
                    changed = True
                present.add(raw['id'])
                calls.append(self.public(call))
            for gone in [i for i in self.known if i not in present]:
                call = self.known.pop(gone)
                if call['state'] != 'ended':
                    call['state'], call['since'] = 'ended', now
                    changed = True
                calls.append(self.public(call))
        events = [{'event': 'call.state', 'calls': calls}] if changed else []
        return [c for c in calls if c['id'] in present], events


class CallBackend:
    def __init__(self, module=None, tracker=None, sleep=time.sleep, dial_wait=10.0):
        self.module, self.tracker, self.sleep, self.dial_wait = module, tracker or CallTracker(), sleep, dial_wait

    def cellular(self):
        module = self.module or cellular()
        if module is None:
            raise LinkError('unavailable', 'the call backend client (cellular_audio) is not installed')
        return module

    def request(self, op, **fields):
        module = self.cellular()
        try:
            return module.request(op, **fields)
        except RuntimeError as e:
            raise call_error(str(e)) from None
        except (OSError, ValueError) as e:
            code = 'failed' if op == 'dial' else 'unavailable'     # a dial's outcome is unknown: never retried
            raise LinkError(code, f'call backend: {e.__class__.__name__}') from None

    def status(self):
        """(§5.3 call.status, events): the tracker sees every status, whoever asked."""
        raw = self.request('status')
        calls, events = self.tracker.update(raw.get('calls') or [])
        accounts = [{'id': a.get('id'), 'label': a.get('label')} for a in raw.get('accounts') or [] if isinstance(a, dict)]
        return {'calls': calls, 'accounts': accounts}, events

    def dial(self, number_, account=None):
        """CallDaemon accepts a dial before Telecom lists the call: wait (up to dial_wait) for the new
        call with this number to report it. {'call': None} when it did not appear in time."""
        before = {c['id'] for c in (self.request('status').get('calls') or []) if isinstance(c, dict)}
        fields = {'requestId': uuid.uuid4().hex, 'number': number_}
        if account:
            fields['account'] = account
        self.tracker.dialed(number_)
        try:
            result = self.request('dial', **fields)
            if not result.get('accepted'):
                raise LinkError('failed', 'the dial request was not accepted')
        except LinkError:
            self.tracker.forget_dialed(number_)
            raise
        events, deadline = [], time.monotonic() + self.dial_wait
        while True:
            (status, found) = self.status()
            events += found
            call = next((c for c in status['calls'] if c['id'] not in before and same_number(c['number'], number_)), None)
            if call or time.monotonic() >= deadline:
                return {'call': call}, events
            self.sleep(0.25)

    def act(self, op, call_id, **fields):
        result = self.request(op, id=call_id, **fields)
        if not result.get('accepted', result.get('ok')):
            raise LinkError('failed', f'{op} was not accepted')
        return {}

    def open_audio(self, call_id):
        """A connected CallDaemon socket past its `audio` handshake: raw 24 kHz s16le mono both ways."""
        module = self.cellular()
        try:
            sock = module.connect()
        except OSError as e:
            raise LinkError('unavailable', f'call backend: {e.__class__.__name__}') from None
        try:
            reply = module.exchange(sock, {'op': 'audio', 'id': call_id})
            if (reply.get('format'), reply.get('rate'), reply.get('channels')) != \
                    (AUDIO_FORMAT['format'], AUDIO_FORMAT['rate'], AUDIO_FORMAT['channels']):
                raise LinkError('failed', 'unsupported call audio format')
            sock.settimeout(None)
            return sock
        except RuntimeError as e:
            sock.close()
            raise call_error(str(e)) from None
        except (OSError, ValueError) as e:
            sock.close()
            raise LinkError('unavailable', f'call backend: {e.__class__.__name__}') from None
        except BaseException:
            sock.close()
            raise


# ---- remote desktop -------------------------------------------------------------------------------
SCREENS = [{'id': 'desktop', 'name': '我的桌面', 'kind': 'linux'}, {'id': 'android', 'name': 'Android', 'kind': 'android'}]
# Android's own screen (docs/124): scrcpy's server, started as Android shell by the device backend
# (`screen-start`, one per viewer), passed through by the Android screen's Host on 127.0.0.1:3391
# (rungic-android-host.service). Its longest side by profile: lan 1920 (1080x2400 arrives as
# 864x1920), mesh 1600 (720x1600); AndroidScreen.arguments has the same table.
ANDROID_HOST = ('127.0.0.1', 3391)
ANDROID_UNIT = 'rungic-android-host.service'
PROFILES = {'lan': {'width': 864, 'height': 1920, 'scalePercent': 100},
            'mesh': {'width': 720, 'height': 1600, 'scalePercent': 100}}
ANDROID_UNAVAILABLE = 'Android 画面服务没有启动'
GEOMETRY = ('width', 'height', 'scalePercent')


def certificate_sha256(path):
    """The SHA-256 of a PEM certificate's DER, lower-case hex (§5.4 certSha256)."""
    return hashlib.sha256(ssl.PEM_cert_to_DER_cert(Path(path).read_text())).hexdigest()


SHOW_WAIT_S = 6           # how long desktop.session waits for Rungic to come to the front
LOCKED = '手机已锁屏，直接在键盘上输 PIN'
BACKGROUND = '手机桌面不在前台，先在手机上打开 Rungic 再试'
UNLOCK_KEYS = frozenset([*'0123456789', 'backspace', 'enter'])


class DesktopBackend:
    """rungic-remote's Host. Its password goes only into the rl-ctl response, never into a log.

    The phone desktop has a picture only while the Rungic app is in front: its KWin draws into that
    app's window, and Android stops the frames while another app, the lock screen or a dark screen
    covers it (docs/research/97 §5; G100, 2026-12-21: a viewer then gets one frozen frame). So a
    session first brings the desktop to the screen (show), and is refused with why when it cannot."""

    def __init__(self, command='rungic-remote', config=None, run=subprocess.run, module=None,
                 inhibit=None, sleep=time.sleep, clock=time.monotonic):
        self.command, self.run, self.module = command, run, module
        self.config = Path(config) if config else Path.home() / '.config/rungic-remote'
        self.inhibit = inhibit or screen_inhibition
        self.sleep, self.clock = sleep, clock

    def screens(self, grants=('desktop', 'android')):
        """§7: the Linux desktop, and Android's own screen with its state for a computer granted
        `android` (docs/124)."""
        out = [dict(SCREENS[0])]
        if 'android' in grants:
            out.append({**SCREENS[1], 'state': self.android_state()})
        return {'screens': out}

    def active(self):
        done = self.run(['systemctl', '--user', 'is-active', '--quiet', 'rungic-remote.service'],
                        capture_output=True, timeout=10)
        return done.returncode == 0

    def session(self, screen='desktop', profile='lan'):
        if screen not in {s['id'] for s in SCREENS}:
            raise LinkError('not_found', f'no screen {screen!r}')
        if screen == 'android':
            return self.android_session(profile)
        self.show()
        try:
            if not self.active():
                # `on` prints the password the first time: its output is dropped, never logged.
                done = self.run([self.command, 'on'], capture_output=True, text=True, timeout=60)
                if done.returncode != 0:
                    raise LinkError('unavailable', 'rungic-remote on failed: ' + (done.stderr or '').strip()[-200:])
        except (OSError, subprocess.SubprocessError) as e:
            raise LinkError('unavailable', f'rungic-remote: {e.__class__.__name__}') from None
        try:
            data = json.loads((self.config / 'host.json').read_text())
            cert = data.get('certificate') or str(self.config / 'server-cert.pem')
            out = {'username': data['username'], 'password': data['password'], 'certSha256': certificate_sha256(cert)}
        except (OSError, ValueError, KeyError) as e:
            raise LinkError('unavailable', f'rungic-remote configuration: {e.__class__.__name__}') from None
        self.release_touch()
        out.update(self.geometry())
        return out

    def android_session(self, profile='lan'):
        """Android's screen: its Host (rungic-android-host.service, started when it does not answer;
        same login and certificate as rungic-remote's Host), the picture size of `profile` and the
        screen's state. The scrcpy server itself is started per viewer by the rl-rdp stream
        (start_android): it would otherwise wait with nobody to serve."""
        if profile not in PROFILES:
            raise LinkError('invalid', 'profile must be "lan" or "mesh"')
        if not self.answers(ANDROID_HOST):
            try:
                self.run(['systemctl', '--user', 'start', ANDROID_UNIT], capture_output=True, text=True, timeout=30)
            except (OSError, subprocess.SubprocessError) as e:
                raise LinkError('unavailable', f'{ANDROID_UNAVAILABLE}（{e.__class__.__name__}）') from None
            deadline = self.clock() + 10
            while not self.answers(ANDROID_HOST):
                if self.clock() >= deadline:
                    raise LinkError('unavailable', f'{ANDROID_UNAVAILABLE}（{ANDROID_UNIT}）')
                self.sleep(0.25)
        try:
            data = json.loads((self.config / 'host.json').read_text())
            cert = data.get('certificate') or str(self.config / 'server-cert.pem')
            out = {'username': data['username'], 'password': data['password'], 'certSha256': certificate_sha256(cert)}
        except (OSError, ValueError, KeyError) as e:
            raise LinkError('unavailable', f'rungic-remote configuration: {e.__class__.__name__}') from None
        return {**out, **PROFILES[profile], 'state': self.android_state()}

    def start_android(self, profile='lan'):
        """A scrcpy server waiting for the next viewer (the device backend's `screen-start`, as
        Android shell). It wakes the screen when the viewer connects (its power_on)."""
        try:
            reply = self.platform({'op': 'screen-start', 'profile': profile if profile in PROFILES else 'lan'}, 10)
        except (OSError, ValueError) as e:
            reply = {'error': e.__class__.__name__}
        if 'error' in reply or reply.get('ok') is not True:
            log.warning('rl-rdp android: no screen server: %s', str(reply.get('error'))[-200:])
            raise LinkError('unavailable', ANDROID_UNAVAILABLE)

    def android_state(self):
        """awake, asleep (screen off), locked (a lock screen that asks for a PIN, pattern or password)
        or unavailable (no device backend with display-state: an older APK)."""
        try:
            found = self.platform({'op': 'display-state'}, 5)
        except (OSError, ValueError):
            return 'unavailable'
        return screen_state(found)

    def android_wake(self):
        """`android.wake`: the screen on; a lock screen with a PIN shows its entry (desktop.unlock
        types into it). Nothing is tapped, the app in front stays."""
        try:
            found = self.platform({'op': 'display-wake'}, 10)
        except (OSError, ValueError) as e:
            found = {'error': e.__class__.__name__}
        if 'error' in found:
            log.warning('android.wake: %s', str(found['error'])[-200:])
            raise LinkError('unavailable', '手机没有响应唤醒')
        return {'state': screen_state(found)}

    def watch_display(self, epoch=None, seen=None, timeout=30):
        """The device backend's `display` topic: returns when the screen goes on or off or the lock
        screen comes or goes, or after `timeout` seconds. -> (epoch, versions) for the next call."""
        reply = self.platform({'op': 'watch', 'topics': ['display'], 'epoch': epoch, 'seen': seen,
                               'timeout': timeout * 1000}, timeout + 10)
        if 'error' in reply:
            raise ValueError(reply['error'])
        return reply.get('epoch'), reply.get('versions')

    @staticmethod
    def answers(address):
        try:
            socket.create_connection(address, timeout=1).close()
            return True
        except OSError:
            return False

    def platform(self, data, timeout):
        module = self.module or transport()
        if module is None:
            raise OSError('rungic_platform_transport is not installed')
        return module.request(data, timeout)

    def show(self):
        """Wake the phone, put away a lock screen that asks for nothing and bring Rungic to the front
        (the device backend's `desktop-show`, as root: no tap), then wait for Rungic to say it is in
        front. A lock screen with a PIN, pattern or password stays, showing its entry: the session is
        refused at once with LOCKED (reason `locked`: the computer offers to type the PIN, unlock_key),
        and with BACKGROUND when Rungic does not come to the front; never a frozen frame. A device
        backend without `desktop-show` (older APK): only the wait."""
        try:
            shown = self.platform({'op': 'desktop-show'}, 10)
        except (OSError, ValueError) as e:
            shown = {'error': e.__class__.__name__}
        if 'error' in shown:
            log.warning('desktop.session: the phone was not brought to the front: %s', str(shown['error'])[-200:])
        if shown.get('secure') and shown.get('locked'):
            raise LinkError('unavailable', LOCKED, reason='locked')       # its PIN entry is up: no wait
        deadline = self.clock() + SHOW_WAIT_S
        while True:
            try:
                if self.platform({'op': 'status'}, 2).get('foreground') is True:
                    return
            except (OSError, ValueError):
                pass                          # Rungic frozen or restarting: ask again until the deadline
            if self.clock() >= deadline:
                break
            self.sleep(0.25)
        raise LinkError('unavailable', BACKGROUND, reason='background')

    def unlock_key(self, key):
        """One key of the lock screen's PIN, typed on the computer, to the phone's lock screen (the
        device backend's `keyguard-key`, as root; it presses nothing while the phone is unlocked).
        Never kept and never logged, not even on failure: only the error's class goes to the log."""
        try:
            reply = self.platform({'op': 'keyguard-key', 'key': key}, 10)
        except (OSError, ValueError) as e:
            log.warning('desktop.unlock: the phone did not take the key: %s', e.__class__.__name__)
            raise LinkError('unavailable', '手机没有收到按键') from None
        if 'error' in reply or not isinstance(reply.get('locked'), bool):
            log.warning('desktop.unlock: the phone did not take the key')
            raise LinkError('unavailable', '手机没有收到按键')
        return {'locked': reply['locked']}

    def release_touch(self):
        """End any touch point the phone's KWin still holds (`rungic-remote release-touch`): one left
        down keeps every click of the viewer from reaching a window (G100, 2026-12-21). Nothing is
        tapped. Failing that, the session goes ahead and the log says why."""
        try:
            done = self.run([self.command, 'release-touch'], capture_output=True, text=True, timeout=15)
        except (OSError, subprocess.SubprocessError) as e:
            log.warning('desktop.session: touch points not released: rungic-remote %s', e.__class__.__name__)
            return
        if done.returncode != 0:
            why = (done.stderr or '').strip() or (done.stdout or '').strip() or f'exit {done.returncode}'
            log.warning('desktop.session: touch points not released: %s', why[-300:])

    def keep_screen_on(self):
        """Hold the phone's screen on while a viewer is connected (rl-rdp): the viewer's input goes to
        KWin, which Android does not count, so Android's screen-off timeout (60 s on the G100) would
        darken the phone and freeze the picture mid-session. Returns what to release afterwards."""
        try:
            return self.inhibit()
        except Exception as e:                # D-Bus absent or refusing: the session goes ahead
            log.warning('rl-rdp: the phone screen may turn off during the session: %s', e.__class__.__name__)
            return None

    def geometry(self):
        """The phone desktop's width, height and scalePercent as `rungic-remote geometry` reads them
        now: a viewer asking for another size or scale resizes the phone's own output (Host 1.4.3).
        Unknown: left out, and why is logged; the session still goes ahead."""
        try:
            done = self.run([self.command, 'geometry'], capture_output=True, text=True, timeout=30)
        except (OSError, subprocess.SubprocessError) as e:
            log.warning('desktop.session without the phone geometry: rungic-remote %s', e.__class__.__name__)
            return {}
        try:
            found = json.loads(done.stdout) if done.returncode == 0 else None
        except ValueError:
            found = None
        if not isinstance(found, dict) or any(type(found.get(k)) is not int or found[k] <= 0 for k in GEOMETRY):
            why = (done.stderr or '').strip() or (done.stdout or '').strip() or f'exit {done.returncode}'
            log.warning('desktop.session without the phone geometry: %s', why[-300:])
            return {}
        return {k: found[k] for k in GEOMETRY}


class ScreenInhibition:
    """An org.freedesktop.ScreenSaver inhibition on the user's session bus: desktop/power-policy.py
    turns it into Android's FLAG_KEEP_SCREEN_ON while Rungic is in front. Its own connection: the
    lease ends with it, so a gateway that dies leaves no screen on."""

    def __init__(self):
        import dbus                           # python3-dbus, on the phone; only needed here
        self.bus = dbus.SessionBus(private=True)
        self.saver = dbus.Interface(self.bus.get_object('org.freedesktop.ScreenSaver', '/org/freedesktop/ScreenSaver'),
                                    'org.freedesktop.ScreenSaver')
        self.cookie = self.saver.Inhibit('Rungic Link', '电脑正在看手机桌面')

    def release(self):
        try:
            self.saver.UnInhibit(self.cookie)
        finally:
            self.bus.close()


def screen_inhibition():
    return ScreenInhibition()


def screen_state(found):
    """display-state's answer as desktop.screens' `state`. `displayOn` false: display 0 is off while the
    phone is awake (G100 2026-12-22: the proximity sensor after a call), nothing is drawn or dispatched,
    so it is asleep too; the screen server's start and android.wake turn it on (AndroidScreen). An APK
    without `displayOn`: interactive alone."""
    if not isinstance(found, dict) or 'error' in found or not isinstance(found.get('interactive'), bool):
        return 'unavailable'
    if not found['interactive'] or found.get('displayOn') is False:
        return 'asleep'
    return 'locked' if found.get('locked') and found.get('secure') else 'awake'


# ---- Android: clipboard, rotation, files (docs/124 §7) ----------------------------------------------
ANDROID_CONTROL = 'rungic-android-host.sock'      # rungic-android-host's ControlServer, in $XDG_RUNTIME_DIR
NO_VIEW = 'Android 画面没有打开'
FILE_MAX = 16 << 30                                # docs/123 §7a
FILES_TIMEOUT_S = 20
INSTALL_TIMEOUT_S = 300                            # pm install of a large APK
CODES_BY_PREFIX = ('not_found', 'invalid', 'busy')


def shared_path(path, allow_root=True):
    """A path in the phone's shared storage (/storage/emulated/0) as the device backend takes it:
    relative, '/'-separated, no '.', '..' or empty segments, no NUL, not under Android/data or
    Android/obb (Android's shell cannot go there either). LinkError('invalid') otherwise."""
    if not isinstance(path, str) or '\0' in path or len(path.encode()) > 4096:
        raise LinkError('invalid', 'path must be a string')
    parts = [p for p in path.strip('/').split('/') if p != '']
    if any(p in ('.', '..') for p in parts):
        raise LinkError('invalid', 'path must stay inside the shared storage')
    if len(parts) >= 2 and parts[0].lower() == 'android' and parts[1].lower() in ('data', 'obb'):
        raise LinkError('invalid', 'Android/data and Android/obb are not shared')
    if not parts and not allow_root:
        raise LinkError('invalid', 'a file path is needed')
    return '/'.join(parts)


def device_failure(reply, fallback='failed'):
    """A device-backend error reply as a LinkError: `not_found: …`, `invalid: …` keep their code."""
    text = str(reply.get('error') if isinstance(reply, dict) else reply)
    for code in CODES_BY_PREFIX:
        if text.startswith(code + ':'):
            return LinkError(code, text[len(code) + 1:].strip() or code)
    return LinkError(fallback, text[-300:])


def read_line(sock, longest=65536):
    """One reply line from a device-backend socket, byte by byte so the raw bytes after it stay."""
    data = bytearray()
    while True:
        b = sock.recv(1)
        if not b:
            raise ConnectionError('the device backend closed the connection')
        if b == b'\n':
            break
        data += b
        if len(data) > longest:
            raise ValueError('device reply too long')
    value = json.loads(data)
    if not isinstance(value, dict):
        raise ValueError('device reply is not an object')
    return value


class AndroidBackend:
    """The Android screen's extras for its viewer: rungic-android-host's control socket (which has a
    scrcpy session only while a viewer is connected) and the device backend's files. Never logs
    clipboard text, file names or paths."""

    def __init__(self, control=None, module=None, timeout=5):
        self.control = Path(control) if control else None
        self.module, self.timeout = module, timeout

    @property
    def control_path(self):
        return self.control or Path(os.environ.get('XDG_RUNTIME_DIR', '/tmp')) / ANDROID_CONTROL

    def host(self, request):
        """One request to rungic-android-host; its answer, or LinkError('unavailable')."""
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
                sock.settimeout(self.timeout)
                sock.connect(str(self.control_path))
                sock.sendall(json.dumps(request, ensure_ascii=False).encode() + b'\n')
                reply = read_line(sock, 1 << 16)
        except (OSError, ValueError) as e:
            log.warning('android %s: the Android screen host did not answer: %s', request.get('op'), e.__class__.__name__)
            raise LinkError('unavailable', NO_VIEW) from None
        if reply.get('ok') is not True:
            log.warning('android %s: %s', request.get('op'), str(reply.get('error'))[:100])
            raise LinkError('unavailable', NO_VIEW if reply.get('error') == 'no viewer' else 'Android 画面没有接受这个请求')
        return reply

    def rotate(self):
        self.host({'op': 'rotate'})
        return {}

    def clipboard_set(self, text, paste=False):
        self.host({'op': 'clipboard-set', 'text': text, 'paste': bool(paste)})
        return {}

    async def watch(self):
        """The phone's clipboard as it changes while a viewer is connected: yields each text."""
        reader, writer = await asyncio.open_unix_connection(str(self.control_path), limit=1 << 20)
        try:
            writer.write(b'{"op":"watch"}\n')
            await writer.drain()
            first = json.loads(await reader.readline() or b'{}')
            if first.get('ok') is not True:
                return
            while line := await reader.readline():
                try:
                    event = json.loads(line)
                except ValueError:
                    continue
                if isinstance(event, dict) and event.get('event') == 'clipboard' and isinstance(event.get('text'), str):
                    yield event['text']
        finally:
            writer.close()

    # -- files: the device backend, as Android shell for writing (docs/124 §7.4) --
    def transport(self):
        module = self.module or transport()
        if module is None:
            raise LinkError('unavailable', 'rungic_platform_transport is not installed')
        return module

    def files_list(self, path):
        path = shared_path(path)
        try:
            reply = self.transport().request({'op': 'files-list', 'path': path}, FILES_TIMEOUT_S, limit=4 << 20)
        except (OSError, ValueError) as e:
            raise LinkError('unavailable', f'手机没有列出文件（{e.__class__.__name__}）') from None
        if 'error' in reply:
            raise device_failure(reply)
        return {'path': reply.get('path', path), 'entries': reply.get('entries', []),
                'truncated': reply.get('truncated') is True}

    def open_read(self, path):
        """files-read: -> (header {name, size}, socket positioned at the file's bytes)."""
        path = shared_path(path, allow_root=False)
        try:
            sock = self.transport().open_device({'op': 'files-read', 'path': path}, FILES_TIMEOUT_S)
        except (OSError, ValueError) as e:
            raise LinkError('unavailable', f'手机没有响应（{e.__class__.__name__}）') from None
        try:
            header = read_line(sock)
        except (OSError, ValueError) as e:
            sock.close()
            raise LinkError('unavailable', f'手机没有响应（{e.__class__.__name__}）') from None
        if header.get('ok') is not True or type(header.get('size')) is not int or header['size'] < 0:
            sock.close()
            raise device_failure(header)
        return {'name': str(header.get('name') or path.rsplit('/', 1)[-1]), 'size': header['size']}, sock

    def open_write(self, name, size, target):
        """files-write: the request sent; send `size` bytes on the socket, then read_line for the result."""
        try:
            return self.transport().open_device({'op': 'files-write', 'name': name, 'size': size, 'target': target},
                                                INSTALL_TIMEOUT_S if target == 'install' else FILES_TIMEOUT_S)
        except (OSError, ValueError) as e:
            raise LinkError('unavailable', f'手机没有响应（{e.__class__.__name__}）') from None


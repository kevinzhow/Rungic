# SPDX-License-Identifier: MIT
"""The real phone gateway (agent/workspace/rungic_link) for driving a Link app by hand, on an Android
emulator or a narrow Mac window: the gateway itself is the real one, only what sits behind it on a
phone is stood in for (an SMS store, a call list, CallDaemon's audio, the desktop's RDP server).
Not a test: test/fixtures/gateway.py is the automated one.

    python3 test/fixtures/demo_gateway.py STATE_DIR [--port 47390] [--name G100] [--rdp HOST:PORT --rdp-cert PEM] [--confirm-after S]

It listens on 127.0.0.1 (an emulator reaches it as 10.0.2.2), keeps its identity and paired
computers in STATE_DIR (pair once, restart freely; two state folders, two ports and two --name are two
phones), and confirms every pairing with sms, calls and
desktop (printing the six digits). A control port on 127.0.0.1 (the listening port + 9) takes one
line per connection:

    sms <from> <text…>    a text arrives (sms.received within a second)
    ring <number>         an incoming call rings (call.state)
    answer                the ringing call is answered on the phone itself (its sound stays there)
    end                   every call ends
    status                the calls and the call audio's byte counts

Call audio: the downlink is a 440 Hz tone (s16le, 24 kHz, mono, 20 ms writes), the uplink is
counted and its level printed once a second, so both directions can be seen flowing.
--rdp points the desktop at a real RDP server (e.g. weston --backend=rdp) whose TLS certificate is
--rdp-cert; desktop.session then gives its fingerprint and the emulator-sized geometry.

--push-adb SERIAL: pushes (docs/125) on an Android emulator without the relay and FCM. The gateway
decides and seals as it does for the relay; each push is then delivered as FCM's own broadcast
(com.google.android.c2dm.intent.RECEIVE to the app's FirebaseInstanceIdReceiver) by adb as root,
after `cmd deviceidle tempwhitelist`, the temporary allowlist a high-priority FCM message gets.
Without it pushes are off, and nothing ever reaches the deployed relay."""
import argparse
import asyncio
import json
import math
import os
import shlex
import socket
import struct
import subprocess
import uuid
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(ROOT / 'agent/workspace'))
from rungic_link import events, pairing  # noqa: E402
from rungic_link.backends import CallBackend, DesktopBackend, DeviceBackend, SmsBackend, certificate_sha256  # noqa: E402
from rungic_link.gateway import Backends, Gateway  # noqa: E402
from rungic_link.identity import Paths  # noqa: E402

STATUS = {'version': 1, 'model': 'XT2537-4', 'android': '16', 'orientation': 'portrait', 'foreground': True,
          'keepAwake': False, 'battery': {'percent': 76, 'temperature': 30.5, 'status': 2, 'plugged': 2},
          'network': {'connected': True, 'transport': 'Wi-Fi'}}
SIMS = [{'subscription': 1, 'slot': 0, 'label': '中国电信', 'carrier': '中国电信', 'defaultSms': True, 'defaultVoice': True},
        {'subscription': 3, 'slot': 1, 'label': '中国移动', 'carrier': '中国移动'}]
lock = threading.Lock()


def now_ms():
    return int(time.time() * 1000)


class Phone:
    """What the platform bridge (`op: sms`, `status`, `telephony state`) and CallDaemon answer."""

    def __init__(self):
        start = now_ms() - 3_600_000
        self.next_id = 100
        self.messages = [
            {'id': 1, 'address': '10086', 'text': '【中国移动】您本月套餐内通用流量已使用 80%，剩余 4.1 GB。', 'date': start,
             'box': 'inbox', 'read': False, 'subscription': 3},
            {'id': 2, 'address': '+8613800138000', 'text': '今天还去吃饭吗？', 'date': start + 60_000, 'box': 'inbox',
             'read': True, 'subscription': 1},
            {'id': 3, 'address': '+8613800138000', 'text': '去，我六点半下班。', 'date': start + 120_000, 'box': 'sent',
             'read': True, 'subscription': 1},
            {'id': 4, 'address': '106980095188', 'text': '【顺丰速运】您的快件已到达丰巢柜，取件码 528114。',
             'date': start + 600_000, 'box': 'inbox', 'read': False, 'subscription': 3},
        ]
        self.calls = []
        self.audio = {'up': 0, 'down': 0, 'upPeak': 0, 'relays': 0}

    # ---- the platform bridge (rungic_platform_transport.request) ----
    def request(self, data, timeout=None, limit=None):
        with lock:
            if data.get('op') == 'status':
                return dict(STATUS)
            if data.get('op') == 'telephony':
                return {'modem': True, 'sims': SIMS}
            if data.get('op') != 'sms':
                return {'error': 'unknown op'}
            action = data.get('action')
            if action == 'list':
                rows = [m for m in self.messages
                        if (data.get('box', 'all') in ('all', m['box']))
                        and (not data.get('from') or m['address'].endswith(data['from'].lstrip('+')[-11:]))
                        and m['date'] >= data.get('since', 0)]
                rows.sort(key=lambda m: m['date'], reverse=True)
                return {'messages': rows[:data.get('limit', 100)], 'truncated': len(rows) > data.get('limit', 100)}
            if action == 'read':
                ids = set(data.get('ids') or [])
                hit = [m for m in self.messages if m['id'] in ids and m['box'] == 'inbox']
                for m in hit:
                    m['read'] = True
                return {'read': len(hit)}
            if action == 'send':
                self.next_id += 1
                sub = data.get('subscription', 1)
                self.messages.append({'id': self.next_id, 'address': data['to'], 'text': data['text'], 'date': now_ms(),
                                      'box': 'sent', 'read': True, 'subscription': sub})
                print(json.dumps({'sent': {'to': data['to'], 'chars': len(data['text'])}}, ensure_ascii=False), flush=True)
                return {'status': 'sent', 'parts': 1, 'sentParts': 1, 'subscription': sub, 'submittedAt': now_ms(),
                        'delivery': 'unconfirmed', 'delivered': False}
            return {'error': 'Unknown sms action'}

    def receive(self, address, text):
        with lock:
            self.next_id += 1
            self.messages.append({'id': self.next_id, 'address': address, 'text': text, 'date': now_ms(),
                                  'box': 'inbox', 'read': False, 'subscription': 3})

    # ---- CallDaemon (cellular_audio's request / connect / exchange) ----
    def call_request(self, op, **fields):
        with lock:
            if op == 'status':
                return {'protocol': 1, 'phoneState': 1 if self.calls else 0, 'audioCapable': True,
                        'calls': [dict(c) for c in self.calls],
                        'accounts': [{'id': '1', 'label': '中国电信'}, {'id': '3', 'label': '中国移动'}]}
            if op == 'dial':
                self.calls = [{'id': f'out-{now_ms()}', 'state': 4, 'number': fields['number'], 'emergency': False}]
                return {'accepted': True, 'requestId': fields.get('requestId')}
            call = next((c for c in self.calls if c['id'] == fields.get('id')), None)
            if call is None:
                raise RuntimeError('cellular: stale-call')
            if op == 'answer':
                call['state'] = 4
            elif op == 'hangup':
                self.calls.remove(call)
            return {'accepted': True}

    def ring(self, number):
        with lock:
            self.calls = [{'id': f'in-{now_ms()}', 'state': 2, 'number': number, 'emergency': False}]

    def answer_here(self):
        with lock:
            for call in self.calls:
                if call['state'] == 2:
                    call['state'] = 4

    def end(self):
        with lock:
            self.calls = []

    def connect(self):
        ours, theirs = socket.socketpair()
        self.pending = ours
        return theirs

    def exchange(self, sock, request):
        threading.Thread(target=self.relay_audio, args=(self.pending, request.get('id')), daemon=True).start()
        return {'ok': True, 'format': 's16le', 'rate': 24000, 'channels': 1}

    def relay_audio(self, sock, call_id):
        """CallDaemon's side: a 440 Hz tone down, the uplink counted; until either side closes."""
        self.audio['relays'] += 1
        done = threading.Event()

        def downlink():
            phase, step = 0.0, 2 * math.pi * 440 / 24000
            started = time.monotonic()
            sent = 0
            while not done.is_set():
                samples = []
                for _ in range(480):
                    samples.append(int(6000 * math.sin(phase)))
                    phase += step
                try:
                    sock.sendall(struct.pack('<480h', *samples))
                except OSError:
                    break
                sent += 1
                self.audio['down'] += 960
                time.sleep(max(0.0, started + sent * 0.02 - time.monotonic()))
            done.set()
        threading.Thread(target=downlink, daemon=True).start()
        last = time.monotonic()
        peak = 0
        while not done.is_set():
            try:
                data = sock.recv(4096)
            except OSError:
                break
            if not data:
                break
            self.audio['up'] += len(data)
            usable = len(data) // 2 * 2
            if usable:
                peak = max(peak, max(abs(s) for s in struct.unpack(f'<{usable // 2}h', data[:usable])))
            if time.monotonic() - last >= 1:
                self.audio['upPeak'] = peak
                print(json.dumps({'audio': {'call': call_id, **self.audio}}), flush=True)
                last, peak = time.monotonic(), 0
        done.set()
        sock.close()
        print(json.dumps({'audioEnded': {'call': call_id, **self.audio}}), flush=True)


class DemoDesktop(DesktopBackend):
    """The phone desktop as a real RDP server on this machine: its fingerprint, and a phone-sized
    picture the client asks for exactly (§5.4)."""

    def __init__(self, cert):
        super().__init__(inhibit=lambda: None)
        self.cert = cert

    def screens(self, grants=('desktop',)):
        return {'screens': [{'id': 'desktop', 'name': '我的桌面'}]}

    def session(self, screen='desktop', profile='lan'):
        if not self.cert:
            from rungic_link.protocol import LinkError
            raise LinkError('unavailable', 'demo gateway: no RDP server (--rdp)')
        return {'username': 'rungic', 'password': 'demo', 'certSha256': certificate_sha256(self.cert),
                'width': 1080, 'height': 2400, 'scalePercent': 300}


class Printing(pairing.AutoConfirmer):
    """Prints each pairing's six digits and how it ended; with `after`, the person at the phone
    takes that many seconds to press “一致” (to try a computer that leaves meanwhile)."""

    def __init__(self, after=0.0, **kwargs):
        super().__init__(**kwargs)
        self.after = after

    async def confirm(self, request):
        stamp = lambda: time.strftime('%H:%M:%SZ', time.gmtime())  # noqa: E731
        print(json.dumps({'pairing': {'code': request.code, 'name': request.name}, 'at': stamp()}, ensure_ascii=False), flush=True)
        if self.after:
            await asyncio.sleep(self.after)
            print(json.dumps({'confirmed': request.code, 'at': stamp()}), flush=True)
        return await super().confirm(request)

    def finished(self, request, paired, reason=None):
        print(json.dumps({'finished': request.code, 'paired': paired, 'at': time.strftime('%H:%M:%SZ', time.gmtime())}), flush=True)


class AdbPush:
    """The relay client's interface (push.RelayClient), delivering to an emulator through adb."""
    pin = 'adb'
    package = 'com.rungic.link'

    def __init__(self, serial, adb=None):
        self.serial, self.adb = serial, adb or os.environ.get('ADB', 'adb')

    def shell(self, *words):
        return subprocess.run([self.adb, '-s', self.serial, 'shell', ' '.join(shlex.quote(w) for w in words)],
                              capture_output=True, text=True, timeout=20)

    def register(self, device, data):
        return 204, None

    def unregister(self, device):
        return 204, None

    def deliver(self, data):
        self.shell('cmd', 'deviceidle', 'tempwhitelist', '-d', '10000', self.package)
        words = ['am', 'broadcast', '-a', 'com.google.android.c2dm.intent.RECEIVE',
                 '-n', f'{self.package}/com.google.firebase.iid.FirebaseInstanceIdReceiver',
                 '--es', 'google.message_id', f'0:{uuid.uuid4().hex}', '--es', 'google.delivered_priority', 'high',
                 '--es', 'google.original_priority', 'high', '--es', 'from', 'adb']
        for key, value in data.items():
            if value is not None:
                words += ['--es', key, str(value)]
        result = self.shell(*words)
        print(json.dumps({'pushed': data.get('kind'), 'call': data.get('call'), 'at': time.strftime('%H:%M:%SZ', time.gmtime()),
                          'am': result.stdout.strip().splitlines()[-1:] or result.stderr.strip()[:200]},
                         ensure_ascii=False), flush=True)
        return 200, {'fcmId': 'adb'}

    def call(self, device, call_id, sealed=None):
        return self.deliver({'v': '1', 'kind': 'call', 'call': call_id, 'sealed': sealed})

    def sms(self, device, count, sealed=None):
        return self.deliver({'v': '1', 'kind': 'sms', 'count': count, 'sealed': sealed})


def control(phone, port):
    server = socket.create_server(('127.0.0.1', port))
    while True:
        conn, _ = server.accept()
        with conn:
            line = conn.makefile(encoding='utf-8').readline().strip()
            word, _, rest = line.partition(' ')
            if word == 'sms':
                address, _, text = rest.partition(' ')
                phone.receive(address, text)
            elif word == 'ring':
                phone.ring(rest or '021 6888 1234')
            elif word == 'answer':
                phone.answer_here()
            elif word == 'end':
                phone.end()
            answer = json.dumps({'calls': phone.calls, 'audio': phone.audio}, ensure_ascii=False)
            conn.sendall((answer + '\n').encode())
            print(json.dumps({'control': line}, ensure_ascii=False), flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('state')
    parser.add_argument('--port', type=int, default=47390)
    parser.add_argument('--name', default='G100', help='what the phone calls itself (hello, pairing)')
    parser.add_argument('--rdp', default=None)
    parser.add_argument('--rdp-cert', default=None)
    parser.add_argument('--push-adb', default=None, metavar='SERIAL',
                        help='deliver pushes to this emulator through adb (FCM\'s broadcast), not the relay')
    parser.add_argument('--confirm-after', type=float, default=0.0, metavar='SECONDS',
                        help='the phone confirms a pairing this long after showing its digits')
    args = parser.parse_args()
    root = Path(args.state)
    phone = Phone()
    sms = SmsBackend(module=phone)
    calls = CallBackend(module=type('Cellular', (), {'request': staticmethod(phone.call_request),
                                                     'connect': staticmethod(phone.connect),
                                                     'exchange': staticmethod(phone.exchange)}))
    device = DeviceBackend(module=phone)
    rdp = None
    if args.rdp:
        host, _, port = args.rdp.rpartition(':')
        rdp = (host, int(port))
    backends = Backends(device=device, sms=sms, calls=calls, desktop=DemoDesktop(args.rdp_cert))
    sources = [events.SmsPoller(sms, interval=1.0), events.CallPoller(calls, interval=0.5), events.DevicePoller(device)]
    gateway = Gateway(Paths(root / 'config', root / 'state', root / 'run'), backends, name=args.name,
                      host='127.0.0.1', port=args.port, rdp=rdp or ('127.0.0.1', 9), sources=sources, control=False,
                      push_client=AdbPush(args.push_adb) if args.push_adb else None)
    gateway.confirmer = Printing(after=args.confirm_after, grants=['sms', 'calls', 'desktop'])
    threading.Thread(target=control, args=(phone, args.port + 9), daemon=True).start()
    loop = asyncio.new_event_loop()
    loop.run_until_complete(gateway.start())
    print(json.dumps({'listening': args.port, 'phoneId': gateway.identity.id, 'control': args.port + 9}), flush=True)
    loop.run_forever()


if __name__ == '__main__':
    main()

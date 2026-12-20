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
import os
import socket
import ssl
import stat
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
from rungic_link import backends, cli, events, pairing, protocol  # noqa: E402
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
    sms.rows.insert(0, row(2, '10086', 10_500, read=False, text='hello'))
    sms.rows.insert(0, row(3, '10000', 10_600, 'other'))                     # outbox: not yet sent
    got = poller.poll()
    assert [(e['event'], e['message']['id']) for e in got] == [('sms.received', 2)]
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
        def __init__(self, code):
            self.returncode, self.stdout, self.stderr = code, '{"password": "secret-pw"}', ''

    def run(argv, **kwargs):
        ran.append(argv)
        return Done(3 if argv[0] == 'systemctl' else 0)
    desktop = backends.DesktopBackend(config=config, run=run)
    session = desktop.session()
    assert session == {'username': 'rungic', 'password': 'secret-pw', 'certSha256': hashlib.sha256(der).hexdigest()}
    assert ran[-1] == ['rungic-remote', 'on']
    with pytest.raises(protocol.LinkError) as caught:
        desktop.session('ws-1')
    assert caught.value.code == 'not_found'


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
    sms = {'messages': [{'id': 7, 'address': '10000', 'text': '余额 12.3 元', 'date': 1700000000000, 'box': 'inbox', 'read': False}],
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
            assert request.grants == ('sms', 'calls', 'desktop')                  # all offered, ticked by default

            stored = json.loads(paths.peers.read_text())['peers'][0]
            assert (stored['id'], stored['name'], stored['platform'], stored['grants']) == (client.id, 'Kevin 的 MacBook', 'macos', ['sms', 'desktop'])
            assert stat.S_IMODE(paths.peers.stat().st_mode) == 0o600
            for name in ('key.pem', 'cert.pem'):
                assert stat.S_IMODE((paths.identity / name).stat().st_mode) == 0o600
            assert stat.S_IMODE(paths.control.stat().st_mode) == 0o600

            connection, hello = client.control(running.where)
            assert hello == {'event': 'hello', 'v': 1, 'name': 'G100', 'port': running.gateway.port, 'grants': ['sms', 'desktop'],
                             'device': {'battery': 76, 'charging': True, 'network': 'wifi', 'signal': 3}}
            assert client.request(connection, 1, 'device.status')['network'] == 'wifi'
            listed = client.request(connection, 2, 'sms.list', address='10000')
            assert listed['messages'] == sms['messages'] and listed['truncated'] is False
            threads = client.request(connection, 3, 'sms.threads')
            assert threads['threads'][0]['address'] == '10000' and threads['threads'][0]['unread'] == 1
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


# covers: desktop.rungic-link/E6
def test_rdp_bytes_reach_the_host_and_need_the_desktop_grant(home):
    root, paths = home
    echo = socket.create_server(('127.0.0.1', 0))

    def serve():
        conn, _ = echo.accept()
        with conn:
            while data := conn.recv(65536):
                conn.sendall(data)
    threading.Thread(target=serve, daemon=True).start()
    gateway = make_gateway(paths, confirmer=pairing.AutoConfirmer(), rdp=echo.getsockname())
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
        stream.close()
        with pytest.raises(LinkFailure) as caught:
            client.stream(running.where, protocol.ALPN_RDP, {'screen': 'ws-1'})
        assert caught.value.code == 'not_found'
        gateway.confirmer = pairing.AutoConfirmer(grants=['sms'])
        viewer.pair(running.where, 'no desktop')
        with pytest.raises(LinkFailure) as caught:
            viewer.stream(running.where, protocol.ALPN_RDP, {'screen': 'desktop'})
        assert caught.value.code == 'not_granted'


# covers: desktop.rungic-link/E6
# covers[consumer]: iface:telephony
def test_call_audio_is_relayed_to_the_call_daemon(home, monkeypatch):
    root, paths = home
    uplink = bytearray()
    done = threading.Event()

    def audio(conn, stream, request):
        # CallDaemon's side after its ok line: 20 ms of the remote party, then what the computer said.
        conn.sendall(b'\x01\x02' * 480)
        while len(uplink) < 1920:
            data = stream.read1(4096) if hasattr(stream, 'read1') else stream.read(1)
            if not data:
                break
            uplink.extend(data)
        done.set()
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


# covers: desktop.rungic-link/E1 desktop.rungic-link/E2
def test_the_command_line_pairs_lists_and_forgets(home, monkeypatch, capsys):
    root, paths = home
    monkeypatch.setattr(Paths, 'from_env', classmethod(lambda cls: paths))
    with Running(make_gateway(paths)) as running:
        asked = []
        outcome = {}

        def ask(prompt):
            asked.append(prompt)
            return 'y'
        thread = threading.Thread(target=lambda: outcome.setdefault('code', cli.pair(paths, ask)))
        thread.start()
        deadline = time.monotonic() + 5
        while running.gateway.confirmer is None and time.monotonic() < deadline:
            time.sleep(0.02)
        client = Client(root / 'computer')
        assert client.info(running.where)['pairing'] is True
        paired = client.pair(running.where, 'Kevin 的 MacBook', 'macos')
        thread.join(5)
        assert outcome['code'] == 0 and len(asked) == 1
        shown = capsys.readouterr().out
        assert f'配对码：{paired["code"][:3]} {paired["code"][3:]}' in shown and 'Kevin 的 MacBook' in shown
        assert f'已配对：Kevin 的 MacBook（{client.id[:16]}）' in shown
        deadline = time.monotonic() + 5
        while running.gateway.confirmer is not None and time.monotonic() < deadline:
            time.sleep(0.02)
        assert client.info(running.where)['pairing'] is False          # the command ended: pairing mode ends
        assert cli.main(['peers']) == 0 and client.id[:16] in capsys.readouterr().out
        connection, _ = client.control(running.where)
        assert cli.main(['forget', client.id[:8]]) == 0
        with pytest.raises((LinkFailure, ConnectionError, ssl.SSLError)):
            connection.receive()
        assert cli.main(['forget', client.id[:8]]) == 1
    assert PeerStore(paths.peers).all() == []

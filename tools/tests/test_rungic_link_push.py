# SPDX-License-Identifier: MIT
"""Rungic Link's push to an iPhone that is away (docs/125), offline: the AES-256-GCM sealing on a
published vector and against an independent implementation, the relay client's mutual TLS and
certificate pin against a stand-in relay over real TLS, and the gateway's push.register, push.away,
forgetting and what it pushes for calls and texts, with a recording relay client. The real relay
(services/rungic-push-relay) has its own tests; nothing here reaches APNs."""
import asyncio
import base64
import http.server
import json
import logging
import os
import ssl
import stat
import subprocess
import sys
import threading
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'agent/workspace'))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from rungic_link import backends, events, pairing, push  # noqa: E402
from rungic_link.client import Client, LinkFailure  # noqa: E402
from rungic_link.gateway import Backends, from_settings  # noqa: E402
from rungic_link.identity import Paths, PeerStore, cert_id, ensure_identity  # noqa: E402
from test_rungic_link import FakeCellular, Running, control, home, make_gateway, wait_until  # noqa: E402,F401

KEY = bytes(range(32))
VOIP, ALERT = 'ab' * 32, 'cd' * 40


# ---- sealing ----------------------------------------------------------------------------------------
# covers: desktop.rungic-link-push/E3
def test_sealing_is_aes_256_gcm_on_the_published_vector():
    # The GCM specification's test case 16 (AES-256, 96-bit IV, with associated data).
    key = bytes.fromhex('feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308')
    iv = bytes.fromhex('cafebabefacedbaddecaf888')
    plaintext = bytes.fromhex('d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525'
                              'b16aedf5aa0de657ba637b39')
    aad = bytes.fromhex('feedfacedeadbeeffeedfacedeadbeefabaddad2')
    sealed = base64.b64decode(push.seal(key, plaintext, aad, nonce=iv))
    assert sealed[:12] == iv
    assert sealed[12:-16].hex() == ('522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838'
                                    'c5f61e6393ba7a0abcc9f662')
    assert sealed[-16:].hex() == '76fc6ece0f4e1768cddf8853bb2d551b'


# covers: desktop.rungic-link-push/E3
def test_a_sealed_text_opens_with_its_key_and_device_only():
    sealed = push.seal(KEY, '验证码 4821'.encode(), b'device-a')
    assert push.open_sealed(KEY, sealed, b'device-a').decode() == '验证码 4821'
    with pytest.raises(push.SealError):
        push.open_sealed(KEY, sealed, b'device-b')                  # another iPhone's id
    with pytest.raises(push.SealError):
        push.open_sealed(bytes(32), sealed, b'device-a')            # another key
    raw = bytearray(base64.b64decode(sealed))
    raw[15] ^= 1
    with pytest.raises(push.SealError):
        push.open_sealed(KEY, base64.b64encode(bytes(raw)).decode(), b'device-a')
    assert push.seal(KEY, b'x', b'a') != push.seal(KEY, b'x', b'a')   # a fresh nonce each time


# covers: desktop.rungic-link-push/E3
def test_sealing_agrees_with_an_independent_aes_gcm():
    aesgcm = pytest.importorskip('cryptography.hazmat.primitives.ciphers.aead')
    sealed = base64.b64decode(push.seal(KEY, b'{"from":"10086"}', b'id'))
    assert aesgcm.AESGCM(KEY).decrypt(sealed[:12], sealed[12:], b'id') == b'{"from":"10086"}'
    nonce = os.urandom(12)
    theirs = nonce + aesgcm.AESGCM(KEY).encrypt(nonce, 'é'.encode() * 300, b'id')
    assert push.open_sealed(KEY, base64.b64encode(theirs).decode(), b'id') == 'é'.encode() * 300


def test_what_a_text_push_carries_is_clipped_on_a_character():
    body = json.loads(push.sms_plaintext({'address': '10086', 'text': '码' * 400, 'date': 7, 'contact': '中国移动'}))
    assert body['from'] == '10086' and body['name'] == '中国移动' and body['at'] == 7
    assert len(body['text'].encode()) <= push.TEXT_BYTES and set(body['text']) == {'码'}


def test_registration_fields_are_checked():
    good = {'voipToken': VOIP, 'alertToken': None, 'topic': 'com.kevinzhow.rungiclink', 'environment': 'sandbox',
            'sealKey': base64.b64encode(KEY).decode()}
    assert push.check_registration(good)['voipToken'] == VOIP
    for change in ({'voipToken': None}, {'voipToken': 'XYZ'}, {'environment': 'test'}, {'topic': ''},
                   {'sealKey': base64.b64encode(b'short').decode()}, {'sealKey': '***'}):
        with pytest.raises(ValueError):
            push.check_registration({**good, **change})


def test_the_relay_setting_and_its_pin():
    assert push.relay_settings(False) is None
    assert push.relay_settings(None)['host'] == push.RELAY_HOST
    assert push.relay_settings({'relay': '[::1]:9', 'pin': 'AB' * 32}) == {'host': '::1', 'port': 9, 'pin': 'ab' * 32}
    for bad in ({'relay': 'nohost'}, {'pin': 'xyz'}):
        with pytest.raises(ValueError):
            push.relay_settings(bad)


# ---- the relay client over real TLS -----------------------------------------------------------------
class StandInRelay:
    """An HTTPS server asking for a client certificate and trusting only the given one, recording
    (method, path, body, the client certificate's id) and answering with `status`."""

    def __init__(self, folder, trust_der):
        folder.mkdir(parents=True, exist_ok=True)
        subprocess.run(['openssl', 'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256', '-nodes',
                        '-days', '1', '-subj', '/CN=relay', '-keyout', str(folder / 'k.pem'), '-out', str(folder / 'c.pem')],
                       check=True, capture_output=True)
        self.der = ssl.PEM_cert_to_DER_cert((folder / 'c.pem').read_text())
        self.requests, self.status, self.reply = [], 204, None
        relay = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def handle_one(self):
                size = int(self.headers.get('Content-Length') or 0)
                body = json.loads(self.rfile.read(size)) if size else None
                relay.requests.append((self.command, self.path, body, cert_id(self.connection.getpeercert(binary_form=True))))
                data = json.dumps(relay.reply).encode() if relay.reply is not None else b''
                self.send_response(relay.status)
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            do_PUT = do_POST = do_DELETE = handle_one

            def log_message(self, *args):
                pass

        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(folder / 'c.pem', folder / 'k.pem')
        context.verify_mode = ssl.CERT_REQUIRED
        context.load_verify_locations(cadata=trust_der)
        class Server(http.server.ThreadingHTTPServer):
            def handle_error(self, request, client_address):
                pass                     # a client that hung up on the pin: expected here

        self.server = Server(('127.0.0.1', 0), Handler)
        self.server.socket = context.wrap_socket(self.server.socket, server_side=True)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *exc):
        self.server.shutdown()
        self.server.server_close()

    @property
    def port(self):
        return self.server.server_address[1]


# covers: desktop.rungic-link-push/E2
def test_the_relay_client_presents_the_gateway_identity_and_pins_the_relay(tmp_path):
    identity = ensure_identity(tmp_path / 'identity')
    with StandInRelay(tmp_path / 'relay', identity.der) as relay:
        client = push.RelayClient(identity, '127.0.0.1', relay.port, cert_id(relay.der))
        assert client.register('e' * 64, {'voipToken': VOIP, 'alertToken': None, 'topic': 't', 'environment': 'sandbox',
                                          'sealKey': 'never sent'})[0] == 204
        assert relay.requests == [('PUT', '/v1/devices/' + 'e' * 64, {'voipToken': VOIP, 'alertToken': None, 'topic': 't',
                                                                     'environment': 'sandbox'}, identity.id)]
        relay.status, relay.reply = 410, {'error': {'code': 'token_invalid', 'message': 'BadDeviceToken'}}
        with pytest.raises(push.RelayError) as failed:
            client.call('e' * 64, 'c1', 'c2VhbGVk')
        assert (failed.value.status, failed.value.code, failed.value.message) == (410, 'token_invalid', 'BadDeviceToken')
        assert relay.requests[-1][:3] == ('POST', '/v1/devices/' + 'e' * 64 + '/call', {'call': 'c1', 'sealed': 'c2VhbGVk'})
        # Another certificate where the relay should be: nothing is sent to it.
        sent = len(relay.requests)
        with pytest.raises(push.RelayError) as wrong:
            push.RelayClient(identity, '127.0.0.1', relay.port, 'f' * 64).sms('e' * 64, 1)
        assert wrong.value.code == 'pin_mismatch' and len(relay.requests) == sent
        with pytest.raises(push.RelayError) as unpinned:
            push.RelayClient(identity, '127.0.0.1', relay.port, '').sms('e' * 64, 1)
        assert unpinned.value.code == 'no_pin' and len(relay.requests) == sent


# ---- the gateway ------------------------------------------------------------------------------------
class RecordingRelay:
    """RelayClient's calls, recorded; `fail` maps a method to the RelayError it raises."""

    def __init__(self):
        self.calls, self.fail, self.pin = [], {}, 'p' * 64

    def _record(self, name, *args):
        self.calls.append((name, *args))
        if name in self.fail:
            raise self.fail[name]
        return 200, {}

    def register(self, device, data):
        return self._record('register', device, {k: data.get(k) for k in ('voipToken', 'alertToken', 'topic', 'environment')})

    def unregister(self, device):
        return self._record('unregister', device)

    def call(self, device, call_id, sealed=None):
        return self._record('call', device, call_id, sealed)

    def sms(self, device, count, sealed=None):
        return self._record('sms', device, count, sealed)


class Texts(events.EventSource):
    """An SMS source the test emits from (stands in for SmsPoller in the push-only set)."""
    def __init__(self):
        self.emit = None

    async def run(self, emit):
        self.emit = emit
        await asyncio.sleep(3600)


class PushOnlyTexts(Texts, events.SmsPoller):
    """Counts as the SMS poller for refresh_sources (which keeps it running for push)."""
    def __init__(self):
        Texts.__init__(self)


def registration(**change):
    return {'voipToken': VOIP, 'alertToken': ALERT, 'topic': 'com.kevinzhow.rungiclink', 'environment': 'production',
            'sealKey': base64.b64encode(KEY).decode(), **change}


def iphone_gateway(paths, relay, fake):
    calls = backends.CallBackend(module=fake)
    texts = PushOnlyTexts()
    gateway = make_gateway(paths, Backends(calls=calls), confirmer=pairing.AutoConfirmer(),
                           sources=[texts, events.CallPoller(calls, interval=0.05)], push_client=relay)
    return gateway, texts


# covers: desktop.rungic-link-push/E1
def test_an_iphone_registers_its_tokens_and_key_and_they_never_reach_the_log(home, caplog):
    root, paths = home
    relay, fake = RecordingRelay(), FakeCellular()
    gateway, _ = iphone_gateway(paths, relay, fake)
    caplog.set_level(logging.DEBUG)
    with Running(gateway) as running:
        iphone = Client(root / 'iphone')
        iphone.pair(running.where, 'iPhone', platform='ios')
        connection, _ = iphone.control(running.where)
        reply = iphone.request(connection, 5, 'push.register', **registration())
        assert reply == {'id': 5, 'ok': True, 'relay': True}
        assert relay.calls == [('register', iphone.id, {'voipToken': VOIP, 'alertToken': ALERT,
                                                       'topic': 'com.kevinzhow.rungiclink', 'environment': 'production'})]
        stored = PeerStore(paths.peers).get(iphone.id)['push']
        assert stored['sealKey'] == base64.b64encode(KEY).decode() and stored['voipToken'] == VOIP
        assert stat.S_IMODE(os.stat(paths.peers).st_mode) == 0o600
        listed = control(paths, {'id': 1, 'op': 'peers'})[0]['peers']
        assert listed[0]['push'] == {'voip': True, 'alert': True, 'environment': 'production', 'relayed': True}
        assert 'sealKey' not in json.dumps(listed) and VOIP not in json.dumps(listed)
        # Every connection registers again; the relay hears only of a change (or of what it lost).
        other_key = base64.b64encode(b'k' * 32).decode()
        assert iphone.request(connection, 8, 'push.register', **registration(sealKey=other_key))['relay'] is True
        assert len(relay.calls) == 1
        assert iphone.request(connection, 9, 'push.register', **registration(voipToken='ef' * 32))['relay'] is True
        assert [c[0] for c in relay.calls] == ['register'] * 2
        relay.fail['register'] = push.RelayError(503, 'unavailable')
        assert iphone.request(connection, 10, 'push.register', **registration())['relay'] is False
        del relay.fail['register']
        assert iphone.request(connection, 11, 'push.register', **registration())['relay'] is True
        assert [c[0] for c in relay.calls] == ['register'] * 4
        with pytest.raises(LinkFailure) as bad:
            iphone.request(connection, 6, 'push.register', **registration(sealKey='AAAA'))
        assert bad.value.code == 'invalid'
        with pytest.raises(LinkFailure) as bad:
            iphone.request(connection, 7, 'push.away', away='yes')
        assert bad.value.code == 'invalid'
        connection.close()
    logged = caplog.text + paths.actions.read_text() if paths.actions.exists() else caplog.text
    assert VOIP not in logged and ALERT not in logged and base64.b64encode(KEY).decode() not in logged


# covers: desktop.rungic-link-push/E1
def test_a_computer_without_calls_or_sms_cannot_register(home):
    root, paths = home
    relay = RecordingRelay()
    gateway, _ = iphone_gateway(paths, relay, FakeCellular())
    gateway.confirmer = pairing.AutoConfirmer(grants=['desktop'])
    with Running(gateway) as running:
        iphone = Client(root / 'iphone')
        iphone.pair(running.where, 'iPhone', platform='ios')
        connection, _ = iphone.control(running.where)
        with pytest.raises(LinkFailure) as refused:
            iphone.request(connection, 5, 'push.register', **registration())
        assert refused.value.code == 'not_granted'
        connection.close()
    assert relay.calls == []


# covers: desktop.rungic-link-push/E2 desktop.rungic-link-push/E3
def test_an_iphone_away_gets_its_calls_and_texts_sealed_and_a_connected_one_does_not(home):
    root, paths = home
    relay, fake = RecordingRelay(), FakeCellular()
    gateway, texts = iphone_gateway(paths, relay, fake)
    with Running(gateway) as running:
        iphone = Client(root / 'iphone')
        iphone.pair(running.where, 'iPhone', platform='ios')
        connection, _ = iphone.control(running.where)
        assert iphone.request(connection, 5, 'push.register', **registration())['ok']
        # Connected and in the foreground: events go down the connection, nothing is pushed.
        fake.calls.append({'id': 'c1', 'state': 2, 'number': '10086'})
        assert connection.receive()['event'] == 'call.state'
        fake.calls.clear()
        assert connection.receive()['event'] == 'call.state'
        assert [c[0] for c in relay.calls] == ['register']
        # In the background (still connected): pushed to.
        assert iphone.request(connection, 6, 'push.away', away=True)['ok']
        fake.calls.append({'id': 'c2', 'state': 2, 'number': '13800138000'})
        wait_until(lambda: any(c[0] == 'call' for c in relay.calls))
        connection.close()
        # Gone: the call and SMS sources keep running for the push alone.
        wait_until(lambda: not gateway.sessions)
        assert set(gateway.source_tasks) == set(gateway.sources)
        message = {'id': 9, 'address': '106900', 'text': '您的验证码是 4821', 'date': 1700000000000, 'box': 'inbox',
                   'read': False, 'contact': '银行'}
        running.call(texts.emit, {'event': 'sms.received', 'message': message})
        wait_until(lambda: any(c[0] == 'sms' for c in relay.calls))
        fake.calls[0]['state'] = 4                                    # c2 answered elsewhere: no second push
        fake.calls.append({'id': 'c3', 'state': 1, 'number': '10010'})  # an outgoing call: none either
        running.run(asyncio.sleep(0.3))
    kinds = [c[0] for c in relay.calls]
    assert kinds == ['register', 'call', 'sms']
    _, device, call_id, sealed = relay.calls[1]
    assert (device, call_id) == (iphone.id, 'c2')
    assert json.loads(push.open_sealed(KEY, sealed, iphone.id.encode())) == {'number': '13800138000'}
    _, device, count, sealed = relay.calls[2]
    assert count == 1 and json.loads(push.open_sealed(KEY, sealed, iphone.id.encode())) == {
        'from': '106900', 'name': '银行', 'text': '您的验证码是 4821', 'at': 1700000000000}


# covers: desktop.rungic-link-push/E2
def test_a_token_apple_refuses_is_dropped_and_forgetting_the_iphone_tells_the_relay(home):
    root, paths = home
    relay, fake = RecordingRelay(), FakeCellular()
    gateway, texts = iphone_gateway(paths, relay, fake)
    with Running(gateway) as running:
        iphone = Client(root / 'iphone')
        iphone.pair(running.where, 'iPhone', platform='ios')
        connection, _ = iphone.control(running.where)
        assert iphone.request(connection, 5, 'push.register', **registration())['ok']
        connection.close()
        wait_until(lambda: not gateway.sessions)
        relay.fail['sms'] = push.RelayError(410, 'token_invalid', 'Unregistered')
        running.call(texts.emit, {'event': 'sms.received', 'message': {'address': '1', 'text': 't', 'date': 1}})
        wait_until(lambda: (PeerStore(paths.peers).get(iphone.id)['push'] or {}).get('alertToken') is None)
        assert PeerStore(paths.peers).get(iphone.id)['push']['voipToken'] == VOIP
        # The relay lost the registration (404): it is told again at the next push.register.
        relay.fail['call'] = push.RelayError(404, 'unknown_device')
        fake.calls.append({'id': 'c5', 'state': 2, 'number': '10086'})
        wait_until(lambda: PeerStore(paths.peers).get(iphone.id)['push']['relayed'] is False)
        # The phone forgets the iPhone: the relay is told, and with no one left the sources stop.
        running.run(_forget(gateway, iphone.id))
        wait_until(lambda: ('unregister', iphone.id) in relay.calls)
        wait_until(lambda: not gateway.source_tasks)


async def _forget(gateway, peer_id):
    gateway.forget(peer_id)


# covers: desktop.rungic-link-push/E1
def test_the_relay_is_on_by_default_and_off_when_the_setting_says_so(home):
    root, paths = home
    paths.config.mkdir(parents=True)
    assert from_settings(paths, sources=[]).pusher.enabled is bool(push.RELAY_PIN)
    paths.settings.write_text(json.dumps({'push': False}))
    assert from_settings(paths, sources=[]).pusher.enabled is False
    paths.settings.write_text(json.dumps({'push': {'relay': '127.0.0.1:1', 'pin': 'ab' * 32}}))
    pusher = from_settings(paths, sources=[]).pusher
    assert pusher.enabled and (pusher.client.host, pusher.client.port, pusher.client.pin) == ('127.0.0.1', 1, 'ab' * 32)


# ---- the deployed relay (opt-in: it reaches dmit-gia and Apple) --------------------------------------
# covers: desktop.rungic-link-push/E2
@pytest.mark.skipif(not os.environ.get('RUNGIC_PUSH_RELAY_E2E'), reason='set RUNGIC_PUSH_RELAY_E2E=1 to reach the relay')
def test_the_deployed_relay_takes_the_gateway_and_apple_refuses_a_made_up_token(home, caplog):
    """The default relay and pin: the gateway's certificate is taken (a new gateway on first use), the
    pushes go to APNs, and Apple's BadDeviceToken for a token of zeros comes back as 410, so the
    gateway drops each token and with the last one the registration."""
    root, paths = home
    fake = FakeCellular()
    calls = backends.CallBackend(module=fake)
    texts = PushOnlyTexts()
    gateway = make_gateway(paths, Backends(calls=calls), confirmer=pairing.AutoConfirmer(),
                           sources=[texts, events.CallPoller(calls, interval=0.05)], push=push.relay_settings(None))
    caplog.set_level(logging.INFO)
    with Running(gateway) as running:
        iphone = Client(root / 'iphone')
        iphone.pair(running.where, 'iPhone', platform='ios')
        connection, _ = iphone.control(running.where)
        made_up = registration(voipToken='00' * 32, alertToken='00' * 32, environment='sandbox')
        assert iphone.request(connection, 5, 'push.register', **made_up)['relay'] is True
        connection.close()
        wait_until(lambda: not gateway.sessions)
        fake.calls.append({'id': 'c1', 'state': 2, 'number': '10086'})
        wait_until(lambda: PeerStore(paths.peers).get(iphone.id)['push'].get('voipToken') is None, seconds=20)
        running.call(texts.emit, {'event': 'sms.received', 'message': {'address': '1', 'text': 't', 'date': 1}})
        wait_until(lambda: not PeerStore(paths.peers).get(iphone.id).get('push'), seconds=20)
    assert 'push call to iPhone: 410 token_invalid' in caplog.text
    assert 'push sms to iPhone: 410 token_invalid' in caplog.text


# ---- Android (FCM through the same relay) -----------------------------------------------------------
FCM = 'dQw4w9WgXcQ:APA91b' + 'Fx-_9' * 28


def android_registration(**change):
    return {'platform': 'android', 'fcmToken': FCM, 'topic': 'com.rungic.link',
            'sealKey': base64.b64encode(KEY).decode(), 'away': False, **change}


class AndroidRecordingRelay(RecordingRelay):
    def register(self, device, data):
        return self._record('register', device, {k: data[k] for k in ('fcmToken', 'voipToken', 'alertToken', 'topic',
                                                                       'environment') if data.get(k) is not None})


# covers: desktop.rungic-link-push/E6
def test_an_android_registration_is_checked_and_an_iphone_one_is_as_before():
    assert push.check_registration(android_registration()) == {
        'platform': 'android', 'fcmToken': FCM, 'topic': 'com.rungic.link', 'sealKey': base64.b64encode(KEY).decode()}
    for change in ({'fcmToken': None}, {'fcmToken': 'short'}, {'fcmToken': FCM + '/'}, {'topic': ''},
                   {'sealKey': 'AAAA'}, {'platform': 'windows'}):
        with pytest.raises(ValueError):
            push.check_registration(android_registration(**change))
    # No platform: an iPhone, field for field as before Android.
    assert 'platform' not in push.check_registration(registration())
    assert (push.call_token({'fcmToken': FCM}), push.text_token({'fcmToken': FCM})) == ('fcmToken', 'fcmToken')
    assert (push.call_token({'voipToken': VOIP}), push.text_token({'alertToken': ALERT})) == ('voipToken', 'alertToken')


# covers: desktop.rungic-link-push/E6
def test_the_relay_client_registers_an_android_device_with_its_fcm_token_only(tmp_path):
    identity = ensure_identity(tmp_path / 'identity')
    with StandInRelay(tmp_path / 'relay', identity.der) as relay:
        client = push.RelayClient(identity, '127.0.0.1', relay.port, cert_id(relay.der))
        client.register('e' * 64, push.check_registration(android_registration()))
        assert relay.requests == [('PUT', '/v1/devices/' + 'e' * 64, {'fcmToken': FCM, 'topic': 'com.rungic.link'},
                                   identity.id)]


# covers: desktop.rungic-link-push/E6
def test_an_android_device_gets_its_calls_and_texts_sealed_while_disconnected(home, caplog):
    root, paths = home
    relay, fake = AndroidRecordingRelay(), FakeCellular()
    gateway, texts = iphone_gateway(paths, relay, fake)
    caplog.set_level(logging.DEBUG)
    with Running(gateway) as running:
        phone = Client(root / 'android')
        phone.pair(running.where, 'Pixel', platform='android')
        connection, _ = phone.control(running.where)
        assert phone.request(connection, 5, 'push.register', **android_registration())['relay'] is True
        assert relay.calls == [('register', phone.id, {'fcmToken': FCM, 'topic': 'com.rungic.link'})]
        listed = control(paths, {'id': 1, 'op': 'peers'})[0]['peers']
        assert listed[0]['push'] == {'voip': False, 'alert': False, 'fcm': True, 'environment': None, 'relayed': True}
        # Connected (the link stays up in the background on Android): nothing is pushed.
        fake.calls.append({'id': 'c1', 'state': 2, 'number': '10086'})
        assert connection.receive()['event'] == 'call.state'
        fake.calls.clear()
        assert connection.receive()['event'] == 'call.state'
        # Unchanged on the next connection: the relay is not told again.
        assert phone.request(connection, 6, 'push.register', **android_registration())['relay'] is True
        assert len(relay.calls) == 1
        connection.close()
        wait_until(lambda: not gateway.sessions)
        fake.calls.append({'id': 'c2', 'state': 2, 'number': '13800138000'})
        wait_until(lambda: any(c[0] == 'call' for c in relay.calls))
        message = {'id': 9, 'address': '95555', 'text': '您的验证码是 731905', 'date': 1700000000000, 'box': 'inbox',
                   'read': False, 'contact': '招商银行'}
        running.call(texts.emit, {'event': 'sms.received', 'message': message})
        wait_until(lambda: any(c[0] == 'sms' for c in relay.calls))
        # Google no longer takes the token: the registration goes with its only token.
        relay.fail['sms'] = push.RelayError(410, 'token_invalid', 'UNREGISTERED')
        running.call(texts.emit, {'event': 'sms.received', 'message': message})
        wait_until(lambda: 'push' not in PeerStore(paths.peers).get(phone.id))
    _, device, call_id, sealed = relay.calls[1]
    assert (device, call_id) == (phone.id, 'c2')
    assert json.loads(push.open_sealed(KEY, sealed, phone.id.encode())) == {'number': '13800138000'}
    _, _, count, sealed = relay.calls[2]
    assert count == 1 and json.loads(push.open_sealed(KEY, sealed, phone.id.encode()))['name'] == '招商银行'
    assert FCM not in caplog.text and base64.b64encode(KEY).decode() not in caplog.text

# SPDX-License-Identifier: MIT
"""Push to a paired iPhone or Android device while it is not connected (docs/125).

An iPhone app gives the gateway its PushKit (VoIP) and alert tokens, an Android app its FCM
registration token (`platform: android`), and either a 32-byte sealing key, over its paired rl-ctl/1
connection (`push.register`); they are kept in its peers.json entry (0600). While that device has no
live control connection (or, an iPhone, said it went to the background: `push.away`), a ringing
incoming call and a received SMS are pushed through the push relay (services/rungic-push-relay),
which holds the APNs key and the FCM service account: the same two relay requests for both
platforms, the relay picks APNs or FCM by the device's registration. The relay, Apple and Google
see only the call's opaque id and ciphertext: the number, the sender and the text are sealed with
the device's key.

  seal(key, plaintext, aad)  AES-256-GCM through OpenSSL's libcrypto (ctypes): the phone's Python has
                             no `cryptography`, and `openssl enc` refuses AEAD ciphers. The result is
                             base64(nonce ‖ ciphertext ‖ tag), CryptoKit's AES.GCM `combined` form.
  RelayClient                HTTPS to the relay with mutual TLS: the gateway's identity certificate as
                             the client certificate, the relay's certificate pinned by the SHA-256 of
                             its DER (as §1 pins phones and computers); nothing is sent before the pin
                             matches.
  Pusher                     decides what to push to whom, from the events the gateway already makes.
"""
import asyncio
import base64
import ctypes
import ctypes.util
import http.client
import json
import logging
import os
import re
import ssl
from collections import OrderedDict

from .identity import cert_id

log = logging.getLogger('rungic-link')

# The relay on dmit-gia (docs/125 §9). config.json's "push": {"relay": "host:port", "pin": "<hex>"}
# replaces it; "push": false turns pushing off.
RELAY_HOST = '179.253.226.27'
RELAY_PORT = 47400
# The SHA-256 of the relay certificate's DER (self-signed, CN=rungic-push-relay, made on dmit-gia 2026-12-22).
RELAY_PIN = '40acfdbf9ade507e562a1ac691fcf7dd4105b914c550351960f364c52d1346ed'

KEY_BYTES = 32
NONCE_BYTES = 12
TAG_BYTES = 16
TEXT_BYTES = 600         # an SMS's text in a push, at most (the full text loads when the app connects)
TOKEN = re.compile(r'^(?:[0-9a-f]{2}){16,200}$')
FCM_TOKEN = re.compile(r'^[A-Za-z0-9_:-]{32,4096}$')     # opaque; the relay checks the same
ENVIRONMENTS = ('production', 'sandbox')
PLATFORMS = ('ios', 'android')
# What the relay holds of a registration: a change is told to it again.
RELAYED = ('voipToken', 'alertToken', 'fcmToken', 'topic', 'environment')
TIMEOUT_S = 10.0


class SealError(Exception):
    pass


class _Gcm:
    """AES-256-GCM from libcrypto (the library Python's ssl module itself uses)."""
    CTRL_GCM_GET_TAG, CTRL_GCM_SET_TAG = 0x10, 0x11

    def __init__(self):
        name = ctypes.util.find_library('crypto') or 'libcrypto.so.3'
        lib = ctypes.CDLL(name)
        vp, ip, cp = ctypes.c_void_p, ctypes.POINTER(ctypes.c_int), ctypes.c_char_p
        lib.EVP_CIPHER_CTX_new.restype = vp
        lib.EVP_CIPHER_CTX_new.argtypes = []
        lib.EVP_CIPHER_CTX_free.argtypes = [vp]
        lib.EVP_aes_256_gcm.restype = vp
        lib.EVP_aes_256_gcm.argtypes = []
        for f in (lib.EVP_EncryptInit_ex, lib.EVP_DecryptInit_ex):
            f.argtypes, f.restype = [vp, vp, vp, cp, cp], ctypes.c_int
        for f in (lib.EVP_EncryptUpdate, lib.EVP_DecryptUpdate):
            f.argtypes, f.restype = [vp, vp, ip, cp, ctypes.c_int], ctypes.c_int
        for f in (lib.EVP_EncryptFinal_ex, lib.EVP_DecryptFinal_ex):
            f.argtypes, f.restype = [vp, vp, ip], ctypes.c_int
        lib.EVP_CIPHER_CTX_ctrl.argtypes, lib.EVP_CIPHER_CTX_ctrl.restype = [vp, ctypes.c_int, ctypes.c_int, vp], ctypes.c_int
        self.lib = lib

    def _run(self, encrypt, key, nonce, data, aad, tag=None):
        if len(key) != KEY_BYTES or len(nonce) != NONCE_BYTES:
            raise SealError('key or nonce size')
        lib = self.lib
        ctx = lib.EVP_CIPHER_CTX_new()
        if not ctx:
            raise SealError('no cipher context')
        init, update, final = ((lib.EVP_EncryptInit_ex, lib.EVP_EncryptUpdate, lib.EVP_EncryptFinal_ex) if encrypt else
                               (lib.EVP_DecryptInit_ex, lib.EVP_DecryptUpdate, lib.EVP_DecryptFinal_ex))
        try:
            # The default GCM IV length is 12 bytes: key and nonce go in with the cipher.
            if init(ctx, lib.EVP_aes_256_gcm(), None, key, nonce) != 1:
                raise SealError('init')
            n = ctypes.c_int(0)
            if aad and update(ctx, None, ctypes.byref(n), aad, len(aad)) != 1:
                raise SealError('aad')
            out = ctypes.create_string_buffer(len(data) + 16)
            if update(ctx, out, ctypes.byref(n), data, len(data)) != 1:
                raise SealError('update')
            size = n.value
            if not encrypt:
                buffer = ctypes.create_string_buffer(tag, TAG_BYTES)
                if lib.EVP_CIPHER_CTX_ctrl(ctx, self.CTRL_GCM_SET_TAG, TAG_BYTES, buffer) != 1:
                    raise SealError('tag')
            rest = ctypes.create_string_buffer(16)
            if final(ctx, rest, ctypes.byref(n)) != 1:
                raise SealError('authentication failed' if not encrypt else 'final')
            result = out.raw[:size] + rest.raw[:n.value]
            if encrypt:
                buffer = ctypes.create_string_buffer(TAG_BYTES)
                if lib.EVP_CIPHER_CTX_ctrl(ctx, self.CTRL_GCM_GET_TAG, TAG_BYTES, buffer) != 1:
                    raise SealError('tag')
                return result, buffer.raw
            return result
        finally:
            lib.EVP_CIPHER_CTX_free(ctx)

    def encrypt(self, key, nonce, plaintext, aad):
        return self._run(True, key, nonce, plaintext, aad)

    def decrypt(self, key, nonce, ciphertext, tag, aad):
        return self._run(False, key, nonce, ciphertext, aad, tag)


_gcm = None


def gcm():
    global _gcm
    if _gcm is None:
        _gcm = _Gcm()
    return _gcm


def seal(key, plaintext, aad, nonce=None):
    """base64(nonce ‖ ciphertext ‖ tag) of `plaintext` under `key`, authenticating `aad`."""
    nonce = nonce or os.urandom(NONCE_BYTES)
    ciphertext, tag = gcm().encrypt(key, nonce, plaintext, aad)
    return base64.b64encode(nonce + ciphertext + tag).decode()


def open_sealed(key, sealed, aad):
    """seal's inverse (the iPhone does this with CryptoKit; here for tests and checks)."""
    raw = base64.b64decode(sealed)
    if len(raw) < NONCE_BYTES + TAG_BYTES:
        raise SealError('too short')
    return gcm().decrypt(key, raw[:NONCE_BYTES], raw[NONCE_BYTES:-TAG_BYTES], raw[-TAG_BYTES:], aad)


def clip(text, limit=TEXT_BYTES):
    """At most `limit` UTF-8 bytes of `text`, cut on a character boundary."""
    return text.encode()[:limit].decode('utf-8', 'ignore')


def sms_plaintext(message):
    """What an SMS push carries, sealed: the sender, the contact's name, the start of the text, when."""
    body = {'from': message.get('address') or '', 'text': clip(message.get('text') or ''), 'at': message.get('date') or 0}
    if message.get('contact'):
        body['name'] = message['contact']
    return json.dumps(body, ensure_ascii=False).encode()


def call_plaintext(call):
    return json.dumps({'number': call.get('number') or ''}, ensure_ascii=False).encode()


def _seal_key(frame):
    try:
        key = base64.b64decode(frame.get('sealKey') or '', validate=True)
    except (ValueError, TypeError):
        key = b''
    if len(key) != KEY_BYTES:
        raise ValueError('sealKey must be 32 bytes in base64')
    return base64.b64encode(key).decode()


def _topic(frame, what):
    topic = frame.get('topic')
    if not isinstance(topic, str) or not re.match(r'^[A-Za-z0-9._-]{1,155}$', topic):
        raise ValueError(f'topic must be {what}')
    return topic


def check_registration(frame):
    """push.register's fields (docs/125 §5): an iPhone's tokens, topic (bundle id), environment and
    sealing key; an Android device's (`platform: android`) FCM token, topic (package) and sealing
    key. Without `platform` it is an iPhone, as before Android."""
    platform = frame.get('platform', 'ios')
    if platform not in PLATFORMS:
        raise ValueError(f'platform must be one of {", ".join(PLATFORMS)}')
    if platform == 'android':
        token = frame.get('fcmToken')
        if not isinstance(token, str) or not FCM_TOKEN.match(token):
            raise ValueError('fcmToken must be 32 to 4096 characters of A-Z a-z 0-9 - _ :')
        return {'platform': 'android', 'fcmToken': token, 'topic': _topic(frame, 'a package name'),
                'sealKey': _seal_key(frame)}
    tokens = {}
    for kind in ('voipToken', 'alertToken'):
        value = frame.get(kind)
        if value is None:
            continue
        if not isinstance(value, str) or not TOKEN.match(value):
            raise ValueError(f'{kind} must be lower-case hex')
        tokens[kind] = value
    if not tokens:
        raise ValueError('voipToken or alertToken is required')
    topic, environment = frame.get('topic'), frame.get('environment')
    if not isinstance(topic, str) or not re.match(r'^[A-Za-z0-9.-]{1,155}$', topic):
        raise ValueError('topic must be a bundle id')
    if environment not in ENVIRONMENTS:
        raise ValueError(f'environment must be one of {", ".join(ENVIRONMENTS)}')
    return {'voipToken': tokens.get('voipToken'), 'alertToken': tokens.get('alertToken'), 'topic': topic,
            'environment': environment, 'sealKey': _seal_key(frame)}


def call_token(push):
    """The token a call goes to: an iPhone's VoIP token, an Android device's FCM token."""
    return 'fcmToken' if push.get('fcmToken') else 'voipToken'


def text_token(push):
    """The token a text goes to: an iPhone's alert token, an Android device's FCM token."""
    return 'fcmToken' if push.get('fcmToken') else 'alertToken'


class RelayError(Exception):
    def __init__(self, status, code, message=''):
        super().__init__(f'{status} {code} {message}'.strip())
        self.status, self.code, self.message = status, code, message


class RelayClient:
    """The relay's HTTP API (docs/125 §4) over mutual TLS with the relay's certificate pinned."""

    def __init__(self, identity, host=RELAY_HOST, port=RELAY_PORT, pin=RELAY_PIN, timeout=TIMEOUT_S):
        self.identity, self.host, self.port, self.pin, self.timeout = identity, host, port, (pin or '').lower(), timeout

    def context(self):
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.minimum_version = ssl.TLSVersion.TLSv1_3
        context.check_hostname = False                  # no CA and no name: the pin below decides
        context.verify_mode = ssl.CERT_NONE
        context.load_cert_chain(self.identity.cert, self.identity.key)
        return context

    def request(self, method, path, body=None):
        """(status, decoded JSON or None). Raises RelayError for the relay's errors and OSError for the network."""
        if not self.pin:
            raise RelayError(0, 'no_pin', 'the relay certificate is not pinned')
        connection = http.client.HTTPSConnection(self.host, self.port, context=self.context(), timeout=self.timeout)
        try:
            connection.connect()
            der = connection.sock.getpeercert(binary_form=True)
            if not der or cert_id(der) != self.pin:
                raise RelayError(0, 'pin_mismatch', 'the relay presented another certificate')
            data = None if body is None else json.dumps(body).encode()
            connection.request(method, path, body=data, headers={'Content-Type': 'application/json'} if data else {})
            response = connection.getresponse()
            raw = response.read(65536)
            try:
                decoded = json.loads(raw) if raw else None
            except ValueError:
                decoded = None
            if response.status >= 400:
                error = (decoded or {}).get('error') or {} if isinstance(decoded, dict) else {}
                raise RelayError(response.status, error.get('code') or 'failed', error.get('message') or '')
            return response.status, decoded
        finally:
            connection.close()

    def register(self, device, push):
        if push.get('fcmToken'):
            return self.request('PUT', f'/v1/devices/{device}', {'fcmToken': push['fcmToken'], 'topic': push['topic']})
        return self.request('PUT', f'/v1/devices/{device}', {
            'voipToken': push.get('voipToken'), 'alertToken': push.get('alertToken'),
            'topic': push['topic'], 'environment': push['environment']})

    def unregister(self, device):
        return self.request('DELETE', f'/v1/devices/{device}')

    def call(self, device, call_id, sealed=None):
        return self.request('POST', f'/v1/devices/{device}/call', {'call': call_id, 'sealed': sealed})

    def sms(self, device, count, sealed=None):
        return self.request('POST', f'/v1/devices/{device}/sms', {'count': count, 'sealed': sealed})


def relay_settings(config):
    """config.json's "push" (docs/125 §9): None when pushing is off."""
    if config is False:
        return None
    config = config if isinstance(config, dict) else {}
    host, port = RELAY_HOST, RELAY_PORT
    relay = config.get('relay')
    if isinstance(relay, str) and relay:
        host, _, given = relay.rpartition(':')
        if not host or not given.isdigit():
            raise ValueError('config.json: push.relay must be "host:port"')
        host, port = host.strip('[]'), int(given)
    pin = config.get('pin', RELAY_PIN)
    if not isinstance(pin, str) or (pin and not re.match(r'^[0-9a-fA-F]{64}$', pin)):
        raise ValueError('config.json: push.pin must be 64 hex characters')
    return {'host': host, 'port': port, 'pin': pin.lower()}


class Pusher:
    """What to push to whom (docs/125 §2): a ringing incoming call once per call, every received SMS,
    to each iPhone or Android device that registered for push, has the event's grant and is not
    connected now."""

    def __init__(self, gateway, settings, client=None):
        self.gateway = gateway
        if client is None and settings and settings['pin']:
            client = RelayClient(gateway.identity, settings['host'], settings['port'], settings['pin'])
        self.client = client
        self.pushed_calls = OrderedDict()
        self.tasks = set()

    @property
    def enabled(self):
        return self.client is not None

    def peers(self):
        return [p for p in self.gateway.store.all() if p.get('push')]

    def wanted(self):
        """Whether the call and SMS sources must run although no computer is connected."""
        return self.enabled and bool(self.peers())

    def targets(self, grant):
        return [p for p in self.peers() if grant in p['grants'] and not self.gateway.reachable(p['id'])]

    def offer(self, event):
        if not self.enabled:
            return
        kind = event.get('event')
        if kind == 'call.state':
            for call in event.get('calls') or []:
                if call.get('state') != 'ringing' or call.get('direction') == 'out' or not call.get('id'):
                    continue
                if call['id'] in self.pushed_calls:
                    continue
                self.pushed_calls[call['id']] = True
                while len(self.pushed_calls) > 256:
                    self.pushed_calls.popitem(last=False)
                for peer in self.targets('calls'):
                    self.spawn(self.send_call(peer, call))
        elif kind == 'sms.received':
            message = event.get('message') or {}
            for peer in self.targets('sms'):
                self.spawn(self.send_sms(peer, message))

    def spawn(self, coroutine):
        task = asyncio.ensure_future(coroutine)
        self.tasks.add(task)
        task.add_done_callback(self.tasks.discard)

    @staticmethod
    def key(peer):
        return base64.b64decode(peer['push']['sealKey'])

    async def send_call(self, peer, call):
        token = call_token(peer['push'])
        if not peer['push'].get(token):
            return
        sealed = seal(self.key(peer), call_plaintext(call), peer['id'].encode())
        await self.deliver(peer, 'call', token, lambda: self.client.call(peer['id'], call['id'], sealed))

    async def send_sms(self, peer, message):
        token = text_token(peer['push'])
        if not peer['push'].get(token):
            return
        sealed = seal(self.key(peer), sms_plaintext(message), peer['id'].encode())
        await self.deliver(peer, 'sms', token, lambda: self.client.sms(peer['id'], 1, sealed))

    async def deliver(self, peer, kind, token, send):
        """One push; a token Apple or Google no longer takes (410) is dropped here as the relay dropped it."""
        try:
            await asyncio.to_thread(send)
            log.info('push %s to %s: sent', kind, peer['name'])
        except RelayError as e:
            log.info('push %s to %s: %s %s', kind, peer['name'], e.status, e.code)
            if e.status == 410:
                self.gateway.store.drop_push_token(peer['id'], token)
            elif e.status == 404:                     # the relay lost it: told again at the next push.register
                self.gateway.store.mark_relayed(peer['id'], False)
        except (OSError, ssl.SSLError) as e:
            log.info('push %s to %s: relay unreachable (%s)', kind, peer['name'], e.__class__.__name__)

    async def register(self, peer):
        """Tells the relay this device's tokens; False (and why, in the log) when it could not."""
        if not self.enabled:
            return False
        try:
            await asyncio.to_thread(self.client.register, peer['id'], peer['push'])
            return True
        except (RelayError, OSError, ssl.SSLError) as e:
            log.info('push registration for %s: %s', peer['name'], getattr(e, 'code', None) or e.__class__.__name__)
            return False

    async def unregister(self, peer_id, name=''):
        if not self.enabled:
            return
        try:
            await asyncio.to_thread(self.client.unregister, peer_id)
        except (RelayError, OSError, ssl.SSLError) as e:
            log.info('push removal for %s: %s', name or peer_id[:16], getattr(e, 'code', None) or e.__class__.__name__)

# SPDX-License-Identifier: MIT
"""The phone's identity and the computers paired with it (docs/123 §1).

identity/  key.pem and cert.pem (0600, directory 0700), made once by the openssl command of §1 and
           never re-issued: the id is the SHA-256 of the certificate's DER, so a new certificate is a
           new phone to every paired computer.
peers.json the paired computers (0600): id, name, platform, grants, pairedAt, lastSeen, lastPath, and
           the certificate itself (base64 DER), which the TLS server trusts as an anchor (§3); an iPhone
           that registered for push also has `push` (tokens, topic, environment, sealing key: docs/125).
"""
import base64
import hashlib
import json
import os
import ssl
import subprocess
import time
from dataclasses import dataclass
from pathlib import Path

OPENSSL_REQ = ['openssl', 'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256', '-nodes',
               '-days', '36500', '-subj', '/CN=rungic-link']


def now_ms():
    return int(time.time() * 1000)


def cert_id(der):
    """§1: the identity is the SHA-256 of the certificate's DER, lower-case hex."""
    return hashlib.sha256(der).hexdigest()


@dataclass(frozen=True)
class Paths:
    config: Path      # ~/.config/rungic-link
    state: Path       # ~/.local/state/rungic-link (actions.log)
    runtime: Path     # $XDG_RUNTIME_DIR (the control socket)

    @classmethod
    def from_env(cls):
        home = Path.home()
        config = Path(os.environ.get('XDG_CONFIG_HOME') or home / '.config') / 'rungic-link'
        state = Path(os.environ.get('XDG_STATE_HOME') or home / '.local/state') / 'rungic-link'
        runtime = Path(os.environ.get('XDG_RUNTIME_DIR') or f'/run/user/{os.getuid()}')
        return cls(config, state, runtime)

    @property
    def identity(self):
        return self.config / 'identity'

    @property
    def peers(self):
        return self.config / 'peers.json'

    @property
    def settings(self):
        return self.config / 'config.json'

    @property
    def actions(self):
        return self.state / 'actions.log'

    @property
    def control(self):
        return self.runtime / 'rungic-link.sock'


@dataclass(frozen=True)
class Identity:
    cert: Path
    key: Path
    der: bytes

    @property
    def id(self):
        return cert_id(self.der)


def private_dir(path):
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(path, 0o700)


def generate(directory, openssl='openssl'):
    """A new key and certificate in `directory` (key.pem, cert.pem), with §1's command."""
    private_dir(directory)
    key, cert = directory / 'key.pem', directory / 'cert.pem'
    new_key, new_cert = directory / 'key.pem.new', directory / 'cert.pem.new'
    old = os.umask(0o077)
    try:
        subprocess.run([openssl, *OPENSSL_REQ[1:], '-keyout', str(new_key), '-out', str(new_cert)],
                       check=True, capture_output=True, timeout=60)
    finally:
        os.umask(old)
    for path in (new_key, new_cert):
        os.chmod(path, 0o600)
    os.replace(new_key, key)
    os.replace(new_cert, cert)       # last: a certificate is never left without its key
    return key, cert


def ensure_identity(directory):
    """The phone's identity, made the first time. A half identity (one file missing) is an error,
    never silently replaced: a new certificate would unpair every computer."""
    key, cert = directory / 'key.pem', directory / 'cert.pem'
    if not key.exists() and not cert.exists():
        generate(directory)
    elif not (key.exists() and cert.exists()):
        raise RuntimeError(f'{directory}: key.pem or cert.pem is missing; not re-issuing the identity')
    private_dir(directory)
    for path in (key, cert):
        os.chmod(path, 0o600)
    der = ssl.PEM_cert_to_DER_cert(cert.read_text())
    return Identity(cert, key, der)


def check_certificate(der):
    """A certificate OpenSSL accepts as a trust anchor (raises ValueError otherwise). It is loaded,
    not parsed here: that is all §3 needs of it."""
    if not isinstance(der, bytes) or not der or len(der) > 16384:
        raise ValueError('certificate size')
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    try:
        context.load_verify_locations(cadata=der)
    except (ssl.SSLError, ValueError) as e:
        raise ValueError(f'not a certificate: {e}') from None


def write_private_json(path, data):
    if not path.parent.exists():
        private_dir(path.parent)
    temporary = path.with_name(path.name + '.tmp')
    old = os.umask(0o077)
    try:
        temporary.write_text(json.dumps(data, ensure_ascii=False, indent=1))
    finally:
        os.umask(old)
    os.chmod(temporary, 0o600)
    os.replace(temporary, path)


class PeerStore:
    """peers.json: the paired computers, keyed by id."""

    def __init__(self, path):
        self.path = Path(path)
        self.peers = {}
        self.load()

    def load(self):
        try:
            data = json.loads(self.path.read_text())
        except FileNotFoundError:
            data = {}
        self.peers = {p['id']: p for p in data.get('peers', []) if isinstance(p, dict) and p.get('id')}
        if self.path.exists():
            os.chmod(self.path, 0o600)

    def save(self):
        write_private_json(self.path, {'version': 1, 'peers': sorted(self.peers.values(), key=lambda p: p['pairedAt'])})

    def get(self, peer_id):
        return self.peers.get(peer_id)

    def all(self):
        return sorted(self.peers.values(), key=lambda p: p['pairedAt'])

    def add(self, der, name, platform, grants, when=None):
        peer_id = cert_id(der)
        self.peers[peer_id] = {'id': peer_id, 'name': name, 'platform': platform, 'grants': list(grants),
                               'pairedAt': when or now_ms(), 'lastSeen': None, 'lastPath': None,
                               'cert': base64.b64encode(der).decode()}
        self.save()
        return self.peers[peer_id]

    def set_grants(self, peer_id, grants):
        peer = self.peers.get(peer_id)
        if peer:
            peer['grants'] = list(grants)
            self.save()
        return peer

    def set_push(self, peer_id, push):
        """An iPhone's or Android device's push registration (docs/125 §5): its tokens, topic,
        environment (iPhone) and sealing key; None removes it."""
        peer = self.peers.get(peer_id)
        if peer:
            if push:
                peer['push'] = dict(push, registeredAt=now_ms())
            else:
                peer.pop('push', None)
            self.save()
        return peer

    def mark_relayed(self, peer_id, relayed):
        """Whether the relay holds this registration's tokens (it is told again when not)."""
        peer = self.peers.get(peer_id)
        if peer and peer.get('push'):
            peer['push']['relayed'] = relayed
            self.save()
        return peer

    def drop_push_token(self, peer_id, kind):
        """A token Apple or Google no longer accepts (`voipToken`, `alertToken` or `fcmToken`); the
        registration goes with its last token."""
        peer = self.peers.get(peer_id)
        if peer and peer.get('push'):
            peer['push'][kind] = None
            if not any(peer['push'].get(k) for k in ('voipToken', 'alertToken', 'fcmToken')):
                peer.pop('push')
            self.save()
        return peer

    def find(self, prefix):
        prefix = prefix.lower()
        return [p for p in self.all() if p['id'].startswith(prefix)] if prefix else []

    def remove(self, peer_id):
        found = self.peers.pop(peer_id, None)
        if found:
            self.save()
        return found

    def touch(self, peer_id, path, when=None):
        """The last connection's time and path (the address it came from, §1)."""
        peer = self.peers.get(peer_id)
        if peer:
            peer['lastSeen'], peer['lastPath'] = when or now_ms(), path
            self.save()

    def trust(self):
        """(fingerprint, DER bundle) of the trust anchors: the fingerprint changes only when the set of
        certificates does, so a rebuilt TLS context follows pairing and forgetting, not lastSeen."""
        ders = [base64.b64decode(p['cert']) for p in self.all()]
        return tuple(sorted(cert_id(d) for d in ders)), b''.join(ders)

# SPDX-License-Identifier: MIT
"""How the gateway's side reaches Android's 本机服务 (docs/126 §3): the one place that knows the transport.

root 授权 (no token configured): the service's abstract unix socket, refused unless the server runs as
the uid its client expects (SO_PEERCRED), as before.

有线授权, 无线授权 (RUNGIC_SERVICES_TOKEN_FILE names a file holding the token, `Launcher token` on the
phone): TCP on 127.0.0.1, the service's port (PORTS), and the handshake of the Android side's Token.java
before anything else: send a nonce; the service answers with its nonce and its proof; only when that
proof is right send ours. A squatter on the port gets a random nonce and nothing else. Then the
service's own protocol, unchanged.

proof(side) = HMAC-SHA256(token, LABEL + side + b'\\0' + name + b'\\0' + nc + ns).

网关模式 (docs/129; RUNGIC_SERVICES_LINK names a unix socket of the gateway on another host): that socket
instead of 127.0.0.1. Send {"service": name} and a newline, read one line back; after {"ok": true} the
bytes go to the service on the phone through the phone's own connection (the gateway's phone_link.py),
and the token's handshake above runs on them end to end, as on the phone. Without the variable nothing
here changes.

The screen over the cable (docs/129 §6): connect(..., port=N) is TCP on this host's 127.0.0.1:N, an
`adb forward` to the service's port on the phone, and the same handshake, whatever else is configured.
"""
import hashlib
import hmac
import json
import os
import secrets
import socket
import struct

TOKEN_FILE_ENV = 'RUNGIC_SERVICES_TOKEN_FILE'
LINK_ENV = 'RUNGIC_SERVICES_LINK'
REPLY_MAX = 1024
HOST = '127.0.0.1'
# Endpoint.port on the Android side (tools/tests/test_rungic_services.py checks they agree).
PORTS = {'com.rungic.calls.v1': 24860, 'com.rungic.device.v1': 24861,
         'com.rungic.clipboard.v1': 24862, 'scrcpy_72756e67': 24863}
LABEL = b'rungic-services-v1 '
NONCE = PROOF = 32
TOKEN_MAX = 256


def token(environ=os.environ):
    """The configured token (bytes), or None under root 授权 (nothing configured)."""
    path = environ.get(TOKEN_FILE_ENV)
    if not path:
        return None
    with open(path, 'rb') as f:
        value = f.read(TOKEN_MAX + 1).strip()
    if not value or len(value) > TOKEN_MAX:
        raise PermissionError('unusable services token')
    return value


def proof(secret, side, name, nc, ns):
    return hmac.new(secret, LABEL + side + b'\0' + name.encode() + b'\0' + nc + ns, hashlib.sha256).digest()


def _exactly(sock, n):
    data = b''
    while len(data) < n:
        part = sock.recv(n - len(data))
        if not part:
            break
        data += part
    return data


def handshake(sock, secret, name):
    """The client's side; PermissionError (nothing but our nonce sent) when the service does not prove
    the token."""
    nc = secrets.token_bytes(NONCE)
    sock.sendall(nc)
    reply = _exactly(sock, NONCE + PROOF)
    ns, theirs = reply[:NONCE], reply[NONCE:]
    if len(reply) != NONCE + PROOF or not hmac.compare_digest(theirs, proof(secret, b'service', name, nc, ns)):
        raise PermissionError(f'{name}: the service did not prove the token')
    sock.sendall(proof(secret, b'client', name, nc, ns))


def through_link(path, name, timeout):
    """A unix socket to the gateway's phone link, opened to the service `name` (ConnectionRefusedError
    with the gateway's reason when the phone cannot give it: not connected, service not running)."""
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        sock.settimeout(timeout)
        sock.connect(path)
        sock.sendall(json.dumps({'service': name}).encode() + b'\n')
        line = b''
        while not line.endswith(b'\n'):        # a byte at a time: what follows the line is the service's
            part = sock.recv(1)
            if not part or len(line) >= REPLY_MAX:
                raise ConnectionError(f'{name}: the phone link closed without an answer')
            line += part
        try:
            reply = json.loads(line)
        except ValueError:
            raise ConnectionError(f'{name}: the phone link answered {line[:80]!r}') from None
        if not isinstance(reply, dict) or reply.get('ok') is not True:
            detail = reply.get('error') if isinstance(reply, dict) else None
            message = detail.get('message') if isinstance(detail, dict) else detail
            raise ConnectionRefusedError(f'{name}: {message or "refused"}')
    except BaseException:
        sock.close()
        raise
    return sock


def connect(name, timeout, uid=None, refused='unexpected service identity', port=None):
    """A socket connected to the service `name` (its abstract socket name), ready for its protocol.
    uid: the server's uid required under root 授权 (None: not checked); `refused` is the message of
    the PermissionError otherwise. port: 127.0.0.1's port forwarded to the service (the cable); it
    needs the token."""
    secret = token()
    if port is not None:
        if secret is None:
            raise PermissionError(f'{name}: no services token for 127.0.0.1:{port}')
        sock = socket.create_connection((HOST, port), timeout=timeout)
        try:
            handshake(sock, secret, name)
        except BaseException:
            sock.close()
            raise
        return sock
    link = os.environ.get(LINK_ENV)
    if link:
        sock = through_link(link, name, timeout)
        try:
            if secret is not None:
                handshake(sock, secret, name)
        except BaseException:
            sock.close()
            raise
        return sock
    if secret is not None:
        sock = socket.create_connection((HOST, PORTS[name]), timeout=timeout)
        try:
            handshake(sock, secret, name)
        except BaseException:
            sock.close()
            raise
        return sock
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        sock.settimeout(timeout)
        sock.connect('\0' + name)
        if uid is not None:
            _, peer, _ = struct.unpack('3i', sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
            if peer != uid:
                raise PermissionError(refused)
    except BaseException:
        sock.close()
        raise
    return sock

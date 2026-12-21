# SPDX-License-Identifier: MIT
"""A reference Rungic Link client (docs/123): the computer's side, for tests and for debugging a phone.

  rungic-link-client info HOST[:PORT]
  rungic-link-client pair HOST[:PORT] [--name NAME] [--yes]
  rungic-link-client call HOST[:PORT] OP ['{"param": ...}']     one rl-ctl/1 request, e.g. device.status
  rungic-link-client events HOST[:PORT]                          print pushed events until Ctrl-C
  rungic-link-client rdp HOST[:PORT] [--local-port 3391]         a local port for an RDP client (rl-rdp/1)
  rungic-link-client audio HOST[:PORT] CALL_ID                   stdin PCM to the call, its PCM to stdout

Its own identity is in --identity (default ~/.config/rungic-link-client/: key.pem, cert.pem made with
the same openssl command as the phone's, phones.json with the paired phones' ids). Every connection
after pairing checks that the phone's certificate is the one paired with (§1). Not the desktop app:
no discovery, no address racing, no reconnect.
"""
import argparse
import base64
import json
import os
import secrets
import socket
import ssl
import sys
import threading
from pathlib import Path

if __package__ in (None, ''):                    # run as a file: python3 rungic_link/client.py
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = 'rungic_link'

from .identity import cert_id, ensure_identity, write_private_json          # noqa: E402
from .pairing import commitment, pair_code                                  # noqa: E402
from .protocol import ALPN_AUDIO, ALPN_CTL, ALPN_PAIR, ALPN_RDP, AUDIO_FORMAT, MAX_LINE, PORT, encode  # noqa: E402


class LinkFailure(Exception):
    """An error response (code, message) or a broken connection."""

    def __init__(self, code, message=''):
        super().__init__(f'{code}: {message}' if message else code)
        self.code, self.message = code, message


def address(text, default_port=PORT):
    host, _, port = text.rpartition(':') if text.count(':') == 1 else (text, None, None)
    return (host, int(port)) if port else (text, default_port)


class Connection:
    """One TLS connection with newline-framed JSON."""

    def __init__(self, sock):
        self.sock, self.buffer = sock, bytearray()
        self.phone_id = cert_id(sock.getpeercert(binary_form=True))

    def send(self, obj):
        self.sock.sendall(encode(obj))

    def receive(self):
        while b'\n' not in self.buffer:
            data = self.sock.recv(65536)
            if not data:
                raise LinkFailure('closed', 'the phone closed the connection')
            self.buffer += data
            if len(self.buffer) > MAX_LINE + 1 and b'\n' not in self.buffer:
                raise LinkFailure('invalid', 'line too long')
        line, _, rest = bytes(self.buffer).partition(b'\n')
        self.buffer = bytearray(rest)
        return json.loads(line)

    def take_rest(self):
        """Bytes received after the last line (the start of a raw stream)."""
        rest, self.buffer = bytes(self.buffer), bytearray()
        return rest

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


class Client:
    def __init__(self, identity=None, timeout=10.0):
        self.dir = Path(identity) if identity else Path.home() / '.config/rungic-link-client'
        self.identity = ensure_identity(self.dir)
        self.timeout = timeout

    @property
    def id(self):
        return self.identity.id

    # ---- paired phones -----------------------------------------------------------------------
    def phones(self):
        try:
            return json.loads((self.dir / 'phones.json').read_text()).get('phones', [])
        except (OSError, ValueError):
            return []

    def remember(self, phone_id, name, where):
        phones = [p for p in self.phones() if p['id'] != phone_id]
        phones.append({'id': phone_id, 'name': name, 'addresses': [f'{where[0]}:{where[1]}']})
        write_private_json(self.dir / 'phones.json', {'phones': phones})

    def phone_for(self, where):
        """The paired phone's id last seen at this address, or the only paired phone."""
        phones = self.phones()
        text = f'{where[0]}:{where[1]}'
        found = [p for p in phones if text in p.get('addresses', [])] or (phones if len(phones) == 1 else [])
        if not found:
            raise LinkFailure('not_paired', f'no phone paired at {text} (rungic-link-client pair {text})')
        return found[0]['id']

    # ---- connections -------------------------------------------------------------------------
    def connect(self, where, alpn, certificate=True, phone_id=None):
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.minimum_version = ssl.TLSVersion.TLSv1_3
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE          # the phone is checked by its id below, not by a CA
        context.set_alpn_protocols([alpn])
        if certificate:
            context.load_cert_chain(self.identity.cert, self.identity.key)
        raw = socket.create_connection(where, timeout=self.timeout)
        try:
            sock = context.wrap_socket(raw)
        except BaseException:
            raw.close()
            raise
        connection = Connection(sock)
        if phone_id and connection.phone_id != phone_id:
            connection.close()
            raise LinkFailure('wrong_phone', f'the phone at {where[0]} is {connection.phone_id[:16]}, not {phone_id[:16]}')
        return connection

    @staticmethod
    def answer(connection, request_id):
        """The response to request_id; pings answered, events skipped."""
        while True:
            frame = connection.receive()
            if frame.get('op') == 'ping' and 'id' not in frame:
                connection.send({'op': 'pong'})
                continue
            if 'event' in frame:
                continue
            if frame.get('id') == request_id or (frame.get('id') is None and frame.get('ok') is False):
                return frame           # the answer, or an error answering no request (a refused stream, §3)

    def request(self, connection, request_id, op, **params):
        connection.send({'id': request_id, 'op': op, **params})
        reply = self.answer(connection, request_id)
        if not reply.get('ok'):
            raise LinkFailure(reply['error']['code'], reply['error'].get('message', ''))
        return reply

    def info(self, where):
        connection = self.connect(where, ALPN_PAIR, certificate=False)
        try:
            return self.request(connection, 1, 'info')
        finally:
            connection.close()

    def pair(self, where, name, platform='linux', confirm=None):
        """§4 from the computer's side. `confirm(code, info)` is the computer user's “一致” (True)."""
        connection = self.connect(where, ALPN_PAIR, certificate=False)
        try:
            info = self.request(connection, 1, 'info')
            if connection.phone_id != info['phoneId']:
                raise LinkFailure('wrong_phone', 'phoneId differs from the certificate')
            n_m = secrets.token_bytes(32)
            begun = self.request(connection, 2, 'pair.begin', name=name, platform=platform,
                                 cert=base64.b64encode(self.identity.der).decode(), commit=commitment(n_m))
            n_p = bytes.fromhex(begun['nonce'])
            self.request(connection, 3, 'pair.reveal', nonce=n_m.hex())
            code = pair_code(bytes.fromhex(connection.phone_id), bytes.fromhex(self.id), n_p, n_m)
            if confirm is not None and not confirm(code, info):
                raise LinkFailure('rejected', 'not confirmed on this computer')
            done = self.request(connection, 4, 'pair.confirm')
            self.remember(connection.phone_id, info.get('name', ''), where)
            return {'phoneId': connection.phone_id, 'name': info.get('name'), 'code': code, 'grants': done['grants']}
        finally:
            connection.close()

    def control(self, where):
        """An rl-ctl/1 connection and its hello."""
        connection = self.connect(where, ALPN_CTL, phone_id=self.phone_for(where))
        hello = connection.receive()
        if hello.get('event') != 'hello':
            connection.close()
            error = hello.get('error') or {}
            raise LinkFailure(error.get('code', 'invalid'), error.get('message', 'no hello'))
        return connection, hello

    def stream(self, where, alpn, header):
        """An rl-audio/1 or rl-rdp/1 connection past its header's ok."""
        connection = self.connect(where, alpn, phone_id=self.phone_for(where))
        connection.send(header)
        reply = connection.receive()
        if not reply.get('ok'):
            connection.close()
            raise LinkFailure(reply['error']['code'], reply['error'].get('message', ''))
        return connection, reply


def pump(source, target, first=b''):
    try:
        if first:
            target.sendall(first)
        while True:
            data = source.recv(65536)
            if not data:
                break
            target.sendall(data)
    except OSError:
        pass
    finally:
        for s in (source, target):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def serve_rdp(client, where, local_port):
    """A loopback port whose every connection becomes one rl-rdp/1 stream (§7 step 4)."""
    server = socket.create_server(('127.0.0.1', local_port))
    print(json.dumps({'listening': f'127.0.0.1:{server.getsockname()[1]}'}), flush=True)
    while True:
        local, _ = server.accept()
        try:
            remote, _ = client.stream(where, ALPN_RDP, {'screen': 'desktop'})
        except (LinkFailure, OSError) as e:
            print(json.dumps({'error': str(e)}), file=sys.stderr, flush=True)
            local.close()
            continue
        remote.sock.settimeout(None)
        threading.Thread(target=pump, args=(local, remote.sock), daemon=True).start()
        threading.Thread(target=pump, args=(remote.sock, local, remote.take_rest()), daemon=True).start()


def main(argv=None):
    parser = argparse.ArgumentParser(prog='rungic-link-client', description='A Rungic Link test client (docs/123).')
    parser.add_argument('--identity', help='the client identity folder (default ~/.config/rungic-link-client)')
    commands = parser.add_subparsers(dest='command', required=True)
    for name in ('info', 'events'):
        commands.add_parser(name).add_argument('host')
    pairing = commands.add_parser('pair')
    pairing.add_argument('host')
    pairing.add_argument('--name', default=socket.gethostname())
    pairing.add_argument('--platform', default={'darwin': 'macos', 'win32': 'windows'}.get(sys.platform, 'linux'))
    pairing.add_argument('--yes', action='store_true', help='do not ask (the phone still asks)')
    call = commands.add_parser('call')
    call.add_argument('host')
    call.add_argument('op')
    call.add_argument('params', nargs='?', default='{}')
    rdp = commands.add_parser('rdp')
    rdp.add_argument('host')
    rdp.add_argument('--local-port', type=int, default=3391)
    audio = commands.add_parser('audio')
    audio.add_argument('host')
    audio.add_argument('call')
    args = parser.parse_args(argv)
    client = Client(args.identity)
    where = address(args.host)
    try:
        if args.command == 'info':
            print(json.dumps(client.info(where), ensure_ascii=False))
        elif args.command == 'pair':
            def confirm(code, info):
                print(f'手机：{info.get("name")}（{info["phoneId"][:16]}）\n配对码：{code[:3]} {code[3:]}', flush=True)
                if args.yes:
                    return True
                return input('与手机上显示的一致吗？[y/N] ').strip().lower() in ('y', 'yes')
            print(json.dumps(client.pair(where, args.name, args.platform, confirm), ensure_ascii=False))
        elif args.command == 'call':
            connection, _ = client.control(where)
            try:
                print(json.dumps(client.request(connection, 1, args.op, **json.loads(args.params)), ensure_ascii=False))
            finally:
                connection.close()
        elif args.command == 'events':
            connection, hello = client.control(where)
            connection.sock.settimeout(None)
            print(json.dumps(hello, ensure_ascii=False), flush=True)
            while True:
                frame = connection.receive()
                if frame.get('op') == 'ping':
                    connection.send({'op': 'pong'})
                    continue
                print(json.dumps(frame, ensure_ascii=False), flush=True)
        elif args.command == 'rdp':
            serve_rdp(client, where, args.local_port)
        elif args.command == 'audio':
            connection, reply = client.stream(where, ALPN_AUDIO, {'call': args.call, **AUDIO_FORMAT})
            connection.sock.settimeout(None)
            print(json.dumps(reply), file=sys.stderr, flush=True)
            out = os.fdopen(sys.stdout.fileno(), 'wb', closefd=False)
            rest = connection.take_rest()
            if rest:
                out.write(rest)

            def downlink():
                while data := connection.sock.recv(65536):
                    out.write(data)
                    out.flush()
            threading.Thread(target=downlink, daemon=True).start()
            while data := sys.stdin.buffer.read(960):
                connection.sock.sendall(data)
            connection.close()
    except (LinkFailure, OSError, ssl.SSLError) as e:
        print(json.dumps({'error': str(e)}, ensure_ascii=False), file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130
    return 0


if __name__ == '__main__':
    sys.exit(main())

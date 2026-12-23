# SPDX-License-Identifier: MIT
"""The phone gateway: one TLS 1.3 port, a connection's purpose chosen by ALPN (docs/123 §3).

  rl-pair/1   info and pairing (pairing.py); no client certificate
  rl-ctl/1    requests, responses and events (§5), for a paired computer
  rl-audio/1  one call's PCM, bridged to CallDaemon's `audio` (§6), with the `calls` grant
  rl-rdp/1    RDP bytes to the RemoteSurface Host on 127.0.0.1:3390 (§7), with the `desktop` grant
  rl-file/1   one file into or out of the phone's shared storage (§7a), with the `android` grant

The TLS context asks for a client certificate optionally and trusts exactly the paired computers'
certificates, so an unpaired certificate fails the handshake; it is rebuilt when the set of paired
certificates changes, and each accepted connection starts TLS with the context current then. After
the handshake a non-pairing connection must carry a paired certificate and the stream's grant;
grants are read again for every request, so a change applies at once.

A local control socket ($XDG_RUNTIME_DIR/rungic-link.sock, 0600, the same user only) serves the
phone's 连接电脑 page (pairing_page.py, through the Agent app's voice service) and the `rungic-link`
command: pairing mode with its Confirmer, the peer list, a computer's grants, forgetting a computer.

An iPhone that registered for push is pushed to through the relay while it is away (push.py,
docs/125): the call and SMS sources then run with no computer connected.

Logs carry operations and computer names, never message text, numbers' content beyond actions.log,
call audio, the RDP password or push tokens and keys; actions.log (§8) records sms.send and call.dial with time, computer and
number, and pairing, forgetting and remote-desktop sessions.
"""
import asyncio
import fcntl
import json
import logging
import os
import signal
import socket
import ssl
import struct
import termios
import time
from dataclasses import dataclass, field

from . import pairing
from .backends import (ANDROID_HOST, FILE_MAX, NO_VIEW, UNLOCK_KEYS, AndroidBackend, CallBackend, DesktopBackend,
                       DeviceBackend, SmsBackend, device_failure, number as sms_number, shared_path)
from .discovery import Advertiser
from .events import CallPoller, DevicePoller, ScreenWatcher, SmsPoller
from .identity import PeerStore, Paths, cert_id, ensure_identity, private_dir
from .push import RELAYED, Pusher, check_registration, relay_settings
from .protocol import (ALPN_AUDIO, ALPN_CTL, ALPN_FILE, ALPN_PAIR, ALPN_RDP, ALPNS, AUDIO_FORMAT, GRANTS, MAX_LINE, PORT,
                       STREAM_GRANT, FramingError, LinkError, check_request, encode, error, error_line,
                       grant_for, ok, read_frame)

log = logging.getLogger('rungic-link')
MODE_FILE = '/var/lib/rungic-host/network-mode'     # shared/platform/own-network.py
RDP_TARGET = ('127.0.0.1', 3390)
EVENT_GRANT = {'sms.received': 'sms', 'sms.sent': 'sms', 'call.state': 'calls', 'screens.state': 'android',
               'android.clipboard': 'android'}
CLIPBOARD_MAX = (1 << 18) - 14          # scrcpy's SET_CLIPBOARD text limit (UTF-8 bytes), docs/124 §7.3


def default_listen(mode_file=MODE_FILE):
    """§8: 47390 is not listened on outside the container. With its own network (docs/116) the
    container's interfaces are its own: all of them. Sharing Android's network, all interfaces would
    be the phone's: loopback only, until an address is configured."""
    try:
        with open(mode_file) as stream:
            mode = stream.read().strip()
    except OSError:
        mode = 'shared'
    return '0.0.0.0' if mode == 'own' else '127.0.0.1'


@dataclass
class Backends:
    device: object = field(default_factory=DeviceBackend)
    sms: object = field(default_factory=SmsBackend)
    calls: object = field(default_factory=CallBackend)
    desktop: object = field(default_factory=DesktopBackend)
    android: object = field(default_factory=AndroidBackend)


class Writer:
    """Frames to one connection, one at a time."""

    def __init__(self, writer):
        self.writer, self.lock, self.sent = writer, asyncio.Lock(), time.monotonic()

    async def __call__(self, obj):
        async with self.lock:
            self.writer.write(encode(obj))
            await self.writer.drain()
            self.sent = time.monotonic()

    def close(self):
        if not self.writer.is_closing():
            self.writer.close()


class Gateway:
    def __init__(self, paths=None, backends=None, *, name=None, host=None, port=PORT, rdp=RDP_TARGET,
                 android_rdp=ANDROID_HOST, sources=None, pair_timeout=pairing.TIMEOUT_S, ping_after=30.0, dead_after=90.0,
                 handshake_timeout=15.0, control=True, advertiser=None, push=None, push_client=None):
        self.paths = paths or Paths.from_env()
        self.backends = backends or Backends()
        self.identity = ensure_identity(self.paths.identity)
        self.store = PeerStore(self.paths.peers)
        self.name = name or socket.gethostname()
        self.host = host or default_listen()
        self.port, self.rdp, self.android_rdp = port, rdp, android_rdp
        self.pair_timeout, self.ping_after, self.dead_after = pair_timeout, ping_after, dead_after
        self.handshake_timeout, self.with_control = handshake_timeout, control
        self.lockout = pairing.Lockout()
        self.confirmer = None            # set while the phone is in pairing mode (“连接电脑”)
        self._pairing = None             # (computer id, supersede) of the pairing in progress
        self.sessions = set()            # rl-ctl sessions
        self.audio = set()               # AudioStats of the rl-audio relays now running
        self.audio_log_every = 30.0
        self.rdp_log_every = 10.0
        self.android_viewer = None       # the peer whose rl-rdp stream shows Android now (docs/124 §7.3)
        self.by_peer = {}                # peer id -> set of Writer (every stream), for forgetting
        self.sources = sources if sources is not None else [
            SmsPoller(self.backends.sms), CallPoller(self.backends.calls), DevicePoller(self.backends.device),
            ScreenWatcher(self.backends.desktop)]
        self.source_tasks = {}           # source -> its task (refresh_sources)
        self.closing = False
        self.pusher = Pusher(self, push, client=push_client)     # docs/125; push=None: off
        self.advertiser = advertiser or Advertiser()          # NSD through the app (§2, discovery.py)
        self._context = self._trust = None
        self.server = self.control_server = None

    # ---- TLS ---------------------------------------------------------------------------------
    def ssl_context(self):
        trust, bundle = self.store.trust()
        if self._context is None or trust != self._trust:
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.minimum_version = ssl.TLSVersion.TLSv1_3
            context.load_cert_chain(self.identity.cert, self.identity.key)
            context.verify_mode = ssl.CERT_OPTIONAL
            if bundle:
                context.load_verify_locations(cadata=bundle)
            context.set_alpn_protocols(list(ALPNS))
            self._context, self._trust = context, trust
        return self._context

    async def start(self):
        self.ssl_context()
        self.server = await asyncio.start_server(self.accept, self.host, self.port, limit=MAX_LINE + 2)
        self.port = self.server.sockets[0].getsockname()[1]
        if self.with_control:
            await self.start_control()
        log.info('listening on %s:%d as %s (%s)', self.host, self.port, self.name, self.identity.id[:16])
        self.advertiser.start(self.name, self.port, self.phone_id, self.host)
        self.refresh_sources()

    async def close(self):
        self.closing = True              # connections closing below must not restart the sources
        await self.advertiser.stop()
        for task in self.source_tasks.values():
            task.cancel()
        self.source_tasks = {}
        for task in list(self.pusher.tasks):
            task.cancel()
        for server in (self.server, self.control_server):
            if server:
                server.close()
        for writers in list(self.by_peer.values()):
            for w in list(writers):
                w.close()
        if self.control_server:
            try:
                self.paths.control.unlink()
            except OSError:
                pass

    async def accept(self, reader, writer):
        set_tcp_nodelay(writer)
        source = (writer.get_extra_info('peername') or ('?',))[0]
        try:
            await writer.start_tls(self.ssl_context(), ssl_handshake_timeout=self.handshake_timeout)
        except (ssl.SSLError, OSError, asyncio.TimeoutError, ConnectionError) as e:
            # An unpaired certificate ends here (§3): it is not one of the trust anchors.
            log.info('handshake from %s refused: %s', source, getattr(e, 'reason', None) or e.__class__.__name__)
            writer.close()
            return
        tls = writer.get_extra_info('ssl_object')
        alpn, der = tls.selected_alpn_protocol(), tls.getpeercert(binary_form=True)
        write = Writer(writer)
        peer_id = None
        try:
            if alpn == ALPN_PAIR:
                await pairing.serve(self, reader, write, source)
                return
            if alpn not in (ALPN_CTL, ALPN_AUDIO, ALPN_RDP, ALPN_FILE):
                await write(error_line('invalid', 'no supported ALPN protocol'))
                return
            peer = self.store.get(cert_id(der)) if der else None
            if peer is None:
                await write(error_line('not_paired', 'this computer is not paired'))
                return
            peer_id = peer['id']
            grant = STREAM_GRANT.get(alpn)
            if grant and grant not in peer['grants']:
                await write(error_line('not_granted', f'{grant} is not allowed for this computer'))
                return
            self.store.touch(peer_id, source)
            self.by_peer.setdefault(peer_id, set()).add(write)
            log.info('%s from %s (%s)', alpn, peer['name'], source)
            if alpn == ALPN_CTL:
                await CtlSession(self, peer_id, reader, write).run()
            elif alpn == ALPN_AUDIO:
                await self.serve_audio(reader, write)
            elif alpn == ALPN_FILE:
                await self.serve_file(reader, write, peer_id)
            else:
                await self.serve_rdp(reader, write, peer_id)
        except (ConnectionError, ssl.SSLError, OSError, asyncio.IncompleteReadError):
            pass
        finally:
            if peer_id:
                self.by_peer.get(peer_id, set()).discard(write)
            write.close()

    # ---- pairing (pairing.serve's gateway) ---------------------------------------------------
    @property
    def phone_id(self):
        return self.identity.id

    def pairing_claim(self, computer_id, supersede):
        """One pairing at a time (§4): the claim, or None while another computer pairs. A newer
        attempt of the computer already pairing takes the claim over and supersede()s the older one
        (whose connection may be dead without our knowing)."""
        held = self._pairing
        if held is not None:
            if held[0] != computer_id:
                return None
            held[1]()
        self._pairing = claim = (computer_id, supersede)
        return claim

    def pairing_release(self, claim):
        if self._pairing is claim:           # not the newer attempt's claim, after a supersede
            self._pairing = None

    def paired(self, der, name, platform, grants):
        peer = self.store.add(der, name, platform, grants)
        self.action(peer, 'pair', grants=grants)
        log.info('paired %s (%s) with %s', name, peer['id'][:16], ','.join(grants))
        return peer

    def forget(self, peer_id, by='phone'):
        """Remove a computer and cut every connection of it at once (§4 移除)."""
        peer = self.store.remove(peer_id)
        if peer:
            self.action(peer, 'forget', by=by)
            log.info('forgot %s (%s)', peer['name'], peer_id[:16])
            if peer.get('push'):                 # the relay forgets its tokens too (docs/125 §4)
                self.pusher.spawn(self.pusher.unregister(peer_id, peer['name']))
                self.refresh_sources()
        for w in list(self.by_peer.pop(peer_id, ())):
            w.close()
        return peer

    def grant(self, prefix, grant, allow):
        """The phone allows or stops one grant for a paired computer (`rungic-link allow/deny`); its
        next request already sees it. Stopping one cuts the computer's open connections (it reconnects
        with what is left), so no stream started under the grant goes on."""
        if grant not in GRANTS:
            raise LinkError('invalid', f'grant must be one of {", ".join(GRANTS)}')
        found = self.store.find(prefix)
        if not found:
            raise LinkError('not_found', 'no paired computer with that id')
        if len(found) > 1:
            raise LinkError('invalid', 'the id prefix matches several computers')
        peer = found[0]
        grants = [g for g in GRANTS if g in peer['grants'] or (allow and g == grant)]
        if not allow and grant in grants:
            grants.remove(grant)
            for w in list(self.by_peer.get(peer['id'], ())):
                w.close()
        self.store.set_grants(peer['id'], grants)
        self.action(peer, 'grant', grant=grant, allow=allow)
        log.info('%s %s for %s (%s)', 'allowed' if allow else 'stopped', grant, peer['name'], peer['id'][:16])
        return self.store.get(peer['id'])

    def action(self, peer, action, **fields):
        """actions.log (§8): never message text, audio or passwords."""
        private_dir(self.paths.state)
        line = json.dumps({'time': time.strftime('%Y-%m-%dT%H:%M:%S%z'), 'computer': peer.get('name'),
                           'id': peer.get('id', '')[:16], 'action': action, **fields}, ensure_ascii=False)
        fd = os.open(self.paths.actions, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
        with os.fdopen(fd, 'a') as stream:
            stream.write(line + '\n')

    # ---- events ------------------------------------------------------------------------------
    def attach(self, session):
        self.sessions.add(session)
        self.refresh_sources()

    def detach(self, session):
        self.sessions.discard(session)
        self.refresh_sources()

    def refresh_sources(self):
        """The event sources run while a computer is connected. The call and SMS ones also run while
        an iPhone is registered for push (docs/125), so a call or a text reaches it while it is away."""
        if self.closing:
            wanted = []
        elif self.sessions:
            wanted = list(self.sources)
        elif self.pusher.wanted():
            wanted = [s for s in self.sources if isinstance(s, (SmsPoller, CallPoller))]
        else:
            wanted = []
        for source in list(self.source_tasks):
            if source not in wanted:
                self.source_tasks.pop(source).cancel()
        for source in wanted:
            if source not in self.source_tasks:
                self.source_tasks[source] = asyncio.ensure_future(source.run(self.broadcast))

    def reachable(self, peer_id):
        """A live control connection of this computer that is not away (an iPhone in the background)."""
        return any(s.peer_id == peer_id and not s.away for s in self.sessions)

    def broadcast(self, event):
        for session in list(self.sessions):
            session.push(event)
        self.pusher.offer(event)

    def push_to(self, peer_id, event):
        """An event for one computer's control connections only (the Android viewer's clipboard)."""
        for session in list(self.sessions):
            if session.peer_id == peer_id:
                session.push(event)

    async def follow_clipboard(self, peer_id):
        """While `peer_id` views Android: the phone's clipboard changes as `android.clipboard` to it alone."""
        try:
            async for text in self.backends.android.watch():
                if self.android_viewer == peer_id:
                    self.push_to(peer_id, {'event': 'android.clipboard', 'text': text})
        except (OSError, ValueError) as e:
            log.info('android clipboard not followed: %s', e.__class__.__name__)

    # ---- streams -----------------------------------------------------------------------------
    async def header(self, reader, write):
        try:
            frame = await asyncio.wait_for(read_frame(reader), 15)
        except FramingError as e:
            await write(error_line('invalid', str(e)))
            return None
        except asyncio.TimeoutError:
            await write(error_line('invalid', 'no stream header'))
            return None
        if frame is None:
            return None
        return frame

    async def serve_audio(self, reader, write):
        """§6: the header, CallDaemon's audio handshake, then raw PCM both ways until either side ends
        (the call ending ends CallDaemon's side)."""
        frame = await self.header(reader, write)
        if frame is None:
            return
        call = frame.get('call')
        if not isinstance(call, str) or not call:
            await write(error_line('invalid', 'call must be a call id'))
            return
        if any(frame.get(k, v) != v for k, v in AUDIO_FORMAT.items()):
            await write(error_line('invalid', 'only s16le, 24000 Hz, 1 channel'))
            return
        try:
            sock = await asyncio.to_thread(self.backends.calls.open_audio, call)
        except LinkError as e:
            await write(error_line(e.code, e.message))
            return
        try:
            phone_reader, phone_writer = await asyncio.open_unix_connection(sock=sock)
        except BaseException:
            sock.close()
            raise
        await write({'ok': True, **AUDIO_FORMAT})
        stats = AudioStats(call, write.writer, phone_writer)
        self.audio.add(stats)
        reporter = asyncio.ensure_future(stats.report(self.audio_log_every))
        try:
            await relay(reader, write.writer, phone_reader, phone_writer, counts=stats.counts)
        finally:
            reporter.cancel()
            self.audio.discard(stats)
            log.info('rl-audio ended: %s', json.dumps(stats.snapshot()))

    async def serve_rdp(self, reader, write, peer_id=None):
        """§7: the header, a connection to the Host, then bytes both ways. `{"screen":"android"}`
        (docs/124) needs the `android` grant; a scrcpy server is started for each such stream (the
        header's `profile`, lan or mesh) and the stream goes to the Android screen's Host."""
        frame = await self.header(reader, write)
        if frame is None:
            return
        screen = frame.get('screen', 'desktop')
        if screen not in ('desktop', 'android'):
            await write(error_line('not_found', 'only the screens "desktop" and "android"'))
            return
        if screen == 'android':
            peer = self.store.get(peer_id) if peer_id else None
            if peer is None or 'android' not in peer['grants']:
                await write(error_line('not_granted', 'android is not allowed for this computer'))
                return
            try:
                await asyncio.to_thread(self.backends.desktop.start_android, frame.get('profile', 'lan'))
            except LinkError as e:
                await write(error_line(e.code, e.message))
                return
            self.action(peer, 'android.view')
        target = self.rdp if screen == 'desktop' else self.android_rdp
        try:
            host_reader, host_writer = await asyncio.wait_for(asyncio.open_connection(*target), 5)
            set_tcp_nodelay(host_writer)
        except (OSError, asyncio.TimeoutError):
            await write(error_line('unavailable', f'the RDP host does not answer on {target[0]}:{target[1]}'))
            return
        await write({'ok': True})
        # Android's own screen stays on through the viewer's input (scrcpy injects it as Android's).
        screen_on = clipboard = None
        if screen == 'desktop':
            screen_on = await asyncio.to_thread(self.backends.desktop.keep_screen_on)
        else:
            # One viewer at a time (screen-start stopped any other): its clipboard, rotation (docs/124 §7.3).
            self.android_viewer = peer_id
            clipboard = asyncio.ensure_future(self.follow_clipboard(peer_id))
        counts = {'up': 0, 'down': 0}
        reporter = asyncio.ensure_future(report_relay(f'rl-rdp {screen}', counts, self.rdp_log_every))
        try:
            await relay(reader, write.writer, host_reader, host_writer, counts=counts)
        finally:
            reporter.cancel()
            log.info('rl-rdp %s ended: up %d B, down %d B', screen, counts['up'], counts['down'])
            if screen_on is not None:
                await asyncio.to_thread(release, screen_on)
            if clipboard is not None:
                clipboard.cancel()
                if self.android_viewer == peer_id:
                    self.android_viewer = None

    async def serve_file(self, reader, write, peer_id):
        """§7a: one push (into Download, or an APK installed) or one pull, through the device backend.
        actions.log gets the direction, target and size: never a file name or path."""
        frame = await self.header(reader, write)
        if frame is None:
            return
        peer = self.store.get(peer_id)
        android = self.backends.android
        try:
            if frame.get('op') == 'push':
                name, size, target = frame.get('name'), frame.get('size'), frame.get('target', 'download')
                if not isinstance(name, str) or not name.strip() or len(name.encode()) > 255 or '\0' in name:
                    raise LinkError('invalid', 'name must be a file name')
                if type(size) is not int or not 0 <= size <= FILE_MAX:
                    raise LinkError('invalid', f'size must be an integer from 0 to {FILE_MAX}')
                if target not in ('download', 'install'):
                    raise LinkError('invalid', 'target must be "download" or "install"')
                if target == 'install' and not name.lower().endswith('.apk'):
                    raise LinkError('invalid', 'only an .apk can be installed')
                sock = await asyncio.to_thread(android.open_write, name, size, target)
                self.action(peer, 'android.push', target=target, size=size)
                await self.push_file(reader, write, sock, size, target)
            elif frame.get('op') == 'pull':
                header, sock = await asyncio.to_thread(android.open_read, frame.get('path'))
                self.action(peer, 'android.pull', size=header['size'])
                await self.pull_file(write, sock, header)
            else:
                raise LinkError('invalid', 'op must be "push" or "pull"')
        except LinkError as e:
            await write(error_line(e.code, e.message))

    async def push_file(self, reader, write, sock, size, target):
        try:
            phone_reader, phone_writer = await asyncio.open_unix_connection(sock=sock)
        except BaseException:
            sock.close()
            raise
        try:
            await write({'ok': True})
            left = size
            while left:
                data = await reader.read(min(left, 1 << 16))
                if not data:              # the computer stopped early: the phone drops the partial file
                    return
                phone_writer.write(data)
                await phone_writer.drain()
                left -= len(data)
            line = await phone_reader.readline()
            try:
                result = json.loads(line) if line else {'error': 'the phone closed the connection'}
            except ValueError:
                result = {'error': 'the phone answered something else'}
            if not isinstance(result, dict) or result.get('ok') is not True:
                failure = device_failure(result if isinstance(result, dict) else {'error': result})
                await write(error_line(failure.code, failure.message))
                return
            out = {'ok': True, 'target': target}
            for key in ('path', 'message'):
                if isinstance(result.get(key), str):
                    out[key] = result[key]
            await write(out)
        finally:
            phone_writer.close()

    async def pull_file(self, write, sock, header):
        try:
            phone_reader, phone_writer = await asyncio.open_unix_connection(sock=sock)
        except BaseException:
            sock.close()
            raise
        try:
            await write({'ok': True, 'name': header['name'], 'size': header['size']})
            left = header['size']
            while left:
                data = await phone_reader.read(min(left, 1 << 16))
                if not data:              # the phone stopped early: the computer sees a short file and fails
                    return
                write.writer.write(data)
                await write.writer.drain()
                left -= len(data)
        finally:
            phone_writer.close()

    # ---- the local control socket ------------------------------------------------------------
    async def start_control(self):
        path = self.paths.control
        path.parent.mkdir(parents=True, exist_ok=True)
        try:
            path.unlink()
        except FileNotFoundError:
            pass
        old = os.umask(0o077)
        try:
            self.control_server = await asyncio.start_unix_server(self.control, str(path))
        finally:
            os.umask(old)
        os.chmod(path, 0o600)

    async def control(self, reader, writer):
        sock = writer.get_extra_info('socket')
        _, uid, _ = struct.unpack('3i', sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
        if uid != os.getuid():
            writer.close()
            return
        write = Writer(writer)
        confirmer = None
        try:
            while True:
                try:
                    frame = await read_frame(reader)
                except FramingError as e:
                    await write(error(None, 'invalid', str(e)))
                    if e.fatal:
                        return
                    continue
                if frame is None:
                    return
                request_id = frame.get('id')
                op = frame.get('op')
                try:
                    if op == 'status':
                        await write(ok(request_id, name=self.name, phoneId=self.phone_id, host=self.host, port=self.port,
                                       pairing=self.confirmer is not None, connected=len(self.sessions),
                                       audio=[a.snapshot() for a in self.audio]))
                    elif op == 'peers':
                        await write(ok(request_id, peers=[dict(shown_peer(p), online=self.reachable(p['id']))
                                                          for p in self.store.all()]))
                    elif op == 'forget':
                        found = self.store.find(str(frame.get('peer') or ''))
                        if not found:
                            raise LinkError('not_found', 'no paired computer with that id')
                        if len(found) > 1:
                            raise LinkError('invalid', 'the id prefix matches several computers')
                        self.forget(found[0]['id'], by='phone')
                        await write(ok(request_id, forgot={k: found[0][k] for k in ('id', 'name')}))
                    elif op == 'grant':
                        peer = self.grant(str(frame.get('peer') or ''), frame.get('grant'), frame.get('allow') is True)
                        await write(ok(request_id, peer={k: peer[k] for k in ('id', 'name', 'grants')}))
                    elif op == 'pair':
                        if self.confirmer is not None and self.confirmer is not confirmer:
                            raise LinkError('busy', 'another pairing prompt is open')
                        confirmer = self.confirmer = ControlConfirmer(write)
                        await write(ok(request_id, name=self.name, phoneId=self.phone_id, port=self.port))
                    elif op == 'confirm' and confirmer is not None:
                        if not confirmer.answer(frame.get('request'), frame.get('accept') is True, frame.get('grants')):
                            # Answered too late: that computer left, timed out or started again.
                            await write({'event': 'gone', 'request': frame.get('request')})
                    else:
                        raise LinkError('invalid', f'unknown control op {op!r}')
                except LinkError as e:
                    await write(error(request_id, e.code, e.message))
        except (ConnectionError, OSError):
            pass
        finally:
            if confirmer is not None:
                if self.confirmer is confirmer:
                    self.confirmer = None
                confirmer.close()
            write.close()


def shown_peer(peer):
    """A peers.json entry for the local command: not the certificate, and of a push registration only
    which kinds it has (never the tokens or the sealing key)."""
    shown = {k: v for k, v in peer.items() if k not in ('cert', 'push')}
    if peer.get('push'):
        shown['push'] = {'voip': bool(peer['push'].get('voipToken')), 'alert': bool(peer['push'].get('alertToken')),
                         'environment': peer['push'].get('environment'), 'relayed': bool(peer['push'].get('relayed'))}
        if peer['push'].get('fcmToken'):                 # an Android device
            shown['push']['fcm'] = True
    return shown


def release(holder):
    """Let go of what DesktopBackend.keep_screen_on gave; a failure only goes to the log."""
    try:
        holder.release()
    except Exception as e:
        log.warning('rl-rdp: the screen-on lease was not released: %s', e.__class__.__name__)


def set_tcp_nodelay(writer):
    sock = writer.get_extra_info('socket')
    if sock is not None and sock.family in (socket.AF_INET, socket.AF_INET6):
        try:
            sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except OSError:
            pass


def kernel_queue(writer, request):
    """Bytes the kernel holds for a stream's socket: FIONREAD (received, not yet read) or TIOCOUTQ
    (sent, not yet taken: for TCP unacknowledged and unsent bytes; for a unix socket an upper bound,
    as it counts buffer overhead too). None when the socket cannot say."""
    sock = writer.get_extra_info('socket')
    try:
        return struct.unpack('i', fcntl.ioctl(sock.fileno(), request, b'\0' * 4))[0]
    except (AttributeError, OSError, ValueError):
        return None


class AudioStats:
    """One rl-audio relay's counters (docs/123 通话延迟), for `rungic-link status` and the log:
    bytes each way and, at the moment asked, what waits at this hop. `up` is computer → phone (the
    call's uplink), `down` phone → computer. Bytes are 24 kHz s16le mono: 48 a millisecond."""

    def __init__(self, call, computer, phone):
        self.call, self.computer, self.phone = call, computer, phone
        self.started = time.monotonic()
        self.counts = {'up': 0, 'down': 0}

    @staticmethod
    def buffered(writer):
        transport = writer.transport
        return transport.get_write_buffer_size() if not transport.is_closing() else None

    def snapshot(self):
        return {'call': self.call, 'seconds': round(time.monotonic() - self.started, 3),
                'upBytes': self.counts['up'], 'downBytes': self.counts['down'],
                # waiting here: in the kernel from the computer (TLS records), in asyncio for the
                # phone, and in the unix socket to CallDaemon (or the own-network relay)
                'upTcpUnread': kernel_queue(self.computer, termios.FIONREAD),
                'upBuffered': self.buffered(self.phone),
                'upSocketQueued': kernel_queue(self.phone, termios.TIOCOUTQ),
                'downSocketUnread': kernel_queue(self.phone, termios.FIONREAD),
                'downBuffered': self.buffered(self.computer),
                'downTcpQueued': kernel_queue(self.computer, termios.TIOCOUTQ)}

    async def report(self, every):
        while True:
            await asyncio.sleep(every)
            log.info('rl-audio: %s', json.dumps(self.snapshot()))


async def report_relay(name, counts, every):
    """Every [every] s while a relay runs: the bytes it passed each way in that time (up: computer to
    host, down: back), also when nothing moved: a stalled direction shows as 0. Counts only."""
    last = dict(counts)
    while True:
        await asyncio.sleep(every)
        now = dict(counts)
        log.info('%s: up %d B, down %d B in %.0f s', name, now['up'] - last['up'], now['down'] - last['down'], every)
        last = now


async def relay(a_reader, a_writer, b_reader, b_writer, chunk=65536, counts=None):
    """Bytes both ways until either side ends; then both close. With [counts], the bytes passed a → b
    add to counts['up'], b → a to counts['down']."""
    async def pipe(source, target, key):
        while True:
            data = await source.read(chunk)
            if not data:
                return
            target.write(data)
            if counts is not None:
                counts[key] += len(data)
            await target.drain()
    tasks = [asyncio.ensure_future(pipe(a_reader, b_writer, 'up')), asyncio.ensure_future(pipe(b_reader, a_writer, 'down'))]
    try:
        await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    finally:
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        for w in (a_writer, b_writer):
            if not w.is_closing():
                w.close()


class ControlConfirmer(pairing.Confirmer):
    """Whoever holds pairing mode on the control socket (the 连接电脑 page, `rungic-link pair`) as
    the phone's confirmation UI: the request goes to it as an event, its answer comes back as
    `confirm`. Its going away is “不一致”. Every event names its request number, so the UI can tell
    a `failed` apart from the request it is asking about; a `failed` says why (pairing.ENDINGS); an
    answer to a request no longer pending is told `gone`."""

    def __init__(self, write):
        self.write, self.pending, self.counter = write, {}, 0
        self.numbers = {}            # id(PairingRequest) -> its number, until finished()

    async def confirm(self, request):
        self.counter += 1
        number_ = self.counter
        self.numbers[id(request)] = number_   # pairing.serve holds the request until finished()
        future = asyncio.get_running_loop().create_future()
        self.pending[number_] = (future, request)
        try:
            await self.write({'event': 'confirm', 'request': number_, 'name': request.name, 'platform': request.platform,
                              'computerId': request.computer_id, 'code': request.code, 'grants': list(request.grants)})
            return await future
        except (ConnectionError, OSError):
            return None
        finally:
            self.pending.pop(number_, None)

    def answer(self, number_, accept, grants):
        """False: request `number_` is not waiting for an answer (any more)."""
        known = isinstance(number_, int) and not isinstance(number_, bool)
        future, request = self.pending.get(number_, (None, None)) if known else (None, None)
        if future is None or future.done():
            return False
        chosen = [g for g in request.grants if grants is None or g in grants]
        future.set_result(chosen if accept else None)
        return True

    def finished(self, request, paired, reason=None):
        number_ = self.numbers.pop(id(request), None)    # None: ended before it was ever shown

        async def tell():
            told = {'event': 'paired' if paired else 'failed', 'request': number_, 'name': request.name,
                    'computerId': request.computer_id}
            if not paired and reason:
                told['reason'] = reason
            try:
                await self.write(told)
            except (ConnectionError, OSError):
                pass
        asyncio.ensure_future(tell())

    def close(self):
        for future, _ in list(self.pending.values()):
            if not future.done():
                future.set_result(None)


class CtlSession:
    """One rl-ctl/1 connection (§5): hello, then requests answered concurrently, events pushed,
    ping/pong, and the connection dropped after `dead_after` seconds without data."""

    def __init__(self, gateway, peer_id, reader, write):
        self.gateway, self.peer_id, self.reader, self.write = gateway, peer_id, reader, write
        self.received = time.monotonic()
        self.away = False                # an iPhone in the background: pushed to although connected
        self.tasks = set()
        self.handlers = {
            'device.status': self.device_status,
            'sms.threads': self.sms_threads, 'sms.list': self.sms_list, 'sms.send': self.sms_send,
            'sms.read': self.sms_read,
            'call.status': self.call_status, 'call.dial': self.call_dial, 'call.answer': self.call_answer,
            'call.hangup': self.call_hangup, 'call.dtmf': self.call_dtmf, 'call.mute': self.call_mute,
            'desktop.screens': self.desktop_screens, 'desktop.session': self.desktop_session,
            'desktop.unlock': self.desktop_unlock, 'android.wake': self.android_wake,
            'android.rotate': self.android_rotate, 'android.clipboard.set': self.android_clipboard_set,
            'android.files.list': self.android_files_list,
            'peer.forget': self.peer_forget,
            'push.register': self.push_register, 'push.unregister': self.push_unregister,
            'push.away': self.push_away,
        }

    @property
    def peer(self):
        return self.gateway.store.get(self.peer_id)

    async def run(self):
        peer = self.peer
        try:
            device = await asyncio.to_thread(self.gateway.backends.device.status)
        except LinkError:
            device = {}
        await self.write({'event': 'hello', 'v': 1, 'name': self.gateway.name, 'port': self.gateway.port,
                          'grants': peer['grants'], 'device': device})
        self.gateway.attach(self)
        heartbeat = asyncio.ensure_future(self.heartbeat())
        try:
            while True:
                try:
                    frame = await read_frame(self.reader)
                except FramingError as e:
                    await self.write(error(None, 'invalid', str(e)))
                    if e.fatal:
                        return
                    self.received = time.monotonic()
                    continue
                if frame is None:
                    return
                self.received = time.monotonic()
                self.dispatch(frame)
        finally:
            heartbeat.cancel()
            self.gateway.detach(self)
            for task in list(self.tasks):
                task.cancel()

    async def heartbeat(self):
        pinged = 0.0
        while True:
            await asyncio.sleep(min(1.0, self.gateway.ping_after / 4))
            idle = time.monotonic() - self.received
            if idle >= self.gateway.dead_after:
                log.info('%s: no data for %d s, closing', self.peer_id[:16], idle)
                self.write.close()
                return
            if idle >= self.gateway.ping_after and pinged < self.received:
                pinged = time.monotonic()
                self.spawn(self.write({'op': 'ping'}))

    def spawn(self, coroutine):
        task = asyncio.ensure_future(coroutine)
        self.tasks.add(task)
        task.add_done_callback(self.done)

    def done(self, task):
        self.tasks.discard(task)
        if not task.cancelled() and isinstance(task.exception(), (ConnectionError, OSError)):
            self.write.close()

    def push(self, event):
        peer = self.peer
        grant = EVENT_GRANT.get(event.get('event'))
        if peer is not None and (grant is None or grant in peer['grants']):
            self.spawn(self.write(event))

    def dispatch(self, frame):
        if 'id' not in frame and frame.get('op') == 'ping':
            self.spawn(self.write({'op': 'pong'}))
            return
        if 'id' not in frame and frame.get('op') == 'pong':
            return
        if 'id' not in frame and frame.get('op') == 'peer.forget':
            self.gateway.forget(self.peer_id, by='computer')
            return
        try:
            request_id, op = check_request(frame)
        except LinkError as e:
            request_id = frame.get('id') if isinstance(frame.get('id'), int) and not isinstance(frame.get('id'), bool) else None
            self.spawn(self.write(error(request_id, e.code, e.message)))
            return
        self.spawn(self.respond(request_id, op, frame))

    async def respond(self, request_id, op, frame):
        try:
            peer = self.peer
            if peer is None:
                await self.write(error(request_id, 'not_paired', 'this computer is no longer paired'))
                self.write.close()
                return
            handler = self.handlers.get(op)
            if handler is None:
                raise LinkError('invalid', f'unknown op {op!r}')
            grant = grant_for(op)
            if grant and grant not in peer['grants']:
                raise LinkError('not_granted', f'{grant} is not allowed for this computer')
            result = await handler(frame, peer)
            await self.write(ok(request_id, **result))
            if op == 'peer.forget':        # answered first, then the connections are cut
                self.gateway.forget(self.peer_id, by='computer')
        except LinkError as e:
            await self.write(error(request_id, e.code, e.message, e.reason))
        except (ConnectionError, OSError):
            raise
        except Exception as e:
            log.warning('%s failed: %s', op, e.__class__.__name__)      # never the parameters: they may be texts
            await self.write(error(request_id, 'failed', e.__class__.__name__))

    # ---- handlers: (frame, peer) -> result fields ---------------------------------------------
    @staticmethod
    def integer(frame, key, default=None, low=None, high=None):
        value = frame.get(key, default)
        if value is None:
            return None
        if not isinstance(value, int) or isinstance(value, bool) or (low is not None and value < low) \
                or (high is not None and value > high):
            raise LinkError('invalid', f'{key} must be an integer' + (f' from {low} to {high}' if high else ''))
        return value

    @staticmethod
    def text(frame, key, required=True, longest=1000):
        value = frame.get(key)
        if value is None and not required:
            return None
        if not isinstance(value, str) or not value or len(value) > longest:
            raise LinkError('invalid', f'{key} must be a non-empty string')
        return value

    def broadcast(self, events):
        for event in events:
            self.gateway.broadcast(event)

    async def device_status(self, frame, peer):
        return await asyncio.to_thread(self.gateway.backends.device.status)

    async def sms_threads(self, frame, peer):
        limit = self.integer(frame, 'limit', 50, 1, 100)
        before = self.integer(frame, 'before', None, 0)
        return await asyncio.to_thread(self.gateway.backends.sms.threads, limit, before)

    async def sms_list(self, frame, peer):
        address = self.text(frame, 'address', longest=64)
        before = self.integer(frame, 'before', None, 0)
        limit = self.integer(frame, 'limit', 50, 1, 100)
        return await asyncio.to_thread(self.gateway.backends.sms.conversation, address, before, limit)

    async def sms_read(self, frame, peer):
        ids = frame.get('ids')
        if not isinstance(ids, list) or not 1 <= len(ids) <= 100 or \
                not all(isinstance(i, int) and not isinstance(i, bool) and i >= 0 for i in ids):
            raise LinkError('invalid', 'ids must be 1 to 100 message ids')
        return await asyncio.to_thread(self.gateway.backends.sms.read, ids)

    async def sms_send(self, frame, peer):
        to = self.text(frame, 'to', longest=32)
        text = self.text(frame, 'text', longest=4000)          # the bridge enforces its 1000 characters
        subscription = self.integer(frame, 'subscription', None)
        self.gateway.action(peer, 'sms.send', to=to)
        return await asyncio.to_thread(self.gateway.backends.sms.send, to, text, subscription)

    async def call_status(self, frame, peer):
        result, events = await asyncio.to_thread(self.gateway.backends.calls.status)
        self.broadcast(events)
        return result

    async def call_dial(self, frame, peer):
        number_ = self.text(frame, 'number', longest=32)
        account = self.text(frame, 'account', required=False, longest=200)
        number_ = sms_number(number_)
        if number_ is None:
            raise LinkError('invalid', 'number must be a phone number')
        self.gateway.action(peer, 'call.dial', number=number_)
        result, events = await asyncio.to_thread(self.gateway.backends.calls.dial, number_, account)
        self.broadcast(events)
        return result

    async def call_answer(self, frame, peer):
        return await asyncio.to_thread(self.gateway.backends.calls.act, 'answer', self.text(frame, 'call', longest=200))

    async def call_hangup(self, frame, peer):
        return await asyncio.to_thread(self.gateway.backends.calls.act, 'hangup', self.text(frame, 'call', longest=200))

    async def call_dtmf(self, frame, peer):
        call = self.text(frame, 'call', longest=200)
        digit = frame.get('digit')
        if not isinstance(digit, str) or len(digit) != 1 or digit not in '0123456789*#':
            raise LinkError('invalid', 'digit must be one of 0-9, * and #')
        return await asyncio.to_thread(self.gateway.backends.calls.act, 'dtmf', call, digit=digit)

    async def call_mute(self, frame, peer):
        # InCallBridge has `mute`, but only root reaches it, and CallDaemon does not forward it.
        raise LinkError('unavailable', 'muting is not available from Linux yet')

    async def desktop_screens(self, frame, peer):
        return await asyncio.to_thread(self.gateway.backends.desktop.screens, peer['grants'])

    async def desktop_session(self, frame, peer):
        screen = frame.get('screen', 'desktop')
        if not isinstance(screen, str):
            raise LinkError('invalid', 'screen must be a string')
        if screen == 'android' and 'android' not in peer['grants']:
            raise LinkError('not_granted', 'android is not allowed for this computer')
        profile = frame.get('profile', 'lan')
        if not isinstance(profile, str):
            raise LinkError('invalid', 'profile must be a string')
        result = await asyncio.to_thread(self.gateway.backends.desktop.session, screen, profile)
        self.gateway.action(peer, 'desktop.session', screen=screen)
        return result

    async def android_wake(self, frame, peer):
        """docs/124: wake Android's screen without opening it (the asleep card's button)."""
        result = await asyncio.to_thread(self.gateway.backends.desktop.android_wake)
        self.gateway.action(peer, 'android.wake')
        return result

    def viewing(self):
        """android.rotate and android.clipboard.set: only for the computer viewing Android now."""
        if self.gateway.android_viewer != self.peer_id:
            raise LinkError('unavailable', NO_VIEW)

    async def android_rotate(self, frame, peer):
        """docs/124 §7.1: scrcpy's ROTATE_DEVICE (portrait <-> landscape)."""
        self.viewing()
        return await asyncio.to_thread(self.gateway.backends.android.rotate)

    async def android_clipboard_set(self, frame, peer):
        """docs/124 §7.3: the computer's clipboard to the phone (`paste`: then KEYCODE_PASTE). Never logged."""
        text = frame.get('text')
        if not isinstance(text, str) or len(text.encode()) > CLIPBOARD_MAX or '\0' in text:
            raise LinkError('invalid', f'text must be a string of at most {CLIPBOARD_MAX} bytes')
        self.viewing()
        return await asyncio.to_thread(self.gateway.backends.android.clipboard_set, text, frame.get('paste') is True)

    async def android_files_list(self, frame, peer):
        """docs/123 §7a: one level of the phone's shared storage."""
        path = frame.get('path', '')
        shared_path(path)
        return await asyncio.to_thread(self.gateway.backends.android.files_list, path)

    async def desktop_unlock(self, frame, peer):
        """One key of the phone's lock-screen PIN typed on the computer (§5.4): passed on, never kept
        or logged (neither here nor in actions.log)."""
        key = frame.get('key')
        if key not in UNLOCK_KEYS:
            raise LinkError('invalid', 'key must be a digit, "backspace" or "enter"')
        return await asyncio.to_thread(self.gateway.backends.desktop.unlock_key, key)

    async def peer_forget(self, frame, peer):
        return {}                          # respond() forgets once the answer is out

    # ---- push (docs/125) ----------------------------------------------------------------------
    async def push_register(self, frame, peer):
        """An iPhone's or Android device's tokens and sealing key, kept in peers.json. Sent on every connection; the relay
        is told only when what it holds changed or it has not taken it yet (its limit is 30 an hour).
        `relay` says whether the relay has them."""
        if not {'calls', 'sms'} & set(peer['grants']):
            raise LinkError('not_granted', 'push needs the calls or sms grant')
        try:
            push = check_registration(frame)
        except ValueError as e:
            raise LinkError('invalid', str(e)) from None
        self.away = frame.get('away') is True
        old = peer.get('push') or {}
        known = old.get('relayed') and all(old.get(k) == push.get(k) for k in RELAYED)
        peer = self.gateway.store.set_push(self.peer_id, dict(push, relayed=bool(known)))
        self.gateway.refresh_sources()
        if not known and await self.gateway.pusher.register(peer):
            self.gateway.store.mark_relayed(self.peer_id, True)
            known = True
        return {'relay': bool(known)}

    async def push_unregister(self, frame, peer):
        if peer.get('push'):
            self.gateway.store.set_push(self.peer_id, None)
            self.gateway.refresh_sources()
            await self.gateway.pusher.unregister(self.peer_id, peer['name'])
        return {}

    async def push_away(self, frame, peer):
        """The iPhone went to the background (true) or came back (false): while away it is pushed to."""
        away = frame.get('away')
        if not isinstance(away, bool):
            raise LinkError('invalid', 'away must be true or false')
        self.away = away
        return {}


def settings(paths):
    try:
        return json.loads(paths.settings.read_text())
    except (OSError, ValueError):
        return {}


def config_port(config):
    """config.json's `port`: an integer from 1024 to 65535, 47390 when it is not set (ValueError when
    it is something else). The forwarders read the same setting as root and keep this rule:
    rungic-own-network's link_port (pasta, from the local network) and mesh.py's (SwiftWire)."""
    port = config.get('port', PORT)
    if not isinstance(port, int) or isinstance(port, bool) or not 1024 <= port <= 65535:
        raise ValueError('config.json: port must be an integer from 1024 to 65535')
    return port


def from_settings(paths, name=None, host=None, port=None, **kwargs):
    """A Gateway configured by ~/.config/rungic-link/config.json (name, listen, port: default 47390),
    command-line values first (`--port 0`: any free port, for tests). It listens on container
    addresses only (default_listen): a mesh (SwiftWire) reaches it through forwarding into the
    container, never by binding its address."""
    config = settings(paths)
    port = port if port is not None else config_port(config)
    if not isinstance(port, int) or isinstance(port, bool) or not 0 <= port <= 65535:
        raise ValueError('port must be an integer from 0 to 65535')
    kwargs.setdefault('push', relay_settings(config.get('push')))
    return Gateway(paths, name=name or config.get('name'), host=host or config.get('listen'), port=port, **kwargs)


async def serve_forever(paths=None, name=None, host=None, port=None):
    paths = paths or Paths.from_env()
    gateway = from_settings(paths, name, host, port)
    await gateway.start()
    stopping = asyncio.Event()
    # systemd stops the service with SIGTERM, whose default action ends Python at once: the close below
    # would never run and Android would keep advertising a gateway that is gone (seen on the G100).
    asyncio.get_running_loop().add_signal_handler(signal.SIGTERM, stopping.set)
    try:
        await stopping.wait()
    finally:
        await gateway.close()


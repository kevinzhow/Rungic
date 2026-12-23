# SPDX-License-Identifier: MIT
"""The phone's 「连接电脑」 page (docs/123 §4, “手机上的配对页”), the gateway side of it: what the
Agent app's settings page asks for through the voice service (rungic_voice_agent.py, its Link*
methods). Nothing here speaks to a computer: it is a client of the gateway's control socket, the
same one `rungic-link pair/peers/forget/allow/deny` use (cli.Control), and pairing goes through the
gateway's own ControlConfirmer, pairing claim and lockout.

  PairingMode   the page is open: Rungic Link is turned on (and enabled) if it is off, the gateway
                is in pairing mode (`pair`) until close(); its control events (`confirm`, `paired`,
                `failed` with a reason, `gone`) go to `emit`, the person's answer goes back as
                `confirm`. A second holder of pairing mode (the command line, another page) is
                refused by the gateway (`busy`), never replaced.
  overview      the paired computers and whether the gateway runs, without starting it (the
                settings row's count, the page's list)
  forget/grant  remove a computer (cutting its connections), allow or stop one of its grants
"""
import ipaddress
import subprocess
import threading
import time

from .cli import Control
from .identity import Paths, PeerStore  # noqa: F401  (Paths: for the voice service)
from .protocol import GRANTS, OPT_IN

UNIT = 'rungic-link.service'
START_WAIT_S = 15.0


class PageError(Exception):
    """What the page shows instead: code `not_started` (the service did not come up), `busy`
    (someone else holds pairing mode), `closed` (the gateway went away), or the gateway's own
    error codes (`not_found`, `invalid`) for forget and grant."""

    def __init__(self, code, message):
        super().__init__(message)
        self.code, self.message = code, message

    def reply(self):
        return {'error': {'code': self.code, 'message': self.message}}


def systemctl(*args):
    return subprocess.run(['systemctl', '--user', *args], capture_output=True, text=True, timeout=30)


def connect(paths, wait=0.0):
    """A control connection to the running gateway, waiting up to `wait` seconds for its socket; None
    when it does not come."""
    deadline = time.monotonic() + wait
    while True:
        try:
            return Control(paths)
        except OSError:
            if time.monotonic() >= deadline:
                return None
            time.sleep(0.1)


def ensure_running(paths, run=None, wait=START_WAIT_S):
    """(control connection, whether it was started now). Rungic Link is off by default (docs/123
    运行); opening the page is the person asking for it, so it is enabled too: the computers paired
    here find the phone again after a restart."""
    control = connect(paths)
    if control is not None:
        return control, False
    try:
        result = (run or systemctl)('enable', '--now', UNIT)
    except (OSError, subprocess.SubprocessError) as e:
        raise PageError('not_started', f'systemctl: {e.__class__.__name__}') from None
    if result.returncode != 0:
        raise PageError('not_started', (result.stderr or result.stdout or '').strip()[-300:] or f'systemctl exit {result.returncode}')
    control = connect(paths, wait)
    if control is None:
        raise PageError('not_started', f'{UNIT} started but its control socket did not appear within {int(wait)} s')
    return control, True


def checked(reply):
    if not reply.get('ok'):
        problem = reply.get('error') or {}
        raise PageError(problem.get('code') or 'invalid', problem.get('message') or 'the gateway refused')
    return reply


def shown_name(name):
    """The phone's name as the computers show it: the gateway's name (config.json `name`, else the
    host name), except that a bare hex host name (the Linux container's), `localhost` or nothing
    reads 我的手机. The same rule as phoneName() in apps/rungic_link_desktop/lib/src/app/phones.dart, so
    the page names the phone as the computer's list does."""
    n = (name or '').strip()
    if not n or n == 'localhost' or (8 <= len(n) <= 64 and all(c in '0123456789abcdefABCDEF' for c in n)):
        return '我的手机'
    return n


def phone_addresses(listening, status=None):
    """Where a computer on the local network can reach the phone when it does not find it by itself
    (§2 手填): the IPv4 addresses of Android's active network (the platform bridge's `status`). Only
    when the gateway listens beyond loopback, i.e. Linux has its own network and pasta forwards the
    port (docs/123 第二片); sharing Android's network it is not reachable from the LAN: none."""
    if not listening or listening in ('127.0.0.1', '::1', 'localhost'):
        return []
    if status is None:
        from .backends import DeviceBackend
        try:
            status = DeviceBackend().request({'op': 'status'})
        except Exception:                   # no bridge (the app is closed), an older APK: no address
            return []
    network = status.get('network') if isinstance(status, dict) else None
    found = []
    for entry in (network or {}).get('addresses') or []:
        try:
            address = ipaddress.ip_address(str(entry).split('/')[0])
        except ValueError:
            continue
        if address.version == 4 and not (address.is_loopback or address.is_link_local) and str(address) not in found:
            found.append(str(address))
    return found


def overview(paths):
    """The paired computers ({id, name, platform, grants, pairedAt, lastSeen, lastPath, online}, never
    their certificates or push tokens) and whether the gateway runs. Does not start it: with it off
    the list comes from peers.json and nobody is online."""
    control = connect(paths)
    if control is None:
        from .gateway import shown_peer
        return {'running': False, 'peers': [dict(shown_peer(p), online=False) for p in PeerStore(paths.peers).all()]}
    try:
        return {'running': True, 'peers': checked(control.request('peers'))['peers']}
    finally:
        control.sock.close()


def _with_gateway(paths, op, **fields):
    control = connect(paths)
    if control is None:
        raise PageError('closed', 'Rungic Link is not running')
    try:
        return checked(control.request(op, **fields))
    finally:
        control.sock.close()


def forget(paths, peer_id):
    """Remove a paired computer: out of peers.json, its connections cut at once (§4 移除)."""
    return {'forgot': _with_gateway(paths, 'forget', peer=peer_id)['forgot']}


def grant(paths, peer_id, name, allow):
    """Allow or stop one grant of a paired computer (`rungic-link allow/deny`): stopping one cuts its
    connections, which come back without it."""
    return {'peer': _with_gateway(paths, 'grant', peer=peer_id, grant=name, allow=bool(allow))['peer']}


class PairingMode:
    """One open 连接电脑 page: pairing mode on the gateway for as long as it is open."""

    def __init__(self, paths, emit, run=None, wait=START_WAIT_S, busy_wait=1.0):
        self.paths, self.emit, self.run, self.wait, self.busy_wait = paths, emit, run, wait, busy_wait
        self.control = None
        self.lock = threading.Lock()
        self.closed = False

    def open(self):
        """Pairing mode on. Returns what the page shows while it waits: the phone's name (as sent and
        as shown), its id and port, its addresses on the local network, whether Rungic Link was
        started just now, the grants a request offers and those not ticked by default, the paired
        computers. Raises PageError."""
        control, started = ensure_running(self.paths, self.run, self.wait)
        try:
            status = checked(control.request('status'))
            peers = checked(control.request('peers'))['peers']
            # The page opened again right after it closed: the gateway may not have seen the old
            # connection go yet. Anyone else holding pairing mode stays: this page is told busy.
            deadline = time.monotonic() + self.busy_wait
            while True:
                reply = control.request('pair')
                if reply.get('ok') or (reply.get('error') or {}).get('code') != 'busy' or time.monotonic() >= deadline:
                    break
                time.sleep(0.1)
            checked(reply)
        except BaseException:
            control.sock.close()
            raise
        self.control = control
        threading.Thread(target=self.listen, args=(control,), name='rungic-link pairing page', daemon=True).start()
        return {'name': reply.get('name') or status.get('name') or '', 'shownName': shown_name(reply.get('name') or status.get('name')),
                'phoneId': reply.get('phoneId') or '', 'port': reply.get('port'), 'started': started,
                'addresses': phone_addresses(status.get('host')), 'grants': list(GRANTS), 'optIn': list(OPT_IN),
                'peers': peers}

    def listen(self, control):
        """The gateway's control events, to `emit`, until close(); a gateway that goes away is `closed`."""
        try:
            while True:
                event = control.receive()
                if 'event' in event:
                    self.emit(event)
        except (OSError, ConnectionError, ValueError):
            pass
        with self.lock:
            gone, self.closed = not self.closed, True
        if gone:
            self.emit({'event': 'closed'})

    def answer(self, request, accept, grants):
        """The person's answer to request `request`: “一致” with the grants left ticked, or “不一致”.
        The gateway keeps only grants the request offered; a request no longer waiting comes back as
        a `gone` event."""
        if not isinstance(request, int) or isinstance(request, bool):
            raise PageError('invalid', 'request must be a request number')
        chosen = [g for g in GRANTS if g in (grants or [])]
        with self.lock:
            if self.control is None or self.closed:
                raise PageError('closed', 'pairing mode is not on')
            self.control.send({'op': 'confirm', 'request': request, 'accept': bool(accept), 'grants': chosen})
        return {'answered': request}

    def close(self):
        """Pairing mode off: the gateway's Confirmer goes, a request still shown is “不一致”."""
        with self.lock:
            self.closed = True
            control, self.control = self.control, None
        if control is not None:
            try:
                control.sock.shutdown(2)
            except OSError:
                pass
            control.sock.close()

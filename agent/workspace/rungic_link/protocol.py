# SPDX-License-Identifier: MIT
"""Wire format shared by every Rungic Link connection (docs/123 §3, §5).

One JSON object per line, UTF-8, `\\n`-terminated, at most 1 MiB a line. Requests carry an integer
`id`; responses repeat it with `ok`; events carry `event` and no `id`; ping/pong carry neither.
"""
import asyncio
import json

PORT = 47390            # the default; the gateway's port is config.json's `port` (gateway.from_settings)
MAX_LINE = 1 << 20

ALPN_PAIR = 'rl-pair/1'
ALPN_CTL = 'rl-ctl/1'
ALPN_AUDIO = 'rl-audio/1'
ALPN_RDP = 'rl-rdp/1'
ALPN_FILE = 'rl-file/1'           # one file into or out of the phone's shared storage (§7a, docs/124 §7.4)
ALPNS = (ALPN_PAIR, ALPN_CTL, ALPN_AUDIO, ALPN_RDP, ALPN_FILE)   # rl-media/1 is phase 2: not offered yet

GRANTS = ('sms', 'calls', 'desktop', 'android')       # 'photos' with rl-media/1 in phase 2
# Offered when pairing but not ticked by default: Android's own screen shows every app's data (docs/124 D4).
OPT_IN = ('android',)
STREAM_GRANT = {ALPN_AUDIO: 'calls', ALPN_RDP: 'desktop', ALPN_FILE: 'android'}
OP_GRANT = {'sms.': 'sms', 'call.': 'calls', 'desktop.': 'desktop', 'android.': 'android'}

CODES = frozenset(('invalid', 'not_paired', 'not_granted', 'unavailable', 'busy', 'failed', 'not_found',
                   'emergency', 'not_pairing', 'bad_commit', 'rejected'))

AUDIO_FORMAT = {'format': 's16le', 'rate': 24000, 'channels': 1}


class LinkError(Exception):
    """A request's failure as §5 reports it: a code from CODES and a message for people."""

    def __init__(self, code, message='', reason=None):
        assert code in CODES, code
        super().__init__(message or code)
        self.code, self.message, self.reason = code, message or code, reason


class FramingError(Exception):
    """The peer broke the framing: the connection cannot continue (`fatal`) or only this line is bad."""

    def __init__(self, message, fatal=False):
        super().__init__(message)
        self.fatal = fatal


def grant_for(op):
    """The grant an op needs, or None (device.*, ping, peer.forget need only a paired computer)."""
    return next((grant for prefix, grant in OP_GRANT.items() if op.startswith(prefix)), None)


def encode(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(',', ':')).encode() + b'\n'


def ok(request_id, **fields):
    return {'id': request_id, 'ok': True, **fields}


def error(request_id, code, message='', reason=None):
    """`reason`: what a client acts on beyond the code (desktop.session's `locked`, `background`)."""
    detail = {'code': code, 'message': message or code}
    if reason:
        detail['reason'] = reason
    return {'id': request_id, 'ok': False, 'error': detail}


def error_line(code, message=''):
    """An error not answering any request (a refused stream, §3): no id."""
    return {'ok': False, 'error': {'code': code, 'message': message or code}}


def parse(line):
    """One received line (without its newline) as a dict, or FramingError (not fatal)."""
    try:
        value = json.loads(line.decode('utf-8'))
    except (UnicodeDecodeError, ValueError) as e:
        raise FramingError(f'not JSON: {e.__class__.__name__}') from None
    if not isinstance(value, dict):
        raise FramingError('not a JSON object')
    return value


async def read_frame(reader):
    """The next frame as a dict, None at a clean end of stream. A line over MAX_LINE is fatal (the
    rest of it cannot be told from the next frame without reading it all); a bad line is not."""
    try:
        line = await reader.readuntil(b'\n')
    except asyncio.IncompleteReadError as e:
        if e.partial.strip():
            raise FramingError('stream ended inside a line', fatal=True) from None
        return None
    except asyncio.LimitOverrunError:
        raise FramingError(f'line longer than {MAX_LINE} bytes', fatal=True) from None
    if len(line) - 1 > MAX_LINE:
        raise FramingError(f'line longer than {MAX_LINE} bytes', fatal=True)
    return parse(line[:-1])


def check_request(frame):
    """(id, op) of a request frame, or LinkError('invalid') naming what is wrong. The id must be an
    integer (bools are not): a frame without a usable id is answered with id null."""
    request_id = frame.get('id')
    if not isinstance(request_id, int) or isinstance(request_id, bool):
        raise LinkError('invalid', 'a request needs an integer id')
    op = frame.get('op')
    if not isinstance(op, str) or not op:
        raise LinkError('invalid', 'a request needs an op')
    return request_id, op

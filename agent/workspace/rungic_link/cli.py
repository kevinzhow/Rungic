# SPDX-License-Identifier: MIT
"""rungic-link: the phone gateway for paired computers (docs/123-rungic-link.md).

  rungic-link run [--listen ADDR] [--port N] [--name NAME]   what rungic-link.service runs
  rungic-link pair             pairing mode: shows each computer's name and six digits, asks y/n
  rungic-link peers            the paired computers
  rungic-link forget ID        remove a computer (an id prefix) and cut its connections
  rungic-link allow ID GRANT   allow a paired computer one more thing (android: Android's own screen)
  rungic-link deny ID GRANT    stop allowing it (its connections are cut and come back without it)
  rungic-link status           whether the gateway runs, where it listens, who is connected
  rungic-link audio [--every S] [--count N]
                               during a call: a JSON line per sample with each rl-audio relay's bytes
                               and queues and CallDaemon's audioDiagnostics (docs/123 通话延迟)

The service is off by default: `systemctl --user enable --now rungic-link.service`. Settings in
~/.config/rungic-link/config.json: name, listen, port.
"""
import argparse
import asyncio
import json
import logging
import select
import socket
import sys
import time

from .identity import Paths, PeerStore
from .protocol import OPT_IN, encode

GRANT_NAMES = {'sms': '短信', 'calls': '电话', 'desktop': '远程桌面', 'android': 'Android 画面与控制'}


class Control:
    """The gateway's local control socket, one JSON line each way."""

    def __init__(self, paths):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(str(paths.control))
        self.buffer = b''

    def send(self, obj):
        self.sock.sendall(encode(obj))

    def receive(self, wait=True):
        """The next line; with wait=False, None unless a whole line is already here."""
        while b'\n' not in self.buffer:
            if not wait and not select.select([self.sock], [], [], 0)[0]:
                return None
            data = self.sock.recv(65536)
            if not data:
                raise ConnectionError('the gateway closed the control connection')
            self.buffer += data
        line, _, self.buffer = self.buffer.partition(b'\n')
        return json.loads(line)

    def waiting(self):
        """Every event that has arrived already, without blocking."""
        found = []
        while (event := self.receive(wait=False)) is not None:
            found.append(event)
        return found

    def request(self, op, **fields):
        self.send({'id': 1, 'op': op, **fields})
        while True:
            reply = self.receive()
            if 'event' not in reply:
                return reply


def connect(paths):
    try:
        return Control(paths)
    except OSError:
        print('rungic-link is not running (systemctl --user start rungic-link.service)', file=sys.stderr)
        return None


def when(ms):
    return time.strftime('%Y-%m-%d %H:%M', time.localtime(ms / 1000)) if ms else '-'


def pair(paths, ask=input):
    control = connect(paths)
    if control is None:
        return 1
    reply = control.request('pair')
    if not reply.get('ok'):
        print(reply['error']['message'], file=sys.stderr)
        return 1
    print(f'连接电脑：{reply["name"]} 等待电脑配对（端口 {reply["port"]}，手机 id {reply["phoneId"][:16]}）。Ctrl-C 结束。', flush=True)
    queue = []           # events arrived and not handled yet
    quiet = set()        # requests whose end needs no more words: never shown, or already told gone
    while True:
        event = queue.pop(0) if queue else control.receive()
        queue += control.waiting()
        kind = event.get('event')
        if kind == 'confirm':
            number = event['request']
            if any(ended(number, e) or (e.get('event') == 'confirm' and e.get('computerId') == event['computerId'])
                   for e in queue):
                quiet.add(number)        # its connection is gone already, or that computer started again
                continue
            code = event['code']
            grants = [g for g in event['grants'] if g not in OPT_IN]
            print(f'\n电脑：{event["name"]}（{event["platform"]}，{event["computerId"][:16]}）\n'
                  f'配对码：{code[:3]} {code[3:]}\n'
                  f'允许：{"、".join(GRANT_NAMES.get(g, g) for g in grants)}', flush=True)
            answer = ask('与电脑上显示的一致吗？[y/N] ').strip().lower() in ('y', 'yes', '是')
            # Not ticked by default (docs/124 D4): each asked for on its own.
            for extra in (g for g in event['grants'] if g in OPT_IN and answer):
                if ask(f'也允许{GRANT_NAMES.get(extra, extra)}吗？手机里所有应用的内容都会在电脑上看到 [y/N] ').strip().lower() in ('y', 'yes', '是'):
                    grants.append(extra)
            queue += control.waiting()
            if any(ended(number, e) for e in queue):
                quiet.add(number)        # it died while the person was reading
                print(GONE, flush=True)
                continue
            control.send({'op': 'confirm', 'request': number, 'accept': answer, 'grants': grants})
        elif kind == 'paired':
            print(f'已配对：{event["name"]}（{event["computerId"][:16]}）')
            return 0
        elif kind == 'failed' and event.get('request') not in quiet:
            print(f'未配对：{event["name"]}。继续等待。', flush=True)
        elif kind == 'gone' and event.get('request') not in quiet:
            quiet.add(event.get('request'))  # the answer crossed its end on the way
            print(GONE, flush=True)


GONE = '这次配对已经断开，不用回答；等电脑重新发起。'


def ended(number, event):
    """`event` says request `number` is over (paired is not: only this command's answer pairs)."""
    return event.get('event') in ('failed', 'gone') and event.get('request') == number


def peers(paths):
    control = connect(paths) if paths.control.exists() else None
    found = control.request('peers')['peers'] if control else PeerStore(paths.peers).all()
    for p in found:
        print(f'{p["id"][:16]}  {p["name"]}  {p["platform"]}  {",".join(p["grants"])}  '
              f'配对 {when(p["pairedAt"])}  最近 {when(p.get("lastSeen"))} {p.get("lastPath") or ""}'
              + ('  推送' if p.get('push') else ''))
    if not found:
        print('没有已配对的电脑')
    return 0


def forget(paths, prefix):
    control = connect(paths) if paths.control.exists() else None
    if control:
        reply = control.request('forget', peer=prefix)
        if not reply.get('ok'):
            print(reply['error']['message'], file=sys.stderr)
            return 1
        print(f'已移除：{reply["forgot"]["name"]}（{reply["forgot"]["id"][:16]}）')
        return 0
    store = PeerStore(paths.peers)            # the gateway is not running: nothing to disconnect
    found = store.find(prefix)
    if len(found) != 1:
        print('no paired computer with that id' if not found else 'the id prefix matches several computers', file=sys.stderr)
        return 1
    store.remove(found[0]['id'])
    print(f'已移除：{found[0]["name"]}（{found[0]["id"][:16]}）')
    return 0


def grant(paths, prefix, name, allow):
    control = connect(paths)
    if control is None:
        return 1
    reply = control.request('grant', peer=prefix, grant=name, allow=allow)
    if not reply.get('ok'):
        print(reply['error']['message'], file=sys.stderr)
        return 1
    peer = reply['peer']
    print(f'{peer["name"]}（{peer["id"][:16]}）现在允许：{"、".join(GRANT_NAMES.get(g, g) for g in peer["grants"]) or "无"}')
    return 0


def audio(control, every, count, phone=None):
    """docs/123 通话延迟: the gateway's relays and CallDaemon's side of the call, read one right after
    the other, so the queues of each hop are seen at (nearly) the same moment."""
    if phone is None:
        from .backends import cellular
        module = cellular()
        phone = (lambda: module.request('status')) if module else (lambda: {})
    taken = 0
    while not count or taken < count:
        started = time.time()
        gateway = control.request('status').get('audio')
        try:
            diagnostics = phone().get('audioDiagnostics')
        except (OSError, RuntimeError, ValueError) as e:
            diagnostics = {'error': e.__class__.__name__}
        print(json.dumps({'time': round(started, 3), 'gateway': gateway, 'phone': diagnostics}, ensure_ascii=False), flush=True)
        taken += 1
        if not count or taken < count:
            time.sleep(max(0.0, started + every - time.time()))
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(prog='rungic-link', description=__doc__.split('\n')[0],
                                     formatter_class=argparse.RawDescriptionHelpFormatter, epilog=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    run = commands.add_parser('run')
    run.add_argument('--listen')
    run.add_argument('--port', type=int)
    run.add_argument('--name')
    run.add_argument('--verbose', action='store_true')
    commands.add_parser('pair')
    commands.add_parser('peers')
    commands.add_parser('status')
    sampling = commands.add_parser('audio')
    sampling.add_argument('--every', type=float, default=1.0)
    sampling.add_argument('--count', type=int, default=0, help='0: until interrupted')
    forgetting = commands.add_parser('forget')
    forgetting.add_argument('id')
    for verb in ('allow', 'deny'):
        granting = commands.add_parser(verb)
        granting.add_argument('id')
        granting.add_argument('grant')
    args = parser.parse_args(argv)
    paths = Paths.from_env()
    if args.command == 'run':
        from .gateway import serve_forever
        logging.basicConfig(level=logging.DEBUG if args.verbose else logging.INFO, format='%(message)s')
        try:
            asyncio.run(serve_forever(paths, args.name, args.listen, args.port))
        except KeyboardInterrupt:
            pass
        return 0
    try:
        if args.command == 'pair':
            return pair(paths)
        if args.command == 'peers':
            return peers(paths)
        if args.command == 'forget':
            return forget(paths, args.id)
        if args.command in ('allow', 'deny'):
            return grant(paths, args.id, args.grant, args.command == 'allow')
        control = connect(paths)
        if control is None:
            return 1
        if args.command == 'audio':
            return audio(control, args.every, args.count)
        print(json.dumps(control.request('status'), ensure_ascii=False))
        return 0
    except KeyboardInterrupt:
        return 130


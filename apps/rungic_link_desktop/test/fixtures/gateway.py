# SPDX-License-Identifier: MIT
"""The real phone gateway (agent/workspace/rungic_link) on 127.0.0.1, for the desktop client's
interop test (test/gateway_interop_test.dart). Its platform bridge is the contracts' stand-in
(tools/contracts.py) and its RDP target an echo server; the phone's person always says “一致”
and ticks sms and desktop. Prints one JSON line {"port", "phoneId"} when listening, one line
{"code"} when a pairing reaches the phone's confirmation, and runs until stdin closes. An argument
is the port to listen on (default: any free one)."""
import asyncio
import json
import os
import socket
import sys
import tempfile
import threading
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(ROOT / 'tools'))
sys.path.insert(0, str(ROOT / 'agent/workspace'))
import contracts  # noqa: E402
from rungic_link import pairing  # noqa: E402
from rungic_link.backends import DesktopBackend  # noqa: E402
from rungic_link.gateway import Backends, Gateway  # noqa: E402
from rungic_link.identity import Paths  # noqa: E402

STATUS = {'version': 1, 'model': 'XT2537-4', 'android': '16', 'orientation': 'portrait', 'foreground': True,
          'keepAwake': False, 'battery': {'percent': 76, 'temperature': 30.5, 'status': 2, 'plugged': 2},
          'network': {'connected': True, 'transport': 'Wi-Fi'}}
SMS = {'messages': [{'id': 7, 'address': '10086', 'text': '您的验证码是 4821', 'date': 1700000000000, 'box': 'inbox',
                     'read': False, 'subscription': 3}], 'truncated': False}


class Printing(pairing.AutoConfirmer):
    async def confirm(self, request):
        print(json.dumps({'code': request.code, 'computerId': request.computer_id, 'name': request.name}), flush=True)
        return await super().confirm(request)


def echo_server():
    server = socket.create_server(('127.0.0.1', 0))

    def serve():
        while True:
            connection, _ = server.accept()
            threading.Thread(target=lambda c=connection: [c.sendall(d) for d in iter(lambda: c.recv(65536), b'')],
                             daemon=True).start()
    threading.Thread(target=serve, daemon=True).start()
    return server.getsockname()


def main():
    with tempfile.TemporaryDirectory(prefix='rl-') as folder, \
            contracts.StandIn(['platform-bridge', 'telephony'], {'status': STATUS, 'sms-list': SMS}) as bridge:
        os.environ['RUNGIC_PLATFORM_SOCKET'] = bridge.path
        root = Path(folder)
        # No screen-on lease on the test machine's own session bus while the RDP bytes go through.
        backends = Backends(desktop=DesktopBackend(inhibit=lambda: None))
        gateway = Gateway(Paths(root / 'config', root / 'state', root / 'run'), backends, name='G100',
                          host='127.0.0.1', port=int(sys.argv[1]) if len(sys.argv) > 1 else 0, rdp=echo_server(),
                          sources=[], control=False)
        gateway.confirmer = Printing(grants=['sms', 'desktop'])
        loop = asyncio.new_event_loop()
        threading.Thread(target=loop.run_forever, daemon=True).start()
        asyncio.run_coroutine_threadsafe(gateway.start(), loop).result(20)
        print(json.dumps({'port': gateway.port, 'phoneId': gateway.identity.id}), flush=True)
        sys.stdin.read()
        asyncio.run_coroutine_threadsafe(gateway.close(), loop).result(20)


if __name__ == '__main__':
    main()

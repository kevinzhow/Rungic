# SPDX-License-Identifier: MIT
"""Finding the phone on the local network (docs/123 §2): DNS-SD `_rungic-link._tcp` with TXT `v=1`,
`id=<the first 16 hex of the phone's id>`, `name=<the phone's name>`, registered by the Rungic app
through Android's NsdManager. Linux asks for it over the platform bridge (`nsd-register`,
`nsd-unregister`, quality/contracts/platform-bridge.json): the container's pasta neither sends nor
receives multicast, so Linux cannot answer mDNS itself.

The gateway registers once it listens where the local network reaches it, and unregisters when it
stops. Sharing Android's network it listens on 127.0.0.1 only (§8), which no computer reaches: then
nothing is registered. The app holds the registration while its process lives and Android drops it
when the process ends, so the gateway asks again every `refresh` seconds; the app answers an
unchanged registration from what it holds. Without a bridge (the app not running, a computer
without Android) nothing is advertised and the gateway runs on; state changes are logged once.
"""
import asyncio
import ipaddress
import logging

from .backends import transport

log = logging.getLogger('rungic-link')

SERVICE_TYPE = '_rungic-link._tcp'
INSTANCE_BYTES = 63          # a DNS-SD instance name's limit (RFC 6763 §4.1.1)
TXT_NAME_BYTES = 200         # a TXT entry (key=value) is at most 255 bytes
REFRESH_S = 30.0


def clip(text, limit):
    """`text` cut to `limit` UTF-8 bytes without splitting a character."""
    return text.encode()[:limit].decode(errors='ignore')


def lan_reachable(host):
    """Whether a computer on the local network can reach a server listening on `host`."""
    try:
        return not ipaddress.ip_address(host).is_loopback
    except ValueError:
        return host != 'localhost'


def registration(name, port, phone_id):
    """The platform bridge request that registers the gateway (§2)."""
    return {'op': 'nsd-register', 'type': SERVICE_TYPE, 'name': clip(name, INSTANCE_BYTES) or 'Rungic',
            'port': port, 'txt': {'v': '1', 'id': phone_id[:16], 'name': clip(name, TXT_NAME_BYTES)}}


UNREGISTRATION = {'op': 'nsd-unregister', 'type': SERVICE_TYPE}


class Advertiser:
    """Keeps the gateway registered while it runs. `request(data)` answers a platform bridge request
    (default: rungic_platform_transport to the app's platform.sock)."""

    def __init__(self, request=None, refresh=REFRESH_S):
        self.request_function, self.refresh = request, refresh
        self.data, self.task, self.state = None, None, None

    def request(self, data):
        if self.request_function:
            return self.request_function(data)
        module = transport()
        if module is None:
            raise OSError('rungic_platform_transport is not installed')
        return module.request(data, 4)

    def start(self, name, port, phone_id, host):
        if not lan_reachable(host):
            log.info('not registered for discovery: listening on %s, which the local network does not reach', host)
            return
        self.data = registration(name, port, phone_id)
        self.task = asyncio.ensure_future(self.run())

    async def run(self):
        while True:
            await self.register()
            await asyncio.sleep(self.refresh)

    async def register(self):
        """One registration request; the outcome is logged when it differs from the last one."""
        try:
            reply = await asyncio.to_thread(self.request, self.data)
        except (OSError, ValueError) as e:
            state, detail = 'absent', f'no platform bridge ({e.__class__.__name__}); not discoverable on the local network'
        else:
            if 'error' in reply:
                state, detail = 'refused', str(reply['error'])
            else:
                state = str(reply.get('state'))
                detail = f'{reply.get("name")!r} port {reply.get("port")}' + (
                    f' (NsdManager error {reply["code"]})' if 'code' in reply else '')
        if state != self.state:
            log.info('discovery (%s): %s %s', SERVICE_TYPE, state, detail)
        self.state = state
        return state

    async def stop(self):
        if self.task is None:
            return
        self.task.cancel()
        await asyncio.gather(self.task, return_exceptions=True)
        self.task = None
        try:
            reply = await asyncio.wait_for(asyncio.to_thread(self.request, UNREGISTRATION), 5)
        except (OSError, ValueError, asyncio.TimeoutError) as e:
            reply = {'error': e.__class__.__name__}
        reply = reply if isinstance(reply, dict) else {}
        log.info('discovery (%s): withdrawn%s', SERVICE_TYPE, f' ({reply["error"]})' if reply.get('error') else '')
        self.state = None

# SPDX-License-Identifier: MIT
"""Where rl-ctl/1's pushed events come from (docs/123 §5).

An EventSource delivers events ({"event": ...}) to the gateway, which sends each to the connected
computers whose grants allow it. The protocol layer only knows EventSource.

INTERIM: Android does not push SMS or call changes to Linux yet (the ContentObserver of §5.2 and the
InCallBridge callbacks of §5.3 are not written), so the sources here poll the existing interfaces:
SMS every 3 s with a since-watermark, calls every 1 s, device status every 10 s (sent at most every
30 s). They run only while at least one computer is connected. A push implementation replaces a
poller by implementing EventSource.run(); nothing else changes.
"""
import asyncio
import logging
from collections import OrderedDict

from .backends import message
from .identity import now_ms

log = logging.getLogger('rungic-link')


class EventSource:
    """Delivers events with emit(event) until cancelled. run() starts fresh each time the first
    computer connects (no backlog of what happened while nobody listened)."""

    async def run(self, emit):
        raise NotImplementedError


class Poller(EventSource):
    """INTERIM (see the module): poll() in a thread every `interval` seconds; its events are emitted."""
    interval = 1.0

    def reset(self):
        pass

    def poll(self):
        raise NotImplementedError

    async def run(self, emit):
        self.reset()
        while True:
            try:
                events = await asyncio.to_thread(self.poll)
            except Exception as e:           # a backend away for a while: keep polling, quietly
                log.debug('%s: %s', type(self).__name__, e.__class__.__name__)
                events = []
            for event in events:
                emit(event)
            await asyncio.sleep(self.interval)


class SmsPoller(Poller):
    """sms.received / sms.sent from the SMS list (INTERIM). The watermark is the newest date seen; each
    poll asks for messages since the watermark minus `lookback` and skips (id, box) already seen, so a
    message that turns from outbox into sent after a slow radio is still reported once. The first poll
    only sets the watermark: what was there before nobody pushes."""
    interval = 3.0

    def __init__(self, sms, interval=3.0, lookback_ms=120000, clock=now_ms, remember=4096):
        self.sms, self.interval, self.lookback, self.clock, self.remember = sms, interval, lookback_ms, clock, remember
        self.reset()

    def reset(self):
        self.watermark, self.seen = None, OrderedDict()

    def mark(self, key):
        self.seen[key] = True
        while len(self.seen) > self.remember:
            self.seen.popitem(last=False)

    def poll(self):
        first = self.watermark is None
        if first:
            newest = self.sms.list('all', limit=1)['messages']
            self.watermark = max([self.clock()] + [m.get('date') or 0 for m in newest])
        rows = self.sms.list('all', since=self.watermark - self.lookback)['messages']
        events = []
        for raw in reversed(rows):            # oldest first
            m = message(raw)
            if m is None:
                continue
            key = (m['id'], m['box'])
            if key in self.seen:
                continue
            self.mark(key)
            if not first:
                events.append({'event': 'sms.received' if m['box'] == 'inbox' else 'sms.sent', 'message': m})
            self.watermark = max(self.watermark, m['date'])
        return events


class CallPoller(Poller):
    """call.state from CallDaemon's status every second (INTERIM). The tracker is the one call.status
    uses, so a change seen by either is pushed once."""
    interval = 1.0

    def __init__(self, calls, interval=1.0):
        self.calls, self.interval = calls, interval

    def poll(self):
        _, events = self.calls.status()
        return events


class DevicePoller(Poller):
    """device.status when a field changed, at most every `gap` seconds (INTERIM). The first status is
    only remembered: hello carried it."""
    interval = 10.0

    def __init__(self, device, interval=10.0, gap_ms=30000, clock=now_ms):
        self.device, self.interval, self.gap, self.clock = device, interval, gap_ms, clock
        self.reset()

    def reset(self):
        self.last, self.sent_at = None, None

    def poll(self):
        status = self.device.status()
        now = self.clock()
        if self.last is None:
            self.last, self.sent_at = status, now
            return []
        if status == self.last or now - self.sent_at < self.gap:
            return []
        self.last, self.sent_at = status, now
        return [{'event': 'device.status', 'device': status}]     # as hello carries it


class ScreenWatcher(EventSource):
    """screens.state (docs/124): Android's screen state, pushed when the device backend's `display`
    topic moves (screen on or off, lock screen up or gone). Sent only when the state differs from
    the last one; the first is only remembered (desktop.screens carried it). An APK without the
    topic: nothing is pushed (the computer asks desktop.screens again)."""

    def __init__(self, desktop, retry=10.0):
        self.desktop, self.retry = desktop, retry

    async def run(self, emit):
        epoch = seen = last = None
        while True:
            state = await asyncio.to_thread(self.desktop.android_state)
            if last is not None and state != last:
                emit({'event': 'screens.state', 'screens': [{'id': 'android', 'state': state}]})
            last = state
            try:
                epoch, seen = await asyncio.to_thread(self.desktop.watch_display, epoch, seen)
            except (OSError, ValueError) as e:
                log.debug('ScreenWatcher: %s', e.__class__.__name__)
                await asyncio.sleep(self.retry)

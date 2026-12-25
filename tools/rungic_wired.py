#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""有线授权 (wired authorization): a Linux host that phones stay plugged into starts and restarts
the 本机服务 (on-phone services, docs/126) on them with its own adb. It only grants: the 配对连接 between
Rungic Link and the phone's 网关 stays on the network, and the cable never carries it.

  rungic_wired.py register SERIAL [--apk APK] [--name NAME]   let this host start services on a phone
  rungic_wired.py unregister SERIAL                            stop acting on it (its services keep running)
  rungic_wired.py run                       stay in the foreground: watch `adb track-devices -l`
  rungic_wired.py once SERIAL               do what a plug-in does, once, for one registered phone
  rungic_wired.py status                    print this host's state (the state file below)
  (each takes --config FILE, default ~/.config/rungic/wired.json)

Config (JSON; `register` writes it, the optional keys may be edited):

  name          this host as Rungic 助手 shows it, e.g. "host-a" (default: the host name)
  phones        the only phones this host acts on; plugging one in is not authorisation
  apk           the APK whose com.rungic.services.Launcher runs the 本机服务 (docs/126 §4)
  remote_apk    where it lives on the phone (/data/local/tmp/rungic/services.apk: every starter uses this one path)
  recheck_seconds 300, start_timeout 60 (the launcher's `start` must return by then), answer_timeout 30
  (then every service must answer `status`), boot_timeout 180 (wait for sys.boot_completed after a reboot), state (~/.local/state/rungic/wired.json)

When a registered phone shows up in state `device` (plugged in, USB re-enumerated, rebooted with the cable
in) or at each re-check, after sys.boot_completed:

- Rungic 助手, when installed, is asked over adb through its provider (rungic-link's helper, GrantProvider:
  `content call --uri content://com.rungic.helper.grant --method state | wired_start | wired_started
  --arg <name>`). If the user pressed 停止 there (stopped_by_user), the host stops the 本机服务 itself
  (launcher `stop`): the helper cannot when it has no wireless key. If its 启动方式 is 只用无线授权 or the user
  取消'd this host, nothing is started (services that run are left alone).
- The APK goes to the phone if its SHA-256 differs (pushed beside it and renamed over it), then the
  launcher's `status`. Services that all answer are left alone, also when another starter (Rungic 助手)
  runs them from its own APK path: a start from ours would stop theirs first. Otherwise: `wired_start` (its
  answer must be allowed; the first call registers this host's name with the helper), `stop` first
  when the APK was just replaced, `start wired <name>` (must return within start_timeout), then
  `status` until every service answers (answer_timeout), then `wired_started` and, with the helper
  installed, `pm grant` it WRITE_SECURE_SETTINGS so that 只用有线授权 can switch wireless debugging off.
- Without the helper (or with a build that has no provider) a registered phone is started: registering
  it on this host is the authorisation. Who started the services is in the launcher's `status`
  (grant, starter, since); the outcome also goes to this host's state file.

While `run` watches, every 10 s:

- Each registered phone adb lists as `device` gets `content call … --method wired_heartbeat --arg <name>`
  every 60 s: when the cable is in and the heartbeats stop, Rungic 助手 shows a problem on its 有线授权 row
  (the host cannot tell the phone when adb no longer reaches it).
- A registered phone that is on USB (a /sys/bus/usb/devices/*/serial equal to its adb serial) but that adb
  has not listed as `device` for 60 s is logged once, and marked in the state file (problem
  usb-without-adb) until adb has it again or it leaves USB.

The watch survives the adb server going away or being restarted by someone else: `track-devices` ends,
the host logs it and follows the new server (after the version check) once one answers.

adb: RUNGIC_ADB / RUNGIC_ADB_PORT as in rungic_device.py. The host's adb server is never stopped: before
running adb this checks the server's protocol version (host:version) and refuses when it differs from
this adb's, since that adb would kill the server (packages/modules/adb client/adb_client.cpp).
"""
import argparse
import dataclasses
import datetime
import hashlib
import json
import os
import queue
import re
import signal
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path

LAUNCHER = 'com.rungic.services.Launcher'
HELPER = 'com.rungic.helper'
GRANT_PROVIDER = 'content://com.rungic.helper.grant'
BOOT_POLL = 2
ANSWER_POLL = 1
TICK = 10               # seconds between heartbeat / USB checks
HEARTBEAT = 60          # seconds between wired_heartbeat calls while adb has the phone
USB_GRACE = 60          # on USB but not in adb this long: report it
RETRY = 5               # seconds before following the adb server again
USB_DEVICES = Path('/sys/bus/usb/devices')
CONFIG = Path(os.environ.get('XDG_CONFIG_HOME') or Path.home() / '.config') / 'rungic/wired.json'


class WiredError(RuntimeError):
    pass


def log(message):
    print(f'{utc()} {message}', flush=True)


def utc():
    return datetime.datetime.now(datetime.UTC).strftime('%Y-%m-%dT%H:%M:%SZ')


@dataclasses.dataclass
class Config:
    phones: list
    apk: str
    name: str = socket.gethostname()
    remote_apk: str = '/data/local/tmp/rungic/services.apk'
    recheck_seconds: int = 300
    start_timeout: int = 60
    answer_timeout: int = 30
    boot_timeout: int = 180
    state: str = str(Path(os.environ.get('XDG_STATE_HOME') or Path.home() / '.local/state') / 'rungic/wired.json')


def load_config(path):
    values = json.loads(Path(path).read_text())
    if not values.get('phones') or not all(isinstance(p, str) for p in values['phones']):
        raise WiredError(f'{path}: phones must list the serials of the phones this host may start services on')
    if not values.get('apk'):
        raise WiredError(f'{path}: apk is missing')
    try:
        return Config(**values)
    except TypeError as error:
        raise WiredError(f'{path}: {error}') from error


def register(path, serial, apk=None, name=None, add=True):
    """Add (or remove) a phone in the config, creating it; the APK must be known by then."""
    path = Path(path)
    values = json.loads(path.read_text()) if path.exists() else {}
    phones = [p for p in values.get('phones', []) if p != serial] + ([serial] if add else [])
    values.update(phones=phones, **({'apk': apk} if apk else {}), **({'name': name} if name else {}))
    if add and not values.get('apk'):
        raise WiredError(f'{path}: no apk yet: register {serial} --apk PATH')
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_suffix('.tmp')
    temp.write_text(json.dumps(values, ensure_ascii=False, indent=1) + '\n')
    os.replace(temp, path)
    log(f'有线授权 {values.get("name", Config.name)}: phones {", ".join(phones) or "none"}')


# ---------------------------------------------------------------- the adb server

def server_version(port):
    """The protocol version of the adb server on 127.0.0.1:port, or None when none listens. Read-only:
    the one request adb's own client sends first (docs/dev/overview.md: 4-hex length, payload)."""
    try:
        with socket.create_connection(('127.0.0.1', port), timeout=3) as s:
            s.sendall(b'000chost:version')
            reply = b''
            while chunk := s.recv(64):
                reply += chunk
    except ConnectionRefusedError:
        return None
    if not reply.startswith(b'OKAY') or len(reply) < 12:
        raise WiredError(f'adb server on port {port} answered host:version with {reply!r}')
    return int(reply[8:12], 16)


def check_server(adb, port):
    """The running server's version when this adb may talk to it (None: no server, adb starts one)."""
    server = server_version(port)
    if server is None:
        return None
    found = re.search(r'version 1\.0\.(\d+)', adb(['version'], 15).stdout)
    client = int(found.group(1)) if found else None
    if server != client:
        raise WiredError(f'the adb server on port {port} speaks version {server}, this adb {client}: running it '
                         'would kill the server; set RUNGIC_ADB to the adb that started it')
    return server


@dataclasses.dataclass(frozen=True)
class Device:
    state: str
    transport_id: str | None = None


DETAIL = re.compile(r'\s+(usb|product|model|device|transport_id):\S*$')


def parse_devices(text):
    """`adb devices -l` lines: serial, a state (which may hold spaces: “no permissions (…)”), then
    key:value details, transport_id last (adb transport.cpp)."""
    found = {}
    for line in text.splitlines():
        if not line.strip():
            continue
        serial, _, rest = line.strip().partition(' ')
        details = {}
        while m := DETAIL.search(rest):
            details[m.group(1)] = m.group(0).split(':', 1)[1]
            rest = rest[:m.start()]
        found[serial] = Device(rest.strip(), details.get('transport_id'))
    return found


class TrackReader:
    """`adb track-devices -l` sends the whole device list on every change, each as a 4-hex length and
    the list; one read may hold several, or part of one."""

    def __init__(self):
        self.buffer = b''

    def feed(self, data):
        self.buffer += data
        lists = []
        while len(self.buffer) >= 4:
            size = int(self.buffer[:4], 16)
            if len(self.buffer) < 4 + size:
                break
            lists.append(parse_devices(self.buffer[4:4 + size].decode(errors='replace')))
            self.buffer = self.buffer[4 + size:]
        return lists


def usb_serials(root=USB_DEVICES):
    """The serial numbers of the USB devices plugged in now (Linux sysfs; an adb USB transport's serial is
    the device's iSerial). Empty where there is no sysfs."""
    found = set()
    try:
        entries = list(Path(root).iterdir())
    except OSError:
        return found
    for entry in entries:
        try:
            found.add((entry / 'serial').read_text().strip())
        except OSError:
            pass
    return found


# ---------------------------------------------------------------- Rungic 助手

BUNDLE = re.compile(r'^Result: Bundle\[\{(.*)\}\]$', re.M)


def parse_bundle(out):
    """The provider's answer from `content call`'s output, which is Bundle.toString(): `Result:
    Bundle[{key=value, …}]` (cmds/content Content.java); None when there was no answer. The helper's
    values never hold ", " (host names are [A-Za-z0-9._-], lists are joined with ",")."""
    found = BUNDLE.search(out)
    if not found:
        return None
    return dict(item.split('=', 1) for item in found.group(1).split(', ') if '=' in item)


# ---------------------------------------------------------------- one host

class WiredHost:
    def __init__(self, config, adb, sleep=time.sleep, clock=time.monotonic):
        self.config, self.adb, self.hostname, self.sleep, self.clock = config, adb, config.name, sleep, clock
        self.state_path = Path(config.state).expanduser()
        self.phones = {serial: {'adb': 'absent'} for serial in config.phones}
        self.lock = threading.Lock()
        self.local_sha = None
        self.timers = {serial: {} for serial in config.phones}     # clock() times, not saved

    def tick(self, usb):
        """Every TICK: report registered phones on USB (serials in `usb`) that adb has not had for USB_GRACE,
        and send each phone adb has a wired_heartbeat every HEARTBEAT."""
        now, beats, changed = self.clock(), [], False
        with self.lock:
            for serial, phone in self.phones.items():
                timer = self.timers.setdefault(serial, {})
                if serial in usb and phone['adb'] != 'device':
                    since, at = timer.setdefault('usbOnly', (now, utc()))
                    if now - since >= USB_GRACE and 'problem' not in phone:
                        phone.update(problem='usb-without-adb', usbWithoutAdbSince=at)
                        changed = True
                        log(f'{serial}: on USB (sysfs) but adb has it as {phone["adb"]} for {int(now - since)} s '
                            f'(since {at}): adb does not reach it, so 有线授权 can neither start nor check its 本机服务 '
                            '(replug the cable; the kernel log may say why)')
                else:
                    timer.pop('usbOnly', None)
                    if phone.pop('problem', None):
                        phone.pop('usbWithoutAdbSince', None)
                        changed = True
                        log(f'{serial}: ' + ('adb reaches it again' if phone['adb'] == 'device' else 'no longer on USB'))
                if phone['adb'] == 'device' and now - timer.get('beat', now - HEARTBEAT) >= HEARTBEAT:
                    timer['beat'] = now
                    beats.append(serial)
            if changed:
                self.save()
        for serial in beats:
            try:
                outcome = 'ok' if self.grant(serial, 'wired_heartbeat') else 'no answer'
            except (WiredError, subprocess.TimeoutExpired, OSError) as error:
                outcome = f'failed: {error}'
            with self.lock:
                phone = self.phones[serial]
                previous = phone.get('heartbeat')
                phone.update(heartbeat=outcome, heartbeatAt=utc())
                self.save()
            if outcome != previous:
                log(f'{serial}: heartbeat: {outcome}' + {
                    'ok': f' (Rungic 助手 hears from this host every {HEARTBEAT} s)',
                    'no answer': ' (Rungic 助手 not installed, or a build without wired_heartbeat)'}.get(outcome, ''))

    def changes(self, devices):
        """Registered phones that just became ready (state `device`, or a new transport: re-enumerated or
        rebooted) in this device list."""
        ready = []
        with self.lock:
            for serial, phone in self.phones.items():
                device = devices.get(serial, Device('absent'))
                if device.state == 'device' and (phone['adb'] != 'device' or phone.get('transport') != device.transport_id):
                    ready.append(serial)
                if device.state != phone['adb']:
                    log(f'{serial}: adb {phone["adb"]} -> {device.state}'
                        + (' (tap 允许 and 始终允许 on the phone)' if device.state == 'unauthorized' else ''))
                phone.update(adb=device.state, transport=device.transport_id)
            self.save()
        return ready

    def ready(self):
        with self.lock:
            return [serial for serial, phone in self.phones.items() if phone['adb'] == 'device']

    def save(self):
        self.state_path.parent.mkdir(parents=True, exist_ok=True)
        temp = self.state_path.with_suffix('.tmp')
        temp.write_text(json.dumps({'authorization': 'wired', 'host': self.hostname, 'updatedAt': utc(),
                                    'phones': self.phones}, ensure_ascii=False, indent=1) + '\n')
        os.replace(temp, self.state_path)

    def shell(self, serial, command, timeout=30):
        return self.adb(['-s', serial, 'shell', command], timeout)

    def launcher(self, serial, sub, timeout=30):
        """Exit code and the JSON status line of the services launcher (docs/126 §4)."""
        result = self.shell(serial, f'CLASSPATH={self.config.remote_apk} app_process / {LAUNCHER} {sub}', timeout)
        lines = [line for line in result.stdout.splitlines() if line.startswith('{')]
        try:
            return result.returncode, json.loads(lines[-1]) if lines else None
        except json.JSONDecodeError:
            return result.returncode, None

    def ensure(self, serial):
        """Start the 本机服务 on one registered phone if they are not running from our APK and Rungic 助手
        allows it; stop them if the user stopped them in the helper; record the outcome."""
        result = {'at': utc(), 'authorization': 'wired', 'host': self.hostname}
        try:
            result.update(self._ensure(serial))
        except (WiredError, subprocess.TimeoutExpired, OSError) as error:
            result.update(result='failed', error=str(error))
        with self.lock:
            self.phones.setdefault(serial, {'adb': 'absent'})['last'] = result
            self.save()
        status = result.get('status') or {}
        why = result.get('reason') or result.get('error')
        log(f'有线授权 {serial}: {result["result"]}' + (f' ({why})' if why else '')
            + (f', start took {result["startSeconds"]} s' if 'startSeconds' in result else '')
            + (f'; 本机服务 started by {status.get("grant")} {status.get("starter")} since {status.get("since")} from '
               f'{status.get("apk")}, supervisor {status.get("supervisor")}, '
               + ' '.join(f'{name} {(entry or {}).get("pid")}{"" if (entry or {}).get("ok") else " (not answering)"}'
                          for name, entry in (status.get('services') or {}).items())
               if status.get('running') else ''))
        return result

    def grant(self, serial, method):
        """Rungic 助手's answer to one provider method, or None without an answer."""
        arg = '' if method == 'state' else f' --arg {self.hostname}'
        return parse_bundle(self.shell(serial, f'content call --uri {GRANT_PROVIDER} --method {method}{arg}').stdout)

    def _ensure(self, serial):
        for _ in range(self.config.boot_timeout // BOOT_POLL + 1):
            if self.shell(serial, 'getprop sys.boot_completed').stdout.strip() == '1':
                break
            self.sleep(BOOT_POLL)
        else:
            raise WiredError(f'sys.boot_completed not 1 after {self.config.boot_timeout} s')
        installed = self.shell(serial, f'pm path {HELPER}').returncode == 0
        state = self.grant(serial, 'state') if installed else None
        result = {'helper': 'ok' if state else 'no-provider' if installed else 'absent'}
        if state and state.get('stopped_by_user') == 'true':
            code, status = self.launcher(serial, 'status')
            if status and status.get('running'):
                code, status = self.launcher(serial, 'stop', 60)
                return {**result, 'result': 'stopped', 'reason': 'stopped_by_user', 'launcherExit': code,
                        'status': status}
            return {**result, 'result': 'skipped', 'reason': 'stopped_by_user', 'status': status}
        refused = state and ('wireless_only' if state.get('start_mode') == 'wireless' else
                             'host_refused' if self.hostname in state.get('refused_hosts', '').split(',') else None)
        if refused:
            code, status = self.launcher(serial, 'status')
            running = code == 0 and status and status.get('running')
            return {**result, 'result': 'running' if running else 'skipped', 'reason': refused, 'status': status}
        pushed = self.put_apk(serial)
        code, status = self.launcher(serial, 'status')
        # Every service answers: from this APK (and it was not just replaced), or from another starter's
        # APK path, which a start from ours would stop first (docs/126 §4): leave them alone.
        if code == 0 and status and (status.get('apk') != self.config.remote_apk or not pushed):
            return {**result, 'result': 'running', 'apkPushed': pushed, 'status': status}
        if state:
            answer = self.grant(serial, 'wired_start') or {}
            if answer.get('allowed') != 'true':
                return {**result, 'result': 'skipped', 'reason': answer.get('reason', 'no answer'), 'status': status}
        if pushed and status and status.get('running'):
            self.launcher(serial, 'stop', 60)
        began = self.clock()
        try:
            code, _ = self.launcher(serial, f'start wired {self.hostname}', self.config.start_timeout)
        except subprocess.TimeoutExpired as error:
            raise WiredError(f'the launcher start did not return within {self.config.start_timeout} s') from error
        seconds = round(self.clock() - began, 2)
        for _ in range(self.config.answer_timeout // ANSWER_POLL + 1):
            check, status = self.launcher(serial, 'status')
            if check == 0:
                break
            self.sleep(ANSWER_POLL)
        result.update(apkPushed=pushed, launcherExit=code, startSeconds=seconds, statusExit=check, status=status)
        if code != 0 or check != 0:
            return {**result, 'result': 'failed',
                    'error': f'start exit {code}; not every service answers status (exit {check}) within '
                             f'{self.config.answer_timeout} s'}
        if state:
            self.grant(serial, 'wired_started')
        if installed:
            self.shell(serial, f'pm grant {HELPER} android.permission.WRITE_SECURE_SETTINGS')
        return {**result, 'result': 'started'}

    def put_apk(self, serial):
        """Push the APK when the phone's copy differs: beside it, then renamed over it, so services running
        from the old file keep their file. True when pushed."""
        if self.local_sha is None:
            self.local_sha = hashlib.sha256(Path(self.config.apk).read_bytes()).hexdigest()
        remote = self.config.remote_apk

        def remote_sha():
            words = self.shell(serial, f'sha256sum {remote}').stdout.split()
            return words[0] if words else None
        if remote_sha() == self.local_sha:
            return False
        pushed = self.adb(['-s', serial, 'push', self.config.apk, remote + '.new'], 300)
        if pushed.returncode:
            raise WiredError(f'adb push: {pushed.stderr.strip() or pushed.stdout.strip()}')
        self.shell(serial, f'mv -f {remote}.new {remote}')
        if remote_sha() != self.local_sha:
            raise WiredError(f'{remote} on the phone does not match {self.config.apk} after the push')
        return True


# ---------------------------------------------------------------- command line

def adb_runner(prefix):
    def adb(args, timeout):
        # stdin=DEVNULL: adb shell would otherwise read this process's stdin.
        return subprocess.run([*prefix, *args], capture_output=True, text=True, timeout=timeout,
                              stdin=subprocess.DEVNULL, errors='replace')
    return adb


def adb_setup():
    import rungic_device
    port = int(rungic_device.config().get('RUNGIC_ADB_PORT') or os.environ.get('ANDROID_ADB_SERVER_PORT') or 5037)
    return rungic_device.adb_server(), port


def run(config):
    prefix, port = adb_setup()
    adb = adb_runner(prefix)
    host = WiredHost(config, adb)
    work, pending, guard = queue.Queue(), set(), threading.Lock()

    def enqueue(serial):
        with guard:
            if serial in pending:
                return
            pending.add(serial)
        work.put(serial)

    def worker():
        while True:
            try:
                serial = work.get(timeout=config.recheck_seconds)
            except queue.Empty:
                for serial in host.ready():
                    enqueue(serial)
                continue
            with guard:
                pending.discard(serial)
            try:
                host.ensure(serial)
            except Exception as error:      # one phone's surprise must not end the watch for every phone
                log(f'{serial}: {error!r}')
    def ticker():
        while True:
            time.sleep(TICK)
            try:
                host.tick(usb_serials())
            except Exception as error:      # a surprise here must not end the heartbeats
                log(f'tick: {error!r}')
    threading.Thread(target=worker, daemon=True, name='ensure').start()
    threading.Thread(target=ticker, daemon=True, name='tick').start()
    # SIGTERM ends this like Ctrl-C does, through watch()'s finally: its adb track-devices child goes too.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    log(f'有线授权 on {host.hostname}: phones {", ".join(config.phones)}; apk {config.apk}')
    watch(prefix, port, adb, host, enqueue)


def watch(prefix, port, adb, host, enqueue, popen=subprocess.Popen, sleep=time.sleep, rounds=None):
    """Follow `adb track-devices -l` and hand phones that became ready to enqueue. When the adb server goes
    away or is restarted, track-devices ends: log it, wait until a server this adb may talk to answers
    (check_server; never one this adb would kill) and follow that one. `rounds` bounds it for tests."""
    while rounds is None or (rounds := rounds - 1) >= 0:
        try:
            version = check_server(adb, port)
        except (WiredError, OSError) as error:
            log(f'adb server on port {port}: {error}; again in {RETRY} s')
            sleep(RETRY)
            continue
        log(f'adb server on port {port}: ' + (f'version {version}' if version else 'none yet (adb starts it)'))
        track = popen([*prefix, 'track-devices', '-l'], stdout=subprocess.PIPE, stdin=subprocess.DEVNULL)
        try:
            reader = TrackReader()
            while chunk := os.read(track.stdout.fileno(), 65536):
                for devices in reader.feed(chunk):
                    for serial in host.changes(devices):
                        enqueue(serial)
        finally:
            if track.poll() is None:
                track.terminate()
            code = track.wait()
            track.stdout.close()
        log(f'adb track-devices ended (exit {code}): the adb server went away or restarted; following it again '
            f'in {RETRY} s')
        sleep(RETRY)


def main(argv=None):
    parser = argparse.ArgumentParser(description='有线授权: start the 本机服务 on registered USB phones.')
    parser.add_argument('command', choices=['register', 'unregister', 'run', 'once', 'status'])
    parser.add_argument('serial', nargs='?')
    parser.add_argument('--config', default=str(CONFIG))
    parser.add_argument('--apk', help='register: the APK with the services launcher')
    parser.add_argument('--name', help='register: this host as Rungic 助手 shows it')
    args = parser.parse_args(argv)
    try:
        if args.command in ('register', 'unregister'):
            if not args.serial:
                raise WiredError(f'{args.command} SERIAL')
            register(args.config, args.serial, args.apk and str(Path(args.apk).resolve()), args.name,
                     add=args.command == 'register')
            return 0
        config = load_config(args.config)
        if args.command == 'status':
            print(Path(config.state).expanduser().read_text(), end='')
        elif args.command == 'once':
            if args.serial not in config.phones:
                raise WiredError(f'{args.serial} is not in phones of {args.config}')
            prefix, port = adb_setup()
            adb = adb_runner(prefix)
            check_server(adb, port)
            result = WiredHost(config, adb).ensure(args.serial)
            print(json.dumps(result, ensure_ascii=False))
            return 0 if result['result'] in ('started', 'running', 'skipped') else 1
        else:
            run(config)
    except (WiredError, OSError, json.JSONDecodeError) as error:
        print(f'rungic_wired: {error}', file=sys.stderr)
        return 2
    return 0


if __name__ == '__main__':
    sys.exit(main())

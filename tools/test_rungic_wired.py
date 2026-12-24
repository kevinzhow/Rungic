#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""有线授权 without a phone: rungic_wired.py against a fake adb.

The fake adb is a callable standing in for `adb ARGS` (rungic_wired.WiredHost takes the adb runner as
an argument), with one stand-in phone behind it: its boot state, the APK it holds, the services
launcher (docs/126 §4: start wired|wireless STARTER, status, stop) and Rungic 助手: not installed, an
old build without its provider, or one whose provider content://com.rungic.helper.grant answers
`content call` the way apps/rungic_helper's GrantProvider and GrantRules do. Nothing here starts a
process."""
import json
import socket
import subprocess
import threading

import pytest

import rungic_wired

SERIAL = 'PHONE0000A'
REMOTE = '/data/local/tmp/rungic/services.apk'
LOCAL_SHA = 'a' * 64
ALL_OK = {'calls': {'ok': True}, 'device': {'ok': True}, 'clipboard': {'ok': True}}
DOWN = {'running': False, 'services': {'calls': {'ok': False}, 'device': {'ok': False}, 'clipboard': {'ok': False}}}
GRANT = 'content call --uri content://com.rungic.helper.grant --method '


def done(code=0, out=''):
    return subprocess.CompletedProcess([], code, out, '')


def bundle(values):
    """What `content call` prints: Bundle.toString() of the provider's answer (cmds/content Content.java)."""
    return 'Result: Bundle[{' + ', '.join(f'{k}={v}' for k, v in values.items()) + '}]\n'


class Helper:
    """Rungic 助手's grant settings as GrantSettings keeps them, and its answers (GrantRules.wiredStart)."""

    def __init__(self, start_mode='auto', stopped_by_user=False, refused=()):
        self.start_mode, self.stopped_by_user, self.refused = start_mode, stopped_by_user, set(refused)
        self.hosts, self.last, self.heartbeats = set(), (None, None, 0), []

    def state(self):
        return {'start_mode': self.start_mode, 'stopped_by_user': str(self.stopped_by_user).lower(),
                'hosts': ','.join(sorted(self.hosts)), 'refused_hosts': ','.join(sorted(self.refused)),
                'last_start_by': self.last[0], 'last_start_host': self.last[1], 'last_start_at': self.last[2]}

    def answer(self, host):
        return ('stopped_by_user' if self.stopped_by_user else 'wireless_only' if self.start_mode == 'wireless'
                else 'host_refused' if host in self.refused else 'ok')


class FakePhone:
    """`adb -s SERIAL push|shell …` for one stand-in phone; records every call."""

    def __init__(self, remote_sha='', running=False, helper=None, boot=('1',), start_hangs=False,
                 started_apk=REMOTE, starter=('wireless', 'helper-1'), answers_after=0):
        self.remote_sha, self.running, self.helper = remote_sha, running, helper
        self.boot, self.start_hangs, self.started_apk, self.starter = list(boot), start_hangs, started_apk, starter
        self.answers_after = answers_after          # status calls after a start before every service answers
        self.calls, self.pushed, self.new_sha = [], [], ''

    def status(self):
        if not self.running:
            return 4, DOWN
        answering = self.answers_after <= 0
        self.answers_after -= 1
        services = ALL_OK if answering else dict(ALL_OK, calls={'ok': False, 'error': 'Connection refused'})
        return (0 if answering else 1), {'running': True, 'supervisor': 41, 'grant': self.starter[0],
                                         'starter': self.starter[1], 'apk': self.started_apk, 'services': services}

    def __call__(self, args, timeout):
        self.calls.append(args)
        assert args[:2] == ['-s', SERIAL], args
        if args[2] == 'push':
            self.pushed.append(args[3:])
            self.new_sha = LOCAL_SHA
            return done(0, '1 file pushed')
        assert args[2] == 'shell' and len(args) == 4, args
        command = args[3]
        launcher = f'CLASSPATH={REMOTE} app_process / com.rungic.services.Launcher '
        if command == 'getprop sys.boot_completed':
            return done(0, (self.boot.pop(0) if len(self.boot) > 1 else self.boot[0]) + '\n')
        if command.startswith('sha256sum '):
            return done(0, f'{self.remote_sha}  {REMOTE}\n') if self.remote_sha else done(1, '')
        if command == f'mv -f {REMOTE}.new {REMOTE}':
            self.remote_sha = self.new_sha
            return done(0, '')
        if command == launcher + 'stop':
            self.running = False
            return done(0, json.dumps(DOWN) + '\n')
        if command == launcher + 'status':
            code, status = self.status()
            return done(code, json.dumps(status) + '\n')
        if command.startswith(launcher + 'start '):
            assert command == launcher + 'start wired host-a', command
            if self.start_hangs:
                raise subprocess.TimeoutExpired(args, timeout)
            self.running, self.started_apk, self.starter = True, REMOTE, ('wired', 'host-a')
            return done(0, json.dumps({'running': True, 'started': True}) + '\n')
        if command == f'pm path {rungic_wired.HELPER}':
            return done(0, 'package:/data/app/helper/base.apk\n') if self.helper else done(1, '')
        if command == f'pm grant {rungic_wired.HELPER} android.permission.WRITE_SECURE_SETTINGS':
            assert self.helper
            return done(0, '')
        if command.startswith(GRANT):
            if not isinstance(self.helper, Helper):    # not installed, or a build without the provider
                return done(0, 'Error while accessing provider:com.rungic.helper.grant\n'
                               'java.lang.IllegalArgumentException: Unknown authority com.rungic.helper.grant\n')
            method, _, host = command[len(GRANT):].partition(' --arg ')
            helper = self.helper
            if method == 'state':
                return done(0, bundle(helper.state()))
            reason = helper.answer(host)
            if method == 'wired_start':
                if host not in helper.refused:
                    helper.hosts.add(host)
                return done(0, bundle({'allowed': str(reason == 'ok').lower(), 'reason': reason, **helper.state()}))
            if method == 'wired_heartbeat':
                helper.heartbeats.append(host)
                return done(0, bundle({'ok': 'true'}))
            assert method == 'wired_started', method
            if reason == 'ok':
                helper.last = ('wired', host, 1766464000000)
            return done(0, bundle({'recorded': str(reason == 'ok').lower(), **helper.state()}))
        raise AssertionError(f'unexpected adb shell command: {command}')

    def shells(self, prefix):
        return [c[3] for c in self.calls if c[2] == 'shell' and c[3].startswith(prefix)]

    def launcher(self, sub):
        return self.shells(f'CLASSPATH={REMOTE} app_process / com.rungic.services.Launcher {sub}')

    def order(self, *commands):
        """Index of the first shell call starting with each prefix."""
        shells = [c[3] for c in self.calls if c[2] == 'shell']
        return [next(i for i, c in enumerate(shells) if c.startswith(p)) for p in commands]


def host(phone, tmp_path, phones=(SERIAL,), **config):
    apk = tmp_path / 'rungic.apk'
    apk.write_bytes(b'apk')
    settings = rungic_wired.Config(name='host-a', phones=list(phones), apk=str(apk), remote_apk=REMOTE,
                                   state=str(tmp_path / 'state.json'), **config)
    wired = rungic_wired.WiredHost(settings, phone, sleep=lambda seconds: None)
    wired.local_sha = LOCAL_SHA       # the fake APK's bytes are not what the stand-in phone checks
    return wired


# ---------------------------------------------------------------- adb track-devices -l

LIST = ('PHONE0000A             device usb:4-1.3 product:vantage_cn model:XT2603_1 device:vantage transport_id:6\n'
        'PHONE0000B             device usb:3-5.4 product:portov_cn model:XT2533_4 device:portov transport_id:2\n')


def frame(text):
    return f'{len(text.encode()):04x}{text}'.encode()


# covers: desktop.wired-authorization/E1
def test_track_frames_split_at_their_length_even_two_in_one_read_or_one_across_reads():
    reader = rungic_wired.TrackReader()
    second = 'PHONE0000A             offline usb:4-1.3 transport_id:7\n'
    data = frame(LIST) + frame(second) + frame('')
    lists = reader.feed(data[:10]) + reader.feed(data[10:])
    assert [sorted(found) for found in lists] == [['PHONE0000A', 'PHONE0000B'], ['PHONE0000A'], []]
    assert lists[0]['PHONE0000A'] == rungic_wired.Device('device', '6')
    assert lists[1]['PHONE0000A'] == rungic_wired.Device('offline', '7')


# covers: desktop.wired-authorization/E1
def test_device_states_with_spaces_and_without_details():
    found = rungic_wired.parse_devices(
        'A1  unauthorized usb:1-1 transport_id:3\n'
        'B2  no permissions (missing udev rules? user is in the plugdev group); see [http://developer.android.com/tools/device.html] usb:1-2 transport_id:4\n'
        'C3  authorizing usb:1-3 transport_id:5\n')
    assert found == {'A1': rungic_wired.Device('unauthorized', '3'),
                     'B2': rungic_wired.Device('no permissions (missing udev rules? user is in the plugdev group); '
                                               'see [http://developer.android.com/tools/device.html]', '4'),
                     'C3': rungic_wired.Device('authorizing', '5')}


# covers: desktop.wired-authorization/E2
def test_only_registered_phones_that_become_ready_are_acted_on(tmp_path):
    wired = host(FakePhone(), tmp_path)
    ready = rungic_wired.Device('device', '6')
    assert wired.changes({SERIAL: ready, 'PHONE0000B': rungic_wired.Device('device', '2')}) == [SERIAL]
    assert wired.changes({SERIAL: ready, 'PHONE0000B': rungic_wired.Device('offline', '2')}) == []   # another phone changed
    assert wired.changes({SERIAL: rungic_wired.Device('offline', '6')}) == []                         # cable out / reboot
    assert wired.changes({}) == []
    assert wired.changes({SERIAL: rungic_wired.Device('device', '9')}) == [SERIAL]                    # back
    assert wired.changes({SERIAL: rungic_wired.Device('device', '10')}) == [SERIAL]                   # re-enumerated
    assert wired.phones[SERIAL]['adb'] == 'device'


# covers: desktop.wired-authorization/E2
def test_an_unregistered_phone_is_never_touched(tmp_path):
    phone = FakePhone()
    wired = host(phone, tmp_path, phones=['OTHER'])
    assert wired.changes({SERIAL: rungic_wired.Device('device', '6')}) == []
    assert phone.calls == []


# ---------------------------------------------------------------- starting the 本机服务

START = 'CLASSPATH=' + REMOTE + ' app_process / com.rungic.services.Launcher start'
STATUS = 'CLASSPATH=' + REMOTE + ' app_process / com.rungic.services.Launcher status'


# covers: desktop.wired-authorization/E3
def test_without_rungic_helper_a_registered_phone_gets_the_apk_and_the_services_started_then_checked(tmp_path):
    phone = FakePhone(remote_sha='b' * 64)
    wired = host(phone, tmp_path)
    result = wired.ensure(SERIAL)
    assert phone.pushed == [[str(tmp_path / 'rungic.apk'), REMOTE + '.new']]   # renamed over the old one
    assert phone.launcher('stop') == [] and phone.launcher('start') == [START + ' wired host-a']
    assert result['result'] == 'started' and result['authorization'] == 'wired' and result['helper'] == 'absent'
    assert result['launcherExit'] == 0 and result['status']['grant'] == 'wired' and result['status']['starter'] == 'host-a'
    assert phone.shells('pm grant') == []
    assert json.loads((tmp_path / 'state.json').read_text())['phones'][SERIAL]['last']['result'] == 'started'


# covers: desktop.wired-authorization/E3
def test_a_start_is_verified_by_status_until_every_service_answers(tmp_path):
    phone = FakePhone(answers_after=2)
    assert host(phone, tmp_path).ensure(SERIAL)['result'] == 'started'
    assert len(phone.launcher('status')) == 4            # before, then three after the start


# covers: desktop.wired-authorization/E3
def test_services_that_never_all_answer_are_a_failure(tmp_path):
    phone = FakePhone(answers_after=99)
    result = host(phone, tmp_path, answer_timeout=4).ensure(SERIAL)
    assert result['result'] == 'failed' and 'answer' in result['error']


# covers: desktop.wired-authorization/E3
def test_the_same_apk_is_not_pushed_again_and_running_services_are_left_alone(tmp_path):
    phone = FakePhone(remote_sha=LOCAL_SHA, running=True, helper=Helper())
    result = host(phone, tmp_path).ensure(SERIAL)
    assert phone.pushed == [] and phone.launcher('start') == []
    assert result['result'] == 'running' and result['status']['starter'] == 'helper-1'   # who started them
    assert phone.shells(GRANT + 'wired_start') == [] and phone.shells('pm grant') == []


# covers: desktop.wired-authorization/E3
def test_answering_services_from_another_apk_are_left_alone(tmp_path):
    # Rungic 助手 (无线授权) or another starter runs them from its own APK path: a start from ours would
    # stop theirs first (docs/126 §4), so two starters with different paths would keep replacing each other.
    phone = FakePhone(remote_sha=LOCAL_SHA, running=True, started_apk='/data/local/tmp/other.apk')
    result = host(phone, tmp_path).ensure(SERIAL)
    assert result['result'] == 'running' and result['status']['apk'] == '/data/local/tmp/other.apk'
    assert phone.launcher('start') == [] and phone.launcher('stop') == []


# covers: desktop.wired-authorization/E3
def test_services_from_another_apk_that_do_not_all_answer_are_restarted_from_ours(tmp_path):
    phone = FakePhone(remote_sha=LOCAL_SHA, running=True, started_apk='/data/local/tmp/other.apk', answers_after=1)
    assert host(phone, tmp_path).ensure(SERIAL)['result'] == 'started'
    assert phone.launcher('start') == [START + ' wired host-a']


# covers: desktop.wired-authorization/E3
def test_a_new_apk_restarts_services_that_run_the_old_one(tmp_path):
    phone = FakePhone(remote_sha='b' * 64, running=True)
    result = host(phone, tmp_path).ensure(SERIAL)
    assert result['result'] == 'started' and result['apkPushed'] is True
    stop, start = phone.order(STATUS.replace('status', 'stop'), START)
    assert stop < start


# covers: desktop.wired-authorization/E4
def test_rungic_helper_is_asked_before_the_start_and_told_after_it_then_gets_write_secure_settings(tmp_path):
    helper = Helper()
    phone = FakePhone(helper=helper)
    result = host(phone, tmp_path).ensure(SERIAL)
    assert result['result'] == 'started' and result['helper'] == 'ok'
    asked, started, told, granted = phone.order(GRANT + 'wired_start --arg host-a', START, GRANT + 'wired_started --arg host-a',
                                                'pm grant ' + rungic_wired.HELPER)
    assert asked < started < told < granted
    assert helper.hosts == {'host-a'} and helper.last[:2] == ('wired', 'host-a')   # the first wired_start registered host-a


# covers: desktop.wired-authorization/E4
@pytest.mark.parametrize('helper, reason', [(Helper(start_mode='wireless'), 'wireless_only'),
                                            (Helper(refused={'host-a'}), 'host_refused'),
                                            (Helper(stopped_by_user=True), 'stopped_by_user')])
def test_nothing_starts_when_rungic_helper_says_no(tmp_path, helper, reason):
    phone = FakePhone(helper=helper)
    result = host(phone, tmp_path).ensure(SERIAL)
    assert result['result'] == 'skipped' and result['reason'] == reason
    assert phone.launcher('start') == [] and phone.shells(GRANT + 'wired_started') == []
    assert phone.shells('pm grant') == []


# covers: desktop.wired-authorization/E4
def test_services_the_user_stopped_in_rungic_helper_are_stopped_by_the_host(tmp_path):
    phone = FakePhone(remote_sha=LOCAL_SHA, running=True, helper=Helper(stopped_by_user=True))
    result = host(phone, tmp_path).ensure(SERIAL)
    assert result['result'] == 'stopped' and result['reason'] == 'stopped_by_user'
    assert len(phone.launcher('stop')) == 1 and phone.launcher('start') == [] and not phone.running


# covers: desktop.wired-authorization/E4
def test_services_running_under_wireless_only_or_another_host_are_left_alone(tmp_path):
    phone = FakePhone(remote_sha=LOCAL_SHA, running=True, helper=Helper(start_mode='wireless'))
    assert host(phone, tmp_path).ensure(SERIAL)['result'] == 'running'
    assert phone.launcher('stop') == []


# covers: desktop.wired-authorization/E4
def test_a_helper_build_without_the_provider_counts_as_no_helper_but_still_gets_its_permission(tmp_path):
    phone = FakePhone(helper='old')
    result = host(phone, tmp_path).ensure(SERIAL)
    assert result['result'] == 'started' and result['helper'] == 'no-provider'
    assert phone.shells('pm grant') == [f'pm grant {rungic_wired.HELPER} android.permission.WRITE_SECURE_SETTINGS']


# covers: desktop.wired-authorization/E4
def test_the_providers_answer_is_read_from_content_calls_output():
    out = ('Result: Bundle[{allowed=false, reason=host_refused, start_mode=auto, stopped_by_user=false, '
           'hosts=mac-mini,host-a, refused_hosts=host-a, last_start_by=null, last_start_host=null, last_start_at=0}]\n')
    assert rungic_wired.parse_bundle(out) == {
        'allowed': 'false', 'reason': 'host_refused', 'start_mode': 'auto', 'stopped_by_user': 'false',
        'hosts': 'mac-mini,host-a', 'refused_hosts': 'host-a', 'last_start_by': 'null', 'last_start_host': 'null',
        'last_start_at': '0'}
    assert rungic_wired.parse_bundle('Error while accessing provider:com.rungic.helper.grant\n') is None


# covers: desktop.wired-authorization/E3
def test_a_start_that_does_not_return_is_a_failure(tmp_path):
    phone = FakePhone(start_hangs=True)
    result = host(phone, tmp_path, start_timeout=5).ensure(SERIAL)
    assert result['result'] == 'failed' and 'did not return' in result['error']


# covers: desktop.wired-authorization/E3
def test_a_booting_phone_is_waited_for(tmp_path):
    phone = FakePhone(boot=('', '0', '1'))
    assert host(phone, tmp_path).ensure(SERIAL)['result'] == 'started'
    assert sum(1 for c in phone.calls if c[3:] == ['getprop sys.boot_completed']) == 3


# covers: desktop.wired-authorization/E3
def test_a_phone_that_never_finishes_booting_is_a_failure(tmp_path):
    phone = FakePhone(boot=('0',))
    result = host(phone, tmp_path, boot_timeout=3).ensure(SERIAL)
    assert result['result'] == 'failed' and 'boot' in result['error'] and phone.launcher('start') == []


# ---------------------------------------------------------------- never kill the host's adb server

def fake_server(reply):
    listener = socket.socket()
    listener.bind(('127.0.0.1', 0))
    listener.listen(1)

    def serve():
        conn, _ = listener.accept()
        conn.recv(64)
        conn.sendall(reply)
        conn.close()
        listener.close()
    threading.Thread(target=serve, daemon=True).start()
    return listener.getsockname()[1]


def adb_version(version):
    return lambda args, timeout: done(0, f'Android Debug Bridge version 1.0.{version}\nVersion 37.0.0-1\n')


# covers: desktop.wired-authorization/E5
def test_a_server_of_another_version_is_refused_not_killed():
    port = fake_server(b'OKAY00040028')
    with pytest.raises(rungic_wired.WiredError, match='40.*41'):
        rungic_wired.check_server(adb_version(41), port)


# covers: desktop.wired-authorization/E5
def test_a_server_of_the_same_version_or_none_is_fine():
    assert rungic_wired.check_server(adb_version(41), fake_server(b'OKAY00040029')) == 41
    unused = socket.socket()
    unused.bind(('127.0.0.1', 0))
    port = unused.getsockname()[1]
    unused.close()
    assert rungic_wired.check_server(adb_version(41), port) is None


# covers: desktop.wired-authorization/E2
def test_phones_are_registered_and_unregistered_by_a_command_on_the_host(tmp_path, capsys):
    path = tmp_path / 'config/wired.json'
    assert rungic_wired.main(['register', SERIAL, '--config', str(path)]) == 2      # no APK yet
    assert 'apk' in capsys.readouterr().err
    assert rungic_wired.main(['register', SERIAL, '--apk', '/srv/rungic.apk', '--name', 'host-a', '--config', str(path)]) == 0
    assert rungic_wired.main(['register', 'SECOND', '--config', str(path)]) == 0
    config = rungic_wired.load_config(path)
    assert config.phones == [SERIAL, 'SECOND'] and config.apk == '/srv/rungic.apk' and config.name == 'host-a'
    assert config.remote_apk == rungic_wired.Config.remote_apk
    assert rungic_wired.main(['unregister', SERIAL, '--config', str(path)]) == 0
    assert rungic_wired.load_config(path).phones == ['SECOND']
    assert rungic_wired.main(['once', SERIAL, '--config', str(path)]) == 2           # no longer registered
    path.write_text('{"apk": "/srv/rungic.apk", "phones": []}')
    with pytest.raises(rungic_wired.WiredError, match='phones'):
        rungic_wired.load_config(path)


# ---------------------------------------------------------------- following adb track-devices -l

class FakeTrack:
    """`adb track-devices -l` as a child process: its output through a real pipe, then end of file
    (the server went away) or nothing more (still running)."""

    def __init__(self, data, ends=True):
        read, write = __import__('os').pipe()
        __import__('os').write(write, data)
        self.write = write
        if ends:
            __import__('os').close(write)
        self.stdout = open(read, 'rb')
        self.ended = ends
        self.terminated = False

    def poll(self):
        return 0 if self.ended else None

    def terminate(self):
        self.terminated = self.ended = True
        __import__('os').close(self.write)

    def wait(self, timeout=None):
        return 0 if not self.terminated else -15


class Watched:
    def __init__(self, tracks, servers):
        self.tracks, self.servers, self.started, self.slept, self.ready = list(tracks), list(servers), [], [], []

    def popen(self, argv, **kwargs):
        self.started.append(argv)
        return self.tracks.pop(0)

    def check(self, adb, port):
        server = self.servers.pop(0)
        if isinstance(server, Exception):
            raise server
        return server


# covers: desktop.wired-authorization/E5
def test_the_watch_survives_the_adb_server_going_away_and_a_server_it_must_not_use(tmp_path, monkeypatch):
    watched = Watched([FakeTrack(frame(LIST)), FakeTrack(frame(LIST.replace('transport_id:6', 'transport_id:1')))],
                      [41, ConnectionResetError('reset by peer'),
                       rungic_wired.WiredError('the adb server on port 5037 speaks version 40, this adb 41'), None])
    monkeypatch.setattr(rungic_wired, 'check_server', watched.check)
    wired = host(FakePhone(), tmp_path)
    rungic_wired.watch(['adb'], 5037, None, wired, watched.ready.append, popen=watched.popen,
                       sleep=watched.slept.append, rounds=4)
    assert len(watched.started) == 2                       # no adb run while the server is wrong or unreachable
    assert watched.ready == [SERIAL, SERIAL]               # the new server's transport: checked again
    assert len(watched.slept) == 4


# covers: desktop.wired-authorization/E5
def test_stopping_the_host_ends_its_adb_track_devices_child(tmp_path, monkeypatch):
    track = FakeTrack(frame(LIST), ends=False)
    watched = Watched([track], [41])
    monkeypatch.setattr(rungic_wired, 'check_server', watched.check)

    def stop(serial):
        raise SystemExit(0)                                 # what the SIGTERM handler raises
    with pytest.raises(SystemExit):
        rungic_wired.watch(['adb'], 5037, None, host(FakePhone(), tmp_path), stop, popen=watched.popen,
                           sleep=watched.slept.append)
    assert track.terminated


# ---------------------------------------------------------------- the phone is on the cable but adb does not reach it

class Clock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now


def ticking(phone, tmp_path, **config):
    wired, clock = host(phone, tmp_path, **config), Clock()
    wired.clock = clock
    return wired, clock


# covers: desktop.wired-authorization/E6
def test_a_registered_phone_on_usb_that_adb_does_not_list_for_60_s_is_reported_once_until_adb_has_it(tmp_path, capsys):
    phone = FakePhone()
    wired, clock = ticking(phone, tmp_path)
    wired.changes({})                                           # adb: absent
    wired.tick({SERIAL, 'PHONE0000B'})
    clock.now += 59
    wired.tick({SERIAL})
    assert 'adb does not reach it' not in capsys.readouterr().out
    clock.now += 1
    wired.tick({SERIAL})
    clock.now += 60
    wired.tick({SERIAL})
    out = capsys.readouterr().out
    assert out.count('adb does not reach it') == 1 and f'{SERIAL}: on USB' in out and 'for 60 s' in out
    state = json.loads((tmp_path / 'state.json').read_text())['phones'][SERIAL]
    assert state['problem'] == 'usb-without-adb' and state['usbWithoutAdbSince']
    wired.changes({SERIAL: rungic_wired.Device('device', '16')})
    wired.tick({SERIAL})
    assert 'adb reaches it again' in capsys.readouterr().out
    assert 'problem' not in json.loads((tmp_path / 'state.json').read_text())['phones'][SERIAL]
    assert phone.calls == [['-s', SERIAL, 'shell', GRANT + 'wired_heartbeat --arg host-a']]


# covers: desktop.wired-authorization/E6
def test_off_usb_or_unregistered_is_not_a_problem(tmp_path, capsys):
    wired, clock = ticking(FakePhone(), tmp_path)
    wired.changes({})
    for _ in range(3):
        wired.tick({'PHONE0000B'})          # cable out (or another phone): nothing to say
        clock.now += 60
    assert 'adb does not reach it' not in capsys.readouterr().out


# covers: desktop.wired-authorization/E6
def test_the_helper_hears_a_heartbeat_every_60_s_while_adb_has_the_phone(tmp_path):
    helper = Helper()
    phone = FakePhone(helper=helper)
    wired, clock = ticking(phone, tmp_path)
    wired.tick({SERIAL})                    # not in adb yet: no heartbeat
    wired.changes({SERIAL: rungic_wired.Device('device', '6')})
    wired.tick({SERIAL})
    clock.now += 30
    wired.tick({SERIAL})
    assert helper.heartbeats == ['host-a']
    clock.now += 30
    wired.tick({SERIAL})
    assert helper.heartbeats == ['host-a', 'host-a']
    wired.changes({SERIAL: rungic_wired.Device('offline', '6')})
    clock.now += 120
    wired.tick({SERIAL})
    assert helper.heartbeats == ['host-a', 'host-a']
    assert json.loads((tmp_path / 'state.json').read_text())['phones'][SERIAL]['heartbeat'] == 'ok'


# covers: desktop.wired-authorization/E6
def test_a_helper_without_the_heartbeat_is_said_once_and_a_failing_adb_does_not_end_the_ticks(tmp_path, capsys):
    phone = FakePhone(helper='old')
    wired, clock = ticking(phone, tmp_path)
    wired.changes({SERIAL: rungic_wired.Device('device', '6')})
    for _ in range(3):
        wired.tick({SERIAL})
        clock.now += 60
    assert capsys.readouterr().out.count('heartbeat: no answer') == 1
    assert len(phone.shells(GRANT + 'wired_heartbeat')) == 3

    def broken(args, timeout):
        raise subprocess.TimeoutExpired(args, timeout)
    wired.adb = broken
    wired.tick({SERIAL})                    # logged, not raised
    assert 'heartbeat' in capsys.readouterr().out


# covers: desktop.wired-authorization/E6
def test_usb_serials_come_from_sysfs(tmp_path):
    for name, serial in [('4-1.2', 'PHONE0000A\n'), ('3-5.4', 'PHONE0000B\n'), ('usb1', '0000:00:14.0\n')]:
        (tmp_path / name).mkdir()
        (tmp_path / name / 'serial').write_text(serial)
    (tmp_path / '4-1.2:1.0').mkdir()                                  # an interface: no serial
    assert rungic_wired.usb_serials(tmp_path) == {'PHONE0000A', 'PHONE0000B', '0000:00:14.0'}
    assert rungic_wired.usb_serials(tmp_path / 'none') == set()      # not Linux: nothing known

# SPDX-License-Identifier: MIT
"""A device backend remains reachable with the UI absent; uncertain submissions never replay."""
import importlib.util
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import threading
import uuid

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tools'))
import pq
sys.path.insert(0, str(pq.pinned('rungic-link') / 'gateway/platform'))
import rungic_platform_transport as transport


class Backend:
    def __init__(self, path, reply):
        self.path, self.reply, self.requests = str(path), reply, []
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.bind(self.path)
        self.sock.listen(4)
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    def serve(self):
        conn, _ = self.sock.accept()
        with conn:
            raw = conn.makefile('rb').readline()
            if raw:
                self.requests.append(json.loads(raw))
                if self.reply is not None:
                    conn.sendall(self.reply)

    def close(self):
        self.sock.close()
        self.thread.join(timeout=2)


# covers: desktop.host-bridges/E4 desktop.network/E8 desktop.sms/E4
# covers[consumer]: iface:network iface:telephony iface:device-backend
@pytest.mark.parametrize('op', ['network-get', 'wifi', 'network-wifi', 'telephony', 'sms', 'bluetooth', 'container-memory'])
def test_device_request_succeeds_without_any_ui_socket(tmp_path, monkeypatch, op):
    monkeypatch.delenv('RUNGIC_PLATFORM_SOCKET', raising=False)
    backend = Backend(tmp_path / 'device', b'{"ok":true}\n')
    monkeypatch.setenv('RUNGIC_DEVICE_SOCKET', backend.path)
    try:
        assert transport.request({'op': op}) == {'ok': True}
        assert backend.requests == [{'op': op}]
    finally:
        backend.close()


# covers: desktop.host-bridges/E4 desktop.sms/E2 desktop.sms/E4
# covers[consumer]: iface:telephony
@pytest.mark.parametrize('reply,exception', [(None, ConnectionError), (b'{"status":"sent"}', ConnectionError),
                                            (b'[]\n', ValueError), (b'x' * 129 + b'\n', transport.ResponseTooLarge)])
def test_ambiguous_submission_never_falls_back_to_a_live_ui(tmp_path, monkeypatch, reply, exception):
    backend = Backend(tmp_path / 'device', reply)
    ui = socket.socket(socket.AF_UNIX)
    ui.bind(str(tmp_path / 'ui')); ui.listen(4); ui.settimeout(0.05)
    monkeypatch.setenv('RUNGIC_DEVICE_SOCKET', backend.path)
    try:
        with pytest.raises(exception) as raised:
            transport.request({'op': 'sms', 'action': 'send', 'to': '10000', 'text': 'test'},
                              ui_socket=str(tmp_path / 'ui'), limit=128)
        if exception is transport.ResponseTooLarge:
            assert isinstance(raised.value, ValueError)
        assert len(backend.requests) == 1
        with pytest.raises(TimeoutError):
            ui.accept()
    finally:
        backend.close(); ui.close()


# covers: desktop.host-bridges/E4
# covers[consumer]: iface:platform-bridge
def test_presentation_and_mixed_watches_stay_on_the_ui_endpoint(tmp_path, monkeypatch):
    monkeypatch.setenv('RUNGIC_DEVICE_SOCKET', 'device')
    assert transport.endpoint({'op': 'display-get'}, 'ui') == 'ui'
    assert transport.endpoint({'op': 'watch', 'topics': ['network', 'capture']}, 'ui') == 'ui'
    assert transport.endpoint({'op': 'watch', 'topics': ['network', 'telephony']}, 'ui') == 'device'
    monkeypatch.delenv('RUNGIC_DEVICE_SOCKET')
    assert transport.endpoint({'op': 'sms'}, 'explicit-contract-endpoint') == 'explicit-contract-endpoint'


# covers: desktop.host-bridges/E4 desktop.sms/E4
def test_unexpected_default_backend_identity_is_rejected_before_sending(monkeypatch):
    path = '\0rungic-test-' + uuid.uuid4().hex
    monkeypatch.setattr(transport, 'DEVICE_DEFAULT', path)
    monkeypatch.delenv('RUNGIC_DEVICE_SOCKET', raising=False)
    monkeypatch.delenv('RUNGIC_PLATFORM_SOCKET', raising=False)
    backend = Backend(path, None)
    try:
        if os.getuid() == 0:
            pytest.skip('This check needs an unprivileged provider')
        with pytest.raises(PermissionError):
            transport.request({'op': 'sms'})
        assert backend.requests == []
    finally:
        backend.close()


# covers: agent.voice/E9
def test_execution_is_owned_by_the_user_manager_and_preserves_the_login_environment(tmp_path):
    spec = importlib.util.spec_from_file_location('workspace_unit', ROOT / 'tools/tests/test_workspace_unit.py')
    module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    sections = module.unit(ROOT / 'agent/assistant/rungic-voice-agent.service')
    for entries in sections.values():
        for key, value in entries:
            if key in module.STOPPED_WITH:
                assert not any(name in value for name in module.SESSION)
    assert dict(sections['Install'])['WantedBy'] == 'default.target'
    # No screen, Android mount or preexisting session environment is needed to invoke execution.
    script = ROOT / 'agent/assistant/rungic-agent-start'
    result = subprocess.run(['sh', str(script), sys.executable, '-c', 'import os; print(os.getuid())'],
                            env={'PATH': os.environ['PATH'], 'HOME': str(tmp_path)},
                            capture_output=True, text=True, check=True)
    assert result.stdout.strip() == str(os.getuid())
    keepalive = module.unit(ROOT / 'agent/assistant/rungic-agent-user.service')
    assert dict(keepalive['Service'])['ExecCondition'] == '/usr/bin/getent passwd 1000'
    assert 'enable-linger' in dict(keepalive['Service'])['ExecStart']


def supervisor(tmp_path, group='0::/\n', rc=1, name='android-device', fakes=None):
    """Run the production watcher with every Android filesystem/command redirected to a sandbox,
    installed as `name` (android-device or android-media: the same script, docs/117)."""
    base, states, proc = tmp_path / 'base', tmp_path / 'state', tmp_path / 'proc'
    state = states / name.removeprefix('android-')
    for path in (base, states, proc / 'self', tmp_path / 'bin'):
        path.mkdir(parents=True)
    (base / (name.removeprefix('android-') + '.enabled')).touch()
    (proc / 'self/cgroup').write_text(group)
    text = (ROOT / 'system/android-device').read_text()
    text = text.replace('/data/adb/rungic-plasma', str(base)).replace(
        '/data/adb/rungic-lxc/runtime/var/lib/lxc/plasma/state/host/', str(states) + '/')
    text = text.replace('/proc/', str(proc) + '/')
    # The production script resolves the root provider from its own directory (system/root-provider).
    (base / 'root-provider').write_text('RUNGIC_BUSYBOX=/data/adb/magisk/busybox\nRUNGIC_MAGISK=\n')
    for mount in ('/sys/fs/cgroup', '/dev/memcg', '/dev/cpuctl', '/dev/stune'):
        path = tmp_path / mount.lstrip('/'); path.mkdir(parents=True)
        (path / 'cgroup.procs').touch()
        text = text.replace(mount, str(path))
    script = tmp_path / name; script.write_text(text)
    calls = tmp_path / 'calls'
    commands = {'id': 'echo 0', 'stat': 'echo 10000', 'pm': 'echo package:/tmp/candidate.apk',
                'app_process': f'echo launch >> "{calls}"; echo PRIVATE-CONTENT; exit {rc}',
                'sleep': f'echo delay-$1 >> "{calls}"', **(fakes or {})}
    for name, body in commands.items():
        path = tmp_path / 'bin' / name; path.write_text('#!/bin/sh\n' + body + '\n'); path.chmod(0o755)
    result = subprocess.run(['sh', str(script), 'watch'], env={**os.environ, 'PATH': str(tmp_path / 'bin') + ':' + os.environ['PATH']},
                            capture_output=True, text=True, timeout=10)
    return result, calls, state


# covers: desktop.host-bridges/E5
@pytest.mark.parametrize('name', ['android-device', 'android-media'])
def test_supervisor_has_finite_recovery_without_container_restarts_or_payload_logs(tmp_path, name):
    result, calls, state = supervisor(tmp_path, name=name)
    assert result.returncode == 1
    assert calls.read_text().splitlines() == ['launch', 'delay-3', 'launch', 'delay-12', 'launch', 'delay-27',
                                             'launch', 'delay-30', 'launch']
    log = (state / 'lifecycle.log').read_text()
    assert 'restart-limit' in log and log.count('backend-exit code=1') == 5
    assert 'PRIVATE-CONTENT' not in log + result.stdout + result.stderr
    assert 'lxc-stop' not in (ROOT / 'system/android-device').read_text()
    # Each backend its own state, flag and lock; the media backend's state reachable by the desktop user.
    assert oct(state.stat().st_mode & 0o777) == ('0o711' if name == 'android-media' else '0o700')


# covers: desktop.host-bridges/E7
@pytest.mark.parametrize('name', ['android-device', 'android-media'])
def test_a_backend_that_ends_after_an_apk_update_restarts_from_the_new_path(tmp_path, name):
    """`pm install -r` deletes the APK a backend runs from; the backend ends (ApkWatch, exit 0) and the
    watch loop starts it again with what `pm path` says now (G100 2026-12-22)."""
    pm_path, calls = tmp_path / 'pm-path', tmp_path / 'calls'
    pm_path.write_text('/data/app/~~old/com.rungic.plasma-1/base.apk')
    enabled = tmp_path / 'base' / (name.removeprefix('android-') + '.enabled')
    # First run: the APK is replaced under it and it ends cleanly. Second run: the operator stops it.
    app = (f'echo "launch CLASSPATH=$CLASSPATH arg=$4" >> "{calls}"\n'
           f'if [ -s "{tmp_path}/replaced" ]; then rm -f "{enabled}"; exit 0; fi\n'
           f'echo yes > "{tmp_path}/replaced"; echo /data/app/~~new/com.rungic.plasma-2/base.apk > "{pm_path}"; exit 0')
    result, calls, state = supervisor(tmp_path, name=name, fakes={'pm': f'echo "package:$(cat "{pm_path}")"', 'app_process': app})
    assert result.returncode == 0, result.stderr
    assert calls.read_text().splitlines() == [
        'launch CLASSPATH=/data/app/~~old/com.rungic.plasma-1/base.apk arg=/data/app/~~old/com.rungic.plasma-1/base.apk',
        'delay-3',
        'launch CLASSPATH=/data/app/~~new/com.rungic.plasma-2/base.apk arg=/data/app/~~new/com.rungic.plasma-2/base.apk']
    log = (state / 'lifecycle.log').read_text()
    assert log.count('backend-exit code=0') == 2 and 'restart-limit' not in log
    assert (tmp_path / 'base' / (name.removeprefix('android-') + '-apk')).read_text().strip().endswith('~~new/com.rungic.plasma-2/base.apk')


# covers: desktop.host-bridges/E7
def test_the_clipboard_backend_restarts_from_the_new_path_too(tmp_path):
    """system/android-clipboard runs ClipboardDaemon as shell with CLASSPATH set to `pm path`, read
    again before every start: the APK ApkWatch watches there."""
    base, state, bin_ = tmp_path / 'base', tmp_path / 'state', tmp_path / 'bin'
    for path in (base, bin_):
        path.mkdir()
    (base / 'clipboard.enabled').touch()
    (base / 'root-provider').write_text('RUNGIC_BUSYBOX=/data/adb/magisk/busybox\nRUNGIC_MAGISK=\n')
    text = (ROOT / 'system/android-clipboard').read_text().replace('/data/adb/rungic-plasma', str(base)).replace(
        '/data/adb/rungic-lxc/runtime/var/lib/lxc/plasma/state/host/clipboard', str(state))
    script = tmp_path / 'android-clipboard'; script.write_text(text)
    pm_path, calls = tmp_path / 'pm-path', tmp_path / 'calls'
    pm_path.write_text('/data/app/~~old/com.rungic.plasma-1/base.apk')
    app = (f'echo "launch CLASSPATH=$CLASSPATH" >> "{calls}"\n'
           f'if [ -s "{tmp_path}/replaced" ]; then rm -f "{base}/clipboard.enabled"; exit 0; fi\n'
           f'echo yes > "{tmp_path}/replaced"; echo /data/app/~~new/com.rungic.plasma-2/base.apk > "{pm_path}"; exit 0')
    fakes = {'id': 'echo 0', 'stat': 'echo 10000', 'chown': 'true', 'pm': f'echo "package:$(cat "{pm_path}")"',
             'su': '[ "$1" = 2000 ] && [ "$2" = -c ] && exec sh -c "$3"', 'app_process': app,
             'sleep': f'echo delay-$1 >> "{calls}"'}
    for command, body in fakes.items():
        path = bin_ / command; path.write_text('#!/bin/sh\n' + body + '\n'); path.chmod(0o755)
    result = subprocess.run(['sh', str(script), 'watch'], env={**os.environ, 'PATH': str(bin_) + ':' + os.environ['PATH']},
                            capture_output=True, text=True, timeout=10)
    assert result.returncode == 0, result.stderr
    assert calls.read_text().splitlines() == ['launch CLASSPATH=/data/app/~~old/com.rungic.plasma-1/base.apk', 'delay-3',
                                             'launch CLASSPATH=/data/app/~~new/com.rungic.plasma-2/base.apk']


# covers: desktop.host-bridges/E5
def test_supervisor_refuses_to_run_inside_an_app_freezer_group(tmp_path):
    result, calls, state = supervisor(tmp_path, '0::/apps/uid_10123/pid_1234\n')
    assert result.returncode != 0 and not calls.exists()
    assert 'inherited-app-cgroup' in (state / 'lifecycle.log').read_text()


# covers: agent.voice/E9
@pytest.mark.parametrize('enabled', [True, False])
def test_agent_upgrade_refreshes_targets_only_for_an_enabled_service(tmp_path, enabled):
    """An old graphical-session enable must migrate; an administrator's disable must survive."""
    calls = tmp_path / 'calls'
    ctl = tmp_path / 'systemctl'
    ctl.write_text('#!/bin/sh\n'
                   f'echo "$*" >> "{calls}"\n'
                   f'if [ "$2" = is-enabled ]; then exit {0 if enabled else 1}; fi\n')
    ctl.chmod(0o755)
    env = {**os.environ, 'PATH': str(tmp_path) + ':' + os.environ['PATH'], 'DPKG_ROOT': ''}
    script = ROOT / 'packaging/rungic-voice-agent/postinst'
    subprocess.run(['sh', str(script), 'configure'], env=env, check=True)
    seen = calls.read_text().splitlines()
    assert any(' enable ' in line for line in seen) == enabled
    # Removal or an offline rootfs operation must not alter the running host's enable state.
    calls.unlink()
    subprocess.run(['sh', str(script), 'remove'], env=env, check=True)
    subprocess.run(['sh', str(script), 'configure'], env={**env, 'DPKG_ROOT': '/offline'}, check=True)
    assert not calls.exists()

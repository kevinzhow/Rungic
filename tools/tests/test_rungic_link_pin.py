# SPDX-License-Identifier: MIT
"""What Rungic ships from kevinzhow/rungic-link (packages/rungic-link, docs/123): the phone services in the APK,
their Python clients and Android's screen Host in the packages. That repository is their one source, so its own
tests of them run here, from the pinned commit; and no copy of a pinned file comes back into this repository."""
import functools
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tools'))
import pq  # noqa: E402
import rungic_package  # noqa: E402

LINK = pq.pinned('rungic-link')

SERVICES = [
    # covers: desktop.host-bridges/E7
    'ApkWatchTest',
    # covers: desktop.rungic-link-nonroot/E4
    'BatteryDumpTest',
    # covers: desktop.rungic-link-nonroot/E3
    'CallSlotsTest', 'DtmfTest', 'ToneGateTest',
    # covers: desktop.rungic-link-android/E8
    'DisplayPowerTest',
    # covers: desktop.rungic-link/E10
    'JitterBufferTest',
    # covers: desktop.rungic-link-android/E2
    'MirrorRefreshRestoreTest',
    # covers: desktop.rungic-link-nonroot/E1
    'RestartsTest',
    # covers: desktop.rungic-link-nonroot/E2
    'ServiceModeTest',
    # covers: desktop.rungic-link-android/E7
    'SharedPathsTest',
    # covers: desktop.rungic-link-nonroot/E5
    'TokenTest',
]

CLIENTS = [
    # covers: agent.cellular-call/E5
    'test_cellular_audio.py',
    # covers: desktop.rungic-link-android/E2 desktop.rungic-link-android/E4 desktop.rungic-link-android/E5
    # covers: desktop.rungic-link-android/E6 desktop.rungic-link-android/E8 desktop.rungic-link-gateway-mode/E8
    'test_rungic_android_host.py',
    # covers: desktop.rungic-link-nonroot/E6 desktop.rungic-link-gateway-mode/E7 desktop.rungic-link-gateway-mode/E8
    'test_rungic_gateway.py',
    # covers: desktop.rungic-link-nonroot/E5 desktop.rungic-link-gateway-mode/E8
    'test_rungic_services.py',
]


@functools.cache
def services_tests(out):
    """services/test.sh once: every plain-Java test there. -> (names that failed, its output)"""
    result = subprocess.run(['sh', str(LINK / 'services/test.sh')], capture_output=True, text=True,
                            env=dict(os.environ, RUNGIC_SERVICES_OUT=str(out)))
    said = result.stdout + result.stderr
    failed = re.search(r'^FAILED:(.*)$', said, re.M)
    assert result.returncode == 0 or failed, said[-3000:]
    return (failed[1].split() if failed else []), said


@pytest.fixture(scope='module')
def services_out(tmp_path_factory):
    return tmp_path_factory.mktemp('services')


@pytest.mark.skipif(not (shutil.which('javac') and shutil.which('java')), reason='JDK required')
@pytest.mark.parametrize('name', SERVICES)
def test_the_phone_services_own_tests_pass(name, services_out):
    failed, said = services_tests(services_out)
    assert 'javac' not in failed and name not in failed, said[-3000:]


def test_every_services_test_is_listed_here():
    """A test added there names what it covers here (SERVICES), and services/test.sh runs it."""
    there = {path.stem for path in (LINK / 'services/tests').glob('*Test.java')}
    run = set(re.findall(r'^\s*java -cp \S+ [\w.]+\.(\w+Test)\b', (LINK / 'services/test.sh').read_text(), re.M))
    assert there == run == set(SERVICES)


@pytest.mark.parametrize('name', CLIENTS)
def test_the_clients_own_tests_pass(name):
    result = subprocess.run([sys.executable, '-m', 'pytest', '-q', '-p', 'no:cacheprovider', f'gateway/tests/{name}'],
                            cwd=LINK, capture_output=True, text=True, env=dict(os.environ, RUNGIC_SRC=str(ROOT)))
    assert result.returncode == 0, (result.stdout + result.stderr)[-6000:]


@pytest.mark.parametrize('name, files', [
    ('rungic-plasma-bridges', ['rungic_platform_transport.py', 'rungic_services.py']),
    ('rungic-voice-agent', ['cellular_audio.py']),
    ('rungic-agent-screen', ['rungic-android-host', '../install.sh', '../rungic_link/gateway.py']),
])
def test_a_package_gets_the_pinned_files(name, files, monkeypatch, tmp_path):
    """The tree build.sh gets holds them, and a new pin rebuilds the package."""
    monkeypatch.setattr(rungic_package, 'WORKSPACE', tmp_path)
    (tmp_path / '.work/cache').mkdir(parents=True)
    pkg = {**rungic_package.definitions()[name], 'paths': [], 'dir': tmp_path / 'packaging'}
    subprocess.run(['git', 'init', '-q', str(tmp_path)], check=True)
    with tarfile.open(rungic_package.stage_sources(pkg)) as tar:
        for file in files:
            path = os.path.normpath(f'upstream/rungic-link/gateway/platform/{file}')
            pinned = (LINK / 'gateway/platform' / file).resolve().read_bytes()
            assert tar.extractfile(path).read() == pinned, path
    assert 'packages/rungic-link' in rungic_package.identity_paths(pkg)
    assert 'upstream/rungic-link/gateway/' in (ROOT / 'packaging' / name / 'build.sh').read_text()


def test_no_copy_of_a_pinned_file_is_in_this_repository():
    """One source: neither the same bytes, nor another version of a class the APK takes from there."""
    tracked = [n for n in subprocess.run(['git', 'ls-files', '-z'], cwd=ROOT, capture_output=True, text=True,
                                         check=True).stdout.split('\0') if n and (ROOT / n).is_file()]
    pinned = {hashlib.sha256(path.read_bytes()).hexdigest(): str(path.relative_to(LINK))
              for folder in ('gateway', 'services') for path in (LINK / folder).rglob('*')
              if path.is_file() and path.stat().st_size and '__pycache__' not in path.parts}
    copies = {n: pinned[digest] for n in tracked
              if (digest := hashlib.sha256((ROOT / n).read_bytes()).hexdigest()) in pinned}
    assert copies == {}
    classes = {str(path.relative_to(LINK / 'services/src')) for path in (LINK / 'services/src').rglob('*.java')}
    assert classes and not [n for n in tracked if n.removeprefix('android/app/src/') in classes]
    clients = {path.name for path in (LINK / 'gateway/platform').iterdir() if path.is_file()}
    assert not [n for n in tracked if Path(n).name in clients]


# covers: desktop.rungic-link-push/E1
def test_the_package_installs_the_push_relay_the_gateway_reads(monkeypatch):
    """rungic-link's gateway names no relay (docs/125 §5.3): without this file a phone pushes nothing."""
    monkeypatch.syspath_prepend(str(LINK / 'gateway'))
    from rungic_link import push
    build = (ROOT / 'packaging/rungic-agent-screen/build.sh').read_text()
    assert f'"$A/push.json" "$DESTDIR{push.DEFAULTS}"' in build
    monkeypatch.setattr(push, 'DEFAULTS', ROOT / 'agent/screen/push.json')
    found = push.relay_settings({})
    assert found and found['host'] and len(found['pin']) == 64

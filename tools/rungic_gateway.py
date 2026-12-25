#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""rungic-gateway: the Rungic Link gateway on a Linux computer, for a phone without root (docs/129, 网关模式).

网关模式 (docs/129): the phone's Rungic 助手 dials out to this gateway over Wi-Fi (or the cable when it is
plugged in here) and registers (登记) with six digits; computers pair with the gateway as with a G100.
Paths below without a leading / are in the user's home folder.

  rungic-gateway install [--port N] [--no-wait]
                       copy the code to .local/lib/rungic-gateway (the gateway: the rungic-link that
                       packages/rungic-link pins, or RUNGIC_LINK_SRC's), write, enable and start the user
                       unit rungic-gateway@N, turn on this user's linger (so it runs from boot
                       without a login), print the addresses, wait 5 min for the phone
  rungic-gateway pair-phone       wait for the phone to register (登记), y/N on its six digits
  rungic-gateway status           the gateway, the phone, the phone's link, the cable, the computers, the token
  rungic-gateway pair             pair a computer here (rungic-link pair): only when the phone is not at hand;
                                  while the helper is connected every pairing shows its digits on the phone
  rungic-gateway forget-phone     the phone is no longer registered; its token is deleted
  rungic-gateway start|stop       the unit
  rungic-gateway install-host ARCHIVE
                       RemoteSurface Host (a host/dist bundle .tar.gz, checked against its SHA256SUMS) for
                       the phone's Android screen, into .local/share/rungic-gateway/remote-surface-host
  rungic-gateway serve [--verbose]
                       the unit's command: rungic-link run with this instance's environment (in the
                       foreground, or in a transient `systemd-run --user --scope`, without install)
  rungic-gateway screen-host      rungic-gateway-screen@N's command: rungic-android-host on
                                  127.0.0.1:N+1 with this instance's login, token and cable
  rungic-gateway uninstall [--purge]
                       disable and remove the units and the code, and turn linger off again when install
                       turned it on; --purge also the instances' folders (identity, paired computers, phone):
                       computers pair again, the phone registers again
  (each takes --port N: the instance, which is the gateway's TLS port; default 47390)

第 0 步：只经数据线 (docs/126 §11). The gateway runs on a Linux computer for a phone without root that
is plugged into it. The computer's adb forwards the four 127.0.0.1 ports of the phone's 本机服务
(docs/126 §3) to the same ports on its own 127.0.0.1, and the phone's token is copied into this
instance's folder: rungic_services then connects and proves itself as it would on the phone. Nothing
changes on the phone; nothing listens on its network.

  rungic_gateway.py forward SERIAL [--name NAME]   the four adb forwards and the token (0600, never printed)
  rungic_gateway.py check                          each service answers through the forwards and the token
  rungic_gateway.py run [--name NAME] [--verbose]  the gateway in the foreground (run it in a scope); it
                                                   pairs computers before the phone is plugged in
  rungic_gateway.py link pair|peers|status|forget ID|allow ID GRANT|deny ID GRANT
                                                   rungic-link's own commands, on this instance
  rungic_gateway.py unforward SERIAL               remove this instance's forwards and delete its token
  (each takes --port N: the instance, which is the gateway's TLS port; default 47390)

The gateway is kevinzhow/rungic-link's gateway/ (bin/rungic-link and its rungic_link package), the one
rungic-agent-screen ships: packages/rungic-link pins it and tools/pq.py source unpacks it, once per pinned
commit, into this checkout's .work/build/rungic-gateway/. RUNGIC_LINK_SRC=<a kevinzhow/rungic-link
checkout> takes that checkout's gateway/ instead (development). An install runs its own copy
(.local/lib/rungic-gateway/rungic-link). Rungic's own parts (shared/platform, the voice agent's
cellular_audio, rungic-android-host) come from this tree, on the gateway's PYTHONPATH.

An instance is its port. Its config.json, identity and paired computers are in
$XDG_DATA_HOME/rungic-gateway/<port>/config/rungic-link/ (XDG_DATA_HOME: .local/share when unset), the
token and the phone in .../<port>/phone/, actions.log in $XDG_STATE_HOME/rungic-gateway/<port>/rungic-link/,
the control socket in $XDG_RUNTIME_DIR/rungic-gateway-<port>/. rungic-link finds them through
XDG_CONFIG_HOME, XDG_STATE_HOME and XDG_RUNTIME_DIR (identity.Paths.from_env), set only in the processes
this starts; the LXC gateway's .config/rungic-link, rungic-link.service and /usr/lib/rungic-link are never
read or written.

The instance's environment adds RUNGIC_SERVICES_TOKEN_FILE (127.0.0.1 and the token's handshake) and
RUNGIC_PLATFORM_SOCKET=device-backend (no platform bridge here: `status` goes to the device backend,
docs/126 §6). Its config.json gets listen 0.0.0.0 (without the container's network mode the gateway
listens on loopback only, gateway.default_listen), the port and the phone's name, once; later edits stay.

One phone per computer in this step: the forwards take its 127.0.0.1:24860-24863 (rungic_services.PORTS).

网关模式's environment adds RUNGIC_PHONE_LINK (the phone folder: phone.json, the token) and
RUNGIC_SERVICES_LINK (the unix socket in the runtime folder through which rungic_services reaches the
phone, the gateway's phone_link.py); the LXC gateway's unit sets none of these.

The cable (docs/129 §5): the gateway asks only adb devices it knows. It learns the phone's serial at 登记:
while `pair-phone` (or `install`'s wait) runs, once the phone has registered, each adb device here is
asked which helper it has (`content call … --method gateway_id`, the helper's GrantProvider: the id
登记 pinned) and the one whose helper answers with the registered phone's id is written down
(phone/serial.json). Serials can also be listed by hand in the instance's cable-serials.json
({"serials": ["…"]}). While `serve` runs, a child of it (it ends with the gateway) looks every 3 s
whether such a known device is plugged in, checks its helper's id once per plug-in (again after
10 minutes, or when the registered phone changes) and keeps its `adb reverse tcp:47398 tcp:<port>`,
put back after each re-plug. No other device here (the G100, a test phone) is asked or changed.

The phone's Android screen (docs/129 §6, only over the cable): while the registered phone is plugged in,
the same child keeps an `adb forward tcp:<free port> tcp:24863` to the screen port of its 本机服务 and
reads its display's size (`wm size`) once per plug-in; both go into cable.json. rungic-android-host
(rungic-gateway-screen@N, started by the gateway when a computer opens the screen, stopped with
it) serves it as RDP on 127.0.0.1:N+1 with its own login (screen/host.json, made by install) through the
RemoteSurface Host install-host put here, connecting to that port with the token's handshake. Never
`localabstract:scrcpy_…`: without the token any local process could take the picture.

adb: RUNGIC_ADB / RUNGIC_ADB_PORT as in rungic_device.py, else bin/adb in the home folder; `install`
records the one it found in the instance (adb.json) for the unit. This computer's adb server is never
started, stopped or restarted: its protocol version (host:version) is checked first, and this refuses
when it differs from this adb's, since that adb would kill the server (as tools/rungic_wired.py does);
while no server is up (at boot the gateway can start before anything has started one) the cable waits
and asks again every 3 s.
"""
import argparse
import getpass
import hashlib
import json
import os
import re
import secrets
import shutil
import signal
import socket
import subprocess
import sys
import tarfile
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]      # a Rungic checkout, or LIB when installed
sys.path.insert(0, str(ROOT / 'shared/platform'))
import rungic_services  # noqa: E402

PYTHONPATH = (ROOT / 'shared/platform', ROOT / 'agent/assistant')
DEFAULT_PORT = 47390
CABLE_PORT = 47398              # the phone's end of the cable (design §2.2; 47390 is the G100 gateway's own)
LIB = Path.home() / '.local/lib/rungic-gateway'
BIN = Path.home() / '.local/bin/rungic-gateway'
UNIT = 'rungic-gateway@.service'
# What the gateway needs of Rungic, copied by install in the repository's layout.
CODE = ('agent/workspace/rungic-android-host', 'shared/platform', 'agent/assistant/cellular_audio.py',
        'tools/rungic_gateway.py', 'tools/rungic_device.py')
# The gateway itself: kevinzhow/rungic-link's gateway/ (the launcher finds its package beside bin/).
LINK_SRC_ENV = 'RUNGIC_LINK_SRC'                  # a kevinzhow/rungic-link checkout, for development
LINK_RECIPE = 'rungic-link'                       # packages/rungic-link: the one rungic-agent-screen ships
LINK_DIR = 'rungic-link'                          # LIB/rungic-link: an install's copy of it
LINK_PARTS = ('bin/rungic-link', 'rungic_link')
SCREEN_UNIT = 'rungic-gateway-screen@.service'
ANDROID_HOST = ROOT / 'agent/workspace/rungic-android-host'
SCREEN_SERVICE = 'scrcpy_72756e67'                                # AndroidScreen.SOCKET
SCREEN_PHONE_PORT = rungic_services.PORTS[SCREEN_SERVICE]         # 24863 on the phone's 127.0.0.1
HOST_EXE = 'bin/remote-surface-host'
REGISTER_WAIT_S = 300
CABLE_EVERY_S, CABLE_RECHECK_S = 3.0, 600.0
SERIAL = re.compile(r'[A-Za-z0-9._:-]{1,64}')     # an adb serial as cable-serials.json may list it
# The helper's identity over adb (its GrantProvider, docs/129 §5): `id=<the id 登记 pinned>` when registered.
HELPER_ID = ('shell', 'content', 'call', '--uri', 'content://com.rungic.helper.grant', '--method', 'gateway_id')
DEVICE_ONLY = 'device-backend'                    # rungic_platform_transport.DEVICE_ONLY
REMOTE_TOKEN = '/data/local/tmp/rungic/token'     # docs/126 §3: Shell's, 0600
TOKEN = re.compile(rb'[A-Za-z0-9_=-]{16,%d}' % rungic_services.TOKEN_MAX)
# Each service's own status request, the ones Launcher status sends (docs/126 §4). The screen port has
# none: after the handshake it is the scrcpy server's socket.
CHECKS = {'com.rungic.calls.v1': {'op': 'status'}, 'com.rungic.device.v1': {'op': 'device-status'},
          'com.rungic.clipboard.v1': {'op': 'status'}}
# The mesh's interface on this computer, as rungic-link-mesh's MESH_INTERFACE: what computers dial over it.
MESH_INTERFACE = 'sw0'


class GatewayError(RuntimeError):
    pass


@dataclass(frozen=True)
class Instance:
    port: int
    data: Path        # $XDG_DATA_HOME/rungic-gateway/<port>
    state: Path       # $XDG_STATE_HOME/rungic-gateway/<port>
    runtime: Path     # $XDG_RUNTIME_DIR/rungic-gateway-<port>

    @classmethod
    def of(cls, port, environ=os.environ):
        if not 1024 <= port <= 65535:
            raise GatewayError('--port must be from 1024 to 65535')
        home = Path.home()
        data = Path(environ.get('XDG_DATA_HOME') or home / '.local/share') / 'rungic-gateway' / str(port)
        state = Path(environ.get('XDG_STATE_HOME') or home / '.local/state') / 'rungic-gateway' / str(port)
        runtime = Path(environ.get('XDG_RUNTIME_DIR') or f'/run/user/{os.getuid()}') / f'rungic-gateway-{port}'
        return cls(port, data, state, runtime)

    @property
    def token(self):
        return self.data / 'phone/token'

    @property
    def forwarded(self):
        """第 0 步: the phone whose ports are forwarded (serial, model)."""
        return self.data / 'phone/forwarded.json'

    @property
    def phone_dir(self):
        return self.data / 'phone'

    @property
    def phone(self):
        """网关模式: the registered phone (phone_link.PhoneStore)."""
        return self.data / 'phone/phone.json'

    @property
    def adb_file(self):
        """The adb `install` found (the unit's environment may have neither RUNGIC_ADB nor the home folder's
        bin on PATH)."""
        return self.data / 'adb.json'

    @property
    def linger_mark(self):
        """There when `install` turned linger on: `uninstall` turns it off again only then."""
        return self.data / 'linger-by-install'

    @property
    def cable_serial(self):
        """The registered phone's adb serial, learned at 登记 (learn_serial): {"id": the phone's, "serial"}."""
        return self.data / 'phone/serial.json'

    @property
    def cable_allow(self):
        """Serials the cable may look at besides the learned one, written by hand: {"serials": ["…"]}."""
        return self.data / 'cable-serials.json'

    @property
    def cable_state(self):
        """The cable follower's finding for `status`: {"adb": path or null, "serial": the phone's or null}."""
        return self.runtime / 'cable.json'

    @property
    def services_link(self):
        return self.runtime / 'phone-link.sock'

    @property
    def control(self):
        return self.runtime / 'rungic-link.sock'

    @property
    def settings(self):
        return self.data / 'config/rungic-link/config.json'

    @property
    def screen_port(self):
        """The Android screen's Host on 127.0.0.1 (docs/129 §6): next to the gateway's port (a RemoteSurface
        Host of the computer's own may have 3391, the G100 number)."""
        return self.port + 1

    @property
    def screen_dir(self):
        return self.data / 'screen'

    @property
    def screen_config(self):
        """The Android screen Host's host.json: its own login and certificate (ensure_screen_config)."""
        return self.screen_dir / 'host.json'

    @property
    def screen_unit(self):
        return f'rungic-gateway-screen@{self.port}.service'

    def prepare(self):
        """The instance's folders, each 0700."""
        for path in (self.data, self.data / 'config', self.data / 'config/rungic-link', self.data / 'phone',
                     self.screen_dir, self.state, self.runtime):
            private_dir(path)

    def environment(self, environ=os.environ):
        """The gateway's environment: environ with this instance's folders, token and device backend."""
        env = dict(environ)
        env.pop('RUNGIC_DEVICE_SOCKET', None)
        env.update(XDG_CONFIG_HOME=str(self.data / 'config'), XDG_STATE_HOME=str(self.state),
                   XDG_RUNTIME_DIR=str(self.runtime), RUNGIC_SERVICES_TOKEN_FILE=str(self.token),
                   RUNGIC_PLATFORM_SOCKET=DEVICE_ONLY)
        env['PYTHONPATH'] = os.pathsep.join([*map(str, PYTHONPATH), *filter(None, [environ.get('PYTHONPATH')])])
        return env

    def phone_environment(self, environ=os.environ):
        """网关模式 (docs/129 §5): the instance's environment and the phone link; the Android screen's
        Host, unit and the cable for the gateway's DesktopBackend (§6)."""
        env = self.environment(environ)
        env.update(RUNGIC_PHONE_LINK=str(self.phone_dir), RUNGIC_SERVICES_LINK=str(self.services_link),
                   RUNGIC_ANDROID_HOST_CONFIG=str(self.screen_config), RUNGIC_ANDROID_HOST_PORT=str(self.screen_port),
                   RUNGIC_ANDROID_HOST_UNIT=self.screen_unit, RUNGIC_SCREEN_CABLE=str(self.cable_state),
                   RUNGIC_USER_RUNTIME_DIR=environ.get('XDG_RUNTIME_DIR') or f'/run/user/{os.getuid()}')
        return env

    def screen_environment(self, environ=os.environ):
        """rungic-android-host's (§6): the instance's folders and token (its control socket in the same
        runtime folder as the gateway's), its own login, the Host installed here and the cable; never the
        phone link: the screen goes only over the cable."""
        env = self.environment(environ)
        env.pop('RUNGIC_SERVICES_LINK', None)
        env.update(RUNGIC_ANDROID_HOST_CONFIG=str(self.screen_config), RUNGIC_SCREEN_CABLE=str(self.cable_state),
                   RUNGIC_REMOTE_HOST=str(host_root(environ) / 'current' / HOST_EXE))
        return env


def private_dir(path):
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.chmod(0o700)


def write_private(path, data):
    """data into path (0600), replaced at once."""
    temp = path.with_name(f'.{path.name}.new')
    fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, data)
        os.fsync(fd)
    finally:
        os.close(fd)
    os.replace(temp, path)


def ensure_settings(instance, name=None):
    """config.json for the instance: written with listen 0.0.0.0, the port and the name when absent; an
    existing one keeps its values (a name only filled in when it has none)."""
    try:
        values = json.loads(instance.settings.read_text())
    except FileNotFoundError:
        values = {'listen': '0.0.0.0', 'port': instance.port}
    if values.get('port', DEFAULT_PORT) != instance.port:
        raise GatewayError(f'{instance.settings}: port {values.get("port")} is not this instance ({instance.port})')
    if name and not values.get('name'):
        values['name'] = name
    write_private(instance.settings, (json.dumps(values, ensure_ascii=False, indent=1) + '\n').encode())
    return values


# ---------------------------------------------------------------- the Android screen (docs/129 §6)

def host_root(environ=os.environ):
    """Where install-host puts RemoteSurface Host: the gateway's own copy, beside the instances (the one
    RemoteSurface's own install puts in .local/share/remote-surface-host is another Host's, left alone)."""
    return Path(environ.get('XDG_DATA_HOME') or Path.home() / '.local/share') / 'rungic-gateway' / 'remote-surface-host'


def ensure_screen_config(instance, run=subprocess.run):
    """The Android screen Host's own login, made once as rungic-remote makes its Host's: a self-signed
    certificate and key, the user "rungic" and a random password, in the instance's screen folder (0700,
    the files 0600); never printed (desktop.session gives them to a computer allowed `android`). An
    existing one keeps its values."""
    folder = instance.screen_dir
    private_dir(folder)
    key, cert = folder / 'server-key.pem', folder / 'server-cert.pem'
    if not key.exists() or not cert.exists():
        old = os.umask(0o077)
        try:
            run(['openssl', 'req', '-x509', '-newkey', 'rsa:3072', '-nodes', '-days', '825', '-subj',
                 '/CN=rungic-gateway-screen', '-keyout', str(key), '-out', str(cert)],
                check=True, capture_output=True, timeout=120)
        finally:
            os.umask(old)
    try:
        values = json.loads(instance.screen_config.read_text())
    except (OSError, ValueError):
        values = {}
    if not isinstance(values, dict):
        values = {}
    if not values.get('password'):
        values['password'] = secrets.token_urlsafe(18)
    values.update(username=values.get('username') or 'rungic', certificate=str(cert), privateKey=str(key),
                  address='127.0.0.1', port=instance.screen_port)
    write_private(instance.screen_config, (json.dumps(values, indent=1) + '\n').encode())
    return instance.screen_config


def checked_sums(folder):
    """SHA256SUMS of a Host bundle checked file by file; GatewayError naming the first that differs."""
    sums = folder / 'SHA256SUMS'
    lines = [line.split(None, 1) for line in sums.read_text().splitlines() if line.strip()]
    if not lines or HOST_EXE not in {name.strip().lstrip('*') for _, name in lines}:
        raise GatewayError(f'{sums}: not a RemoteSurface Host bundle (no {HOST_EXE})')
    for digest, name in lines:
        name = name.strip().lstrip('*')
        path = folder / name
        if '..' in Path(name).parts or not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != digest:
            raise GatewayError(f'{name} does not match SHA256SUMS')
    return sums


def install_host(archive, root=None, out=print, run=subprocess.run):
    """RemoteSurface Host, a host/dist bundle packed as .tar.gz, into root/releases/<id> with `current`
    pointing at it (id: the first 16 hex of SHA-256(SHA256SUMS), as RemoteSurface's install-user.sh).
    Every file is checked against SHA256SUMS before anything is moved, and the Host must run here
    (`--help`: this architecture, its libraries) before `current` moves; an installed release is
    checked, never overwritten (a running Host has it mapped). Returns the release folder."""
    root = Path(root) if root else host_root()
    (root / 'releases').mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix='.install-', dir=root / 'releases'))
    made = False
    try:
        try:
            with tarfile.open(archive, 'r:*') as bundle:
                bundle.extractall(staging, filter='data')
        except (tarfile.TarError, OSError) as e:
            raise GatewayError(f'{archive}: {e}') from None
        found = [p.parent for p in staging.rglob('SHA256SUMS') if len(p.relative_to(staging).parts) <= 2]
        if len(found) != 1:
            raise GatewayError(f'{archive}: expected one SHA256SUMS at its top, found {len(found)}')
        sums = checked_sums(found[0])
        release = root / 'releases' / hashlib.sha256(sums.read_bytes()).hexdigest()[:16]
        if release.exists():
            checked_sums(release)
        else:
            found[0].rename(release)
            made = True
        try:
            done = run([str(release / HOST_EXE), '--help'], capture_output=True, text=True, timeout=30)
            said = (done.stdout or '').strip() or (done.stderr or '').strip()
        except (OSError, subprocess.SubprocessError) as e:
            done, said = None, str(e)
        if done is None or done.returncode != 0:
            if made:
                shutil.rmtree(release, ignore_errors=True)
            raise GatewayError(f'RemoteSurface Host does not run here: {said[-300:]}')
    finally:
        shutil.rmtree(staging, ignore_errors=True)
    link = root / '.current.new'
    link.unlink(missing_ok=True)
    link.symlink_to(Path('releases') / release.name)
    os.replace(link, root / 'current')
    out(f'RemoteSurface Host：{next(iter(said.splitlines()), "--help said nothing")}，装在 {release}（current 指向它）')
    return release


def screen_unit_text(python=sys.executable):
    return f"""[Unit]
Description=Rungic 网关: the phone's Android screen over RDP on 127.0.0.1 (docs/129 §6), port %i
# Started by the gateway when a computer opens Android's screen (desktop.session), not at boot;
# stopped and restarted with the gateway.
PartOf=rungic-gateway@%i.service

[Service]
ExecStart={python} %h/.local/lib/rungic-gateway/tools/rungic_gateway.py --port %i screen-host
Restart=on-failure
RestartSec=5
"""


def screen_host(instance, environ=os.environ):
    """(argv, env) of rungic-android-host for this instance; GatewayError when it cannot run here."""
    env = instance.screen_environment(environ)
    if not os.access(env['RUNGIC_REMOTE_HOST'], os.X_OK):
        raise GatewayError(f'RemoteSurface Host is not installed ({env["RUNGIC_REMOTE_HOST"]}): rungic-gateway install-host ARCHIVE')
    if not instance.screen_config.is_file():
        raise GatewayError(f'no {instance.screen_config}: rungic-gateway install')
    return [sys.executable, str(ANDROID_HOST), '--port', str(instance.screen_port)], env


# ---------------------------------------------------------------- adb

def server_version(port):
    """The protocol version of the adb server on 127.0.0.1:port, or None when none listens. Read-only:
    the one request adb's own client sends first (tools/rungic_wired.py)."""
    try:
        with socket.create_connection(('127.0.0.1', port), timeout=3) as s:
            s.sendall(b'000chost:version')
            reply = b''
            while chunk := s.recv(64):
                reply += chunk
    except ConnectionRefusedError:
        return None
    if not reply.startswith(b'OKAY') or len(reply) < 12:
        raise GatewayError(f'adb server on port {port} answered host:version with {reply!r}')
    return int(reply[8:12], 16)


def system_adb(prefix=None, port=None):
    """A runner for this host's adb, after the server check; refuses to start a server. prefix, port:
    the ones `install` recorded (adb.json)."""
    import rungic_device
    if not prefix:
        try:
            prefix = rungic_device.adb_server()
        except rungic_device.DeviceError:
            home = Path.home() / 'bin/adb'                # where some keep adb, off a unit's PATH
            if not os.access(home, os.X_OK):
                raise GatewayError('adb not found (set RUNGIC_ADB)') from None
            prefix = [str(home)]
    port = port or int(rungic_device.config().get('RUNGIC_ADB_PORT') or os.environ.get('ANDROID_ADB_SERVER_PORT') or 5037)

    env = {**os.environ, 'ANDROID_ADB_SERVER_PORT': str(port)}     # the server checked, never another one

    def adb(args, timeout=30):
        # stdin=DEVNULL: adb shell would otherwise read this process's stdin.
        return subprocess.run([*prefix, *args], capture_output=True, timeout=timeout, stdin=subprocess.DEVNULL, env=env)

    server = server_version(port)
    if server is None:
        raise GatewayError(f'no adb server on port {port}: this does not start one (set RUNGIC_ADB_PORT)')
    found = re.search(rb'version 1\.0\.(\d+)', adb(['version'], 15).stdout)
    client = int(found.group(1)) if found else None
    if server != client:
        raise GatewayError(f'the adb server on port {port} speaks version {server}, this adb {client}: running it '
                           'would kill the server; set RUNGIC_ADB to the adb that started it')
    adb.prefix, adb.port = list(prefix), port
    return adb


def text(done):
    return done.stdout.decode(errors='replace').strip()


def forwards(adb):
    """`adb forward --list` as {local: (serial, remote)}."""
    done = adb(['forward', '--list'])
    if done.returncode != 0:
        raise GatewayError('adb forward --list failed: ' + done.stderr.decode(errors='replace').strip()[-200:])
    out = {}
    for line in text(done).splitlines():
        parts = line.split()
        if len(parts) == 3:
            out[parts[1]] = (parts[0], parts[2])
    return out


def port_free(port):
    """Nothing listens on 127.0.0.1:port. SO_REUSEADDR as adb binds: connections the last forward
    accepted, left in TIME_WAIT, do not count."""
    with socket.socket() as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            s.bind(('127.0.0.1', port))
        except OSError:
            return False
    return True


def forward(instance, adb, serial, name=None, free=port_free):
    state = text(adb(['-s', serial, 'get-state']))
    if state != 'device':
        raise GatewayError(f'{serial}: adb has it as {state or "absent"}, not device')
    # The token goes from adb's pipe into the file; it is never printed, logged or put on a command line.
    done = adb(['-s', serial, 'exec-out', 'cat', REMOTE_TOKEN])
    value = done.stdout.strip()
    if done.returncode != 0 or not value:
        raise GatewayError(f'{serial}: no token in {REMOTE_TOKEN} (start the 本机服务 first)')
    if not TOKEN.fullmatch(value):
        raise GatewayError(f'{serial}: {REMOTE_TOKEN} does not hold a token')
    listed = forwards(adb)
    todo = []
    for port in rungic_services.PORTS.values():
        local = f'tcp:{port}'
        if listed.get(local) == (serial, local):
            continue
        if local in listed:
            raise GatewayError(f'127.0.0.1:{port} is already forwarded to {listed[local][0]} {listed[local][1]}')
        if not free(port):
            raise GatewayError(f'127.0.0.1:{port} is in use on this host')
        todo.append(local)
    for local in todo:
        done = adb(['-s', serial, 'forward', '--no-rebind', local, local])
        if done.returncode != 0:
            raise GatewayError(f'adb forward {local} failed: ' + done.stderr.decode(errors='replace').strip()[-200:])
    instance.prepare()
    write_private(instance.token, value + b'\n')
    model = text(adb(['-s', serial, 'shell', 'getprop', 'ro.product.model']))
    write_private(instance.forwarded, (json.dumps({'serial': serial, 'model': model}, ensure_ascii=False) + '\n').encode())
    values = ensure_settings(instance, name or model or serial)
    print(f'{serial}: 127.0.0.1:{min(rungic_services.PORTS.values())}-{max(rungic_services.PORTS.values())} '
          f'forwarded ({len(todo)} new), token stored ({instance.token}, 0600); gateway {values.get("name")!r} '
          f'on port {instance.port}')
    return 0


def unforward(instance, adb, serial):
    listed = forwards(adb)
    removed = 0
    for port in rungic_services.PORTS.values():
        local = f'tcp:{port}'
        if listed.get(local) == (serial, local):
            done = adb(['-s', serial, 'forward', '--remove', local])
            if done.returncode != 0:
                raise GatewayError(f'adb forward --remove {local} failed: ' + done.stderr.decode(errors='replace').strip()[-200:])
            removed += 1
    instance.token.unlink(missing_ok=True)
    print(f'{serial}: {removed} forwards removed, token deleted')
    return 0


# ---------------------------------------------------------------- the gateway

def check(instance, timeout=5):
    """Each service's status request through rungic_services, as the gateway sends it."""
    if not instance.token.is_file():
        raise GatewayError('no token: run `forward SERIAL` first')
    saved = os.environ.get(rungic_services.TOKEN_FILE_ENV)
    os.environ[rungic_services.TOKEN_FILE_ENV] = str(instance.token)
    failed = 0
    try:
        for name, request in CHECKS.items():
            try:
                with rungic_services.connect(name, timeout) as sock:
                    sock.sendall(json.dumps(request).encode() + b'\n')
                    sock.settimeout(timeout)
                    reply = sock.makefile('rb').readline()
                answer = json.loads(reply) if reply else None
                ok = isinstance(answer, dict) and 'error' not in answer
                detail = 'answers' if ok else f'answered {str(answer)[:120]}'
            except (OSError, ValueError) as e:
                ok, detail = False, f'{e.__class__.__name__}: {e}'
            failed += not ok
            print(f'{name} (127.0.0.1:{rungic_services.PORTS[name]}): {detail}')
    finally:
        if saved is None:
            os.environ.pop(rungic_services.TOKEN_FILE_ENV, None)
        else:
            os.environ[rungic_services.TOKEN_FILE_ENV] = saved
    return 1 if failed else 0


def gateway_tree(environ=os.environ, root=ROOT, unpack=None):
    """The rungic-link gateway this runs (LINK_PARTS: its launcher and its package): RUNGIC_LINK_SRC's
    gateway/ when set (development); an install's own copy (LIB/rungic-link); else, in a Rungic
    checkout, the one packages/rungic-link pins (pinned_gateway, or `unpack`)."""
    src = environ.get(LINK_SRC_ENV)
    if src:
        tree = Path(src) / 'gateway'
    elif (root / LINK_DIR).is_dir():
        tree = root / LINK_DIR
    else:
        tree = (unpack or pinned_gateway)(root)
    missing = [part for part in LINK_PARTS if not (tree / part).exists()]
    if missing:
        raise GatewayError(f'{tree} is not a rungic-link gateway (no {", ".join(missing)})'
                           + (f': {LINK_SRC_ENV} names a kevinzhow/rungic-link checkout' if src else ''))
    return tree


def pinned_gateway(root=ROOT):
    """The gateway packages/rungic-link pins, as rungic-agent-screen ships it: `tools/pq.py source
    rungic-link` (the pinned commit's gateway/, checked against the recipe's tree hash), unpacked once
    per pinned commit into .work/build/rungic-gateway/ (a pin never changes; a new one is a new folder)."""
    if not (root / 'packages' / LINK_RECIPE / 'recipe.json').is_file():
        raise GatewayError(f'no rungic-link gateway: set {LINK_SRC_ENV}=<a kevinzhow/rungic-link checkout>, '
                           f'or run this from a Rungic checkout (packages/{LINK_RECIPE})')
    tools = str(root / 'tools')
    if tools not in sys.path:
        sys.path.insert(0, tools)
    import pq
    commit = pq.recipe(LINK_RECIPE)['commit']
    tree = root / '.work/build/rungic-gateway' / f'{LINK_RECIPE}-{commit[:12]}'
    if not all((tree / part).exists() for part in LINK_PARTS):
        try:
            pq.source(LINK_RECIPE, tree)
        except (SystemExit, OSError, subprocess.SubprocessError) as e:
            raise GatewayError(f'tools/pq.py source {LINK_RECIPE} (commit {commit[:12]}) failed: {e}') from None
    return tree


def link_command(instance, args, name=None, phone=False):
    """(argv, env) of rungic-link for this instance: the gateway's own launcher (gateway_tree) with the
    instance's environment (phone: 网关模式's, phone_environment) and the gateway first on PYTHONPATH,
    so its package is the one imported whichever launcher it has."""
    tree = gateway_tree()
    instance.prepare()
    ensure_settings(instance, name)
    env = instance.phone_environment() if phone else instance.environment()
    env['PYTHONPATH'] = os.pathsep.join([str(tree), env['PYTHONPATH']])
    return [sys.executable, str(tree / 'bin/rungic-link'), *args], env


# ---------------------------------------------------------------- 网关模式 (docs/129)

class Control:
    """The gateway's control socket (gateway.Gateway.control): one JSON line each way."""

    def __init__(self, instance, timeout=5):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(timeout)
        try:
            self.sock.connect(str(instance.control))
        except OSError:
            self.sock.close()
            raise GatewayError(f'the gateway on port {instance.port} is not running (rungic-gateway --port {instance.port} start)') from None
        self.buffer = b''
        self.counter = 0

    def send(self, obj):
        self.sock.sendall(json.dumps(obj, ensure_ascii=False).encode() + b'\n')

    def receive(self, timeout=None):
        """The next line, or None when `timeout` passes first."""
        self.sock.settimeout(timeout)
        while b'\n' not in self.buffer:
            try:
                part = self.sock.recv(65536)
            except socket.timeout:
                return None
            if not part:
                raise GatewayError('the gateway closed its control socket')
            self.buffer += part
        line, self.buffer = self.buffer.split(b'\n', 1)
        return json.loads(line)

    def request(self, op, **fields):
        self.counter += 1
        self.send({'id': self.counter, 'op': op, **fields})
        while True:
            reply = self.receive(10)
            if reply is None:
                raise GatewayError(f'the gateway did not answer {op}')
            if reply.get('id') == self.counter:
                if not reply.get('ok'):
                    error = reply.get('error') or {}
                    raise GatewayError(f'{op}: {error.get("message") or error.get("code")}')
                return reply

    def close(self):
        self.sock.close()


def wait_for_control(instance, timeout=15, sleep=time.sleep):
    for _ in range(int(timeout / 0.25)):
        if instance.control.exists():
            try:
                Control(instance, 2).close()
                return True
            except GatewayError:
                pass
        sleep(0.25)
    return False


def digits(code):
    return f'{code[:3]} {code[3:]}'


VIA_WORDS = {'wifi': 'Wi-Fi', 'usb': '数据线'}


def pair_phone(instance, timeout=REGISTER_WAIT_S, ask=input, out=print, adb=None):
    """Wait for the phone's 登记 and ask y/N on its six digits (docs/129 §3.1), then learn which adb
    device here it is (learn_serial; [adb]: the one install recorded). 0 once registered."""
    control = Control(instance)
    try:
        begun = control.request('phone.register')
        if begun.get('phone'):
            out(f'已经登记了「{begun["phone"]}」；同一台手机可以重新登记，别的手机先 rungic-gateway forget-phone。')
        out(f'等手机来登记（{timeout // 60} 分钟；以后再登记：rungic-gateway pair-phone）…')
        deadline = time.monotonic() + timeout
        while (left := deadline - time.monotonic()) > 0:
            event = control.receive(left)
            if event is None:
                break
            kind = event.get('event')
            if kind == 'phone.request':
                out(f'{event.get("name")} 想登记到这个网关：{event.get("source")}，经 {VIA_WORDS.get(event.get("via"), event.get("via"))}')
                try:
                    answer = ask(f'  核对数字：{digits(event.get("code", ""))}   和手机上一样吗？[y/N] ').strip().lower()
                except EOFError:
                    answer = ''
                control.send({'id': 0, 'op': 'phone.answer', 'request': event.get('request'), 'accept': answer in ('y', 'yes')})
            elif kind == 'phone.registered':
                out(f'登记好了：{event.get("name")}。电脑上的 Rungic Link 填这台主机的地址就能配对这台手机。')
                try:
                    learn_serial(instance, adb or cable_adb(instance), out)
                except GatewayError:
                    pass                    # no adb recorded (a gateway without install): no cable
                except (OSError, ValueError, subprocess.SubprocessError) as e:
                    out(f'数据线：没认出这台手机（{e.__class__.__name__}）；插上它再登记一次就走数据线。')
                return 0
            elif kind == 'phone.failed':
                out(f'没登记（{event.get("reason") or "两边没都确认"}）；接着等…')
        out('没有手机来登记；以后再登记：rungic-gateway pair-phone')
        return 1
    finally:
        control.close()


def forget_phone(instance, out=print):
    control = Control(instance)
    try:
        reply = control.request('phone.forget')
    finally:
        control.close()
    instance.cable_serial.unlink(missing_ok=True)
    out(f'不再认「{reply["forgot"]}」了，它的令牌已删除。' if reply.get('forgot') else '这个网关没有登记手机。')
    return 0


def clock(ms):
    return time.strftime('%H:%M', time.localtime(ms / 1000)) if ms else '?'


def status(instance, out=print, ctl=None, linger=None):
    try:
        control = Control(instance, 3)
    except GatewayError as e:
        out(str(e))
        return 3
    try:
        state = control.request('phone.status')
        peers = control.request('peers').get('peers', [])
    finally:
        control.close()
    out(f'网关：{state.get("name")}，端口 {state.get("port")}，在运行（身份 {state.get("gatewayId", "")[:16]}）')
    phone = state.get('phone')
    out(f'手机：{phone["name"]}（{phone.get("model") or "?"}）' if phone else '手机：没登记（rungic-gateway pair-phone）')
    link = state.get('link') or {}
    if link.get('state') == 'up':
        out(f'网关连接：连着，经 {VIA_WORDS.get(link.get("via"), link.get("via"))}，从 {clock(link.get("since"))}（{link.get("host")}）')
    else:
        out(f'网关连接：断开' + (f'，从 {clock(link.get("since"))}' if link.get('since') else ''))
    status_cable(instance, out)
    status_screen(instance, out)
    out(f'电脑：配了 {len(peers)} 台' + (f'（{", ".join(p["name"] for p in peers)}）' if peers else ''))
    out(f'本机服务的令牌：{"有" if state.get("token") else "没有"}')
    linger, ctl = linger or Linger(), ctl or systemctl
    try:
        enabled = ctl('is-enabled', f'rungic-gateway@{instance.port}.service').stdout.strip() == 'enabled'
    except GatewayError:
        enabled = False
    out('一直运行：' + ('是（enable，linger 开着）' if enabled and linger.on() else
                       f'否（{"没 enable" if not enabled else "linger 关着"}：rungic-gateway install）'))
    return 0


def status_cable(instance, out=print):
    try:
        cable = json.loads(instance.cable_state.read_text())
    except (OSError, ValueError):
        cable = None
    if registered_id(instance) and not known_serials(instance):
        out('数据线：不走，不知道这台手机是哪个 adb 设备（登记时它没插在这台主机上）：插上它再 rungic-gateway '
            f'pair-phone，或把它的序列号写进 {instance.cable_allow}（{{"serials": ["…"]}}）')
    elif not cable:
        out('数据线：还没看过')
    elif not cable.get('adb'):
        out(f'数据线：不走（{cable.get("why") or "没有 adb"}）')
    elif cable.get('serial'):
        out(f'数据线：{cable["serial"]} 插在这台主机上，127.0.0.1:{CABLE_PORT} 接到网关')
    else:
        out('数据线：手机没插在这台主机上')


def status_screen(instance, out=print, environ=os.environ):
    """The Android screen (§6): the Host installed here, and what the cable follower found."""
    if not os.access(host_root(environ) / 'current' / HOST_EXE, os.X_OK):
        out('Android 画面：没装 RemoteSurface Host（rungic-gateway install-host 包.tar.gz）')
        return
    try:
        screen = json.loads(instance.cable_state.read_text()).get('screen')
    except (OSError, ValueError, AttributeError):
        screen = None
    if not isinstance(screen, dict):
        out('Android 画面：只走数据线，手机插在这台主机上时才能看')
        return
    size = f'，屏幕 {screen["width"]}x{screen["height"]}' if 'width' in screen and 'height' in screen else '，屏幕尺寸没读到'
    out(f'Android 画面：经数据线（127.0.0.1:{screen.get("port")} 接到手机的画面端口{size}），Host 在 127.0.0.1:{instance.screen_port}')


def addresses(run=subprocess.run):
    """(the address for the phone: the default route's source; the address for computers: this
    computer's on the mesh, MESH_INTERFACE, else the phone's; None when there is none)."""
    # A documentation address (RFC 5737): only its route is looked up, nothing is sent.
    done = run(['ip', '-4', 'route', 'get', '192.0.2.1'], capture_output=True, text=True, timeout=5)
    found = re.search(r'\bsrc (\d+\.\d+\.\d+\.\d+)', done.stdout or '')
    lan = found.group(1) if found else None
    done = run(['ip', '-4', '-o', 'addr', 'show', 'dev', MESH_INTERFACE], capture_output=True, text=True, timeout=5)
    found = re.search(r'\binet (\d+\.\d+\.\d+\.\d+)/', done.stdout or '')
    mesh = found.group(1) if found else None
    return lan, mesh or lan


def firewall_hint(lan, port, read=lambda path: Path(path).read_text()):
    """A line for the person when ufw is on and drops what comes in by default (its rules themselves are
    root's to read): the phone's Wi-Fi path may need a rule. None otherwise."""
    try:
        enabled = re.search(r'^ENABLED=(\w+)', read('/etc/ufw/ufw.conf'), re.M)
        policy = re.search(r'^DEFAULT_INPUT_POLICY="?(\w+)', read('/etc/default/ufw'), re.M)
    except OSError:
        return None
    if not (enabled and enabled.group(1) == 'yes' and policy and policy.group(1) in ('DROP', 'REJECT')):
        return None
    network = '.'.join(lan.split('.')[:3]) + '.0/24' if lan else 'any'
    return (f'这台主机开着防火墙（ufw，默认不让连进来）：手机经 Wi-Fi 连不上（等 10 秒没回应）时，要放开这个端口：'
            f'sudo ufw allow from {network} to any port {port} proto tcp')


def unit_text(python=sys.executable):
    return f"""[Unit]
Description=Rungic 网关 (网关模式, docs/129) on port %i
After=network-online.target

[Service]
ExecStart={python} %h/.local/lib/rungic-gateway/tools/rungic_gateway.py --port %i serve
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
"""


def unit_dir(environ=os.environ):
    return Path(environ.get('XDG_CONFIG_HOME') or Path.home() / '.config') / 'systemd/user'


def copy_code(source=ROOT, target=None, gateway=None):
    """Rungic's CODE from this tree, and the gateway's LINK_PARTS (gateway_tree) as target/rungic-link in
    its own layout, into target (LIB), replaced as a whole (never half old, half new). An installed copy
    keeps its code (False): install from a Rungic checkout to change it."""
    target = target or LIB
    if source.resolve() == target.resolve():
        return False
    gateway = gateway or gateway_tree(root=source)
    fresh = target.with_name(target.name + '.new')
    shutil.rmtree(fresh, ignore_errors=True)
    parts = [(source / part, fresh / part) for part in CODE]
    parts += [(gateway / part, fresh / LINK_DIR / part) for part in LINK_PARTS]
    for origin, copy in parts:
        copy.parent.mkdir(parents=True, exist_ok=True)
        if origin.is_dir():
            shutil.copytree(origin, copy, ignore=shutil.ignore_patterns('__pycache__', '*.pyc'))
        else:
            shutil.copy2(origin, copy)
    old = target.with_name(target.name + '.old')
    shutil.rmtree(old, ignore_errors=True)
    if target.exists():
        target.rename(old)
    fresh.rename(target)
    shutil.rmtree(old, ignore_errors=True)
    return True


def systemctl(*args, run=subprocess.run):
    done = run(['systemctl', '--user', *args], capture_output=True, text=True, timeout=60)
    if done.returncode != 0:
        raise GatewayError(f'systemctl --user {" ".join(args)}: {(done.stderr or done.stdout).strip()[-300:]}')
    return done


class Linger:
    """systemd's linger for this user: its services run without a login, from boot (loginctl). A user may
    set their own (polkit's org.freedesktop.login1.set-self-linger); where an administrator has to, set()
    says why not."""

    def __init__(self, user=None, run=subprocess.run, root=Path('/var/lib/systemd/linger')):
        self.user, self.run, self.root = user or getpass.getuser(), run, root

    def on(self):
        return (self.root / self.user).exists()

    def set(self, on):
        """'' when done, else why not."""
        try:
            done = self.run(['loginctl', 'enable-linger' if on else 'disable-linger', self.user],
                            capture_output=True, text=True, timeout=30)
        except (OSError, subprocess.SubprocessError) as e:
            return str(e)
        if done.returncode != 0:
            return (done.stderr or done.stdout or '').strip()[-200:] or f'loginctl exited {done.returncode}'
        return ''


def install(instance, wait=True, ctl=systemctl, out=print, pair=pair_phone, find=addresses, ready=wait_for_control,
            linger=None, adb=system_adb):
    linger = linger or Linger()
    copy_code()
    BIN.parent.mkdir(parents=True, exist_ok=True)
    BIN.write_text(f'#!/bin/sh\nexec {sys.executable} "{LIB}/tools/rungic_gateway.py" "$@"\n')
    BIN.chmod(0o755)
    folder = unit_dir()
    folder.mkdir(parents=True, exist_ok=True)
    (folder / UNIT).write_text(unit_text())
    (folder / SCREEN_UNIT).write_text(screen_unit_text())
    instance.prepare()
    ensure_settings(instance)
    ensure_screen_config(instance)
    (instance.phone_dir / 'cable.json').unlink(missing_ok=True)      # the first test build's `cable` command
    try:
        found = adb()
        write_private(instance.adb_file, (json.dumps({'adb': found.prefix, 'port': found.port}) + '\n').encode())
        cable = f'登记时手机插在这台主机上，以后插上就自动走数据线（adb：{found.prefix[0]}）。'
    except (GatewayError, OSError, subprocess.SubprocessError) as e:
        instance.adb_file.unlink(missing_ok=True)
        cable = f'没有能用的 adb（{e}）：插在这台主机上也只走 Wi-Fi；装好 adb 后再 install 一次。'
    unit = f'rungic-gateway@{instance.port}.service'
    ctl('daemon-reload')
    ctl('enable', unit)
    ctl('restart', unit)                      # a re-install runs the new code
    why = ''
    if not linger.on():
        why = linger.set(True)
        if not why and linger.on():
            write_private(instance.linger_mark, b'install\n')
    if not ready(instance):
        raise GatewayError(f'{unit} did not come up: journalctl --user -u {unit}')
    lan, mesh = find()
    out(f'装好了：网关 rungic-gateway@{instance.port}（端口 {instance.port}）。')
    suffix = '' if instance.port == DEFAULT_PORT else f':{instance.port}'
    out(f'  手机的 Rungic 助手里填：{lan or "（没找到局域网地址）"}{suffix if lan else ""}      这台主机的局域网地址')
    out(f'  电脑的 Rungic Link 里填：{mesh}{suffix}' + (f'     在同一个局域网里也可以填 {lan}{suffix}' if lan and mesh != lan else ''))
    hint = firewall_hint(lan, instance.port)
    if hint:
        out(hint)
    if linger.on():
        out(f'网关一直运行：开机就起来，不用登录（已 enable，linger 开着）；停：rungic-gateway --port {instance.port} stop')
    else:
        out(f'网关已 enable，但没能开 linger（{why or "loginctl 没报错，linger 还是关着"}）：只在有人登录时运行；'
            f'要一直运行：sudo loginctl enable-linger {linger.user}')
    out(cable)
    status_screen(instance, out)
    if not wait:
        return 0
    if instance.phone.exists():
        out('手机已经登记过；换手机先 rungic-gateway forget-phone，再 rungic-gateway pair-phone。')
        return 0
    return pair(instance)


def instances_root():
    return Path(os.environ.get('XDG_DATA_HOME') or Path.home() / '.local/share') / 'rungic-gateway'


def instances():
    root = instances_root()
    return sorted(int(p.name) for p in root.glob('*') if p.name.isdigit()) if root.is_dir() else []


def uninstall(purge=False, ctl=systemctl, out=print, adb=None, linger=None):
    linger = linger or Linger()
    ports = instances()
    for port in ports:
        for verb in (('stop', f'rungic-gateway-screen@{port}.service'), ('disable', '--now', f'rungic-gateway@{port}.service')):
            try:
                ctl(*verb)
            except GatewayError as e:
                out(f'{verb[-1]}: {e}')
    marks = [mark for mark in (Instance.of(port).linger_mark for port in ports) if mark.exists()]
    if marks:
        why = linger.set(False)
        if why:
            out(f'linger 是 install 开的，没能关掉（{why}）：loginctl disable-linger {linger.user}')
        else:
            out('linger 是 install 开的，关了。')
            for mark in marks:
                mark.unlink()
    if adb is not None and server_version(adb.port) is not None:          # never starts a server
        for port in ports:
            instance = Instance.of(port)
            present = devices(adb)
            for serial in [s for s in known_serials(instance) if s in present]:
                unreverse(instance, adb, serial)
                unforward_screen(adb, serial)
    (unit_dir() / UNIT).unlink(missing_ok=True)
    (unit_dir() / SCREEN_UNIT).unlink(missing_ok=True)
    try:
        ctl('daemon-reload')
    except GatewayError:
        pass
    shutil.rmtree(LIB, ignore_errors=True)
    BIN.unlink(missing_ok=True)
    if purge:
        for port in instances():
            instance = Instance.of(port)
            shutil.rmtree(instance.data, ignore_errors=True)
            shutil.rmtree(instance.state, ignore_errors=True)
        shutil.rmtree(host_root(), ignore_errors=True)
        out('卸掉了，各实例的身份、配对的电脑、登记的手机和 Android 画面用的 RemoteSurface Host 也删了。')
    else:
        out(f'卸掉了；各实例的目录留着（{instances_root()}），--purge 连它们一起删。')
    return 0


def registered_id(instance):
    try:
        return json.loads(instance.phone.read_text()).get('id')
    except (OSError, ValueError, AttributeError):
        return None


def known_serials(instance, phone=None):
    """The adb serials the cable may ask and change (docs/129 §5): the one 登记 learned for the phone
    registered now, then cable-serials.json's. Nothing registered: none."""
    phone = phone or registered_id(instance)
    if not phone:
        return []
    found = []
    try:
        learned = json.loads(instance.cable_serial.read_text())
        if learned.get('id') == phone and SERIAL.fullmatch(str(learned.get('serial'))):
            found.append(learned['serial'])
    except (OSError, ValueError, AttributeError):
        pass
    try:
        listed = json.loads(instance.cable_allow.read_text()).get('serials')
    except (OSError, ValueError, AttributeError):
        listed = None
    for serial in listed if isinstance(listed, list) else []:
        if isinstance(serial, str) and SERIAL.fullmatch(serial) and serial not in found:
            found.append(serial)
    return found


def learn_serial(instance, adb, out=print):
    """At 登记, while the user runs it (pair-phone): which of this host's adb devices has the helper that
    has just registered, written down so that from now on the cable asks only that one. The only time a
    device the gateway does not know is asked. The serial, or None."""
    phone = registered_id(instance)
    if not phone:
        return None
    if server_version(adb.port) is None:                                    # never starts a server
        out('数据线：这台主机的 adb 没在运行，没认出这台手机；以后要走数据线：插上它再登记一次。')
        return None
    for serial in devices(adb):
        if SERIAL.fullmatch(serial) and helper_id(adb, serial) == phone:
            write_private(instance.cable_serial, (json.dumps({'id': phone, 'serial': serial}) + '\n').encode())
            out(f'数据线：{serial} 就是这台手机，以后插在这台主机上就走数据线。')
            return serial
    out('数据线：这台手机没插在这台主机上；以后要走数据线：插上它再登记一次（rungic-gateway pair-phone）。')
    return None


def devices(adb):
    """The serials adb has as `device` (not offline, not unauthorized)."""
    return [parts[0] for parts in (line.split() for line in text(adb(['devices'], 10)).splitlines()[1:])
            if parts[1:2] == ['device']]


def helper_id(adb, serial):
    """The id the helper on that phone reports (GrantProvider gateway_id), or None: no helper, an older one,
    or not registered anywhere."""
    found = re.search(rb'\bid=([0-9a-f]{64})\b', adb(['-s', serial, *HELPER_ID], 15).stdout)
    return found.group(1).decode() if found else None


def unreverse(instance, adb, serial):
    """Removes the phone's tcp:47398 when it goes to this instance (another gateway's stays)."""
    if any(line.split()[1:] == [f'tcp:{CABLE_PORT}', f'tcp:{instance.port}']
           for line in text(adb(['-s', serial, 'reverse', '--list'], 10)).splitlines()):
        adb(['-s', serial, 'reverse', '--remove', f'tcp:{CABLE_PORT}'], 10)


def reverse_once(instance, adb, serial):
    """The phone's tcp:47398 to this gateway when the phone is there and it is missing: True when added."""
    if text(adb(['-s', serial, 'get-state'], 10)) != 'device':
        return False
    if any(line.split()[1:] == [f'tcp:{CABLE_PORT}', f'tcp:{instance.port}']
           for line in text(adb(['-s', serial, 'reverse', '--list'], 10)).splitlines()):
        return False
    done = adb(['-s', serial, 'reverse', '--no-rebind', f'tcp:{CABLE_PORT}', f'tcp:{instance.port}'], 10)
    return done.returncode == 0


def screen_forward(adb, serial):
    """The port on this host's 127.0.0.1 forwarded to the phone's screen port (24863, docs/129 §6): the
    phone's existing forward of it, else a new one on a free port (`adb forward tcp:0`, adb prints the
    port). None when adb refuses."""
    for local, (owner, remote) in forwards(adb).items():
        if owner == serial and remote == f'tcp:{SCREEN_PHONE_PORT}' and re.fullmatch(r'tcp:\d+', local):
            return int(local[4:])
    done = adb(['-s', serial, 'forward', 'tcp:0', f'tcp:{SCREEN_PHONE_PORT}'], 10)
    found = re.fullmatch(r'\d+', text(done))
    return int(found.group()) if done.returncode == 0 and found and 0 < int(found.group()) < 65536 else None


def unforward_screen(adb, serial):
    """Removes the phone's forwards to its screen port that screen_forward made (第 0 步's own
    tcp:24863 -> tcp:24863 stays: `unforward` owns it)."""
    for local, (owner, remote) in forwards(adb).items():
        if owner == serial and remote == f'tcp:{SCREEN_PHONE_PORT}' and local != f'tcp:{SCREEN_PHONE_PORT}':
            adb(['-s', serial, 'forward', '--remove', local], 10)


def display_size(adb, serial):
    """The phone's display as `wm size` reports it, the override when one is set: {width, height} in its
    natural orientation, or None."""
    said = text(adb(['-s', serial, 'shell', 'wm', 'size'], 10))
    found = {kind: (int(w), int(h)) for kind, w, h in re.findall(r'(Physical|Override) size: (\d+)x(\d+)', said)}
    size = found.get('Override') or found.get('Physical')
    return {'width': size[0], 'height': size[1]} if size and min(size) > 0 else None


class CableFollower:
    """The registered phone among the known adb devices (known_serials), confirmed by the id its helper
    reports; its tcp:47398 kept going to this gateway (a re-plug drops the reverse), and its screen port
    forwarded here with its display's size (§6). A known device is asked once per plug-in, again when the
    registered phone changes (登记, forget-phone) or after `recheck` seconds. A device not known is never
    asked or changed."""

    def __init__(self, instance, adb, recheck=CABLE_RECHECK_S, clock=time.monotonic,
                 log=lambda line: print(line, file=sys.stderr, flush=True)):
        self.instance, self.adb, self.recheck, self.clock, self.log = instance, adb, recheck, clock, log
        self.asked = {}           # serial -> (the id it reported, when, the registered id then)
        self.sizes = {}           # serial -> its display's size, read when it was asked
        self.found = False        # (serial, screen) last written to cable_state (False: nothing written yet)

    def step(self):
        instance, adb = self.instance, self.adb
        phone = registered_id(instance)
        known = known_serials(instance, phone)
        up = known and server_version(adb.port) is not None                       # never starts a server
        present = [s for s in devices(adb) if s in known] if up else []
        for serial in [s for s in self.asked if s not in present]:
            del self.asked[serial]
            self.sizes.pop(serial, None)
        now, fresh = self.clock(), set()
        for serial in present:
            seen = self.asked.get(serial)
            if seen is None or (seen[0] != phone and (seen[2] != phone or now - seen[1] >= self.recheck)):
                self.asked[serial] = (helper_id(adb, serial), now, phone)
                fresh.add(serial)
        match = next((s for s in present if phone and self.asked[s][0] == phone), None)
        if match and reverse_once(instance, adb, match):
            self.log(f'rungic-gateway: {match} is the registered phone: its 127.0.0.1:{CABLE_PORT} goes to port {instance.port}')
        screen = None
        if match:
            if match in fresh or match not in self.sizes:
                self.sizes[match] = display_size(adb, match)
            port = screen_forward(adb, match)
            if port:
                screen = {'port': port, **(self.sizes[match] or {})}
        last = self.found if self.found is not False else (None, None)
        if last[0] and last[0] != match and last[1]:
            unforward_screen(adb, last[0])            # no longer the registered phone: no screen port for it
        if (match, screen) != last or self.found is False:
            self.found = (match, screen)
            write_private(instance.cable_state, (json.dumps({'adb': adb.prefix[0], 'serial': match, 'screen': screen})
                                                 + '\n').encode())
            if match is None:
                self.log('rungic-gateway: the registered phone is not plugged in here')
            elif screen and screen != last[1]:
                self.log(f'rungic-gateway: its screen port is on 127.0.0.1:{screen["port"]}'
                         + (f' ({screen["width"]}x{screen["height"]})' if 'width' in screen else ' (display size unknown)'))


def follow_cable(instance, adb, every=CABLE_EVERY_S, sleep=time.sleep,
                 log=lambda line: print(line, file=sys.stderr, flush=True)):
    """While the gateway runs (serve's child): CableFollower every `every` seconds."""
    follower = CableFollower(instance, adb, log=log)
    while True:
        try:
            follower.step()
        except (OSError, ValueError, subprocess.SubprocessError, GatewayError) as e:
            log(f'rungic-gateway: the cable: {e.__class__.__name__}: {e}')
        sleep(every)


def cable_adb(instance):
    """The adb runner for the cable: the one `install` recorded. A `serve` without install (a test, a
    transient scope) never reaches for this host's adb."""
    try:
        values = json.loads(instance.adb_file.read_text())
    except (OSError, ValueError):
        raise GatewayError('no adb recorded for this instance (rungic-gateway install)') from None
    return system_adb(values.get('adb'), values.get('port'))


def cable_adb_when_up(instance, every=CABLE_EVERY_S, sleep=time.sleep,
                      log=lambda line: print(line, file=sys.stderr, flush=True)):
    """cable_adb, asked again every `every` seconds until it answers: at boot the gateway can start
    before anything has started this computer's adb server, and it never starts one itself. Each new
    reason is logged once and goes into cable.json."""
    why = None
    while True:
        try:
            return cable_adb(instance)
        except (GatewayError, OSError, subprocess.SubprocessError) as e:
            if str(e) != why:
                why = str(e)
                log(f'rungic-gateway: the cable is not looked at yet: {e}')
                write_private(instance.cable_state, (json.dumps({'adb': None, 'serial': None, 'why': why}) + '\n').encode())
        sleep(every)


def start_cable_follower(instance, log=lambda line: print(line, file=sys.stderr, flush=True)):
    """A child that dies with the gateway (PR_SET_PDEATHSIG)."""
    pid = os.fork()
    if pid:
        return pid
    try:
        import ctypes
        ctypes.CDLL(None, use_errno=True).prctl(1, signal.SIGTERM)     # PR_SET_PDEATHSIG
        follow_cable(instance, cable_adb_when_up(instance, log=log), log=log)
    finally:
        os._exit(0)


def main(argv=None):
    parser = argparse.ArgumentParser(prog='rungic-gateway', description=__doc__.split('\n')[0],
                                     formatter_class=argparse.RawDescriptionHelpFormatter, epilog=__doc__)
    parser.add_argument('--port', type=int, default=DEFAULT_PORT)
    commands = parser.add_subparsers(dest='command', required=True)
    installing = commands.add_parser('install')
    installing.add_argument('--no-wait', action='store_true', help='do not wait for the phone to register')
    commands.add_parser('uninstall').add_argument('--purge', action='store_true')
    serving = commands.add_parser('serve')
    serving.add_argument('--verbose', action='store_true')
    for name in ('pair-phone', 'forget-phone', 'status', 'pair', 'start', 'stop', 'screen-host'):
        commands.add_parser(name)
    commands.add_parser('install-host').add_argument('archive')
    forwarding = commands.add_parser('forward')
    forwarding.add_argument('serial')
    forwarding.add_argument('--name')
    commands.add_parser('unforward').add_argument('serial')
    commands.add_parser('check')
    running = commands.add_parser('run')
    running.add_argument('--verbose', action='store_true')
    running.add_argument('--name', help="the gateway's name when config.json has none (forward: the phone's model)")
    commands.add_parser('link').add_argument('args', nargs=argparse.REMAINDER)
    args = parser.parse_args(argv)
    try:
        instance = Instance.of(args.port)
        if args.command == 'install':
            return install(instance, wait=not args.no_wait)
        if args.command == 'uninstall':
            try:
                adb = system_adb()
            except (GatewayError, OSError, subprocess.SubprocessError):
                adb = None                          # no adb server here: no cable path to remove either
            return uninstall(args.purge, adb=adb)
        if args.command == 'pair-phone':
            return pair_phone(instance)
        if args.command == 'forget-phone':
            return forget_phone(instance)
        if args.command == 'status':
            return status(instance)
        if args.command == 'install-host':
            install_host(args.archive)
            return 0
        if args.command in ('start', 'stop'):
            systemctl(args.command, f'rungic-gateway@{instance.port}.service')
            return 0
        if args.command == 'forward':
            return forward(instance, system_adb(), args.serial, args.name)
        if args.command == 'unforward':
            return unforward(instance, system_adb(), args.serial)
        if args.command == 'check':
            return check(instance)
        if args.command == 'serve':
            argv, env = link_command(instance, ['run', *(['--verbose'] if args.verbose else [])], phone=True)
            start_cable_follower(instance)
        elif args.command == 'screen-host':
            argv, env = screen_host(instance)
        elif args.command == 'pair':
            argv, env = link_command(instance, ['pair'], phone=True)
        elif args.command == 'run':
            if not instance.token.is_file():
                # The gateway reads the token at each connection: pairing works before the phone is
                # plugged in, the phone's services once `forward` has run.
                print('rungic_gateway: no token yet: the phone\'s services answer after `forward SERIAL`', file=sys.stderr)
            argv, env = link_command(instance, ['run', *(['--verbose'] if args.verbose else [])], args.name)
        else:
            if not args.args:
                parser.error('link needs a rungic-link command (pair, peers, status, ...)')
            argv, env = link_command(instance, args.args)
        os.execve(argv[0], argv, env)
    except GatewayError as e:
        print(f'rungic-gateway: {e}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())

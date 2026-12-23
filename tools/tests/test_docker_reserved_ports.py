"""Rootless Docker's reserved ports (docs/85): netd's port block list, decoded the way its bind4
program reads it, written in the kernel's list format, and the service wired into rungic-docker."""
import fcntl
import importlib.machinery
import importlib.util
import json
import os
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DOCKER = ROOT / 'system/docker'


def service():
    loader = importlib.machinery.SourceFileLoader('reserved_ports', str(DOCKER / 'reserved-ports'))
    spec = importlib.util.spec_from_loader('reserved_ports', loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


# covers: apps.docker/E10
def test_a_bit_of_the_map_is_the_port_in_network_byte_order():
    rp = service()
    # G100, 2026-12-23: bind() to 41093 and 42699 refused; the map's bits for them (dumped with
    # BPF_MAP_LOOKUP_ELEM) were 34208 and 52134, 41093 = 0xa085 read as a little-endian 0x85a0.
    assert rp.port_of(34208) == 41093 and rp.port_of(52134) == 42699
    assert rp.ports_in({34208 // 64: 1 << (34208 % 64), 52134 // 64: 1 << (52134 % 64)}) == {41093, 42699}
    assert rp.ports_in({0: 0}) == set()
    assert rp.ports_in({0: 1 << 63}) == {0x3f00}   # bit 63 is index 63, port 63 << 8


# covers: apps.docker/E10
def test_a_batch_snapshot_decodes_to_its_words():
    rp = service()
    keys = struct.pack('<3I', 0, 534, 814)
    values = struct.pack('<3Q', 0, 1 << 32, 1 << 38)
    assert rp.words(keys + values) == {534: 1 << 32, 814: 1 << 38}
    assert rp.ports_in(rp.words(keys + values)) == {41093, 42699}
    assert rp.words(b'') == {}


# covers: apps.docker/E10
def test_the_kernel_list_format_round_trips():
    rp = service()
    ports = {5060, 7275, 40002} | set(range(50012, 50020)) | {50022, 50023}
    assert rp.ranges(ports) == '5060,7275,40002,50012-50019,50022-50023'
    assert rp.parse(rp.ranges(ports) + '\n') == ports
    assert rp.ranges(set()) == '' and rp.parse('\n') == set() and rp.parse('') == set()
    assert rp.parse('1,3-5') == {1, 3, 4, 5}


# covers: apps.docker/E10
def test_processes_are_looked_at_when_they_appear_and_once_more(monkeypatch):
    rp = service()
    world = {'1': (1, 100, False), '10': (5, 50, True), '11': (5, 51, False), '12': (5, 100, False)}
    looked = []

    class Fake(rp.Processes):
        def look(self, pid):
            looked.append(pid)
            seen = world.get(pid)
            return None if seen is None else (seen[0], None if seen[0] == 1 else seen[1], seen[2])

    monkeypatch.setattr(rp.os, 'listdir', lambda path: list(world) + ['self', 'net'])
    processes = Fake()
    processes.own_user, processes.own_net = 1, 100
    # All on the first pass; Docker's namespaces, not the container's own (pid 12, slirp4netns).
    assert processes.namespaces() == ({50: '10', 51: '11'}, True)
    assert sorted(looked) == ['1', '10', '11', '12']
    # A new process, unsharing its network namespace after the first look: seen on the next pass.
    looked.clear()
    world['13'] = (5, 51, False)
    assert processes.namespaces()[0] == {50: '10', 51: '11'}
    world['13'] = (5, 52, False)
    looked.clear()
    assert processes.namespaces()[0] == {50: '10', 51: '11', 52: '13'}
    assert looked == ['13']
    # Settled: nothing looked at again until RESCAN; a process that went away is dropped.
    looked.clear()
    del world['11']
    assert processes.namespaces() == ({50: '10', 52: '13'}, True)
    assert looked == []
    # Without dockerd its user namespace is no longer Docker's.
    del world['10']
    assert processes.namespaces() == ({}, False)


# covers: apps.docker/E10
def test_a_namespace_is_held_only_while_it_is_the_one_with_that_inode():
    rp = service()
    pid, own = str(os.getpid()), os.stat('/proc/self/ns/net').st_ino
    fd = rp.hold(pid, own)
    try:
        assert fd is not None and os.fstat(fd).st_ino == own
        # The user namespace that owns it, which mirror() joins first.
        user = fcntl.ioctl(fd, rp.NS_GET_USERNS)
        assert os.fstat(user).st_ino == os.stat('/proc/self/ns/user').st_ino
        os.close(user)
    finally:
        os.close(fd)
    assert rp.hold(pid, own + 1) is None   # an inode passed on to another namespace
    assert rp.hold('0', own) is None       # no such process


# covers: apps.docker/E10
def test_the_service_ships_enabled_and_deploys_restart_it():
    package = json.loads((ROOT / 'packaging/rungic-docker/package.json').read_text())
    assert 'rungic-docker-reserved-ports.service' in package['units']['system']
    assert 'python3' in [d.strip() for d in package['depends'].split(',')]
    build = (ROOT / 'packaging/rungic-docker/build.sh').read_text()
    assert '"$D/reserved-ports" "$DESTDIR/usr/libexec/rungic-docker/reserved-ports"' in build
    assert '/usr/lib/systemd/system/rungic-docker-reserved-ports.service' in build
    unit = (DOCKER / 'rungic-docker-reserved-ports.service').read_text()
    assert 'ExecStart=/usr/libexec/rungic-docker/reserved-ports' in unit
    assert 'Restart=always' in unit and 'WantedBy=multi-user.target' in unit
    # Maintainer scripts only enable it (policy-rc.d); deploys restart it after the package changed.
    release = json.loads((ROOT / 'release/packages.json').read_text())
    assert release['service_restart']['rungic-docker'] == ['rungic-docker-reserved-ports.service']
    assert (DOCKER / 'reserved-ports').stat().st_mode & 0o111

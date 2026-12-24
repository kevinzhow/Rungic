# SPDX-License-Identifier: MIT
"""Offline behavioral tests for the Appine Plasma container scripts and Dockerfile."""
import importlib.machinery
import importlib.util
import re
import signal
import stat
import subprocess
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CONTAINER_DIR = ROOT / "packages/appine/container"
APPINE_DIR = CONTAINER_DIR / "appine"
GPU_ENV = APPINE_DIR / "gpu-env"
GPU_PROBE = APPINE_DIR / "rap-gpu-probe"
SESSION_SCRIPT = APPINE_DIR / "rap-session-nosystemd"
DOCKERFILE = CONTAINER_DIR / "Dockerfile"


def _source_gpu_env(extra_env: dict[str, str]) -> dict[str, str]:
    env = {
        "PATH": "/usr/bin:/bin",
        "RAP_GPU_ENV_DIR": str(APPINE_DIR),
        **extra_env,
    }
    proc = subprocess.run(
        ["sh", "-eu", "-c", f'. "{GPU_ENV}" && env -0'],
        env=env,
        capture_output=True,
        check=True,
    )
    return dict(
        line.split("=", 1)
        for line in proc.stdout.decode().split("\0")
        if "=" in line
    )


def _extract_kwin_wrapper(tmp_path: Path) -> Path:
    text = SESSION_SCRIPT.read_text()
    match = re.search(
        r"cat <<'EOF' > /usr/local/bin/kwin_wayland_wrapper\n(.*?)\nEOF\n",
        text,
        re.DOTALL,
    )
    assert match is not None, "kwin_wayland_wrapper heredoc not found in rap-session-nosystemd"
    wrapper = tmp_path / "kwin_wayland_wrapper"
    wrapper.write_text(match.group(1) + "\n")
    wrapper.chmod(0o755)
    return wrapper


def _load_probe_module():
    loader = importlib.machinery.SourceFileLoader("rap_gpu_probe", str(GPU_PROBE))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec is not None
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def test_gpu_env_explicit_override_wins_over_state_file(tmp_path):
    (tmp_path / "rap-gpu-mode").write_text("sw\n")
    env = _source_gpu_env({
        "XDG_RUNTIME_DIR": str(tmp_path),
        "RAP_GPU_MODE": "gpu",
        "FD_KGSL_ENABLE_DMABUF": "1",
        "GSK_RENDERER": "gl",
        "GALLIUM_DRIVER": "llvmpipe",
        "LIBGL_ALWAYS_SOFTWARE": "1",
        "LD_LIBRARY_PATH": "/opt/old/lib",
        "QT_QUICK_BACKEND": "software",
    })
    assert env["VK_DRIVER_FILES"] == "/usr/local/share/vulkan/icd.d/virtio_icd.aarch64.json"
    assert env["VK_ICD_FILENAMES"] == "/usr/local/share/vulkan/icd.d/virtio_icd.aarch64.json"
    assert env["MESA_LOADER_DRIVER_OVERRIDE"] == "zink"
    assert env["QSG_ATLAS_SIZE_LIMIT"] == "0"
    assert env["KWIN_COMPOSE"] == "O2ES"
    assert env["QSG_RHI_BACKEND"] == "opengl"
    assert env["QT_QUICK_BACKEND"] == ""
    assert env["XWAYLAND_NO_GLAMOR"] == "1"
    for cleared in (
        "FD_KGSL_ENABLE_DMABUF",
        "GSK_RENDERER",
        "GALLIUM_DRIVER",
        "LIBGL_ALWAYS_SOFTWARE",
        "LD_LIBRARY_PATH",
    ):
        assert cleared not in env

    (tmp_path / "rap-gpu-mode").write_text("gpu\n")
    sw_env = _source_gpu_env({
        "XDG_RUNTIME_DIR": str(tmp_path),
        "RAP_GPU_MODE": "sw",
        "VK_DRIVER_FILES": "/usr/local/share/vulkan/icd.d/virtio_icd.aarch64.json",
        "VK_ICD_FILENAMES": "/usr/local/share/vulkan/icd.d/virtio_icd.aarch64.json",
        "MESA_LOADER_DRIVER_OVERRIDE": "zink",
        "QSG_ATLAS_SIZE_LIMIT": "0",
        "QSG_RHI_BACKEND": "opengl",
        "GALLIUM_DRIVER": "zink",
        "LIBGL_ALWAYS_SOFTWARE": "1",
        "LD_LIBRARY_PATH": "/opt/old/lib",
    })
    assert sw_env["KWIN_COMPOSE"] == "Q"
    assert sw_env["QT_QUICK_BACKEND"] == "software"
    for cleared in (
        "MESA_LOADER_DRIVER_OVERRIDE",
        "FD_KGSL_ENABLE_DMABUF",
        "VK_DRIVER_FILES",
        "VK_ICD_FILENAMES",
        "QSG_RHI_BACKEND",
        "QSG_ATLAS_SIZE_LIMIT",
        "GSK_RENDERER",
        "GALLIUM_DRIVER",
        "LIBGL_ALWAYS_SOFTWARE",
        "LD_LIBRARY_PATH",
    ):
        assert cleared not in sw_env


def test_gpu_env_reads_state_file_with_and_without_newline(tmp_path):
    (tmp_path / "rap-gpu-mode").write_text("gpu")
    env = _source_gpu_env({
        "XDG_RUNTIME_DIR": str(tmp_path),
        "RAP_GPU_RENDER_NODE": str(tmp_path / "missing-node"),
        "RAP_GPU_ICD": str(tmp_path / "missing-icd.json"),
    })
    assert env["KWIN_COMPOSE"] == "O2ES"
    assert env["MESA_LOADER_DRIVER_OVERRIDE"] == "zink"
    assert env["QSG_ATLAS_SIZE_LIMIT"] == "0"

    (tmp_path / "rap-gpu-mode").write_text("sw\n")
    sw_env = _source_gpu_env({
        "XDG_RUNTIME_DIR": str(tmp_path),
        "RAP_GPU_MODE": "invalid-value",
        "RAP_GPU_RENDER_NODE": "/dev/null",
        "RAP_GPU_ICD": str(GPU_ENV),
    })
    assert sw_env["KWIN_COMPOSE"] == "Q"
    assert sw_env["QT_QUICK_BACKEND"] == "software"


def test_gpu_env_fallback_checks_render_node_and_icd(tmp_path):
    fake_icd = tmp_path / "virtio_icd.aarch64.json"
    fake_icd.write_text("{}\n")

    # Missing render node falls back to software mode.
    sw_env = _source_gpu_env({
        "XDG_RUNTIME_DIR": str(tmp_path),
        "RAP_GPU_RENDER_NODE": str(tmp_path / "no-renderD128"),
        "RAP_GPU_ICD": str(fake_icd),
    })
    assert sw_env["KWIN_COMPOSE"] == "Q"
    assert sw_env["QT_QUICK_BACKEND"] == "software"

    # Character device present + ICD present falls back to GPU mode.
    gpu_env = _source_gpu_env({
        "XDG_RUNTIME_DIR": str(tmp_path),
        "RAP_GPU_RENDER_NODE": "/dev/null",
        "RAP_GPU_ICD": str(fake_icd),
    })
    assert gpu_env["KWIN_COMPOSE"] == "O2ES"
    assert gpu_env["QSG_ATLAS_SIZE_LIMIT"] == "0"

    # Character device present + ICD missing falls back to software mode.
    no_icd_env = _source_gpu_env({
        "XDG_RUNTIME_DIR": str(tmp_path),
        "RAP_GPU_RENDER_NODE": "/dev/null",
        "RAP_GPU_ICD": str(tmp_path / "missing-icd.json"),
    })
    assert no_icd_env["KWIN_COMPOSE"] == "Q"


def test_gpu_env_leaks_no_internal_shell_vars(tmp_path):
    proc = subprocess.run(
        [
            "sh",
            "-eu",
            "-c",
            f'. "{GPU_ENV}" && set',
        ],
        env={
            "PATH": "/usr/bin:/bin",
            "XDG_RUNTIME_DIR": str(tmp_path),
            "RAP_GPU_ENV_DIR": str(APPINE_DIR),
            "RAP_GPU_MODE": "sw",
        },
        capture_output=True,
        check=True,
        text=True,
    )
    assert "_rap_gpu_" not in proc.stdout


def test_rap_gpu_probe_missing_device_fails_fast(tmp_path):
    missing = tmp_path / "renderD128-missing"
    t0 = time.monotonic()
    proc = subprocess.run(
        [str(GPU_PROBE), "--device", str(missing)],
        capture_output=True,
        text=True,
        timeout=2,
    )
    elapsed = time.monotonic() - t0
    assert proc.returncode != 0
    assert elapsed < 2.0
    assert proc.stdout.strip().startswith("rap-gpu-probe: FAIL open:")

    t1 = time.monotonic()
    proc_null = subprocess.run(
        [str(GPU_PROBE), "--device", "/dev/null"],
        capture_output=True,
        text=True,
        timeout=2,
    )
    assert proc_null.returncode != 0
    assert (time.monotonic() - t1) < 2.0
    assert proc_null.stdout.strip().startswith("rap-gpu-probe: FAIL ")
    assert "Traceback" not in proc_null.stderr


def test_rap_gpu_probe_rejects_software_renderers():
    mod = _load_probe_module()
    assert mod.is_software_renderer("") is True
    assert mod.is_software_renderer("   ") is True
    assert mod.is_software_renderer("llvmpipe (LLVM 19.1.7, 256 bits)") is True
    assert mod.is_software_renderer("softpipe") is True
    assert mod.is_software_renderer("Mesa SWRast") is True
    assert mod.is_software_renderer("zink Vulkan 1.4(Adreno (TM) 829 (QUALCOMM_PROPRIETARY))") is False


def test_kwin_wrapper_first_try_gpu_crash_falls_back_once(tmp_path):
    wrapper = _extract_kwin_wrapper(tmp_path)
    run_dir = tmp_path / "run"
    run_dir.mkdir()
    mode_file = run_dir / "rap-gpu-mode"
    mode_file.write_text("gpu\n")
    log_file = tmp_path / "launcher.log"
    calls_file = tmp_path / "calls.log"

    fake_kwin = tmp_path / "fake-rap-kwin"
    fake_kwin.write_text(
        f"""#!/bin/sh
printf 'mode=%s args=%s\\n' "${{RAP_GPU_MODE:-unset}}" "$*" >> "{calls_file}"
if [ "${{RAP_GPU_MODE:-}}" = "sw" ]; then
    exit 0
fi
exit 139
"""
    )
    fake_kwin.chmod(0o755)

    env = {
        "PATH": "/usr/bin:/bin",
        "XDG_RUNTIME_DIR": str(run_dir),
        "RAP_KWIN_BIN": str(fake_kwin),
        "RAP_LAUNCHER_LOG": str(log_file),
    }
    proc = subprocess.run(
        [str(wrapper), "--xwayland", "--exit-with-session=foo"],
        env=env,
        capture_output=True,
        text=True,
        timeout=5,
    )
    assert proc.returncode == 0
    assert calls_file.read_text().splitlines() == [
        "mode=unset args=--xwayland --exit-with-session=foo",
        "mode=sw args=--xwayland --exit-with-session=foo",
    ]
    assert mode_file.read_text().strip() == "sw"
    assert (run_dir / "rap-kwin-gpu-tried").exists()
    assert "falling back to software mode" in proc.stderr
    assert "falling back to software mode" in log_file.read_text()

    # Second run must not loop even if a subsequent kwin invocation fails.
    failing_kwin = tmp_path / "fake-rap-kwin-fail"
    failing_kwin.write_text(
        f"""#!/bin/sh
printf 'second-call\\n' >> "{calls_file}"
exit 2
"""
    )
    failing_kwin.chmod(0o755)
    mode_file.write_text("gpu\n")
    env["RAP_KWIN_BIN"] = str(failing_kwin)
    proc2 = subprocess.run(
        [str(wrapper), "--xwayland"],
        env=env,
        capture_output=True,
        text=True,
        timeout=5,
    )
    assert proc2.returncode == 2
    assert calls_file.read_text().splitlines()[-1] == "second-call"
    assert calls_file.read_text().splitlines().count("second-call") == 1


def test_kwin_wrapper_forced_gpu_mode_skips_fallback(tmp_path):
    wrapper = _extract_kwin_wrapper(tmp_path)
    run_dir = tmp_path / "run"
    run_dir.mkdir()
    mode_file = run_dir / "rap-gpu-mode"
    mode_file.write_text("gpu\n")
    calls_file = tmp_path / "calls.log"

    fake_kwin = tmp_path / "fake-rap-kwin"
    fake_kwin.write_text(
        f"""#!/bin/sh
printf 'called\\n' >> "{calls_file}"
exit 1
"""
    )
    fake_kwin.chmod(0o755)

    proc = subprocess.run(
        [str(wrapper), "--xwayland"],
        env={
            "PATH": "/usr/bin:/bin",
            "XDG_RUNTIME_DIR": str(run_dir),
            "RAP_GPU_MODE": "gpu",
            "RAP_KWIN_BIN": str(fake_kwin),
            "RAP_LAUNCHER_LOG": str(tmp_path / "launcher.log"),
        },
        capture_output=True,
        text=True,
        timeout=5,
    )
    assert proc.returncode == 1
    assert calls_file.read_text().splitlines() == ["called"]
    assert mode_file.read_text().strip() == "gpu"
    assert not (run_dir / "rap-kwin-gpu-tried").exists()


def test_kwin_wrapper_forwards_sigterm_without_fallback(tmp_path):
    wrapper = _extract_kwin_wrapper(tmp_path)
    run_dir = tmp_path / "run"
    run_dir.mkdir()
    mode_file = run_dir / "rap-gpu-mode"
    mode_file.write_text("gpu\n")
    ready_file = tmp_path / "ready"
    got_term_file = tmp_path / "got-term"
    calls_file = tmp_path / "calls.log"

    fake_kwin = tmp_path / "fake-rap-kwin"
    fake_kwin.write_text(
        f"""#!/bin/sh
printf 'call\\n' >> "{calls_file}"
trap 'printf term > "{got_term_file}"; exit 0' TERM
printf ready > "{ready_file}"
while :; do sleep 0.05; done
"""
    )
    fake_kwin.chmod(0o755)

    proc = subprocess.Popen(
        [str(wrapper), "--xwayland"],
        env={
            "PATH": "/usr/bin:/bin",
            "XDG_RUNTIME_DIR": str(run_dir),
            "RAP_KWIN_BIN": str(fake_kwin),
            "RAP_LAUNCHER_LOG": str(tmp_path / "launcher.log"),
        },
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        deadline = time.monotonic() + 3.0
        while not ready_file.exists() and time.monotonic() < deadline:
            time.sleep(0.02)
        assert ready_file.exists(), "fake kwin did not reach ready state"
        proc.send_signal(signal.SIGTERM)
        _, stderr = proc.communicate(timeout=3)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()

    assert proc.returncode == 0
    assert got_term_file.read_text() == "term"
    assert calls_file.read_text().splitlines() == ["call"]
    assert mode_file.read_text().strip() == "gpu"
    assert stderr == ""


def test_kwin_wrapper_untrapped_sigterm_exits_143_without_fallback(tmp_path):
    wrapper = _extract_kwin_wrapper(tmp_path)
    subprocess.run(["sh", "-n", str(wrapper)], check=True)
    run_dir = tmp_path / "run"
    run_dir.mkdir()
    mode_file = run_dir / "rap-gpu-mode"
    mode_file.write_text("gpu\n")
    ready_file = tmp_path / "ready"
    calls_file = tmp_path / "calls.log"

    fake_kwin = tmp_path / "fake-rap-kwin"
    fake_kwin.write_text(
        f"""#!/bin/sh
printf 'call\\n' >> "{calls_file}"
printf ready > "{ready_file}"
exec sleep 30
"""
    )
    fake_kwin.chmod(0o755)

    proc = subprocess.Popen(
        [str(wrapper), "--xwayland"],
        env={
            "PATH": "/usr/bin:/bin",
            "XDG_RUNTIME_DIR": str(run_dir),
            "RAP_KWIN_BIN": str(fake_kwin),
            "RAP_LAUNCHER_LOG": str(tmp_path / "launcher.log"),
        },
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        deadline = time.monotonic() + 3.0
        while not ready_file.exists() and time.monotonic() < deadline:
            time.sleep(0.02)
        assert ready_file.exists(), "fake kwin did not reach ready state"
        proc.send_signal(signal.SIGTERM)
        _, stderr = proc.communicate(timeout=3)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()

    assert proc.returncode == 143
    assert calls_file.read_text().splitlines() == ["call"]
    assert mode_file.read_text().strip() == "gpu"
    assert "falling back" not in stderr


def test_rap_session_tz_and_gpu_mode_passthrough(tmp_path):
    script_text = SESSION_SCRIPT.read_text()
    start = script_text.index('set -- HOME="$home"')
    end = script_text.index("exec setpriv", start)
    env_block = script_text[start:end]

    def run_passthrough(extra_env: dict[str, str]) -> dict[str, str]:
        harness = (
            "set -eu\n"
            "home=/home/rungic\n"
            "run=/run/user/1000\n"
            f"{env_block}\n"
            'exec env -i "$@" /usr/bin/env -0\n'
        )
        proc = subprocess.run(
            ["sh", "-c", harness],
            env={"PATH": "/usr/bin:/bin", "HOST_SECRET": "drop-me", **extra_env},
            capture_output=True,
            check=True,
        )
        return dict(
            line.split("=", 1)
            for line in proc.stdout.decode().split("\0")
            if "=" in line
        )

    with_tz = run_passthrough({"TZ": "Asia/Shanghai", "RAP_GPU_MODE": "gpu"})
    assert with_tz["TZ"] == "Asia/Shanghai"
    assert with_tz["RAP_GPU_MODE"] == "gpu"
    assert "HOST_SECRET" not in with_tz

    without_tz = run_passthrough({})
    assert "TZ" not in without_tz
    assert "RAP_GPU_MODE" not in without_tz
    assert "HOST_SECRET" not in without_tz

    empty_tz = run_passthrough({"TZ": "", "RAP_GPU_MODE": ""})
    assert "TZ" not in empty_tz
    assert "RAP_GPU_MODE" not in empty_tz


def test_container_files_permissions_and_dockerfile_contract():
    assert stat.S_IMODE(GPU_PROBE.stat().st_mode) & 0o111
    assert stat.S_IMODE(SESSION_SCRIPT.stat().st_mode) & 0o111

    dockerfile = DOCKERFILE.read_text()
    assert "FROM ubuntu:26.04 AS venus-builder" in dockerfile
    assert "ARG MESA_VERSION=26.2.8" in dockerfile
    assert "58878dbad3a4bf7ec29639f5db8e2905631a52169729282a2f2614adf3cecbcf" in dockerfile
    assert "libgles2" in dockerfile
    assert "COPY --from=venus-builder /out/usr/local /usr/local" in dockerfile
    for expected_copy in (
        "COPY appine/gpu-env /etc/plasma/gpu-env",
        "COPY appine/gpu-env-gpu /etc/plasma/gpu-env-gpu",
        "COPY appine/gpu-env-sw /etc/plasma/gpu-env-sw",
        "COPY appine/rap-gpu-probe /usr/local/libexec/rap-gpu-probe",
        "COPY appine/rap-session-nosystemd /usr/local/libexec/rap-session-nosystemd",
    ):
        assert expected_copy in dockerfile

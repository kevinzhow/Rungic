# SPDX-License-Identifier: MIT
"""Offline behavioral tests for the Appine Plasma container scripts and Dockerfile."""
import importlib.machinery
import importlib.util
import re
import signal
import socket
import stat
import subprocess
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CONTAINER_DIR = ROOT / "packages/appine/container"
APPINE_DIR = CONTAINER_DIR / "appine"
DISPLAY_SCALE = APPINE_DIR / "rap-display-scale"
GPU_ENV = APPINE_DIR / "gpu-env"
GPU_PROBE = APPINE_DIR / "rap-gpu-probe"
KWIN_WRAPPER = APPINE_DIR / "kwin_wayland"
KWIN_SHM_FAST_SRC = APPINE_DIR / "kwin-zink-shm-fast.c"
PLASMASHELL_WRAPPER = APPINE_DIR / "plasmashell"
PLASMASHELLRC = APPINE_DIR / "plasmashellrc"
WATCHDOG = APPINE_DIR / "rap-plasmashell-watchdog"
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
        "XWAYLAND_NO_GLAMOR": "1",
    })
    assert env["VK_DRIVER_FILES"] == "/usr/local/share/vulkan/icd.d/virtio_icd.aarch64.json"
    assert env["VK_ICD_FILENAMES"] == "/usr/local/share/vulkan/icd.d/virtio_icd.aarch64.json"
    assert env["MESA_LOADER_DRIVER_OVERRIDE"] == "zink"
    assert env["QSG_ATLAS_SIZE_LIMIT"] == "0"
    assert env["KWIN_COMPOSE"] == "O2ES"
    assert env["QSG_RHI_BACKEND"] == "opengl"
    assert env["QT_QUICK_BACKEND"] == ""
    for cleared in (
        "XWAYLAND_NO_GLAMOR",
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

    with_tz = run_passthrough({
        "TZ": "Asia/Shanghai",
        "RAP_GPU_MODE": "gpu",
        "RAP_DISPLAY_SCALE": "3.5",
    })
    assert with_tz["TZ"] == "Asia/Shanghai"
    assert with_tz["RAP_GPU_MODE"] == "gpu"
    assert with_tz["RAP_DISPLAY_SCALE"] == "3.5"
    assert "HOST_SECRET" not in with_tz

    without_tz = run_passthrough({})
    assert "TZ" not in without_tz
    assert "RAP_GPU_MODE" not in without_tz
    assert "RAP_DISPLAY_SCALE" not in without_tz
    assert "HOST_SECRET" not in without_tz

    empty_tz = run_passthrough({"TZ": "", "RAP_GPU_MODE": "", "RAP_DISPLAY_SCALE": ""})
    assert "TZ" not in empty_tz
    assert "RAP_GPU_MODE" not in empty_tz
    assert "RAP_DISPLAY_SCALE" not in empty_tz


def _run_display_scale(
    ini_path: Path,
    extra_env: dict[str, str] | None = None,
) -> dict[str, str]:
    env = {"PATH": "/usr/bin:/bin", **(extra_env or {})}
    proc = subprocess.run(
        [str(DISPLAY_SCALE), str(ini_path)],
        env=env,
        capture_output=True,
        text=True,
        check=True,
        timeout=5,
    )
    return dict(
        line.split("=", 1)
        for line in proc.stdout.strip().splitlines()
        if "=" in line
    )


def test_display_scale_handset_defaults_and_anti_oom_bounds(tmp_path):
    cases = [
        ("width=1264\nheight=2780\n", "3.5", 361, 794, 1264, 2780),
        ("width=2780\nheight=1264\n", "3.5", 794, 361, 2780, 1264),
        ("width=1080\nheight=2400\n", "3", 360, 800, 1080, 2400),
        ("width=1440\nheight=3120\n", "4", 360, 780, 1440, 3120),
        ("width=720\nheight=1600\n", "2", 360, 800, 720, 1600),
        ("width=320\nheight=480\n", "1", 320, 480, 320, 480),
    ]
    for idx, (ini_text, exp_scale, exp_w, exp_h, exp_pw, exp_ph) in enumerate(cases):
        ini = tmp_path / f"display-{idx}.ini"
        ini.write_text(ini_text)
        res = _run_display_scale(ini)
        assert res["scale"] == exp_scale
        assert int(res["width"]) == exp_w
        assert int(res["height"]) == exp_h
        assert int(res["phys_width"]) == exp_pw
        assert int(res["phys_height"]) == exp_ph
        # KWin WaylandBackend computes pixelSize = outputSize * outputScale; verify it never
        # balloons past the physical display size.
        scale_f = float(res["scale"])
        assert round(int(res["width"]) * scale_f) <= exp_pw + 2
        assert round(int(res["height"]) * scale_f) <= exp_ph + 2


def test_display_scale_overrides_and_malformed_inputs(tmp_path):
    missing = _run_display_scale(tmp_path / "missing.ini")
    assert missing == {
        "phys_width": "720",
        "phys_height": "1600",
        "width": "360",
        "height": "800",
        "scale": "2",
    }

    ini = tmp_path / "explicit.ini"
    ini.write_text("width=1264\nheight=2780\nscale=3.25\n")
    res_ini = _run_display_scale(ini)
    assert res_ini["scale"] == "3.25"
    assert int(res_ini["width"]) == 389
    assert int(res_ini["height"]) == 855

    res_env = _run_display_scale(ini, {"RAP_DISPLAY_SCALE": "2.5"})
    assert res_env["scale"] == "2.5"
    assert int(res_env["width"]) == 506
    assert int(res_env["height"]) == 1112

    res_low = _run_display_scale(ini, {"RAP_DISPLAY_SCALE": "0.5"})
    assert res_low["scale"] == "1"
    assert int(res_low["width"]) == 1264

    res_high = _run_display_scale(ini, {"RAP_DISPLAY_SCALE": "9.0"})
    assert res_high["scale"] == "4"
    assert int(res_high["width"]) == 316

    res_bad_env = _run_display_scale(ini, {"RAP_DISPLAY_SCALE": "not-a-scale"})
    assert res_bad_env["scale"] == "3.25"

    bad_ini = tmp_path / "bad.ini"
    bad_ini.write_text("width=0\nheight=abc\nscale=0.0\n")
    res_bad_ini = _run_display_scale(bad_ini)
    assert res_bad_ini["scale"] == "2"
    assert int(res_bad_ini["width"]) == 360
    assert int(res_bad_ini["height"]) == 800

    octal_ini = tmp_path / "leading-zeros.ini"
    octal_ini.write_text("width=0800\nheight=0720\n")
    res_octal = _run_display_scale(octal_ini)
    assert res_octal["phys_width"] == "800"
    assert res_octal["phys_height"] == "720"
    assert res_octal["scale"] == "2"
    assert int(res_octal["width"]) == 400
    assert int(res_octal["height"]) == 360


def test_nested_rap_kwin_heredoc_uses_display_scale_and_valid_shell(tmp_path):
    text = SESSION_SCRIPT.read_text()
    match = re.search(
        r"cat <<'EOF' > /usr/local/libexec/rap-kwin\n(.*?)\nEOF\n",
        text,
        re.DOTALL,
    )
    assert match is not None, "nested rap-kwin heredoc not found in rap-session-nosystemd"
    script = tmp_path / "rap-kwin"
    script.write_text(match.group(1) + "\n")
    subprocess.run(["sh", "-n", str(script)], check=True)
    assert "/usr/local/libexec/rap-display-scale" in match.group(1)
    assert '--width="$width" --height="$height" --scale="$scale"' in match.group(1)
    assert "--android-host" not in match.group(1)


def test_plasmashell_watchdog_recovers_after_kwin_restart_and_exits_on_zombie_session(tmp_path):
    run_dir = tmp_path / "run"
    run_dir.mkdir()
    sock_path = run_dir / "wayland-0"
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(str(sock_path))
    srv.listen(1)

    session_proc = subprocess.Popen(["sleep", "30"])
    shell_flag = tmp_path / "shell-alive"
    kwin_flag = tmp_path / "kwin-alive"
    output_state_file = tmp_path / "output-state"
    respawn_log = tmp_path / "respawns.log"
    session_log = tmp_path / "session.log"

    shell_flag.write_text("1")
    kwin_flag.write_text("1")
    output_state_file.write_text("0")

    fake_shell = tmp_path / "fake-plasmashell"
    fake_shell.write_text(
        f"""#!/bin/sh
printf 'respawn args=%s shell=%s wayland=%s xdg_cfg=%s\\n' "$*" "${{PLASMA_DEFAULT_SHELL:-}}" "${{WAYLAND_DISPLAY:-}}" "${{XDG_CONFIG_DIRS:-}}" >> "{respawn_log}"
printf '1' > "{shell_flag}"
"""
    )
    fake_shell.chmod(0o755)

    env = {
        "PATH": "/usr/bin:/bin",
        "HOME": str(tmp_path),
        "XDG_RUNTIME_DIR": str(run_dir),
        "RAP_WAYLAND_SOCKET": str(sock_path),
        "RAP_SESSION_ENV": str(tmp_path / "missing-session.env"),
        "RAP_GPU_ENV": str(tmp_path / "missing-gpu-env"),
        "RAP_SESSION_LOG": str(session_log),
        "RAP_PLASMASHELL_BIN": str(fake_shell),
        "RAP_WATCHDOG_POLL_SEC": "0.05",
        "RAP_WATCHDOG_BOOT_POLL_SEC": "0.05",
        "RAP_WATCHDOG_OUTPUT_WAIT_SEC": "0.02",
        "RAP_WATCHDOG_OUTPUT_WAIT_ITERS": "3",
        "RAP_WATCHDOG_RAPID_SEC": "1",
        "RAP_WATCHDOG_MAX_RAPID": "3",
        "RAP_WATCHDOG_MAX_BACKOFF_SEC": "0",
        "RAP_WATCHDOG_CHECK_KWIN_CMD": f'test -f "{kwin_flag}"',
        "RAP_WATCHDOG_CHECK_SHELL_CMD": f'test -f "{shell_flag}"',
        "RAP_WATCHDOG_CHECK_OUTPUT_CMD": f'exit $(cat "{output_state_file}")',
    }
    wd = subprocess.Popen(
        [str(WATCHDOG), str(session_proc.pid)],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        time.sleep(0.15)
        assert not respawn_log.exists(), "watchdog must not respawn while plasmashell is alive"

        kwin_flag.unlink()
        shell_flag.unlink()
        time.sleep(0.15)
        assert not respawn_log.exists(), "watchdog must not respawn while kwin_wayland is absent"

        # KWin returns with 0 screens (detached): must keep waiting without spawning or counting a crash.
        output_state_file.write_text("2")
        kwin_flag.write_text("1")
        time.sleep(0.25)
        assert not respawn_log.exists(), "watchdog must not respawn while KWin reports 0 screens"

        output_state_file.write_text("0")
        deadline = time.monotonic() + 3.0
        while not respawn_log.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        assert respawn_log.exists(), "watchdog did not respawn plasmashell after KWin recovered"
        lines = respawn_log.read_text().splitlines()
        assert len(lines) == 1
        assert "args=--no-respawn" in lines[0]
        assert "shell=org.kde.plasma.mobileshell" in lines[0]
        assert "wayland=wayland-0" in lines[0]
        assert not lines[0].endswith(":")

        # Leave session_proc unreaped (zombie Z state) to verify container PID 1 behavior.
        session_proc.terminate()
        stdout, _ = wd.communicate(timeout=3)
        assert wd.returncode == 0
        assert "respawning" in stdout
    finally:
        if wd.poll() is None:
            wd.kill()
            wd.wait()
        if session_proc.poll() is None:
            session_proc.kill()
        session_proc.wait()
        srv.close()


def test_plasmashell_watchdog_stops_after_bounded_rapid_crash_loop(tmp_path):
    run_dir = tmp_path / "run"
    run_dir.mkdir()
    sock_path = run_dir / "wayland-0"
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(str(sock_path))
    srv.listen(1)

    session_proc = subprocess.Popen(["sleep", "30"])
    boot_flag = tmp_path / "boot-once"
    boot_flag.write_text("1")
    respawn_log = tmp_path / "respawns.log"

    check_shell = (
        f'if [ -f "{boot_flag}" ]; then rm -f "{boot_flag}"; exit 0; else exit 1; fi'
    )
    fake_shell = tmp_path / "crashing-plasmashell"
    fake_shell.write_text(
        f"""#!/bin/sh
printf 'crash\\n' >> "{respawn_log}"
exit 1
"""
    )
    fake_shell.chmod(0o755)

    env = {
        "PATH": "/usr/bin:/bin",
        "HOME": str(tmp_path),
        "XDG_RUNTIME_DIR": str(run_dir),
        "RAP_WAYLAND_SOCKET": str(sock_path),
        "RAP_SESSION_ENV": str(tmp_path / "missing-session.env"),
        "RAP_GPU_ENV": str(tmp_path / "missing-gpu-env"),
        "RAP_SESSION_LOG": str(tmp_path / "session.log"),
        "RAP_PLASMASHELL_BIN": str(fake_shell),
        "RAP_WATCHDOG_POLL_SEC": "0.05",
        "RAP_WATCHDOG_BOOT_POLL_SEC": "0.05",
        "RAP_WATCHDOG_OUTPUT_WAIT_SEC": "0.02",
        "RAP_WATCHDOG_OUTPUT_WAIT_ITERS": "2",
        "RAP_WATCHDOG_RAPID_SEC": "30",
        "RAP_WATCHDOG_MAX_RAPID": "3",
        "RAP_WATCHDOG_MAX_BACKOFF_SEC": "0",
        "RAP_WATCHDOG_CHECK_KWIN_CMD": "true",
        "RAP_WATCHDOG_CHECK_SHELL_CMD": check_shell,
        "RAP_WATCHDOG_CHECK_OUTPUT_CMD": "true",
    }
    try:
        proc = subprocess.run(
            [str(WATCHDOG), str(session_proc.pid)],
            env=env,
            capture_output=True,
            text=True,
            timeout=5,
        )
        assert proc.returncode == 1
        assert "stopping recovery" in proc.stdout
        assert len(respawn_log.read_text().splitlines()) == 3
    finally:
        if session_proc.poll() is None:
            session_proc.kill()
            session_proc.wait()
        srv.close()


def test_plasmashell_wrapper_uses_vulkan_config_in_gpu_mode_without_leaking_env(tmp_path):
    subprocess.run(["sh", "-n", str(PLASMASHELL_WRAPPER)], check=True)
    assert "SceneGraphBackend=vulkan" in PLASMASHELLRC.read_text()

    fake_real = tmp_path / "fake-plasmashell"
    fake_real.write_text("#!/bin/sh\nenv -0\n")
    fake_real.chmod(0o755)

    run_dir = tmp_path / "run"
    run_dir.mkdir()
    (run_dir / "rap-gpu-mode").write_text("gpu\n")

    def run_wrapper(extra_env: dict[str, str]) -> dict[str, str]:
        env = {
            "PATH": "/usr/bin:/bin",
            "XDG_RUNTIME_DIR": str(run_dir),
            "RAP_PLASMASHELL_REAL": str(fake_real),
            "QSG_RHI_BACKEND": "opengl",
            "QT_QUICK_BACKEND": "",
            **extra_env,
        }
        proc = subprocess.run(
            [str(PLASMASHELL_WRAPPER), "--no-respawn"],
            env=env,
            capture_output=True,
            check=True,
        )
        return dict(
            line.split("=", 1)
            for line in proc.stdout.decode().split("\0")
            if "=" in line
        )

    # GPU mode unsets QSG_RHI_BACKEND so /etc/xdg/plasmashellrc selects Vulkan
    # without leaking QSG_RHI_BACKEND=vulkan into forked child apps.
    gpu_env = run_wrapper({})
    assert "QSG_RHI_BACKEND" not in gpu_env

    # Software mode preserves QT_QUICK_BACKEND=software and does not unset QSG_RHI_BACKEND.
    sw_env = run_wrapper({"RAP_GPU_MODE": "sw", "QT_QUICK_BACKEND": "software"})
    assert sw_env["QT_QUICK_BACKEND"] == "software"
    assert sw_env["QSG_RHI_BACKEND"] == "opengl"

    # Explicit RAP_PLASMASHELL_RHI override wins (for A/B benchmarks).
    override_env = run_wrapper({"RAP_PLASMASHELL_RHI": "opengl"})
    assert override_env["QSG_RHI_BACKEND"] == "opengl"


def test_kwin_wayland_wrapper_preloads_only_in_zink_mode(tmp_path):
    subprocess.run(["sh", "-n", str(KWIN_WRAPPER)], check=True)
    fake_real = tmp_path / "fake-kwin"
    fake_real.write_text("#!/bin/sh\nenv -0\n")
    fake_real.chmod(0o755)
    fake_lib = tmp_path / "libkwin_zink_shm_fast.so"
    fake_lib.write_bytes(b"stub")

    def run_wrapper(extra_env: dict[str, str]) -> dict[str, str]:
        env = {
            "PATH": "/usr/bin:/bin",
            "RAP_KWIN_WAYLAND_REAL": str(fake_real),
            "RAP_KWIN_SHM_FAST_LIB": str(fake_lib),
            **extra_env,
        }
        proc = subprocess.run(
            [str(KWIN_WRAPPER), "--xwayland"],
            env=env,
            capture_output=True,
            check=True,
        )
        return dict(
            line.split("=", 1)
            for line in proc.stdout.decode().split("\0")
            if "=" in line
        )

    zink_env = run_wrapper({"MESA_LOADER_DRIVER_OVERRIDE": "zink"})
    assert zink_env["LD_PRELOAD"] == str(fake_lib)

    chained_env = run_wrapper({"MESA_LOADER_DRIVER_OVERRIDE": "zink", "LD_PRELOAD": "/opt/other.so"})
    assert chained_env["LD_PRELOAD"] == f"{fake_lib}:/opt/other.so"

    sw_env = run_wrapper({})
    assert "LD_PRELOAD" not in sw_env

    disabled_env = run_wrapper({"MESA_LOADER_DRIVER_OVERRIDE": "zink", "RAP_KWIN_SHM_FAST": "0"})
    assert "LD_PRELOAD" not in disabled_env


def test_kwin_zink_shm_fast_rewrites_bgra_skip_and_strips_ld_preload(tmp_path):
    lib_path = tmp_path / "libkwin_zink_shm_fast.so"
    subprocess.run(
        [
            "gcc", "-O2", "-shared", "-fPIC", "-Wall", "-Wextra", "-Werror",
            str(KWIN_SHM_FAST_SRC), "-ldl", "-lpthread", "-o", str(lib_path),
        ],
        check=True,
    )
    harness_src = Path(__file__).with_name("test_kwin_zink_shm_fast.c")
    fake_gl_lib = tmp_path / "libfake_gl.so"
    subprocess.run(
        [
            "gcc", "-O2", "-shared", "-fPIC", "-DBUILD_FAKE_GL_LIB", "-Wall", "-Wextra", "-Werror",
            str(harness_src), "-o", str(fake_gl_lib),
        ],
        check=True,
    )
    harness_bin = tmp_path / "harness"
    subprocess.run(
        [
            "gcc", "-O2", "-Wall", "-Wextra", "-Werror",
            str(harness_src), f"-L{tmp_path}", "-lfake_gl", f"-Wl,-rpath,{tmp_path}", "-ldl",
            "-o", str(harness_bin),
        ],
        check=True,
    )
    proc = subprocess.run(
        [str(harness_bin)],
        env={
            "MESA_LOADER_DRIVER_OVERRIDE": "zink",
            "LD_PRELOAD": f"/opt/keep_other.so {lib_path}:/opt/not_libkwin_zink_shm_fast.so",
        },
        capture_output=True,
        text=True,
        check=True,
    )
    assert "KWIN_SHM_FAST_UNIT_OK" in proc.stdout


def test_container_files_permissions_and_dockerfile_contract():
    assert stat.S_IMODE(DISPLAY_SCALE.stat().st_mode) & 0o111
    assert stat.S_IMODE(GPU_PROBE.stat().st_mode) & 0o111
    assert stat.S_IMODE(KWIN_WRAPPER.stat().st_mode) & 0o111
    assert stat.S_IMODE(PLASMASHELL_WRAPPER.stat().st_mode) & 0o111
    assert stat.S_IMODE(WATCHDOG.stat().st_mode) & 0o111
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
        "COPY appine/kwin_wayland /usr/local/bin/kwin_wayland",
        "COPY appine/kwin-zink-shm-fast.c /usr/src/kwin-zink-shm-fast.c",
        "COPY appine/plasmashell /usr/local/bin/plasmashell",
        "COPY appine/plasmashellrc /etc/xdg/plasmashellrc",
        "COPY appine/rap-display-scale /usr/local/libexec/rap-display-scale",
        "COPY appine/rap-gpu-probe /usr/local/libexec/rap-gpu-probe",
        "COPY appine/rap-plasmashell-watchdog /usr/local/libexec/rap-plasmashell-watchdog",
        "COPY appine/rap-session-nosystemd /usr/local/libexec/rap-session-nosystemd",
        "TerminalApplication qmlkonsole",
        "TerminalService org.kde.qmlkonsole.desktop",
    ):
        assert expected_copy in dockerfile

#!/bin/bash
set -euo pipefail
task_root=$(cd "$(dirname "$0")/.." && pwd)
task_tools="$task_root/tools/toolchains"
export PYTHONPYCACHEPREFIX=${PYTHONPYCACHEPREFIX:-$task_root/.work/cache/pycache}
task_native=$(python3 "$task_root/tools/prepare_android_host.py")
export PATH="$HOME/.cargo/bin:$PATH"
# The project proxy (AGENTS.md); RUNGIC_PROXY= builds without it on machines that cannot reach it.
task_proxy=${RUNGIC_PROXY-http://192.168.5.45:6152}
[ -z "$task_proxy" ] || export CARGO_HTTP_PROXY="$task_proxy"
# Toolchain: the kernel-tree clang where present, else the newest SDK NDK.
if [ -z "${RUNGIC_ANDROID_CLANG:-}" ] && [ ! -x /home/kevinzhow/android-kernel/prebuilts/clang/host/linux-x86/clang-r510928/bin/clang ]; then
  task_ndk=$(ls -d "${ANDROID_HOME:-$HOME/android-sdk}"/ndk/*/toolchains/llvm/prebuilt/linux-x86_64 2>/dev/null | sort -V | tail -1)
  [ -n "$task_ndk" ] || { echo 'No Android clang: set RUNGIC_ANDROID_CLANG/RUNGIC_ANDROID_SYSROOT or install an NDK' >&2; exit 1; }
  export RUNGIC_ANDROID_CLANG="$task_ndk/bin/clang" RUNGIC_ANDROID_CLANGXX="$task_ndk/bin/clang++" RUNGIC_ANDROID_SYSROOT="$task_ndk/sysroot"
  task_ar="$task_ndk/bin/llvm-ar"
fi
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$task_tools/android-clang"
export CC_aarch64_linux_android="$task_tools/android-clang"
export CXX_aarch64_linux_android="$task_tools/android-clang++"
export AR_aarch64_linux_android=${task_ar:-/home/kevinzhow/android-kernel/prebuilts/clang/host/linux-x86/clang-r510928/bin/llvm-ar}
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$task_root/.work/build/native-target}"
export RUNGIC_JNI_LIBS_DIR="${RUNGIC_JNI_LIBS_DIR:-$task_root/.work/refs/plasma-mobile-20260923/native-libs/lib/arm64-v8a}"
task_native_out=${RUNGIC_NATIVE_OUT:-$task_root/.work/refs/plasma-mobile-20260923/native-libs/lib/arm64-v8a}
# Local Android build of libxkbcommon, else the copy shipped in the installed APK
# (tools/pull_installed_native_libs.py).
export RUNGIC_XKBCOMMON_LIB=${RUNGIC_XKBCOMMON_LIB:-$task_root/.work/deps/libxkbcommon/build-android/libxkbcommon.so}
if [ ! -s "$RUNGIC_XKBCOMMON_LIB" ]; then
    # The copy in RUNGIC_JNI_LIBS_DIR is also where the host's build.rs copies the library to. It skips the
    # copy only when the paths are equal after canonicalizing the source alone, so through a symlinked
    # directory (~/github/range-dev/.work on K8) fs::copy copied the file onto itself and left it 0 bytes:
    # the APKs of 2026-12-22 shipped an empty libxkbcommon.so and the launcher crashed. Copy it aside first.
    [ -s "$RUNGIC_JNI_LIBS_DIR/libxkbcommon.so" ] || { echo "no non-empty libxkbcommon.so: build libxkbcommon or run tools/pull_installed_native_libs.py" >&2; exit 1; }
    task_xkb=$(mktemp -d)
    trap 'rm -rf "$task_xkb"' EXIT
    cp "$RUNGIC_JNI_LIBS_DIR/libxkbcommon.so" "$task_xkb/libxkbcommon.so"
    RUNGIC_XKBCOMMON_LIB=$task_xkb/libxkbcommon.so
fi
cargo build --manifest-path "$task_native/Cargo.toml" --locked --lib --release --target aarch64-linux-android --features smithay_android -j8
mkdir -p "$task_native_out"
[ "$RUNGIC_XKBCOMMON_LIB" -ef "$task_native_out/libxkbcommon.so" ] || cp "$RUNGIC_XKBCOMMON_LIB" "$task_native_out/libxkbcommon.so"
cp "$CARGO_TARGET_DIR/aarch64-linux-android/release/libuniffi_winland_core.so" "$task_native_out/"
for task_lib in "$task_native_out"/*.so; do
    [ -s "$task_lib" ] || { echo "$task_lib is empty" >&2; exit 1; }
done

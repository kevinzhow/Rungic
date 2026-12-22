#!/usr/bin/env bash
# Build Rungic Link's Android APK (the same Flutter app as tool/build-macos.sh, android/ runner).
#
#   RUNGIC_RDP_NATIVE=<RemoteSurface checkout>/android/app/src/main/jniLibs \
#   tool/build-android.sh [--debug] [arm64] [x64]
#
# arm64 (arm64-v8a, phones) is the default; x64 (x86_64) is for the emulator; both give one APK
# with both ABIs. RUNGIC_RDP_NATIVE is what RemoteSurface's native/build-android.sh stages, at the
# commit pubspec.yaml pins for remote_surface_kit: one directory per ABI with librdpbridge.so and
# the libraries it needs. They are copied into android/app/src/main/jniLibs/ (gitignored, replaced
# on every run) and packaged as RemoteSurface's own app packages them. Without RUNGIC_RDP_NATIVE
# the APK still builds and only the remote desktop is missing (Dart says the engine is not
# packaged). Signed with the debug key (android/app/build.gradle.kts). Prints the APK's path last.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=release
abis=()
for arg in "$@"; do
    case "$arg" in
        --debug) mode=debug ;;
        arm64 | x64) abis+=("$arg") ;;
        *) echo "usage: $0 [--debug] [arm64] [x64]" >&2; exit 2 ;;
    esac
done
(( ${#abis[@]} )) || abis=(arm64)

abi_dir() { case "$1" in arm64) echo arm64-v8a ;; x64) echo x86_64 ;; esac; }

jni=android/app/src/main/jniLibs
rm -rf "$jni"
if [[ -n "${RUNGIC_RDP_NATIVE:-}" ]]; then
    for abi in "${abis[@]}"; do
        dir=$(abi_dir "$abi")
        # Never package an empty library (the 2026-12-22 lesson of android/build-native-core.sh).
        if [[ ! -s "$RUNGIC_RDP_NATIVE/$dir/librdpbridge.so" ]]; then
            echo "no librdpbridge.so for $dir in $RUNGIC_RDP_NATIVE" >&2
            exit 1
        fi
        for library in "$RUNGIC_RDP_NATIVE/$dir"/*.so; do
            [[ -s "$library" ]] || { echo "empty native library: $library" >&2; exit 1; }
        done
        mkdir -p "$jni/$dir"
        cp "$RUNGIC_RDP_NATIVE/$dir"/*.so "$jni/$dir/"
    done
fi

platforms=()
for abi in "${abis[@]}"; do platforms+=("android-$abi"); done
flutter=${FLUTTER:-flutter}
"$flutter" pub get
"$flutter" build apk "--$mode" --target-platform "$(IFS=,; echo "${platforms[*]}")"
apk="$PWD/build/app/outputs/flutter-apk/app-$mode.apk"

if [[ -n "${RUNGIC_RDP_NATIVE:-}" ]]; then
    for abi in "${abis[@]}"; do
        dir=$(abi_dir "$abi")
        unzip -l "$apk" "lib/$dir/librdpbridge.so" > /dev/null || { echo "lib/$dir/librdpbridge.so missing from $apk" >&2; exit 1; }
    done
fi
# No empty native library in the APK, whichever way it got there (cf. android/build-native-core.sh).
if unzip -l "$apk" 'lib/*' | awk '$4 ~ /\.so$/ && $1 == 0 { bad = 1 } END { exit !bad }'; then
    echo "an empty native library is packaged in $apk" >&2
    exit 1
fi
echo "$apk"

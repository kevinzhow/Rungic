#!/usr/bin/env bash
# Copy RemoteSurfaceKit's prebuilt native frameworks into the app (Runner.app/Frameworks), as
# macos/embed-rdp-engine.sh does for the Mac and RemoteSurface's own ios/embed-native.sh does for
# its app. They are built outside Xcode by RemoteSurface's native/build-ios.sh (at the commit
# pubspec.yaml pins); RUNGIC_RDP_NATIVE is its output folder (native/ios/xcframeworks): one
# xcframework per library, each with an arm64 device slice and an arm64 simulator slice, and
# runtime-frameworks.txt naming them. Dart and the plugin load the engine at run time, so the
# Runner links none of it. Without RUNGIC_RDP_NATIVE the app builds and runs, and only the remote
# desktop and Android's screen are missing (the page says the engine is not in this app).
set -euo pipefail
native=${RUNGIC_RDP_NATIVE:-}
if [[ -z "$native" ]]; then
    echo "warning: RUNGIC_RDP_NATIVE is not set: the remote desktop engine is not embedded"
    exit 0
fi
manifest="$native/runtime-frameworks.txt"
if [[ ! -f "$manifest" ]]; then
    echo "error: $manifest is missing: run RemoteSurface's native/build-ios.sh first" >&2
    exit 1
fi
case "$PLATFORM_NAME" in
    iphoneos) slice=ios-arm64 ;;
    iphonesimulator) slice=ios-arm64-simulator ;;
    *) echo "error: no remote desktop engine for $PLATFORM_NAME" >&2; exit 1 ;;
esac
destination="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
mkdir -p "$destination"
while IFS= read -r name; do
    [[ -n "$name" && "$name" != */* ]] || { echo "error: bad manifest line: $name" >&2; exit 1; }
    source="$native/$name.xcframework/$slice/$name.framework"
    # Never embed an empty library (the 2026-12-22 lesson of android/build-native-core.sh).
    [[ -s "$source/$name" ]] || { echo "error: no $name for $PLATFORM_NAME in $native" >&2; exit 1; }
    rm -rf "$destination/$name.framework"
    cp -R "$source" "$destination/$name.framework"
    # A simulator build signs ad hoc ("-"); an archive signs with the team's identity here and the
    # export signs again for distribution.
    if [[ "${CODE_SIGNING_ALLOWED:-YES}" != NO && -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]]; then
        codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" ${OTHER_CODE_SIGN_FLAGS:-} "$destination/$name.framework"
    fi
done < "$manifest"

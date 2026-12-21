#!/usr/bin/env bash
# Copy RemoteSurfaceKit's prebuilt native libraries into the app (Contents/Frameworks), as
# RemoteSurface's embed-native.sh does. They are built outside Xcode by RemoteSurface's
# native/build-macos.sh (at the commit pubspec.yaml pins); RUNGIC_RDP_NATIVE is its output folder
# (native/bridge/build). Without it the app builds and runs, and only the remote desktop is missing.
set -euo pipefail
native=${RUNGIC_RDP_NATIVE:-}
if [[ -z "$native" ]]; then
    echo "warning: RUNGIC_RDP_NATIVE is not set: the remote desktop engine is not embedded"
    exit 0
fi
manifest="$native/runtime-libraries.txt"
if [[ ! -f "$manifest" ]]; then
    echo "error: $manifest is missing: run RemoteSurface's native/build-macos.sh first" >&2
    exit 1
fi
destination="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
mkdir -p "$destination"
while IFS= read -r library; do
    [[ "$library" != */* && "$library" == *.dylib ]] || { echo "error: bad manifest line: $library" >&2; exit 1; }
    cp "$native/$library" "$destination/$library"
    if [[ "${CODE_SIGNING_ALLOWED:-YES}" != NO ]]; then
        codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$destination/$library"
    fi
done < "$manifest"

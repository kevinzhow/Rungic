#!/usr/bin/env bash
# Build "Rungic Link.app" on a Mac (arm64 or x86_64, natively).
#
#   RUNGIC_RDP_NATIVE=<RemoteSurface checkout>/native/bridge/build \
#   [DEVELOPER_ID='Developer ID Application: … (TEAM)'] tool/build-macos.sh [--debug]
#
# RUNGIC_RDP_NATIVE is the output of RemoteSurface's native/build-macos.sh at the commit
# pubspec.yaml pins for remote_surface_kit (librdpbridge.dylib and runtime-libraries.txt); the
# Xcode phase macos/embed-rdp-engine.sh copies it into Contents/Frameworks. Without it the app
# still builds and only the remote desktop is missing.
#
# Xcode signs ad hoc. With DEVELOPER_ID the app is re-signed with that identity and the hardened
# runtime, nested code first; that needs an unlocked keychain (a GUI session, not plain SSH).
# Prints the app's path last.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=release configuration=Release entitlements=macos/Runner/Release.entitlements
if [[ "${1:-}" == --debug ]]; then
    mode=debug configuration=Debug entitlements=macos/Runner/DebugProfile.entitlements
fi
flutter=${FLUTTER:-flutter}
"$flutter" pub get
"$flutter" build macos "--$mode"
app="$PWD/build/macos/Build/Products/$configuration/Rungic Link.app"
if [[ -n "${DEVELOPER_ID:-}" ]]; then
    find "$app/Contents" -depth \( -name '*.dylib' -o -name '*.framework' -o -name '*.bundle' \) -print0 |
        while IFS= read -r -d '' item; do
            codesign --force --timestamp --options runtime --sign "$DEVELOPER_ID" "$item"
        done
    codesign --force --timestamp --options runtime --entitlements "$entitlements" --sign "$DEVELOPER_ID" "$app"
    codesign --verify --deep --strict "$app"
fi
echo "$app"

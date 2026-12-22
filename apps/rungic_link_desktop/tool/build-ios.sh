#!/usr/bin/env bash
# Build Rungic Link for an iPhone or iPad on an Apple Silicon Mac (the same Flutter app as
# tool/build-macos.sh and tool/build-android.sh, ios/ runner).
#
#   RUNGIC_RDP_NATIVE=<RemoteSurface checkout>/native/ios/xcframeworks \
#   tool/build-ios.sh simulator [--release]
#   tool/build-ios.sh archive <build number> <output folder>
#
# RUNGIC_RDP_NATIVE is the output of RemoteSurface's native/build-ios.sh at the commit pubspec.yaml
# pins for remote_surface_kit: one xcframework per library (arm64 device and arm64 simulator) and
# runtime-frameworks.txt. The Xcode phase ios/embed-rdp-engine.sh copies the slice being built
# into Runner.app/Frameworks. Without it the app still builds and only the remote desktop and
# Android's screen are missing (Dart says the engine is not packaged).
#
# `simulator` builds a debug app (or --release) for the arm64 simulator, signed ad hoc.
# `archive` makes a signed archive with the given build number and exports an App Store Connect
# package next to it (automatic signing with the project's team; that needs an unlocked keychain
# and Xcode's account: a GUI session, not plain SSH). It never uploads.
# Prints the app's (or the exported package's) path last.
set -euo pipefail
cd "$(dirname "$0")/.."
flutter=${FLUTTER:-flutter}

# The engine is in the app when it was asked for: never ship an app that silently lacks it, or an
# empty library (the 2026-12-22 lesson of android/build-native-core.sh).
check_engine() {
    local app=$1 name
    [[ -n "${RUNGIC_RDP_NATIVE:-}" ]] || return 0
    while IFS= read -r name; do
        [[ -s "$app/Frameworks/$name.framework/$name" ]] || { echo "$name.framework is missing from $app" >&2; exit 1; }
    done < "$RUNGIC_RDP_NATIVE/runtime-frameworks.txt"
}

case "${1:-}" in
    simulator)
        mode=debug
        [[ "${2:-}" != --release ]] || mode=release
        "$flutter" pub get
        "$flutter" build ios --simulator "--$mode"
        app="$PWD/build/ios/iphonesimulator/Runner.app"
        check_engine "$app"
        echo "$app"
        ;;
    archive)
        number=${2:?the build number, e.g. 2}
        out=${3:?where the archive and the exported package go}
        mkdir -p "$out"
        out=$(cd "$out" && pwd)
        "$flutter" pub get
        "$flutter" build ios --release --config-only "--build-number=$number"
        rm -rf "$out/Runner.xcarchive" "$out/export"
        xcodebuild archive -workspace ios/Runner.xcworkspace -scheme Runner -configuration Release \
            -destination 'generic/platform=iOS' -archivePath "$out/Runner.xcarchive" \
            -allowProvisioningUpdates > "$out/archive.log" 2>&1 \
            || { grep -nE 'error:|\*\* ARCHIVE' "$out/archive.log" | tail -30 >&2; exit 1; }
        app=$(ls -d "$out/Runner.xcarchive/Products/Applications/"*.app)
        check_engine "$app"
        built=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Info.plist")
        [[ "$built" == "$number" ]] || { echo "the archive has build $built, not $number" >&2; exit 1; }
        team=$(sed -n 's/.*DEVELOPMENT_TEAM = \([A-Z0-9]*\);.*/\1/p' ios/Runner.xcodeproj/project.pbxproj | head -1)
        cat > "$out/export-options.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>export</string>
	<key>signingStyle</key><string>automatic</string>
	<key>teamID</key><string>$team</string>
	<key>manageAppVersionAndBuildNumber</key><false/>
	<key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST
        xcodebuild -exportArchive -archivePath "$out/Runner.xcarchive" -exportOptionsPlist "$out/export-options.plist" \
            -exportPath "$out/export" -allowProvisioningUpdates > "$out/export.log" 2>&1 \
            || { tail -30 "$out/export.log" >&2; exit 1; }
        ls -d "$out/export/"*.ipa
        ;;
    *)
        echo "usage: $0 simulator [--release] | archive <build number> <output folder>" >&2
        exit 2
        ;;
esac

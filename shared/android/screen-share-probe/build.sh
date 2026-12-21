#!/bin/bash
# Build the Android screen-share probe (docs/research/android-screen-share-probe.md):
#   probe.jar  - the TCP relay to scrcpy-server's abstract socket, for app_process
#   clock.apk  - a test activity drawing the wall clock as a barcode (installed for the probe only)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
sdk=${ANDROID_HOME:-$HOME/android-sdk}
bt=${RUNGIC_ANDROID_BUILD_TOOLS:-$(ls -d "$sdk"/build-tools/* | sort -V | tail -1)}
jar=${RUNGIC_ANDROID_JAR:-$sdk/platforms/android-36/android.jar}
out=${RUNGIC_SHARE_PROBE_OUT:-$root/.work/build/screen-share-probe}
rm -rf "$out" && mkdir -p "$out/classes" "$out/dex" "$out/clock/classes" "$out/clock/dex"
javac -encoding UTF-8 -source 8 -target 8 -classpath "$jar" -d "$out/classes" $(find "$here/src" -name '*.java')
"$bt/d8" --lib "$jar" --min-api 30 --output "$out/dex" $(find "$out/classes" -name '*.class')
(cd "$out/dex" && zip -q -X ../probe.jar classes.dex)
javac -encoding UTF-8 -source 8 -target 8 -classpath "$jar" -d "$out/clock/classes" $(find "$here/clock/src" -name '*.java')
"$bt/d8" --lib "$jar" --min-api 30 --output "$out/clock/dex" $(find "$out/clock/classes" -name '*.class')
"$bt/aapt2" link -o "$out/clock/unsigned.apk" -I "$jar" --manifest "$here/clock/AndroidManifest.xml"
(cd "$out/clock/dex" && zip -q -X ../unsigned.apk classes.dex)
"$bt/zipalign" -f 4 "$out/clock/unsigned.apk" "$out/clock/aligned.apk"
key="$out/clock/probe.keystore"
keytool -genkeypair -keystore "$key" -storepass android -keypass android -alias probe -keyalg RSA \
  -keysize 2048 -validity 3650 -dname CN=rungic-share-probe >/dev/null 2>&1
"$bt/apksigner" sign --ks "$key" --ks-pass pass:android --out "$out/clock.apk" "$out/clock/aligned.apk"
echo "$out/probe.jar"
echo "$out/clock.apk"

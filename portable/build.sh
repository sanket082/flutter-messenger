#!/usr/bin/env bash
set -euo pipefail
sdk="${ANDROID_HOME:?Set ANDROID_HOME}"
export PATH="$sdk/build-tools/35.0.0:$PATH"
android="$sdk/platforms/android-35/android.jar"
if [[ ! -f "$android" || ! -x "$sdk/build-tools/35.0.0/aapt2" ]]; then
  "$sdk/cmdline-tools/latest/bin/sdkmanager" 'build-tools;35.0.0' 'platforms;android-35'
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/classes" "$work/dex"
aapt2 compile --dir portable/res -o "$work/res.zip"
aapt2 link -I "$android" --manifest portable/AndroidManifest.xml -A build/web \
  -0 wasm -0 js -o "$work/base.apk" "$work/res.zip"
javac -source 8 -target 8 -classpath "$android" -d "$work/classes" portable/*.java
d8 --lib "$android" --min-api 26 --output "$work/dex" "$work"/classes/dev/ripple/portable/*.class
zip -qj "$work/base.apk" "$work/dex/classes.dex"
zipalign -p -f 4 "$work/base.apk" "$work/aligned.apk"
if [[ -z "${RIPPLE_KEYSTORE:-}" ]]; then
  RIPPLE_KEYSTORE="$work/test.p12"
  export RIPPLE_PASSWORD=$(openssl rand -hex 24)
  keytool -genkeypair -noprompt -alias ripple -keyalg RSA -keysize 3072 -validity 3650 \
    -keystore "$RIPPLE_KEYSTORE" -storepass:env RIPPLE_PASSWORD -dname "CN=Ripple Test"
fi
apksigner sign --ks "$RIPPLE_KEYSTORE" --ks-pass env:RIPPLE_PASSWORD --out build/Ripple.apk "$work/aligned.apk"
apksigner verify --verbose --print-certs build/Ripple.apk
aapt dump badging build/Ripple.apk | head -n 12 || true
unzip -tq build/Ripple.apk
sha256sum build/Ripple.apk

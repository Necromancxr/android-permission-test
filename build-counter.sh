#!/usr/bin/env bash
set -euo pipefail
out=${1:?}
sdk=${ANDROID_SDK_ROOT:?}
"$sdk/cmdline-tools/latest/bin/sdkmanager" 'platforms;android-35' 'build-tools;35.0.0' >/dev/null
tools="$sdk/build-tools/35.0.0"
platform="$sdk/platforms/android-35/android.jar"
mkdir "$out/classes" "$out/dex"
javac --release 8 -classpath "$platform" -d "$out/classes" counter/Counter.java
jar cf "$out/classes.jar" -C "$out/classes" .
"$tools/d8" --min-api 33 --lib "$platform" --output "$out/dex" "$out/classes.jar"
"$tools/aapt2" link -I "$platform" --manifest counter/AndroidManifest.xml -o "$out/base.apk"
zip -q -j "$out/base.apk" "$out/dex/classes.dex"
"$tools/zipalign" -f 4 "$out/base.apk" "$out/aligned.apk"
keytool -genkeypair -keystore "$out/test.p12" -alias fixture -keyalg RSA -keysize 2048 \
  -dname CN=Disposable -validity 2 -storepass disposable -keypass disposable >/dev/null 2>&1
"$tools/apksigner" sign --ks "$out/test.p12" --ks-pass pass:disposable --out "$out/counter.apk" "$out/aligned.apk"
chmod 0444 "$out/counter.apk"

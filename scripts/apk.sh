#!/usr/bin/env bash
# The two test APKs and the data the phone unpacks into the host app's files:
#   compilerspike.apk         rustc, lld, clang and their libraries as lib/arm64-v8a/lib*.so, plus the test runner
#   compilerspike-client.apk  the runner only: it runs the host APK's binaries from that APK's library folder
#   data.tar.gz               the Rust sysroot (std for aarch64-linux-android), clang's resource dir, the NDK's
#                             crt objects and libc stubs (API 26), the tests and the device scripts
set -euo pipefail
P=$PWD/root/data/data/com.termux/files/usr
OUT=$PWD/out W=$PWD/work
rm -rf "$W"; mkdir -p "$W/lib/arm64-v8a" "$OUT"
JNI=$W/lib/arm64-v8a
BT=$ANDROID_HOME/build-tools/35.0.0
JAR=$ANDROID_HOME/platforms/android-35/android.jar

cp "$P/bin/rustc" "$JNI/libexe_rustc.so"
cp "$(readlink -f "$P/bin/lld")" "$JNI/libexe_lld.so"
cp "$(readlink -f "$P/bin/clang")" "$JNI/libexe_clang.so"
python3 scripts/needed.py "$JNI" "$P/lib" "$P/lib/rustlib/aarch64-linux-android/lib" | tee "$OUT/jni.txt"

D=$W/data/spike
mkdir -p "$D/sysroot/lib" "$D/res" "$D/ndk/usr/lib/aarch64-linux-android" "$D/ndk/unwind"
mkdir -p "$D/sysroot/lib/rustlib"
# Only the phone's own target (Termux ships four), and without rustc's driver, which is in the APK.
cp -a "$P/lib/rustlib/aarch64-linux-android" "$P/lib/rustlib/etc" "$D/sysroot/lib/rustlib/"
rm -f "$D"/sysroot/lib/rustlib/aarch64-linux-android/lib/librustc_driver-*.so
cp -a "$P"/lib/clang/*/lib "$D/res/"
NDKS=$NDK/toolchains/llvm/prebuilt/linux-x86_64/sysroot
cp -a "$NDKS/usr/lib/aarch64-linux-android/26" "$D/ndk/usr/lib/aarch64-linux-android/"
cp "$NDK"/toolchains/llvm/prebuilt/linux-x86_64/lib/clang/*/lib/linux/aarch64/libunwind.a "$D/ndk/unwind/"
cp -a tests device "$D/"
tar czf "$OUT/data.tar.gz" -C "$W/data" spike

javac --release 11 -cp "$JAR" -d "$W/classes" app/src/io/github/juanluci/compilerspike/Run.java
"$BT/d8" --min-api 26 --lib "$JAR" --output "$W" $(find "$W/classes" -name '*.class')
keytool -genkeypair -keystore "$W/ks.jks" -storepass android -keypass android -alias spike -keyalg RSA \
  -keysize 2048 -validity 3650 -dname CN=spike 2>/dev/null
build() {  # name manifest with-libraries
  "$BT/aapt2" link -o "$W/$1.unsigned.apk" --manifest "$2" -I "$JAR" --min-sdk-version 26 --target-sdk-version 35 \
    --version-code 1 --version-name 0.1 --debug-mode
  (cd "$W" && zip -q -X "$1.unsigned.apk" classes.dex)
  if [ "$3" = yes ]; then (cd "$W" && zip -q -r -X -9 "$1.unsigned.apk" lib); fi
  "$BT/zipalign" -f -p 4 "$W/$1.unsigned.apk" "$W/$1.aligned.apk"
  "$BT/apksigner" sign --ks "$W/ks.jks" --ks-pass pass:android --key-pass pass:android --out "$OUT/$1.apk" "$W/$1.aligned.apk"
}
build compilerspike app/host/AndroidManifest.xml yes
build compilerspike-client app/client/AndroidManifest.xml no
{
  echo "host APK: $(stat -c %s "$OUT/compilerspike.apk") bytes"
  echo "client APK: $(stat -c %s "$OUT/compilerspike-client.apk") bytes"
  echo "lib/arm64-v8a uncompressed: $(du -sb "$JNI" | cut -f1) bytes"
  echo "data.tar.gz: $(stat -c %s "$OUT/data.tar.gz") bytes; unpacked $(du -sb "$W/data" | cut -f1) bytes"
  echo "  sysroot: $(du -sb "$D/sysroot" | cut -f1)  res: $(du -sb "$D/res" | cut -f1)  ndk: $(du -sb "$D/ndk" | cut -f1)"
  echo "deb downloads total: $(awk '{s+=$2} END {print s}' "$OUT/downloads.tsv") bytes"
} | tee "$OUT/sizes-apk.txt"

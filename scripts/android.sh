#!/usr/bin/env bash
# Build an isolated APK by default. The release key is never used in this build.
set -euo pipefail
cd "$(dirname "$0")/.."
source env.sh
tools="$ANDROID_HOME/build-tools/${ANDROID_BUILD_TOOLS:-36.0.0}"
sdk="$ANDROID_HOME/platforms/android-36/android.jar"
case "${1:-}" in
    --prepare-release) package=com.example.huginn_messenger ;;
    "") package=com.huginn.rustclient ;;
    *) echo "Usage: $0 [--prepare-release]" >&2; exit 2 ;;
esac
mkdir -p target
work="$(mktemp -d "$HUGINN_RUST/target/apk.XXXXXX")"
trap 'rm -rf "$work"' EXIT
apk="$HUGINN_RUST/dist/Huginn-debug-arm64.apk"
key="$HUGINN_RUST/.tools/huginn-debug.keystore"
mkdir -p .tools dist "$work"/{classes,dex}
"$tools/aapt2" compile --dir android/res -o "$work/res.zip"
# aapt2's package rename doesn't update provider authorities. Keep the two
# installations independent when a debug and a release APK share one device.
sed "s/com\.example\.huginn_messenger\.updates/$package.updates/g" android/AndroidManifest.xml > "$work/AndroidManifest.xml"
"$tools/aapt2" link -I "$sdk" --manifest "$work/AndroidManifest.xml" --rename-manifest-package "$package" -o "$work/base.apk" "$work/res.zip"
javac -encoding UTF-8 -source 8 -target 8 -bootclasspath "$sdk:$tools/core-lambda-stubs.jar" -d "$work/classes" android/src/*.java
"$tools/d8" --min-api 24 --lib "$sdk" --output "$work/dex" "$work"/classes/com/huginn/rustclient/*.class
targets=(aarch64-linux-android)
if [[ "$package" == com.example.huginn_messenger ]]; then
    targets+=(armv7-linux-androideabi x86_64-linux-android)
fi
for triple in "${targets[@]}"; do
    case "$triple" in
        aarch64-linux-android) abi=arm64-v8a; sysroot=$triple ;;
        armv7-linux-androideabi) abi=armeabi-v7a; sysroot=arm-linux-androideabi ;;
        x86_64-linux-android) abi=x86_64; sysroot=$triple ;;
    esac
    mkdir -p "$work/lib/$abi"
    # Reject unresolved strong imports when linking the cdylib, before the
    # dynamic loader on a user's device would encounter them at startup.
    cargo rustc --locked --release --target "$triple" -p huginn-mobile --lib -- -C link-arg=-Wl,-z,defs
    cp "${CARGO_TARGET_DIR:-target}/$triple/release/libhuginn_mobile.so" "$work/lib/$abi/"
    "$LLVM_BIN/llvm-readelf" -d "$work/lib/$abi/libhuginn_mobile.so" > "$work/needed"
    if grep -q libc++_shared.so "$work/needed"; then
        cp "$LLVM_BIN/../sysroot/usr/lib/$sysroot/libc++_shared.so" "$work/lib/$abi/"
    fi
    "$LLVM_BIN/llvm-strip" --strip-unneeded "$work/lib/$abi/"*.so
    "$LLVM_BIN/llvm-readelf" --dyn-syms -W "$work/lib/$abi/libhuginn_mobile.so" > "$work/symbols"
    for symbol in ANativeActivity_onCreate \
            Java_com_huginn_rustclient_HuginnApplication_initialize \
            Java_com_huginn_rustclient_NetworkService_ensureClient \
            Java_com_huginn_rustclient_HuginnActivity_picked \
            Java_com_huginn_rustclient_HuginnActivity_goBack \
            Java_com_huginn_rustclient_HuginnActivity_scanned \
            Java_com_huginn_rustclient_QrActivity_decode \
            Java_com_huginn_rustclient_HuginnActivity_openChat \
            Java_com_huginn_rustclient_HuginnActivity_openUpdates; do
        grep -q "$symbol" "$work/symbols"
    done
done
(
    cd "$work"
    cp dex/classes.dex .
    zip -q -0 base.apk classes.dex lib/*/*.so
    "$tools/zipalign" -P 16 -f 4 base.apk aligned.apk
)
"$tools/aapt" dump badging "$work/aligned.apk" > "$work/manifest"
grep -Fq "package: name='$package'" "$work/manifest"
grep -Fq "launchable-activity: name='com.huginn.rustclient.HuginnActivity'" "$work/manifest"
"$tools/aapt" dump xmltree "$work/aligned.apk" AndroidManifest.xml > "$work/manifest-tree"
grep -Fq "\"$package.updates\"" "$work/manifest-tree"
"$tools/zipalign" -c -P 16 4 "$work/aligned.apk"
if [[ "$package" == com.example.huginn_messenger ]]; then
    python3 scripts/verify-android-linkage.py "$work/aligned.apk"
    install -m 644 "$work/aligned.apk" dist/Huginn-unsigned-universal.apk
    exit 0
fi
python3 scripts/verify-android-linkage.py "$work/aligned.apk" --debug-arm64
if [[ ! -e "$key" ]]; then
    (umask 077; keytool -genkeypair -keystore "$key" -storepass android -keypass android \
        -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 3650 -dname "CN=Huginn Rust Local Test")
fi
"$tools/apksigner" sign --ks "$key" --ks-pass pass:android --key-pass pass:android --out "$apk" "$work/aligned.apk"
"$tools/zipalign" -c -P 16 4 "$apk"
"$tools/apksigner" verify --verbose "$apk"
"$tools/aapt" dump badging "$apk" | grep -E '^(package|native-code|launchable-activity|sdkVersion|targetSdkVersion)'
ls -lh "$apk"

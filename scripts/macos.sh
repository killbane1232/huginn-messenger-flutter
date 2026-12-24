#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source env.sh
target="${CARGO_TARGET_DIR:-target}"
bundle="$HUGINN_RUST/dist/huginn_messenger.app"
contents="$bundle/Contents"
plutil -lint macos/Info.plist macos/Release.entitlements
mkdir -p "$contents/MacOS" "$contents/Resources"
bins=()
for arch in aarch64 x86_64; do
    triple="$arch-apple-darwin"
    cargo build --release --locked --target "$triple" -p huginn-mobile --bin huginn-mobile
    bins+=("$target/$triple/release/huginn-mobile")
done
exe="$contents/MacOS/huginn_messenger"
xcrun lipo -create "${bins[@]}" -output "$exe"
xcrun lipo -verify_arch arm64 "$exe"
xcrun lipo -verify_arch x86_64 "$exe"
chmod 755 "$exe"
install -m 644 macos/Info.plist "$contents/Info.plist"
install -m 644 macos/AppIcon.icns "$contents/Resources/AppIcon.icns"
codesign --force --sign - --entitlements macos/Release.entitlements "$bundle"
python3 scripts/verify-release-compatibility.py --macos-app "$bundle"
./scripts/package-macos.sh "$(plutil -extract CFBundleShortVersionString raw "$contents/Info.plist")"

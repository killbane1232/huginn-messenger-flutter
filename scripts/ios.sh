#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source env.sh
case "${1:-device}" in
    device) target=aarch64-apple-ios; bundle=Huginn-ios.app ;;
    simulator) target=aarch64-apple-ios-sim; bundle=Huginn-simulator.app ;;
    *) echo "Usage: $0 [device|simulator]" >&2; exit 2 ;;
esac
cargo build --locked --release --target "$target" -p huginn-mobile --bin huginn-mobile
out="$HUGINN_RUST/dist/$bundle"
mkdir -p "$out"
install -m 755 "${CARGO_TARGET_DIR:-target}/$target/release/huginn-mobile" "$out/huginn_messenger"
cp ios/Info.plist ios/Icons/*.png "$out/"
plutil -lint "$out/Info.plist"
xcrun vtool -show-build "$out/huginn_messenger"
if [[ "$target" == *sim ]]; then
    codesign -f -s - "$out"
    codesign --verify "$out"
else
    echo "Unsigned device bundle. Sign with your own Apple development profile before installation."
fi
echo "$out"

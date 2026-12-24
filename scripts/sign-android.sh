#!/usr/bin/env bash
# Run only in the protected signing job, which does not build the application.
set -euo pipefail
set +x
cd "$(dirname "$0")/.."
[[ "${GITHUB_EVENT_NAME:-}" == workflow_dispatch ]] || exit 1
case "${GITHUB_REF:-}" in
    refs/heads/main|refs/heads/rust) ;;
    *) exit 1 ;;
esac
: "${ANDROID_KEYSTORE_BASE64:?}" "${ANDROID_KEYSTORE_PASSWORD:?}" "${ANDROID_KEY_ALIAS:?}" "${ANDROID_KEY_PASSWORD:?}"
tools="$ANDROID_HOME/build-tools/36.0.0"
input=dist/Huginn-unsigned-universal.apk
output=dist/Huginn-android-universal.apk
"$tools/zipalign" -c -P 16 4 "$input"
umask 077
dir="$(mktemp -d "$RUNNER_TEMP/huginn-sign.XXXXXX")"
trap 'rm -rf "$dir"' EXIT
printf '%s' "$ANDROID_KEYSTORE_BASE64" | base64 --decode > "$dir/key.jks"
unset ANDROID_KEYSTORE_BASE64
keytool -exportcert -keystore "$dir/key.jks" -storepass:env ANDROID_KEYSTORE_PASSWORD \
    -alias "$ANDROID_KEY_ALIAS" -file "$dir/release.der"
python3 scripts/verify-release-compatibility.py --certificate "$dir/release.der"
"$tools/apksigner" sign --ks "$dir/key.jks" --ks-key-alias "$ANDROID_KEY_ALIAS" \
    --ks-pass env:ANDROID_KEYSTORE_PASSWORD --key-pass env:ANDROID_KEY_PASSWORD \
    --out "$dir/signed.apk" "$input"
unset ANDROID_KEYSTORE_PASSWORD ANDROID_KEY_PASSWORD ANDROID_KEY_ALIAS
"$tools/apksigner" verify --verbose "$dir/signed.apk"
"$tools/zipalign" -c -P 16 4 "$dir/signed.apk"
python3 scripts/verify-release-compatibility.py --apk "$dir/signed.apk" --android-tools "$tools"
install -m 644 "$dir/signed.apk" "$output"

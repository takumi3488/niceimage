#!/bin/sh
# A tag release can replace the verified ad hoc signature with a Developer ID.
set -eu
cd "$(dirname "$0")/.."
if [ -z "${APPLE_CERTIFICATE_BASE64:-}${APPLE_CERTIFICATE_PASSWORD:-}${APPLE_SIGNING_IDENTITY:-}" ]; then
    echo "No Developer ID configured. Keeping the ad hoc signature."
    exit 0
fi
: "${APPLE_CERTIFICATE_BASE64:?Missing Apple certificate}"
: "${APPLE_CERTIFICATE_PASSWORD:?Missing Apple certificate password}"
: "${APPLE_SIGNING_IDENTITY:?Missing Apple signing identity}"

umask 077
tmp=$(mktemp -d "${RUNNER_TEMP:-/tmp}/nimg-sign.XXXXXXXX")
keychain=$tmp/signing.keychain-db
cleanup() {
    security delete-keychain "$keychain" >/dev/null 2>&1 || true
    rm -rf "$tmp"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

password=$(openssl rand -hex 24)
printf '%s' "$APPLE_CERTIFICATE_BASE64" | base64 -D > "$tmp/certificate.p12"
security create-keychain -p "$password" "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$tmp/certificate.p12" -P "$APPLE_CERTIFICATE_PASSWORD" \
    -t cert -f pkcs12 -k "$keychain" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain"
codesign --force --keychain "$keychain" --options runtime --timestamp \
    --sign "$APPLE_SIGNING_IDENTITY" ./nimg
codesign --verify --strict ./nimg
./nimg --version

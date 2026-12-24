#!/bin/bash
# Build and notarize the package on a hosted macOS release runner.
set -euo pipefail
payload=$1
package=$2
keychain="$RUNNER_TEMP/zig-signing.keychain-db"
p12=$(mktemp "$RUNNER_TEMP/zig-cert.XXXXXXXX")
trap 'rm -f "$p12"; security delete-keychain "$keychain"' EXIT
security create-keychain -p "$KEYCHAIN_PASSWORD" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$keychain"
security list-keychains -d user -s "$keychain" login.keychain-db
import_cert() {
    printf '%s' "$1" | base64 -D > "$p12"
    security import "$p12" -P "$2" -A -f pkcs12 -k "$keychain"
}
import_cert "$BUILD_CERTIFICATE_BASE64" "$BUILD_CERTIFICATE_PASSWORD"
import_cert "$INSTALLER_CERTIFICATE_BASE64" "$INSTALLER_CERTIFICATE_PASSWORD"
security set-key-partition-list -S apple-tool:,apple: -k "$KEYCHAIN_PASSWORD" "$keychain"
identity() {
    security find-identity -v "$keychain" | awk -F'"' -v prefix="Developer ID $1:" -v team="($APPLE_TEAM_ID)" \
        'index($2, prefix) == 1 && index($2, team) { print $2 }'
}
app_id=$(identity Application)
installer_id=$(identity Installer)
: "${app_id:?Developer ID Application identity missing}" "${installer_id:?Developer ID Installer identity missing}"

codesign --force --options runtime --timestamp --keychain "$keychain" --sign "$app_id" "$payload/zig"
codesign --verify --strict "$payload/zig"
pkgbuild --root "$payload" --ownership recommended --identifier "io.wljs.zig.$SYSTEM_ID" \
    --version "$ZIG_VERSION" --install-location "/opt/wljs/zig/$SYSTEM_ID" \
    --keychain "$keychain" --sign "$installer_id" "$package"
xcrun notarytool submit "$package" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" \
    --password "$APPLE_APP_SPECIFIC_PASSWORD" --wait
xcrun stapler staple "$package"
spctl --assess --type install "$package"

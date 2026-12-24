#!/bin/bash
# Sign the command-line tool and distribute it in a notarized disk image.
set -euo pipefail
payload=$1
dmg=$2
work=$(mktemp -d "$RUNNER_TEMP/zig-signing.XXXXXXXX")
keychain="$work/signing.keychain-db"
trap 'security delete-keychain "$keychain"; rm -rf "$work"' EXIT
security create-keychain -p "$KEYCHAIN_PASSWORD" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$keychain"
security list-keychains -d user -s "$keychain" login.keychain-db
printf '%s' "$BUILD_CERTIFICATE_BASE64" | base64 -D > "$work/application.p12"
security import "$work/application.p12" -P "$BUILD_CERTIFICATE_PASSWORD" -A -f pkcs12 -k "$keychain"
security set-key-partition-list -S apple-tool:,apple: -k "$KEYCHAIN_PASSWORD" "$keychain"
app_id=$(security find-identity -v -p codesigning "$keychain" | awk -F'"' -v team="($APPLE_TEAM_ID)" \
    'index($2, "Developer ID Application:") == 1 && index($2, team) { print $2 }')
: "${app_id:?Developer ID Application identity missing}"

image_root="$work/image"
toolchain="$image_root/ZIG"
mkdir "$image_root"
ditto "$payload" "$toolchain"
codesign --force --options runtime --timestamp --keychain "$keychain" --sign "$app_id" "$toolchain/zig"
codesign --verify --strict "$toolchain/zig"
cp "$(dirname "$0")/macos-terminal.txt" "$image_root/Terminal setup.txt"
ln -s /Applications "$image_root/Applications"
hdiutil create -srcfolder "$image_root" -volname "Zig" -fs HFS+ -format UDZO "$dmg"
codesign --timestamp --keychain "$keychain" --sign "$app_id" --identifier "io.wljs.zig.$SYSTEM_ID.dmg" "$dmg"
codesign --verify --strict "$dmg"
xcrun notarytool submit "$dmg" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" \
    --password "$APPLE_APP_SPECIFIC_PASSWORD" --wait
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
spctl --assess --type open --context context:primary-signature "$dmg"

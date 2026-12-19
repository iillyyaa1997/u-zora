#!/usr/bin/env bash
# Build, sign (Developer ID), notarize and package uZora on the operator's Mac (decision D53 of the
# unicorns.place home plan: the certificate never leaves this Mac). Output: dist-signed/uZora-v<ver>.dmg
# and its .sha256. Usage: SIGN_DIR=<dir with developer-id.p12, developer-id.p12.password,
# AuthKey_<id>.p8, notary-key-id.txt, notary-issuer-id.txt> scripts/release-signed.sh
# Nothing secret is printed: the p12 password and the notary key are read from files.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SIGN_DIR:?set SIGN_DIR}"
ver=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Sources/uZora/Support/Info.plist)
out=dist-signed; app="$out/uZora.app"; dmg="$out/uZora-v$ver.dmg"
rm -rf "$out"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

swift build -c release
cp .build/release/uZora "$app/Contents/MacOS/uZora"
cp Sources/uZora/Support/Info.plist "$app/Contents/Info.plist"
cp Sources/uZora/Support/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
printf "APPL????" > "$app/Contents/PkgInfo"
[ -d .build/release/uZora_uZora.bundle ] && cp -R .build/release/uZora_uZora.bundle "$app/Contents/Resources/"
if [ -d channel/dist ]; then mkdir -p "$app/Contents/Resources/channel/dist"; cp -R channel/dist/. "$app/Contents/Resources/channel/dist/"; fi

# A throw-away keychain holding only the Developer ID identity.
kc="$(mktemp -d)/sign.keychain-db"; kcpw="$(uuidgen)"
trap 'security delete-keychain "$kc" >/dev/null 2>&1 || true' EXIT
security create-keychain -p "$kcpw" "$kc"
security set-keychain-settings -lut 3600 "$kc"
security unlock-keychain -p "$kcpw" "$kc"
security import "$SIGN_DIR/developer-id.p12" -k "$kc" -P "$(cat "$SIGN_DIR/developer-id.p12.password")" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$kcpw" "$kc" >/dev/null
orig=$(security list-keychains -d user | tr -d '"' | xargs)
security list-keychains -d user -s "$kc" $orig
trap 'security list-keychains -d user -s $orig; security delete-keychain "$kc" >/dev/null 2>&1 || true' EXIT
id=$(security find-identity -v -p codesigning "$kc" | awk '/Developer ID Application/{print $2; exit}')
[ -n "$id" ] || { echo "no Developer ID Application identity in the p12" >&2; exit 1; }

codesign --force --deep --options runtime --timestamp --keychain "$kc" --sign "$id" "$app"
codesign --verify --deep --strict --verbose=2 "$app"

key=$(ls "$SIGN_DIR"/AuthKey_*.p8 | head -1)
notary=(--key "$key" --key-id "$(cat "$SIGN_DIR/notary-key-id.txt")" --issuer "$(cat "$SIGN_DIR/notary-issuer-id.txt")")
ditto -c -k --keepParent "$app" "$out/uZora.zip"
xcrun notarytool submit "$out/uZora.zip" "${notary[@]}" --wait
xcrun stapler staple "$app"

hdiutil create -volname uZora -srcfolder "$app" -ov -format UDZO "$dmg" >/dev/null
codesign --force --timestamp --keychain "$kc" --sign "$id" "$dmg"
xcrun notarytool submit "$dmg" "${notary[@]}" --wait
xcrun stapler staple "$dmg"
spctl -a -t open --context context:primary-signature -vv "$dmg"
spctl -a -vv "$app"
(cd "$out" && shasum -a 256 "$(basename "$dmg")" > "$(basename "$dmg").sha256")
rm -f "$out/uZora.zip"
echo "ready: $dmg"

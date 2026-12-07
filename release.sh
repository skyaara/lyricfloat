#!/bin/bash
# Builds a Developer ID–signed release in ./dist: LyricFloat-<name>.dmg and LyricFloat-<name>.zip,
# with their SHA-256 sums.
#   ./release.sh
#   NOTARY_PROFILE=lyricfloat ./release.sh   also notarizes and staples
#     (create the profile once: xcrun notarytool store-credentials lyricfloat)
#   NOTARY_APPLE_ID=… NOTARY_TEAM_ID=… NOTARY_PASSWORD=… ./release.sh
#     the same without a keychain profile (the password is an app-specific one); this is what
#     the release workflow uses
set -euo pipefail
cd "$(dirname "$0")"
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)}"
[ -n "$SIGN_ID" ] || { echo "No Developer ID Application certificate found"; exit 1; }
export SIGN_ID
./build.sh
APP="build/LyricFloat.app"
NAME=$(/usr/libexec/PlistBuddy -c "Print :LFReleaseName" Info.plist | tr ' ' '-')
codesign --verify --deep --strict --verbose=2 "$APP"

mkdir -p dist
DMG="dist/LyricFloat-$NAME.dmg"
ZIP="dist/LyricFloat-$NAME.zip"
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG" "$ZIP"
hdiutil create -volname "LyricFloat $NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
codesign --force --timestamp --sign "$SIGN_ID" "$DMG"

NOTARY=()
if [ -n "${NOTARY_PROFILE:-}" ]; then
  NOTARY=(--keychain-profile "$NOTARY_PROFILE")
elif [ -n "${NOTARY_APPLE_ID:-}" ]; then
  NOTARY=(--apple-id "$NOTARY_APPLE_ID" --team-id "${NOTARY_TEAM_ID:?}" --password "${NOTARY_PASSWORD:?}")
fi
if [ ${#NOTARY[@]} -gt 0 ]; then
  # Notarizing the disk image also covers the app inside it, so the app can be stapled too:
  # the copy in the zip then opens on a Mac that is offline.
  xcrun notarytool submit "$DMG" "${NOTARY[@]}" --wait
  xcrun stapler staple "$DMG"
  xcrun stapler staple "$APP"
  spctl -a -t open --context context:primary-signature -vv "$DMG"
else
  echo "Not notarized: set NOTARY_PROFILE, or NOTARY_APPLE_ID, NOTARY_TEAM_ID and NOTARY_PASSWORD"
fi
ditto -c -k --keepParent "$APP" "$ZIP"

for f in "$DMG" "$ZIP"; do shasum -a 256 "$f" | tee "$f.sha256"; done
echo "Release: $PWD/$DMG and $PWD/$ZIP"

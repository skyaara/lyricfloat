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

NOTARY=()
if [ -n "${NOTARY_PROFILE:-}" ]; then
  NOTARY=(--keychain-profile "$NOTARY_PROFILE")
elif [ -n "${NOTARY_APPLE_ID:-}" ]; then
  NOTARY=(--apple-id "$NOTARY_APPLE_ID" --team-id "${NOTARY_TEAM_ID:?}" --password "${NOTARY_PASSWORD:?}")
fi

mkdir -p dist
DMG="dist/LyricFloat-$NAME.dmg"
ZIP="dist/LyricFloat-$NAME.zip"
rm -f "$DMG" "$ZIP"
WORK=$(mktemp -d)
trap 'hdiutil detach -quiet "$WORK/mnt" 2>/dev/null || true; rm -rf "$WORK"' EXIT

if [ ${#NOTARY[@]} -gt 0 ]; then
  # The app is notarized and stapled first, on its own, so that every copy shipped carries its
  # ticket (the one in the zip and the one inside the disk image) and opens on a Mac that is
  # offline. Stapling it after the disk image is built would leave the image's copy without one.
  ditto -c -k --keepParent "$APP" "$WORK/app.zip"
  xcrun notarytool submit "$WORK/app.zip" "${NOTARY[@]}" --wait
  xcrun stapler staple "$APP"
fi

mkdir "$WORK/stage" "$WORK/mnt"
cp -R "$APP" "$WORK/stage/"
ln -s /Applications "$WORK/stage/Applications"
hdiutil create -volname "LyricFloat $NAME" -srcfolder "$WORK/stage" -ov -format UDZO "$DMG" >/dev/null
codesign --force --timestamp --sign "$SIGN_ID" "$DMG"

if [ ${#NOTARY[@]} -gt 0 ]; then
  xcrun notarytool submit "$DMG" "${NOTARY[@]}" --wait
  xcrun stapler staple "$DMG"
  spctl -a -t open --context context:primary-signature -vv "$DMG"
  # Check what a user gets: the app as it sits inside the finished disk image.
  hdiutil attach -quiet -nobrowse -readonly -mountpoint "$WORK/mnt" "$DMG"
  xcrun stapler validate "$WORK/mnt/LyricFloat.app"
  spctl -a -vv "$WORK/mnt/LyricFloat.app"
  hdiutil detach -quiet "$WORK/mnt"
else
  echo "Not notarized: set NOTARY_PROFILE, or NOTARY_APPLE_ID, NOTARY_TEAM_ID and NOTARY_PASSWORD"
fi
ditto -c -k --keepParent "$APP" "$ZIP"

for f in "$DMG" "$ZIP"; do shasum -a 256 "$f" | tee "$f.sha256"; done
echo "Release: $PWD/$DMG and $PWD/$ZIP"

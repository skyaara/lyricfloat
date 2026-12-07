#!/bin/bash
# Builds LyricFloat.app into ./build
#   ./build.sh            signed with your Developer ID Application certificate (found in the
#                         keychain), hardened runtime + secure timestamp. Every build then has
#                         the same identity, so macOS keeps the permissions it already granted.
#   SIGN_ID="…" ./build.sh   sign with a specific identity
#   SIGN_ID=- ./build.sh     ad-hoc (no certificate needed; macOS asks for permissions again
#                            after every build, because each ad-hoc build is a new identity)
#   FAST=1 ./build.sh        this Mac's architecture only (quicker; not for release)
set -euo pipefail
cd "$(dirname "$0")"
ARCHS=(--arch arm64 --arch x86_64)
[ -n "${FAST:-}" ] && ARCHS=(--arch "$(uname -m)")
swift build -c release "${ARCHS[@]}"
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)/LyricFloat"
APP="build/LyricFloat.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LyricFloat"
cp Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
if [ -z "${SIGN_ID:-}" ]; then
  SIGN_ID="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)"
  [ -n "$SIGN_ID" ] || { SIGN_ID=-; echo "No Developer ID Application certificate found: signing ad-hoc"; }
fi
if [ "$SIGN_ID" != "-" ]; then
  codesign --force --options runtime --timestamp \
    --entitlements LyricFloat.entitlements --sign "$SIGN_ID" "$APP"
else
  codesign --force --entitlements LyricFloat.entitlements --sign - "$APP" >/dev/null
fi
codesign --verify --strict "$APP"
echo "Built $PWD/$APP (signed: $([ "$SIGN_ID" = "-" ] && echo ad-hoc || echo "$SIGN_ID"))"

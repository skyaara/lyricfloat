#!/bin/bash
# Lays out the DMG window once, with Finder, and saves its layout as template/.DS_Store. release.sh copies
# template/ into every disk image, so the release machine never needs Finder. Run it again after changing
# the background or the positions below. The volume must be named "LyricFloat", as release.sh names it.
set -e
D="$(cd "$(dirname "$0")" && pwd)"; APP="$D/../../build/LyricFloat.app"
[ -d "$APP" ] || { echo "build the app first (./build.sh)"; exit 1; }
[ -d /Volumes/LyricFloat ] && { echo "/Volumes/LyricFloat is already mounted; eject it first"; exit 1; }
T=$(mktemp -d); trap 'hdiutil detach -quiet /Volumes/LyricFloat 2>/dev/null || true; rm -rf "$T"' EXIT
mkdir "$T/stage"; cp -R "$APP" "$T/stage/"; ln -s /Applications "$T/stage/Applications"; cp -R "$D/template/.background" "$T/stage/"
hdiutil create -quiet -volname LyricFloat -srcfolder "$T/stage" -fs HFS+ -format UDRW "$T/rw.dmg"
hdiutil attach -quiet -noautoopen "$T/rw.dmg"
osascript <<'OSA'
tell application "Finder"
  tell disk "LyricFloat"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    -- 640 x 420 of window, plus the title bar
    set the bounds of container window to {240, 160, 880, 608}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set text size of opts to 13
    set label position of opts to bottom
    set shows item info of opts to false
    set shows icon preview of opts to false
    set background picture of opts to file ".background:background.tiff"
    set position of item "LyricFloat.app" of container window to {180, 222}
    set position of item "Applications" of container window to {460, 222}
    update without registering applications
    delay 1
    close
    open
    delay 2
    close
  end tell
end tell
OSA
sync; sleep 1
cp /Volumes/LyricFloat/.DS_Store "$D/template/.DS_Store"
echo "wrote $D/template/.DS_Store"

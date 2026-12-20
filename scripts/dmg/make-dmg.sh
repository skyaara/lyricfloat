#!/bin/bash
# make-dmg.sh APP OUT.dmg: the disk image users open. The app, a link to Applications, and the laid-out
# window from template/ (its background and .DS_Store; see make-template.sh). Needs no Finder.
set -eu
[ $# -eq 2 ] || { echo "usage: make-dmg.sh APP OUT.dmg" >&2; exit 2; }
D="$(cd "$(dirname "$0")" && pwd)"; APP=$1; OUT=$2
for f in "$APP" "$D/template/.DS_Store" "$D/template/.background/background.tiff"; do
  [ -e "$f" ] || { echo "make-dmg.sh: missing $f" >&2; exit 1; }
done
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir "$T/stage"; cp -R "$APP" "$T/stage/"; ln -s /Applications "$T/stage/Applications"
cp -R "$D/template/.background" "$D/template/.DS_Store" "$T/stage/"
# The volume is always "LyricFloat": the saved layout finds its background by the volume's name.
hdiutil create -quiet -volname LyricFloat -srcfolder "$T/stage" -fs HFS+ -ov -format UDZO "$OUT"

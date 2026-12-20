#!/bin/bash
# Renders background.html into template/.background/background.tiff, holding 1x and 2x pictures.
set -e
D="$(cd "$(dirname "$0")" && pwd)"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp "$D/background.html" "$T/"; cp "$D/../../../website/media/fonts/manrope-latin.woff2" "$T/" 2>/dev/null || true
C="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
for s in 1 2; do
  "$C" --headless=new --hide-scrollbars --user-data-dir="$T/p$s" --force-device-scale-factor=$s --window-size=640,420 \
    --virtual-time-budget=3000 --screenshot="$T/bg$s.png" "file://$T/background.html" >/dev/null 2>&1
done
mkdir -p "$D/template/.background"
tiffutil -cathidpicheck "$T/bg1.png" "$T/bg2.png" -out "$D/template/.background/background.tiff" >/dev/null
sips -g pixelWidth -g pixelHeight "$T/bg2.png" | tail -2
cp "$T/bg2.png" "${1:-/dev/null}" 2>/dev/null || true

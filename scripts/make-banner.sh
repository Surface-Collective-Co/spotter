#!/bin/bash
# Redraws docs/brand/banner.png and docs/brand/social.png from docs/brand/banner.html.
# Needs Google Chrome, and the internet for the Inter font.
set -euo pipefail
cd "$(dirname "$0")/../docs/brand"
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
shot() { # file, height, scale, query
  rm -f "$1"
  # Chrome sometimes crashes while closing, after the picture is saved, so check the picture instead.
  "$CHROME" --headless --disable-gpu --hide-scrollbars --default-background-color=00000000 \
    --virtual-time-budget=8000 --force-device-scale-factor="$3" --window-size=1280,"$2" \
    --screenshot="$PWD/$1" "file://$PWD/banner.html$4" >/dev/null 2>&1 || true
  [ -s "$1" ] || { echo "Chrome didn't make $1"; exit 1; }
}
shot banner.png 400 2 ""
shot social.png 640 1 "?social"
ls -l banner.png social.png

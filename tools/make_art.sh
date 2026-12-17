#!/usr/bin/env bash
# Regenerates the branding files from icon.svg (original art):
#   branding/icon.ico   Windows exe icon (16-256 px, each size rendered by Godot's SVG rasteriser)
#   branding/icon.icns  macOS app icon
#   branding/splash.png boot splash (icon + "CAVERN" in Cinzel)
# Needs: Godot (GODOT=... or ./run.sh's pinned copy), python3 + Pillow, ImageMagick `convert`.
set -euo pipefail
cd "$(dirname "$0")/.."
G="${GODOT:-.tools/4.7.2/Godot_v4.7.2-stable_linux.x86_64}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
"$G" --headless --path . --script tools/render_icon.gd -- "$TMP" >/dev/null 2>&1 || true
[ -f "$TMP/icon_256.png" ] || { echo "icon render failed" >&2; exit 1; }
mkdir -p branding
python3 tools/pack_icons.py "$TMP"
convert "$TMP/icon_512.png" -resize 300x300 "$TMP/ic300.png"
convert -size 1280x720 xc:'#0d0b24' "$TMP/ic300.png" -gravity center -geometry +0-90 -composite \
  -font fonts/Cinzel.ttf -pointsize 92 -kerning 28 -fill '#e9f3ff' -stroke '#e9f3ff' -strokewidth 1.5 \
  -annotate +0+165 'CAVERN' -strip branding/splash.png
echo "wrote branding/icon.ico, branding/icon.icns, branding/splash.png"

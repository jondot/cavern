#!/usr/bin/env bash
# Optional: replace Godot Physics 2D with Rapier (appsinacup/godot-rapier-physics).
# Rapier gives better stacking/stability and a cross-platform deterministic build,
# which is the path to rollback netcode later.
#
# Layout checked against the repo at v0.36.0 (the first release built with the `api-4-7` feature):
#   release asset   godot-rapier-2d-single.zip   (single-precision 2D build, all desktop/mobile/web libraries)
#   inside it       godot-rapier-2d-single/addons/godot-rapier2d/  (godot-rapier2d.gdextension, bin/)
#   engine name     Rapier2D  (Project Settings > Physics > 2D > Physics Engine)
# The v0.36.0 zip layout above was checked; loading the library in-engine was NOT tested. Run
# ./run.sh check afterwards and compare a few --trace runs before keeping it.
#   ./tools/install_rapier.sh            install the pinned version and enable it
#   ./tools/install_rapier.sh --off      switch back to Godot Physics (the addon stays in addons/)
#   RAPIER_VERSION=v0.37.0 ./tools/install_rapier.sh   try another release
set -euo pipefail
cd "$(dirname "$0")/.."
LINE_ON='2d/physics_engine="Rapier2D"'
LINE_OFF='; 2d/physics_engine="Rapier2D"'

if [ "${1:-}" = --off ]; then
  sed -i.bak "s|^$LINE_ON|$LINE_OFF|" project.godot && rm -f project.godot.bak
  echo "Rapier disabled (Godot Physics 2D)."; exit 0
fi

VER="${RAPIER_VERSION:-v0.36.0}"
ASSET=godot-rapier-2d-single.zip
URL="https://github.com/appsinacup/godot-rapier-physics/releases/download/$VER/$ASSET"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
echo "Downloading $URL"
if ! curl -fsSL "$URL" -o "$TMP/rapier.zip"; then
  # asset names have changed between releases before: fall back to the newest 2D single-precision zip
  URL=$(curl -fsSL https://api.github.com/repos/appsinacup/godot-rapier-physics/releases/latest | python3 -c '
import json,sys
a=[x["browser_download_url"] for x in json.load(sys.stdin).get("assets",[])
   if "2d" in x["name"].lower() and "double" not in x["name"].lower() and x["name"].endswith(".zip")]
print(a[0] if a else "")') || URL=""
  [ -n "$URL" ] || { echo "No 2D release asset found. Install 'Rapier Physics 2D' from the Godot AssetLib instead." >&2; exit 1; }
  echo "Falling back to $URL"
  curl -fsSL "$URL" -o "$TMP/rapier.zip"
fi
unzip -q -o "$TMP/rapier.zip" -d "$TMP/x"
ADDON=$(find "$TMP/x" -type d -path "*addons/godot-rapier2d" | head -1)
[ -n "$ADDON" ] && [ -f "$ADDON/godot-rapier2d.gdextension" ] || { echo "Unexpected archive layout (no addons/godot-rapier2d)." >&2; exit 1; }
grep -E "compatibility_minimum" "$ADDON/godot-rapier2d.gdextension" || true
mkdir -p addons && rm -rf addons/godot-rapier2d && cp -r "$ADDON" addons/
sed -i.bak "s|^$LINE_OFF|$LINE_ON|" project.godot && rm -f project.godot.bak
grep -q "^$LINE_ON" project.godot || { echo "Could not enable it: set $LINE_ON under [physics] by hand." >&2; exit 1; }
rm -f .godot/.cavern-import-stamp   # make run.sh re-import so the extension is registered
echo "Rapier $VER installed into addons/godot-rapier2d and enabled. Now run ./run.sh check."

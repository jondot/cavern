#!/usr/bin/env bash
# Optional: replace Godot Physics 2D with Rapier (appsinacup/godot-rapier-physics).
# Rapier gives better stacking/stability and a cross-platform deterministic build,
# which is the path to rollback netcode later.
set -euo pipefail
cd "$(dirname "$0")/.."
API=https://api.github.com/repos/appsinacup/godot-rapier-physics/releases/latest
URL=$(curl -fsSL "$API" | python3 -c '
import json,sys
assets=json.load(sys.stdin)["assets"]
cands=[a["browser_download_url"] for a in assets if "2d" in a["name"].lower() and a["name"].endswith(".zip")]
print(cands[0] if cands else "")')
if [ -z "$URL" ]; then
  echo "Could not find a 2D release asset. Install 'Rapier Physics 2D' from the Godot AssetLib instead."; exit 1
fi
echo "Downloading $URL"
TMP=$(mktemp -d)
curl -fsSL "$URL" -o "$TMP/rapier.zip"
unzip -q -o "$TMP/rapier.zip" -d "$TMP/x"
ADDON=$(find "$TMP/x" -type d -path "*addons/godot-rapier2d" | head -1)
mkdir -p addons && rm -rf addons/godot-rapier2d && cp -r "$ADDON" addons/
# enable it
if grep -q '2d/physics_engine' project.godot; then
  sed -i.bak 's|^; 2d/physics_engine="Rapier2D"|2d/physics_engine="Rapier2D"|' project.godot
fi
echo "Rapier installed into addons/godot-rapier2d and enabled in project.godot."
echo "If the engine name differs in your version, pick it in Project Settings > Physics > 2D > Physics Engine."

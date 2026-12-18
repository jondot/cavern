#!/usr/bin/env bash
# On a Mac: turns the exported Cavern.app (zipped) into a disk image players open and drag to Applications.
# Usage: tools/packaging/make_dmg.sh dist/Cavern-v0.9.4-macos-app.zip dist/Cavern-v0.9.4-macos.dmg
set -euo pipefail
IN="$1"; OUT="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
STAGE="$(mktemp -d)/Cavern"
mkdir -p "$STAGE"
ditto -x -k "$IN" "$STAGE"           # keeps the app's permissions and signature
[ -d "$STAGE/Cavern.app" ] || { echo "no Cavern.app in $IN"; ls -la "$STAGE"; exit 1; }
ln -s /Applications "$STAGE/Applications"
cp "$HERE/PLAYING.txt" "$STAGE/How to play.txt"
mkdir -p "$(dirname "$OUT")"; rm -f "$OUT"
hdiutil create -volname Cavern -srcfolder "$STAGE" -ov -format UDZO -fs HFS+ "$OUT"
ls -la "$OUT"

#!/usr/bin/env bash
# Turns the exports in build/<platform>/ (./run.sh export all) into what players download, in dist/:
#   Cavern-<tag>-windows-setup.exe  installer (NSIS: makensis)      Cavern-<tag>-windows.zip   no-install copy
#   Cavern-<tag>-linux.AppImage     one file, double-click to play   Cavern-<tag>-linux.zip
#   Cavern-<tag>-web.zip            the browser build
#   Cavern-<tag>-macos-app.zip      Cavern.app, turned into a .dmg on a Mac (tools/packaging/make_dmg.sh)
# Usage: tools/packaging/package.sh v0.9.4
set -euo pipefail
cd "$(dirname "$0")/../.."
TAG="${1:?usage: package.sh <tag, e.g. v0.9.4>}"
VER="${TAG#v}"; VER="${VER%%-*}"
ROOT="$PWD"; PKG="$ROOT/tools/packaging"; B="$ROOT/build"
rm -rf dist && mkdir -p dist

for p in windows linux macos; do cp "$PKG/PLAYING.txt" "$B/$p/How to play.txt"; done

echo "== windows"
# the game plus its add-on (cavern_net: internet play by invite), which sits next to it
(cd "$B/windows" && zip -q "$ROOT/dist/Cavern-$TAG-windows.zip" Cavern.exe cavern_net.dll "How to play.txt")
makensis -V2 -DVERSION="$VER" -DSRC="$B/windows" -DOUT="$ROOT/dist/Cavern-$TAG-windows-setup.exe" "$PKG/installer.nsi"

echo "== linux"
(cd "$B/linux" && zip -q "$ROOT/dist/Cavern-$TAG-linux.zip" Cavern.x86_64 libcavern_net.so "How to play.txt")
APPDIR="$B/Cavern.AppDir"; rm -rf "$APPDIR"; mkdir -p "$APPDIR/usr/bin"
cp "$B/linux/Cavern.x86_64" "$APPDIR/usr/bin/cavern"
cp "$B/linux/libcavern_net.so" "$APPDIR/usr/bin/"
cp "$PKG/cavern.png" "$APPDIR/cavern.png"
cp "$PKG/cavern.desktop" "$APPDIR/cavern.desktop"
printf '#!/bin/sh\nexec "$(dirname "$(readlink -f "$0")")/usr/bin/cavern" "$@"\n' > "$APPDIR/AppRun"
chmod +x "$APPDIR/AppRun" "$APPDIR/usr/bin/cavern"
TOOL="${APPIMAGETOOL:-$ROOT/.tools/appimagetool-x86_64.AppImage}"
if [ ! -x "$TOOL" ]; then
  mkdir -p "$ROOT/.tools"
  curl -fsSL -o "$TOOL" https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage
  chmod +x "$TOOL"
fi
ARCH=x86_64 APPIMAGE_EXTRACT_AND_RUN=1 "$TOOL" --no-appstream "$APPDIR" "dist/Cavern-$TAG-linux.AppImage" >/dev/null
chmod +x "dist/Cavern-$TAG-linux.AppImage"

echo "== web"
(cd "$B/web" && zip -qr "$ROOT/dist/Cavern-$TAG-web.zip" . -x README.md)

echo "== macos (the .dmg is made on a Mac)"
cp "$B/macos/Cavern.zip" "dist/Cavern-$TAG-macos-app.zip"

ls -la dist

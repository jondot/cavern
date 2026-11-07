#!/usr/bin/env bash
# Cavern launcher: fetches a pinned Godot into ./.tools on first run, then plays.
#
#   ./run.sh                      menu
#   ./run.sh local [N] [map]      straight into an N-pilot local match (default 2, twin-caverns)
#   ./run.sh host                 host an online game (UDP 7777)
#   ./run.sh join <ip>            join a host
#   ./run.sh duo                  host + client on this machine (netplay smoke test)
#   ./run.sh demo [map]           4 autopilots, cycle styles with F1-F5/Tab
#   ./run.sh maps                 serve ./maps on :8000 to try FETCH MAPS in the menu
#   ./run.sh editor               open the project in the Godot editor
#   ./run.sh check                headless smoke test (local + loopback netplay)
#
# Override the engine with GODOT=/path/to/godot ./run.sh
set -euo pipefail
cd "$(dirname "$0")"

GODOT_VERSION="4.5.1"
TOOLS=".tools"
BASE="https://github.com/godotengine/godot/releases/download/${GODOT_VERSION}-stable"

find_godot() {
  if [ -n "${GODOT:-}" ]; then echo "$GODOT"; return; fi
  case "$(uname -s)-$(uname -m)" in
    Darwin-*)
      local app="$TOOLS/Godot.app/Contents/MacOS/Godot"
      if [ ! -x "$app" ]; then
        fetch "Godot_v${GODOT_VERSION}-stable_macos.universal.zip"
      fi
      echo "$app" ;;
    Linux-x86_64)
      local bin="$TOOLS/Godot_v${GODOT_VERSION}-stable_linux.x86_64"
      [ -x "$bin" ] || fetch "Godot_v${GODOT_VERSION}-stable_linux.x86_64.zip"
      echo "$bin" ;;
    Linux-aarch64|Linux-arm64)
      local bin="$TOOLS/Godot_v${GODOT_VERSION}-stable_linux.arm64"
      [ -x "$bin" ] || fetch "Godot_v${GODOT_VERSION}-stable_linux.arm64.zip"
      echo "$bin" ;;
    *)
      echo "Unsupported platform $(uname -s)-$(uname -m). Install Godot ${GODOT_VERSION} and set GODOT=/path/to/godot" >&2
      exit 1 ;;
  esac
}

fetch() {
  mkdir -p "$TOOLS"
  echo "Downloading Godot ${GODOT_VERSION} ($1) ..." >&2
  curl -fL --progress-bar "$BASE/$1" -o "$TOOLS/godot.zip"
  unzip -q -o "$TOOLS/godot.zip" -d "$TOOLS"
  rm "$TOOLS/godot.zip"
  chmod +x "$TOOLS"/Godot_v* 2>/dev/null || true
}

G="$(find_godot)"

# first run: build the import cache so scripts/shaders resolve (class_name registry etc.)
if [ ! -d .godot ]; then
  echo "Importing project (first run) ..." >&2
  "$G" --headless --path . --import --quit >/dev/null 2>&1 || true
fi

play() { exec "$G" --path . -- "$@"; }

cmd="${1:-menu}"; shift || true
case "$cmd" in
  menu)   play ;;
  local)  play --autostart --players="${1:-2}" --map="${2:-twin-caverns}" ;;
  host)   play --host ;;
  join)   play --join="${1:?usage: ./run.sh join <ip>}" ;;
  demo)   play --autostart --demo --players=4 --map="${1:-crossroads}" ;;
  duo)
    "$G" --path . -- --host --players=1 &
    HOST_PID=$!
    trap 'kill $HOST_PID 2>/dev/null || true' EXIT
    sleep 2
    "$G" --path . -- --join=127.0.0.1 --players=1
    ;;
  maps)
    echo "Serving maps on http://127.0.0.1:8000/index.json (Ctrl-C to stop)"
    cd maps && exec python3 -m http.server 8000 ;;
  editor) exec "$G" --path . --editor ;;
  check)
    echo "== local 4-pilot match"
    "$G" --headless --path . -- --autostart --demo --players=4 --map=the-shaft --quit_after=6 --trace 2>&1 | grep -E "SCRIPT ERROR|\[t5 " || true
    echo "== loopback netplay"
    "$G" --headless --path . -- --host --demo --players=1 --quit_after=9 --trace >/tmp/cavern-host.log 2>&1 &
    sleep 2
    "$G" --headless --path . -- --join=127.0.0.1 --demo --players=1 --quit_after=6 --trace 2>&1 | grep -E "SCRIPT ERROR|\[t5 " || true
    wait
    grep -q "SCRIPT ERROR" /tmp/cavern-host.log && { echo "host errors:"; grep -A3 "SCRIPT ERROR" /tmp/cavern-host.log; exit 1; }
    echo "OK" ;;
  *) sed -n '2,15p' "$0"; exit 1 ;;
esac

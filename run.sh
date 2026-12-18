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
#   ./run.sh shots [dir]          render all 5 styles to PNGs (default docs/)
#   ./run.sh thumbs               render the level-picker pictures (maps/thumbs/); rerun after changing a map
#   ./run.sh check                headless smoke test (local + loopback netplay + missile test)
#   ./run.sh test [name]          headless gameplay tests (every tests/*_test.gd, or just tests/<name>_test.gd)
#   ./run.sh native               build the internet-play add-on (native/, needs Rust) for this computer
#   ./run.sh export [platform|all] release builds into build/<platform>/ (linux windows macos web; default all)
#   ./run.sh test                 headless gameplay tests (missiles; match flow; audio; power-ups; environment)
#
# Override the engine with GODOT=/path/to/godot ./run.sh
set -euo pipefail
cd "$(dirname "$0")"

GODOT_VERSION="4.7.2"
TOOLS=".tools/${GODOT_VERSION}"   # one folder per engine version, so upgrades re-download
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
  for t in curl unzip; do
    command -v "$t" >/dev/null || { echo "Need '$t' to download Godot (e.g. apt install $t / brew install $t)" >&2; exit 1; }
  done
  mkdir -p "$TOOLS"
  echo "Downloading Godot ${GODOT_VERSION} ($1) ..." >&2
  curl -fL --progress-bar "$BASE/$1" -o "$TOOLS/godot.zip"
  unzip -q -o "$TOOLS/godot.zip" -d "$TOOLS"
  rm "$TOOLS/godot.zip"
  chmod +x "$TOOLS"/Godot_v* 2>/dev/null || true
}

G="$(find_godot)"

# (re)build the import cache on first run, after a `git pull` that touched the project,
# or when the engine changes, so scripts/shaders/class_name globals always resolve
STAMP=".godot/.cavern-import-stamp"
if [ ! -f "$STAMP" ] || [ "$(cat "$STAMP")" != "$G $GODOT_VERSION" ] || \
   [ -n "$(find project.godot scenes scripts shaders styles maps audio fonts -newer "$STAMP" -print -quit 2>/dev/null)" ]; then
  echo "Importing project ..." >&2
  "$G" --headless --path . --import --quit >/dev/null 2>&1 || true
  mkdir -p .godot && echo "$G $GODOT_VERSION" > "$STAMP"
fi

play() { exec "$G" --path . -- "$@"; }

cmd="${1:-menu}"; shift || true
LOGS=".godot/logs"; mkdir -p "$LOGS"
# headless checks use their own user:// (settings, best times) so they neither read nor clobber the
# player's, and several checkouts can run them side by side (give each its own CAVERN_PORT too)
case "$cmd" in check|test) export XDG_DATA_HOME="$PWD/.godot/test-userdata" ;; esac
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
  native)
    # Internet play by invite (iroh). Without it the game still runs; online is then LAN / address only.
    command -v cargo >/dev/null || { echo "Needs Rust: https://rustup.rs" >&2; exit 1; }
    (cd native && cargo build --release)
    mkdir -p addons/cavern_net/bin
    case "$(uname -s)" in
      Darwin) rm -f addons/cavern_net/bin/libcavern_net.dylib; cp native/target/release/libcavern_net.dylib addons/cavern_net/bin/ ;;
      MINGW*|MSYS*|CYGWIN*) cp native/target/release/cavern_net.dll addons/cavern_net/bin/ ;;
      *) rm -f addons/cavern_net/bin/libcavern_net.so; cp native/target/release/libcavern_net.so addons/cavern_net/bin/ ;;
    esac
    echo "Built addons/cavern_net/bin/" ;;
  thumbs)
    if [ "$(uname -s)" = Linux ] && [ -z "${DISPLAY:-}" ] && command -v xvfb-run >/dev/null; then X="xvfb-run -a -s \"-screen 0 1280x720x24\""; else X=""; fi
    rm -f maps/thumbs/*.webp
    eval $X '"$G"' --path . -- --test=res://tests/thumb_shot.gd
    "$G" --headless --path . --import >/dev/null 2>&1 || true
    sed -i.bak 's/^mipmaps\/generate=false/mipmaps\/generate=true/' maps/thumbs/*.import && rm -f maps/thumbs/*.bak   # drawn small: mipmaps
    "$G" --headless --path . --import >/dev/null 2>&1 || true ;;
  shots)
    out="$(cd "$(dirname "${1:-docs}")" && pwd)/$(basename "${1:-docs}")"
    run() { if [ "$(uname -s)" = Linux ] && [ -z "${DISPLAY:-}" ] && command -v xvfb-run >/dev/null; then
              xvfb-run -a -s "-screen 0 1280x720x24" "$G" --path . -- "$@"; else "$G" --path . -- "$@"; fi; }
    run --shots="$out" --players=4 --map=crossroads --warmup=6 --quality=high
    ui() { SHOT="$1" run --quality=high --style=level --test=res://tests/ui_shot.gd --snap="$out/$2.png" --warmup="$3" "${@:4}"; }
    ui menu:title menu 3 --map=twin-caverns
    ui menu:local menu_local 3 --map=moon-park
    ui menu:settings menu_settings 3 --map=reactor
    ui menu:online menu_online 3 --map=spider-hub
    ui menu:controls menu_controls 3 --map=the-shaft
    for l in es he; do   # translated menus (scripts/l10n.gd); Hebrew is laid out right-to-left
      ui menu:title menu_$l 3 --map=twin-caverns --lang=$l
      ui menu:local menu_${l}_local 3 --map=moon-park --lang=$l
    done
    ui pause game_pause 4.5 --autostart --players=2 --map=crossroads
    ui results game_results 5 --autostart --players=2 --map=twin-caverns
    ui powerups game_powerups 4.6 --autostart --players=2 --map=low-g-arena
    ui weapons game_weapons 4.95 --autostart --players=2 --map=low-g-arena --hulls=dart,tank
    run --editor --snap="$out/editor_start.png" --warmup=3 --quality=high --style=level   # level editor
    run --editor=twin-caverns --snap="$out/editor.png" --warmup=3 --quality=high --style=level
    run --editor=turret-fortress --snap="$out/editor_hazards.png" --warmup=3 --quality=high --style=level   # rings, turrets, gates
    carve() { SHOT="$1" CARVE_AT="$2" CARVE_DIR="$3" run --quality=high --style=level --autostart --players=1 --map="$4" --test=res://tests/terrain_shot.gd --snap="$out/$5.png" --warmup=5; }
    carve before 1450,297 -1.5708 low-g-arena carve_before; carve after 1450,297 -1.5708 low-g-arena carve_after
    carve before 1500,1330 1.5708 crossroads carve_pad_before; carve after 1500,1330 1.5708 crossroads carve_pad_after
    ui race game_race 4.6 --autostart --players=2 --map=crystal-racetrack --mode=race
    ui cargo game_cargo 4.6 --autostart --players=2 --map=low-g-arena --mode=cargo
    ui menu:missions menu_missions 3 --map=treasure-hunt
    ui tutorial game_tutorial 5.5 --map=low-g-arena
    echo "wrote $out/style_*.png, menu*.png, game_*.png, editor*.png" ;;
  check)
    PORT="${CAVERN_PORT:-7777}"
    echo "== local 4-pilot match"
    "$G" --headless --path . -- --autostart --demo --players=4 --map=the-shaft --quit_after=6 --trace >$LOGS/cavern-local.log 2>&1 || true
    grep -E "\[t5 " $LOGS/cavern-local.log || true
    grep -q "SCRIPT ERROR" $LOGS/cavern-local.log && { echo "local errors:"; grep -A3 "SCRIPT ERROR" $LOGS/cavern-local.log; exit 1; }
    echo "== loopback netplay"
    "$G" --headless --path . -- --host --port=$PORT --demo --players=1 --quit_after=9 --trace >$LOGS/cavern-host.log 2>&1 &
    sleep 2
    "$G" --headless --path . -- --join=127.0.0.1 --port=$PORT --demo --players=1 --quit_after=6 --trace >$LOGS/cavern-client.log 2>&1 || true
    wait
    grep -E "\[t5 " $LOGS/cavern-client.log || true
    for l in host client; do
      grep -q "SCRIPT ERROR" $LOGS/cavern-$l.log && { echo "$l errors:"; grep -A3 "SCRIPT ERROR" $LOGS/cavern-$l.log; exit 1; }
    done
    grep -q "\[t5 peer" $LOGS/cavern-client.log || { echo "client never reached t5"; exit 1; }
    if ls addons/cavern_net/bin/*cavern_net* >/dev/null 2>&1; then
      # joining by invite through the internet (iroh): needs internet, so a miss only warns
      echo "== internet invite"
      IPORT=$(( PORT + 3 ))
      "$G" --headless --path . -- --host --port=$IPORT --demo --players=1 --quit_after=30 --trace >$LOGS/cavern-inv-host.log 2>&1 &
      INV=""
      for _ in $(seq 1 30); do sleep 1; INV=$(grep -o "invite: [a-z-]*" $LOGS/cavern-inv-host.log | head -1 | cut -c9- || true); [ -n "$INV" ] && break; done
      if [ -n "$INV" ]; then
        "$G" --headless --path . -- --join="$INV" --demo --players=1 --quit_after=15 --trace >$LOGS/cavern-inv-client.log 2>&1 || true
      fi
      wait
      for l in inv-host inv-client; do
        [ -f $LOGS/cavern-$l.log ] && grep -q "SCRIPT ERROR" $LOGS/cavern-$l.log && { echo "$l errors:"; grep -A3 "SCRIPT ERROR" $LOGS/cavern-$l.log; exit 1; }
      done
      grep -q "\[t10 peer" $LOGS/cavern-inv-client.log 2>/dev/null && echo "joined by invite" || echo "WARNING: joining by invite did not work (no internet here?)"
    fi
    echo "== loopback game modes (race lap, then cargo pod, mirrored on the client)"
    "$G" --headless --path . -- --host --port=$PORT --demo --players=1 --map=low-g-arena --mode=race --quit_after=12 --trace \
      --test=res://tests/modes_net.gd >$LOGS/cavern-modes-host.log 2>&1 &
    sleep 2
    "$G" --headless --path . -- --join=127.0.0.1 --port=$PORT --demo --players=1 --quit_after=9 --trace >$LOGS/cavern-modes-client.log 2>&1 || true
    wait
    for l in host client; do
      grep -q "SCRIPT ERROR" $LOGS/cavern-modes-$l.log && { echo "modes $l errors:"; grep -A3 "SCRIPT ERROR" $LOGS/cavern-modes-$l.log; exit 1; }
    done
    grep -m1 -o "race=Ship_1_0:L1[^ ]*" $LOGS/cavern-modes-client.log || { echo "client never saw the host finish a lap"; exit 1; }
    grep -m1 -o "pod=Ship_1_0" $LOGS/cavern-modes-client.log || { echo "client never saw the host carry the pod"; exit 1; }
    echo "== gameplay tests"
    "$0" test || exit 1
    echo "OK" ;;
  test)
    for f in tests/${1:-*}_test.gd; do t="$(basename "$f" .gd)"
      echo "-- $t"
      n=2; m=low-g-arena; [ "$t" = bot_test ] && n=1   # bot_test: 1 human + bots it adds itself
      [ "$t" = bot_modes_test ] && { n=1; m=lava-lake; }   # needs lava to avoid
      "$G" --headless --path . -- --autostart --players=$n --map=$m --style=level \
        --test=res://tests/$t.gd >$LOGS/cavern-$t.log 2>&1 || true
      grep -E "RESULT|TEST" $LOGS/cavern-$t.log
      grep -q "SCRIPT ERROR" $LOGS/cavern-$t.log && { grep -A3 "SCRIPT ERROR" $LOGS/cavern-$t.log; exit 1; }
      grep -q "TEST OK" $LOGS/cavern-$t.log || exit 1
    done
    [ -n "${1:-}" ] && exit 0   # ./run.sh test validate: just that one
    echo "-- environment_test (loopback: gates mirrored to a client, late-join sync)"
    EPORT=$(( ${CAVERN_PORT:-7777} + 1 ))
    "$G" --headless --path . -- --host --port=$EPORT --players=1 --map=turret-fortress \
      --test=res://tests/environment_test.gd >$LOGS/cavern-env-host.log 2>&1 &
    sleep 2
    "$G" --headless --path . -- --join=127.0.0.1 --port=$EPORT --players=1 \
      --test=res://tests/environment_test.gd >$LOGS/cavern-env-client.log 2>&1 || true
    wait
    for l in env-host env-client; do
      grep -E "RESULT|TEST" $LOGS/cavern-$l.log
      grep -q "SCRIPT ERROR" $LOGS/cavern-$l.log && { grep -A3 "SCRIPT ERROR" $LOGS/cavern-$l.log; exit 1; }
      grep -q "TEST OK" $LOGS/cavern-$l.log || exit 1
    done
    echo "-- netfeel_test (loopback through a ~130 ms laggy relay: prediction, interpolation, LAN finder)"
    NPORT=$(( ${CAVERN_PORT:-7777} + 2 )); RELAY="$LOGS/cavern-netfeel.relay"; rm -f "$RELAY"
    "$G" --headless --path . -- --host --port=$NPORT --lan_port=0 --demo --players=1 --map=low-g-arena \
      --relay_file="$PWD/$RELAY" --test=res://tests/netfeel_test.gd >$LOGS/cavern-netfeel-host.log 2>&1 &
    for i in $(seq 50); do [ -s "$RELAY" ] && break; sleep 0.2; done
    "$G" --headless --path . -- --join=127.0.0.1 --port="$(cut -d' ' -f1 "$RELAY" 2>/dev/null || echo $NPORT)" --players=1 \
      --relay_file="$PWD/$RELAY" --test=res://tests/netfeel_test.gd >$LOGS/cavern-netfeel-client.log 2>&1 || true
    wait
    for l in netfeel-host netfeel-client; do
      grep -E "RESULT|TEST" $LOGS/cavern-$l.log
      grep -q "SCRIPT ERROR" $LOGS/cavern-$l.log && { grep -A3 "SCRIPT ERROR" $LOGS/cavern-$l.log; exit 1; }
      grep -q "TEST OK" $LOGS/cavern-$l.log || exit 1
    done ;;
  export)
    # Export templates are pinned to the engine version and fetched once (~1.3 GB .tpz; only the
    # release templates we use are kept, ~330 MB). Godot looks for them in
    # <editor data dir>/export_templates/<version>.stable: on Linux we point the editor data dir
    # (XDG_DATA_HOME) into .tools so nothing lands in ~/.local; on macOS we link them into
    # ~/Library/Application Support/Godot, where Godot always looks.
    TPL="$TOOLS/templates"
    if [ ! -f "$TPL/version.txt" ]; then
      echo "Downloading export templates ${GODOT_VERSION} (once, ~1.3 GB) ..." >&2
      mkdir -p "$TPL"
      curl -fL --progress-bar "$BASE/Godot_v${GODOT_VERSION}-stable_export_templates.tpz" -o "$TOOLS/templates.tpz"
      unzip -q -j -o "$TOOLS/templates.tpz" templates/version.txt templates/linux_release.x86_64 \
        templates/windows_release_x86_64.exe templates/windows_release_x86_64_console.exe \
        templates/macos.zip templates/web_nothreads_release.zip -d "$TPL"
      rm "$TOOLS/templates.tpz"
    fi
    TVER="$(cat "$TPL/version.txt")"   # e.g. 4.7.2.stable
    if [ "$(uname -s)" = Darwin ]; then
      TDIR="$HOME/Library/Application Support/Godot/export_templates"
    else
      export XDG_DATA_HOME="$PWD/.tools/editor-data"
      TDIR="$XDG_DATA_HOME/godot/export_templates"
    fi
    mkdir -p "$TDIR"
    [ -e "$TDIR/$TVER" ] || ln -s "$PWD/$TPL" "$TDIR/$TVER"
    mkdir -p build && touch build/.gdignore          # keep Godot from importing its own builds
    plats="${1:-all}"; [ "$plats" = all ] && plats="linux windows macos web"
    for plat in $plats; do
      case "$plat" in
        linux)   preset=Linux;   file=Cavern.x86_64 ;;
        windows) preset=Windows; file=Cavern.exe ;;
        macos)   preset=macOS;   file=Cavern.zip ;;
        web)     preset=Web;     file=index.html ;;
        *) echo "unknown platform '$plat' (linux windows macos web all)" >&2; exit 1 ;;
      esac
      rm -rf "build/$plat"; mkdir -p "build/$plat"
      echo "== export $plat -> build/$plat/$file"
      "$G" --headless --path . --export-release "$preset" "$PWD/build/$plat/$file" >"$LOGS/export-$plat.log" 2>&1 || true
      if [ ! -s "build/$plat/$file" ] || grep -q "SCRIPT ERROR" "$LOGS/export-$plat.log"; then
        echo "export $plat failed:"; grep -E "ERROR|error" "$LOGS/export-$plat.log" | head -20; exit 1
      fi
      [ "$plat" = web ] || cp tools/packaging/PLAYING.txt "build/$plat/How to play.txt"
    done
    ls -la build/* ;;
  *) sed -n '2,18p' "$0"; exit 1 ;;
esac

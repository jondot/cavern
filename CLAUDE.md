# CLAUDE.md — handoff for agents working on Cavern

Cavern is a spike of a retro-modern **cave flyer** (lineage: Auts, Gravity Force, Turbo Raketti, Kopter)
in **Godot 4.7 / GDScript**, rendered as **2.5D** (2D physics plane, lit 3D diorama around it). It was built in a Claude chat session on 2026-11-07 and moved here.
Read this file fully before changing anything; README.md is the player-facing doc.

## What the owner (jondot) asked for — treat these as requirements

1. A cave flyer with the classic feel: rotate, thrust vs gravity, fuel, land on pads, **real ballistics**
   (projectiles inherit ship velocity, fall under gravity, recoil). Use a **real physics engine**.
2. **Use libraries for every concern. Do not reinvent or write "a simpler version" of something a library
   or engine subsystem already does** (physics, networking, particles, HTTP, JSON, input, geometry...).
   Before writing any non-trivial system, check for an engine feature or addon first.
3. **Maps are data**: JSON files, downloadable at runtime, so others can author maps later.
4. **Local multiplayer for 2–4 players** (split-screen) **and online multiplayer**.
5. **Five selectable visual styles**, now explicitly **modern 2.5D looks taken from popular 2.5D games**
   (owner's words). Current five: Umbra (Limbo/Inside), Voxel Storm (Resogun/Nex Machina), Luminara (Ori),
   Papercraft (LittleBigPlanet/Tearaway), Steel Abyss (Metroid Dread/Shadow Complex). Original names and
   assets, only the visual language is borrowed. *He has not picked one yet* — keep all five working.
6. Playing locally must be **`git pull` + one script**: `./run.sh` (macOS + Linux) downloads the engine,
   re-imports when sources change, and starts the game. Keep it zero-setup.

## Current state (all verified in the original session)

- Local 1–4 pilots, split-screen, gamepads + keyboard. Ships fly, collide, take impact damage, die, respawn.
- Pads refuel / repair / rearm when landed upright and slow.
- Weapons: cannon (fast bullets, gravity-affected, 60 rounds) and 3 homing missiles (proportional
  navigation, fuel-limited turn rate, gimbal + line-of-sight lock loss, so they can be evaded).
- Pad kinds: home / fuel (fuel+repair), ammo (cannon rounds), missiles (depot with regrowing `stock`).
- Game shell: kid-friendly menus (owner asked for "less technical, more kid-friendly"): Fredoka font,
  big two-line buttons, toggle "pills" instead of dropdowns, plain words (Options, World look, Wins needed).
  Pages: title / local / host / online / settings / controls (`menu.gd`, shared theme in `ui.gd`).
  Levels are picked from **picture tiles** (`map_thumb.gd` draws each map JSON in its own style's colours).
  Key rebinding, full screen/vsync/graphics/shake, pause, countdown → play → results with score limit + rematch.
- **GTA-style minimap** per pilot (`minimap.gd`): round, north-up, ship-centred radar; pads, pilots
  (rim arrows when out of range), missiles, home "H" on the rim.
- 32 built-in maps (owner asked that each level have "its sting": one clear gameplay idea, listed in
  README), each with ammo and missile pads and 1–5 crates. `gen_maps.py` checks every map is flyable and
  exits 1 otherwise: open space eroded by ship clearance (40 px) must connect all pads and crates; rock under
  each pad and crate; no unreachable air (>400 px²) or sealed bubbles; at least one loop.
- **Power-ups and crates** (owner's ask): crates lie in the cave (`map.crates`); a ship flies into one to
  take it (host decides in `game._host_crates`, `_net_crate` RPC mirrors it, late joiners synced in
  `_rq_join`; they respawn after `respawn` s). Kinds: ammo (+30), missiles (+1), and two held power-ups,
  one at a time, used on the `power` action (input bit 32):
  - **parachute**: `linear_damp_mode` REPLACE with damp 3.5, auto-upright, no crash damage while open;
    packs away 0.5 s+ after touching down, or after 14 s.
  - **shield**: 5 s of no damage (except the out-of-bounds 999 kill); a sphere that flickers before it pops.
  Each kind has an icon (`icons/*.svg`, white silhouettes tinted per style `pad.<kind>`); `Look.crate()`
  builds the 3D crate. Pads got beacons, a light column and a floating icon badge instead of text.
  `tests/powerup_test.gd` covers pickup, shield and parachute.
- Online: host-authoritative ENet; tested host + client on loopback, headless. Host streams the map to clients.
- Map download over HTTP from any `index.json` — tested against `python3 -m http.server`.
- 2.5D presentation: lit, shadowed, fogged 3D terrain slabs + parallax layers, 3D ships/projectiles/pads,
  3D particles and physics debris. Five 2.5D styles render correctly (`docs/style_*.png`, `docs/menu.png`,
  regenerate with `./run.sh shots`). Menu has a live 3D preview of the selected map/style and an Effects
  High/Low setting.
- Sound: one shuffled **synthwave playlist** (8 CC0 tracks, ~23 min) that crossfades track to track so it
  never audibly loops (owner's ask), and per-style SFX reverb/low-pass. 22 data-driven
  events (`audio/sfx.json`); positional 3D effects are heard per split-screen camera. Lock-on warning,
  countdown/pause/results stingers, UI clicks, and Master/Music/Effects volume settings. Verified with
  `audio_test` and Movie Maker captures (`docs/sound_demo.mp4`).
- `./run.sh check` passes headless (local match + loopback netplay + `./run.sh test`) and fails on any `SCRIPT ERROR`.

## Layout

```
project.godot        Forward+ renderer with fallback_to_opengl3, autoload App, 60 Hz physics
run.sh               launcher; downloads pinned Godot 4.7.2 into .tools/<version>/, auto re-imports (stamp file), shots, check
scenes/main.tscn     just a Node with scripts/main.gd
scripts/
  app.gd             autoload: style registry, map registry (res:// + user://maps), settings, InputMap setup
  main.gd            root: menu<->game swap, menu post-FX layer, cmdline flags, style screenshot capture
  menu.gd            pages built in code: title/local/online/settings/controls, FETCH MAPS (HTTPRequest)
  ui.gd              class_name Ui: shared Theme recoloured from the style's ui.* colours, Fredoka font, big_button/pills helpers
  map_thumb.gd       class_name MapThumb: level-picker tile picture drawn from the map JSON
  minimap.gd         per-cell round radar (mask Control with clip_children + a terrain Node2D drawn once)
  game.gd            match: hidden Sim viewport + split-screen 3D cells, MultiplayerSpawner, input, weapons, RPCs
  look.gd            class_name Look: 2D px <-> 3D mapping (K), shared style-driven materials/meshes, env/light config
  stage.gd           3D set: WorldEnvironment, key light, backdrop quad, ambient dust (match + menu preview)
  level.gd           map JSON -> StaticBody2D/CollisionPolygon2D (sim) + CSG-extruded rock slabs/layers/trims + pads (3D)
  ship.gd            RigidBody2D ship + 3D mesh/flame/lights; control in _integrate_forces; MultiplayerSynchronizer
  projectile.gd      RigidBody2D bullet/missile + 3D mesh/light; missile guidance; authoritative or cosmetic copy
  debris.gd          cosmetic RigidBody2D chunk drawn as a tumbling 3D mesh
  fx.gd              CPUParticles3D bursts, flash lights, debris (class_name Fx)
  hud.gd             per-cell HUD drawn with _draw
  post.gd            builds/applies the post-FX ShaderMaterial (class_name Post)
  sound.gd           autoload Sound: buses + effects, interactive music, sfx.json events, 3D/flat play(), quit()
shaders/             post.gdshader (2D post stack per cell), rock3d.gdshader (rock material), backdrop.gdshader
styles/*.json        the 5 styles — pure data, format cavern-style/2 (incl. an `audio` block)
fonts/               Fredoka.ttf (variable, OFL) + licence
audio/               music/synth-*.ogg (the playlist), sfx/*.ogg (Kenney), sfx.json event map, CREDITS.md (all CC0)
icons/*.svg          white pickup / pad icons (crates, pad badges, HUD); tinted in code
maps/*.json          32 built-in maps + index.json (format cavern-map/1)
tests/               headless gameplay tests (missile_test, match_test, audio_test, powerup_test) + ui_shot.gd screenshot driver
tools/gen_maps.py    map generator (Shapely/GEOS): carve caves, roughen, split into hole-free polygons
tools/install_rapier.sh  optional swap to Rapier physics (NOT verified — see below)
docs/                style, menu and in-game overlay screenshots (.gdignore keeps Godot from importing them)
```

## Architecture decisions (and why)

- **Physics: Godot Physics 2D.** Rapier (appsinacup/godot-rapier-physics) is the intended upgrade —
  better stability and a deterministic build that enables rollback netcode. It could not be downloaded in
  the original sandbox, so `tools/install_rapier.sh` exists but is **untested**; the asset-name matching and
  the `addons/godot-rapier2d` path are guesses. Verify against the actual release before relying on it.
- **Netcode: host-authoritative, Godot high-level multiplayer over ENet.**
  - Host simulates everything. Clients send 5 input bits per physics tick (`_net_input`, unreliable_ordered).
    The host only accepts input for ships named `Ship_<sender_peer_id>_<n>` — keep that check.
  - Ships are spawned by `MultiplayerSpawner` (custom `spawn_function`) and replicated by a
    `MultiplayerSynchronizer` built in code in `ship.gd`. Clients freeze ships (kinematic, no collision)
    and lerp toward `net_pos`/`net_rot`.
  - Projectiles are not replicated nodes: the host RPCs spawn (`_net_projectile`) and end
    (`_net_projectile_end`) events; clients simulate cosmetic copies that only collide with terrain.
    Missiles are guided on the host only; it streams their state (~20 Hz, `send_missile_state`) and
    clients dead-reckon toward it. Depot stock changes are RPC'd too.
  - Match state (wait / countdown / play / over, winner) is decided by the host and mirrored with
    `_net_match`; late joiners get it in `_rq_join`. Ships get zero input outside "play".
    Pause freezes the tree only in local matches; online, the pause panel just zeroes your own input.
  - No client prediction or lag compensation yet — it will feel laggy over real internet.
- **Node paths must match on every peer**: the game node is always `/root/Main/Game`, ships live at
  `Game/.../World/Ships`. Clients create the Game node *before* connecting so the spawner path exists when
  the host replicates existing ships. Don't rename these.
- **2.5D = 2D sim + 3D view.** Physics, netcode and gameplay are plain 2D (`RigidBody2D`, px, y down).
  Every node also owns 3D visuals placed via `Look.to3()` (K = 0.01 m/px, 3D y = −2D y, play plane z = 0).
  The 2D World lives in a never-drawn `Sim` SubViewport (`Game/Sim/World/Ships`) whose `world_3d` is a
  `World3D` shared by every split-screen cell; each cell is a SubViewport with its own Camera3D. 3 players
  get a 4th overview cell.
- **Camera**: fixed distance per style (`camera.distance`), framing via FOV; fog/DOF distances are derived
  from that distance + style offsets.
- **Terrain**: map solids are extruded with `CSGPolygon3D` and baked to static meshes (`bake_static_mesh`)
  one frame after build; parallax layers are `Geometry2D.offset_polygon` copies pushed back in z, edge
  trims are `offset_polyline` bands. Rock look is `rock3d.gdshader`, parameterised by the style.
- **Quality**: `settings.quality` high/low; low drops volumetric fog, SSAO, SSIL, DOF, spot shadows, MSAA.
  Applied in `Look` — styles never branch on it.
- **Post-FX per cell**: each split-screen cell has `BackBufferCopy` + its own post `ColorRect`, so
  vignette/grain is per screen and the HUD (drawn after) stays readable. The menu uses a global post
  layer with resolution-eating effects (pixelate, palette levels) disabled.
- **Maps**: collision needs hole-free polygons, so `solids` are pre-split by the generator; `edges` are the
  unsplit outlines for drawing (drawing solids' outlines would show tile seams). Every pad has a solid
  plinth under it. Downloaded maps go to `user://maps/`; a map replaces a registered one with the same `id`
  only if its `version` is strictly higher (a stale cache once shadowed a fixed built-in). Bump `version`
  in `gen_maps.py` specs when a built-in changes.
- **Audio** (`sound.gd`, all engine audio, no hand-rolled mixing):
  - **Buses** are built in code: Master (HardLimiter) ← Music (pause muffle), SFX (style reverb + low-pass), UI (dry).
  - **Music** is one `AudioStreamPlaylist` (shuffle + loop, 5 s `fade_time`) of every ogg in `audio/music/`,
    independent of style. Each track is `loop = false` with `bpm = 60` and `beat_count = length − fade`:
    the playlist only overlaps tracks when those are set (it starts the next stream after
    `beat_count * 60 / bpm` s); without them it hard-cuts.
  - **Effects:** each `sfx.json` event is an `AudioStreamRandomizer`.
    - `Sound.play(ev, pos2d, parent)` gives a positional `AudioStreamPlayer3D`; without a position it plays flat on the UI pool.
    - `make_loop(ev)` gives an owned loop (ship engine, missile motor).
  - **Split-screen:** each player cell `SubViewport` has `audio_listener_enable_3d`, so every pilot hears from their own camera.
  - **Netplay needs no audio RPCs.** Peers derive sounds from events they already see:
    - `_spawn_projectile` and `_fx`;
    - edges of replicated ship state (health, landed, ammo, missiles, alive) in `ship._update_sound`.
  - **UI sounds hook in globally:** `node_added` connects every BaseButton/Slider, `gui_focus_changed` ticks,
    and buttons starting with "‹" play the back sound. Give a button meta `silent` to opt out.
  - **Quit via `Sound.quit(code)`, never `get_tree().quit()`.** Streams still playing at engine shutdown are
    reported as leaked ObjectDB instances and resources. `quit()` stops them and waits 0.1 s of real time first.
    Window close is routed there too (`auto_accept_quit = false`). `quit()` also pauses the tree and sets
    `_quitting` (so `play()` refuses), or demo ships start new sounds during the wait and those leak.
- **Styles**: everything visual is read through `App.col("path.to.key")` / `App.num(...)` / `Look.material(...)`
  and re-applied on `App.style_changed` (shared materials update in place).
- **Styles belong to levels** (owner's idea): a map's optional `"style"` picks its look. The menu's Style
  picker defaults to "Level's own" (`settings.style_pick = "level"`); choosing a style forces it everywhere.
  F1–F5/Tab switch live without changing the pick. Flow: `App.use_map(d)` on every map shown → `_apply_pick`.
  Built-ins: twin-caverns=luminara, the-shaft=umbra, crossroads=steel-abyss, low-g-arena=voxel-storm.
  Unknown style ids (e.g. a downloaded map naming a style we don't have) are ignored. Add a style = add a JSON + append its id in `App._load_styles()`.

## Map format `cavern-map/1`

```jsonc
{ "format": "cavern-map/1", "id": "...", "name": "...", "version": 1, "description": "...",
  "style": "umbra",                                            // optional: style id the level is shown in
  "players": [min, max], "size": [w, h],
  "physics": { "gravity": 150, "linear_damp": 0.12 },
  "pads":   [ { "pos": [x, y], "width": 120, "home": 0,       // home = player slot, -1 = neutral pad
                "kind": "home|fuel|ammo|missiles",             // optional; default home if home>=0 else fuel
                "stock": 3 } ],                                // missiles only: depot capacity (regrows)
  "crates": [ { "pos": [x, y], "kind": "parachute|shield|ammo|missiles", "respawn": 20 } ],  // optional;
                                                               // pos = bottom centre, resting on rock
  "solids": [ [x0,y0, x1,y1, ...] ],                           // simple, hole-free, in pixels, y down
  "edges":  [ { "closed": true, "points": [ ... ] } ] }
```
`App.validate_map()` is the gate for anything loaded from disk or network — extend it when the format grows
(maps arrive from untrusted servers and from the host). Regenerate built-ins with `python3 tools/gen_maps.py`
(needs `pip install shapely numpy`).

## Running and verifying (do this before claiming anything works)

```bash
./run.sh check          # headless: 4-pilot local match + host/client loopback; prints "OK"
```
- `run.sh` downloads Godot from github.com releases. If the cloud environment's network blocks that, set
  the environment's network access to allow `github.com` / `objects.githubusercontent.com`, or point
  `GODOT=` at an installed binary.
- First run imports the project (`--headless --import`); needed so `class_name` globals (Fx, Post) resolve.
- Useful flags after `--`: `--autostart --players=N --map=ID --style=I --demo --trace --quit_after=SECS`,
  `--host`, `--join=IP`, `--fetch=URL`, `--shots=DIR` (renders all 5 styles to PNGs, needs a display),
  `--snap=FILE.png` (one screenshot after `--warmup` seconds, then quit). `--style=` takes `level`, a style id
  or a 0-based index.
- `--trace` prints one line per second per peer with every ship's position/hp/fuel/ammo/K/D — use it to
  assert behavior in headless tests.
- Screenshots: `./run.sh shots [dir]` (uses `xvfb-run` on Linux without a display; Vulkan via llvmpipe works).
  Besides the style shots it renders menu pages and the pause/results overlays through `tests/ui_shot.gd`
  (`SHOT=menu:<page>|pause|results|countdown`, plus `--test=` and `--snap=`).
- Show visual changes to the owner as screenshots; he picks styles by looking.

## Gotchas already hit

- An imported SVG texture drawn only by a HUD canvas inside a cell SubViewport (and never by the 3D scene)
  rendered as a solid white square. `Look.icon()` therefore serves cached `ImageTexture`s.
- A ship that dies and is respawned in the same frame stays frozen (the death's deferred `freeze`
  lands after the respawn). The game waits 2.5 s, so only tests hit this; let a frame pass first.

- GDScript can't infer `:=` from properties of untyped nodes (`var t := s.slot * 1.7` fails) — annotate.
- Assigning a freed node to a typed var errors; projectile lookups use an untyped var + `is_instance_valid`.
- Godot's DOF blurred the whole play plane (seen under llvmpipe even with correct distances) — it's off in
  all styles; the code path remains. Re-check on real hardware before enabling.
- Volumetric fog / metallic rock wash out or go black quickly; keep densities ~0.01–0.02, metallic ≤ 0.35.
- Cmdline settings (`--quality=`, `--style=`...) persist into `user://settings.cfg`; `run.sh shots` passes
  `--quality=high` so an earlier `--quality=low` run doesn't leak into screenshots.
- Never add physics bodies (debris) inside a physics callback — use `add_child.call_deferred`, else
  "Can't change this state while flushing queries".
- CSG evaluates a frame late; `bake_static_mesh()` returns null headless (no terrain visuals, by design).
- A Control under a plain Node (menu under Main) is 0×0 — size it from the viewport explicitly.
- The GL fallback renders, but without volumetric fog / SSAO / SSIL.
- Multiple screen-reading shaders in one canvas need a `BackBufferCopy` each, or later ones read a stale copy.
- After respawn, reset `_prev_vel` or the first pad contact registers as a crash.
- Godot logs `ERR_CANT_OPEN` under Xvfb at startup; it's benign.
- Gamepad B is the missile button, so in-match menus use the dedicated `pause` action (Esc / Start), not
  `ui_cancel` — otherwise firing a missile quit the match.
- Labels with autowrap inside a GridContainer collapse to one letter per line; `Ui.label(wrap=true)` only for paragraphs.
- `keyboard_get_keycode_from_physical` maps numpad keys to arrows under Xvfb; `App.key_name` names keypad keys directly.
- Don't put several `;`-separated statements in a one-line lambda; write a method.
- Headless runs use the dummy audio driver: `playing` and the interactive clip index still work, but
  you hear nothing. To listen, capture with Movie Maker under xvfb:
  `--write-movie out.avi --fixed-fps 30`. The AVI holds the real mix.
- `AudioStreamPlaybackPlaylist` has no methods (no current index) and seeking a playlist doesn't work;
  `audio_test` checks the playlist structurally.
- A Node2D under a `clip_children` Control is clipped too — that's how the round minimap works; keep its
  terrain drawn once and only move/scale the node per frame.
- Tests can't drive ships through `game._inputs`, which `_physics_process` overwrites from InputMap
  every tick. Use `Input.action_press("p0_fire")` etc. (see `audio_test._hold`).

## Next steps (rough priority — confirm with the owner first)

1. Owner picks a style (or a blend); then invest in that look (real ship models, terrain props, bespoke music/sfx).
2. Client-side prediction for own ship + interpolation buffer for others; or Rapier + rollback.
3. Destructible terrain (Geometry2D.clip_polygons on solids, rebuild affected CollisionPolygon2Ds, sync as events).
4. Lobby/NAT traversal (Steam/EOS/WebRTC — pick a library, don't hand-roll), more game modes (teams, CTF).
5. Map editor emitting `cavern-map/1`; extend `validate_map` with bounds/size limits.
6. Verify and enable Rapier.

## Conventions

- Owner's handle is **jondot**. Commits: small, descriptive; run `./run.sh check` before pushing.
- Prefer building nodes in code (as now) over hand-edited .tscn to keep diffs readable, unless an editor-made
  scene is clearly better.
- Keep styles and maps as data; no style-specific `if` branches in gameplay code.

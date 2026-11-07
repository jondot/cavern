# CLAUDE.md — handoff for agents working on Cavern

Cavern is a spike of a retro-modern **cave flyer** (lineage: Auts, Gravity Force, Turbo Raketti, Kopter)
in **Godot 4.5 / GDScript**. It was built in a Claude chat session on 2026-11-07 and moved here.
Read this file fully before changing anything; README.md is the player-facing doc.

## What the owner (jondot) asked for — treat these as requirements

1. A cave flyer with the classic feel: rotate, thrust vs gravity, fuel, land on pads, **real ballistics**
   (projectiles inherit ship velocity, fall under gravity, recoil). Use a **real physics engine**.
2. **Use libraries for every concern. Do not reinvent or write "a simpler version" of something a library
   or engine subsystem already does** (physics, networking, particles, HTTP, JSON, input, geometry...).
   Before writing any non-trivial system, check for an engine feature or addon first.
3. **Maps are data**: JSON files, downloadable at runtime, so others can author maps later.
4. **Local multiplayer for 2–4 players** (split-screen) **and online multiplayer**.
5. **Five selectable visual styles** for him to choose from. *He has not picked one yet* — keep all five
   working until he does.
6. Something he can run on his own machine: `./run.sh` (macOS + Linux).

## Current state (all verified in the original session)

- Local 1–4 pilots, split-screen, gamepads + keyboard. Ships fly, collide, take impact damage, die, respawn.
- Pads refuel / repair / rearm when landed upright and slow.
- Weapons: cannon (fast bullets, gravity-affected) and bombs (bounce, fuse, radial blast via physics query).
- Online: host-authoritative ENet; tested host + client on loopback, headless. Host streams the map to clients.
- Map download over HTTP from any `index.json` — tested against `python3 -m http.server`.
- Five styles render correctly (screenshots in `docs/style_*.png`, captured from a live 4-player match).
- `./run.sh check` passes headless (local match + loopback netplay).

## Layout

```
project.godot        GL Compatibility renderer (portable; Mac/Linux/Win), autoload App, 60 Hz physics
run.sh               launcher; downloads pinned Godot 4.5.1 into .tools/ on first run
scenes/main.tscn     just a Node with scripts/main.gd
scripts/
  app.gd             autoload: style registry, map registry (res:// + user://maps), settings, InputMap setup
  main.gd            root: menu<->game swap, menu post-FX layer, cmdline flags, style screenshot capture
  menu.gd            UI built in code; map/players/style pickers, host/join, FETCH MAPS (HTTPRequest)
  game.gd            match: split-screen SubViewports, MultiplayerSpawner, input relay, weapons, RPCs
  level.gd           map JSON -> StaticBody2D/CollisionPolygon2D + Polygon2D fill + Line2D edges + pads
  ship.gd            RigidBody2D ship; control in _integrate_forces; MultiplayerSynchronizer config
  projectile.gd      RigidBody2D bullet/bomb; authoritative or cosmetic (client) copy
  fx.gd              CPUParticles2D bursts (class_name Fx)
  hud.gd             per-cell HUD drawn with _draw
  post.gd            builds/applies the post-FX ShaderMaterial (class_name Post)
shaders/             post.gdshader (whole post stack), rock.gdshader (5 fill patterns), bg.gdshader
styles/*.json        the 5 styles — pure data
maps/*.json          4 built-in maps + index.json (format cavern-map/1)
tools/gen_maps.py    map generator (Shapely/GEOS): carve caves, roughen, split into hole-free polygons
tools/install_rapier.sh  optional swap to Rapier physics (NOT verified — see below)
docs/                style screenshots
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
  - No client prediction or lag compensation yet — it will feel laggy over real internet.
- **Node paths must match on every peer**: the game node is always `/root/Main/Game`, ships live at
  `Game/.../World/Ships`. Clients create the Game node *before* connecting so the spawner path exists when
  the host replicates existing ships. Don't rename these.
- **Split-screen**: one `World2D` shared by up to 4 `SubViewport`s, one Camera2D each. 3 players get a
  4th overview cell.
- **Post-FX per cell**: each split-screen cell has `BackBufferCopy` + its own post `ColorRect`, so CRT
  curvature/vignette is per screen and the HUD (drawn after) stays readable. The menu uses a global post
  layer with resolution-eating effects (pixelate, palette levels) disabled.
- **Maps**: collision needs hole-free polygons, so `solids` are pre-split by the generator; `edges` are the
  unsplit outlines for drawing (drawing solids' outlines would show tile seams). Every pad has a solid
  plinth under it. Downloaded maps go to `user://maps/` and override built-ins with the same `id`.
- **Styles**: everything visual is read through `App.col("path.to.key")` / `App.num(...)` and re-applied on
  `App.style_changed`. Add a style = add a JSON + append its id in `App._load_styles()`.

## Map format `cavern-map/1`

```jsonc
{ "format": "cavern-map/1", "id": "...", "name": "...", "version": 1, "description": "...",
  "players": [min, max], "size": [w, h],
  "physics": { "gravity": 150, "linear_damp": 0.12 },
  "pads":   [ { "pos": [x, y], "width": 120, "home": 0 } ],   // home = player slot, -1 = neutral pad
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
  `--host`, `--join=IP`, `--fetch=URL`, `--shots=DIR` (renders all 5 styles to PNGs, needs a display).
- `--trace` prints one line per second per peer with every ship's position/hp/fuel/ammo/K/D — use it to
  assert behavior in headless tests.
- Screenshots on Linux: `xvfb-run -a -s "-screen 0 1280x720x24" <godot> --path . --rendering-driver opengl3 -- --shots=/tmp/shots --players=4 --map=crossroads --warmup=6`
- Show visual changes to the owner as screenshots; he picks styles by looking.

## Gotchas already hit

- GDScript can't infer `:=` from properties of untyped nodes (`var t := s.slot * 1.7` fails) — annotate.
- Assigning a freed node to a typed var errors; projectile lookups use an untyped var + `is_instance_valid`.
- 2D MSAA is unsupported on the Compatibility renderer — don't re-add it.
- Multiple screen-reading shaders in one canvas need a `BackBufferCopy` each, or later ones read a stale copy.
- After respawn, reset `_prev_vel` or the first pad contact registers as a crash.
- Godot logs `ERR_CANT_OPEN` under Xvfb at startup; it's benign.

## Next steps (rough priority — confirm with the owner first)

1. Owner picks a style (or a blend); then invest in that look (sound, ship sprites, debris).
2. Client-side prediction for own ship + interpolation buffer for others; or Rapier + rollback.
3. Destructible terrain (Geometry2D.clip_polygons on solids, rebuild affected CollisionPolygon2Ds, sync as events).
4. Lobby/NAT traversal (Steam/EOS/WebRTC — pick a library, don't hand-roll), game modes, round/score limits.
5. Map editor emitting `cavern-map/1`; extend `validate_map` with bounds/size limits.
6. Verify and enable Rapier.

## Conventions

- Owner's handle is **jondot**. Commits: small, descriptive; run `./run.sh check` before pushing.
- Prefer building nodes in code (as now) over hand-edited .tscn to keep diffs readable, unless an editor-made
  scene is clearly better.
- Keep styles and maps as data; no style-specific `if` branches in gameplay code.

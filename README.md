# CAVERN — a 2.5D cave flyer

A modern 2.5D take on the Kopter / cave-flyer lineage (Auts, Gravity Force, Turbo Raketti):
rotate, thrust against gravity, manage fuel, land on pads to refuel/rearm/repair, shoot
ballistic rounds that inherit your ship's velocity and fall with the map's gravity, and launch
homing missiles that a good pilot can out-fly.
Gameplay is a strict 2D physics plane; everything you *see* is a lit 3D diorama around it.

![menu](docs/menu.png)

## Play it (macOS / Linux)

```bash
git pull
./run.sh
```

That's all. On first run `run.sh` downloads Godot 4.7.2 into `.tools/4.7.2/` (needs `curl` + `unzip`),
and it re-imports the project automatically whenever a pull changes scripts, shaders, styles or maps.
Nothing is installed system-wide.

The title menu has **Local match** (map, 1–4 split-screen pilots, score limit), **Online** (host / join /
fetch maps), **Settings** (fullscreen, v-sync, effects quality, screen shake, style) and **Controls**
(rebind every pilot's keys; conflicts swap). Everything is navigable with mouse, keyboard or gamepad and
saved to `user://settings.cfg`. A match starts with a 3-2-1 countdown, ends when a pilot reaches the
score limit (or never, with *No limit*), and shows a results table with **Rematch** / **Menu**.
**Esc** / **Start** pauses (local matches freeze; online play keeps running behind the menu).

![local match menu](docs/menu_local.png)

| command | what it does |
|---|---|
| `./run.sh` | menu |
| `./run.sh local 4 crossroads` | straight into a 4-pilot split-screen match |
| `./run.sh demo` | 4 autopilots — flip styles with F1–F5 / Tab |
| `./run.sh host` / `./run.sh join <ip>` | online play, UDP 7777 |
| `./run.sh duo` | host + client windows on one machine (netplay test) |
| `./run.sh maps` | serve `./maps` on :8000, then FETCH MAPS in the menu |
| `./run.sh shots [dir]` | render all 5 styles to PNGs (default `docs/`; uses xvfb on headless Linux) |
| `./run.sh editor` | open in the Godot editor |
| `./run.sh check` | headless smoke test: local match + loopback netplay + gameplay tests, fails on any script error |
| `./run.sh test` | just the gameplay tests (`tests/`: missile guidance/evasion, match flow) |

Already have Godot 4.7? `GODOT=/path/to/godot ./run.sh`. Engine flags after `--` (e.g. `--style=umbra`,
`--map=the-shaft`, `--players=3`, `--quality=low`) also work directly: `godot --path . -- --autostart --players=4`.

## Controls

| | turn | thrust | cannon | missile |
|---|---|---|---|---|
| P1 | A / D | W | F | G |
| P2 | ← / → | ↑ | / | . |
| P3 | J / L | I | ; | ' |
| P4 | numpad 4 / 6 | 8 | 0 | . |

Keys are the defaults; rebind them under **Controls**. Gamepad *n* drives player *n* (stick/d-pad turn,
A or RT thrust, X or RB cannon, B or LB missile, Start pause). **F1–F5 / Tab** switch visual style live.
**F12** screenshot. **Esc** pause menu.

## Weapons and supplies

- **Cannon** — fast rounds that inherit your velocity and drop with gravity. **60 rounds**; refill by
  landing on an **AMMO** pad (crates).
- **Homing missile** — **3 per pilot**. It locks the nearest enemy in front of it and steers with
  proportional navigation, but its motor burns out in ~3.6 s and its turn authority fades with the fuel.
  Break hard across its path, out-turn it (too far off its nose and it loses the lock), or put rock between
  you (it needs line of sight). Spent missiles fall and still explode on contact. Refill at a **MISSILES**
  depot: depots hold a few missiles (shown on the rack) and restock one every 9 s, so they're worth fighting over.
- **Home pads** refuel and repair; neutral **FUEL** pads do the same. Land upright and slowly.

![pause](docs/game_pause.png)

## Styles (data: `styles/*.json`, format `cavern-style/2`)

Five original looks, each *inspired by* a well-known 2.5D game's visual language (no assets or
characters are borrowed). Screenshots are from a live 4-pilot match on `crossroads`.

| | |
|---|---|
| **1. Umbra** — *inspired by Limbo / Inside.* Silhouette noir: black rock against bright fog, volumetric god-rays, one splash of colour per pilot. | ![Umbra](docs/style_1_umbra.png) |
| **2. Voxel Storm** — *inspired by Resogun / Nex Machina.* Glossy dark blocks with neon seams, heavy bloom, explosions that shatter into glowing cubes. | ![Voxel Storm](docs/style_2_voxel-storm.png) |
| **3. Luminara** — *inspired by Ori.* Bioluminescent spirit-forest: deep teal caverns, glowing moss edges, drifting spores, soft shafts of light. | ![Luminara](docs/style_3_luminara.png) |
| **4. Papercraft** — *inspired by LittleBigPlanet / Tearaway.* Handmade diorama: cardboard caves, felt hills, paper-white cut edges, confetti explosions. | ![Papercraft](docs/style_4_papercraft.png) |
| **5. Steel Abyss** — *inspired by Metroid Dread / Shadow Complex.* Derelict facility: hull-plate walls, hazard-lit edges, cold haze cut by ship headlights. | ![Steel Abyss](docs/style_5_steel-abyss.png) |

A style is pure data: environment (tonemap, glow, fog, volumetric fog, SSAO/SSIL), key light,
camera distance/pitch/FOV, rock material and parallax layers, edge trim, backdrop gradient,
ambient dust, ship/flame/bullet/missile/pad materials, explosion and debris, menu (`ui.*`) colours,
a light post pass, and sound (`audio`: music track, reverb, low-pass).
Add one by dropping a JSON in `styles/` and listing its id in `App._load_styles()`.

**Each level has its own style.** A map names one with `"style"`; the built-ins are The Shaft → Umbra,
Twin Caverns → Luminara, Crossroads → Steel Abyss, Low-G Arena → Voxel Storm, Paper Folds → Papercraft,
Reactor → Steel Abyss. The menu's Style picker
defaults to *Level's own*; pick a specific style there to force it on every level. F1–F5 / Tab still
switch live during a match.

## Sound and music

Every style has its own music track and room sound: Umbra's reverb is long and dark, Papercraft's is
small and dry, and switching styles crossfades the music. Effects are positional. Each split-screen
pilot hears the cave from their own camera, so a missile hit across the map is faint and one next to
you is loud. You can hear:
- your engine;
- cannon fire and ricochets;
- missile launches and motors, plus a lock-on warning that beeps faster as the missile closes in;
- explosions and hull hits;
- docking, reloads and depot loads;
- the countdown, pause and results stingers.

Every menu action clicks or ticks. Master, music and effects volumes are under Settings.

▶ [`docs/sound_demo.mp4`](docs/sound_demo.mp4): 20 s of a 2-pilot demo match on The Shaft, captured with sound.

- **Data:**
  - `audio/sfx.json` (`cavern-sfx/1`) maps each game event to sound files, volume, pitch range and a
    cap on how many can play at once.
  - A style's `"audio"` block picks its music and sets the reverb and low-pass.
- **Assets:** all CC0. Effects are Kenney's Sci-Fi and Interface packs; music is from OpenGameArt.
  See [`audio/CREDITS.md`](audio/CREDITS.md).

## Libraries / engine services used (nothing hand-rolled)

| Concern | Library |
|---|---|
| Rigid-body physics, CCD, contacts, blast queries | Godot Physics 2D (`RigidBody2D`, `PhysicsDirectSpaceState2D`) — swap to **Rapier** with `tools/install_rapier.sh` |
| Concave terrain collision | `CollisionPolygon2D` (engine convex decomposition) |
| Networking | Godot High-Level Multiplayer over **ENet** (`ENetMultiplayerPeer`, `MultiplayerSpawner`, `MultiplayerSynchronizer`, RPCs) |
| Map download | `HTTPRequest` |
| Map / style data | `JSON` |
| Input, gamepads | `InputMap` |
| Split-screen | `SubViewport`s sharing one `World3D`, one `Camera3D` each |
| 2.5D rendering | Forward+ (`WorldEnvironment`: glow, fog, volumetric fog, SSAO, SSIL), `StandardMaterial3D`, lights + shadows; GL fallback |
| Terrain meshes | `CSGPolygon3D` extrusion baked to static meshes; `Geometry2D.offset_polygon/offset_polyline` for parallax layers and edge trims |
| Particles, debris | `CPUParticles3D`; debris chunks are `RigidBody2D`s on the play plane |
| Audio | Godot audio: buses with `AudioEffectReverb` / `LowPassFilter` / `HardLimiter`; `AudioStreamInteractive` for crossfaded music; `AudioStreamRandomizer` for varied effects; `AudioStreamPlayer3D` heard by each split-screen viewport |
| Map authoring geometry | Shapely/GEOS (`tools/gen_maps.py`) |

## Multiplayer

Host-authoritative. The host simulates physics; clients send input bits (validated: a peer can only
steer its own ships), receive ships via `MultiplayerSpawner` + `MultiplayerSynchronizer` and
interpolate. Projectiles are spawned by RPC and simulated cosmetically on clients; the host decides
hits. The host **streams the map JSON to joining clients**, who cache it — a client never needs the map
in advance. Each client can bring 1–2 local pilots, the host up to 4. Default port 7777/UDP.

## Maps (data: `maps/*.json`, format `cavern-map/1`)

```jsonc
{
  "format": "cavern-map/1", "id": "twin-caverns", "name": "...", "version": 2,
  "style": "luminara",          // optional: the look this level is shown in (a styles/*.json id)
  "players": [2, 4], "size": [2600, 1700],
  "physics": { "gravity": 150, "linear_damp": 0.12 },
  "pads":   [ { "pos": [350, 1420], "width": 120, "home": 0 },          // a pilot's base (fuel + repair)
              { "pos": [900, 715], "width": 110, "home": -1, "kind": "ammo" },
              { "pos": [1400, 450], "width": 110, "home": -1, "kind": "missiles", "stock": 3 } ],
              // kind: home | fuel | ammo | missiles  (default: home if home >= 0, else fuel)
  "solids": [ [x0, y0, x1, y1, ...], ... ],   // hole-free rock polygons (collision + fill)
  "edges":  [ { "closed": true, "points": [ ... ] } ]  // outline polylines (drawn, not simulated)
}
```

| Paper Folds (Papercraft) | Reactor (Steel Abyss) |
|---|---|
| ![Paper Folds](docs/level_paper-folds.png) | ![Reactor](docs/level_reactor.png) |

- Built-in maps (6): `maps/index.json`. Downloaded maps land in `user://maps`; a map replaces one with
  the same `id` only if its `version` is higher, so bump `version` when you change a map.
- Maps without ammo / missile pads still work: home and fuel pads then hand out both, unlimited.
- **Fetch maps** in the menu points at any `index.json` (`{"maps":[{"file":"x.json"}]}`, files relative to it).
  Try it: `cd maps && python3 -m http.server 8000`, then FETCH MAPS with the default URL.
- `tools/gen_maps.py` carves caves with Shapely and regenerates the built-ins; a future editor only needs
  to emit the same JSON.

## Not in the spike yet

Real ship models, destructible terrain, lag compensation / client prediction, lobby & matchmaking (needs a relay or
Steam/EOS/WebRTC for NAT traversal), a map editor, game modes beyond free-for-all.

# CAVERN — a 2.5D cave flyer

A modern 2.5D take on the Kopter / cave-flyer lineage (Auts, Gravity Force, Turbo Raketti):
rotate, thrust against gravity, manage fuel, land on pads to refuel/rearm/repair, and shoot
ballistic rounds that inherit your ship's velocity and fall with the map's gravity.
Gameplay is a strict 2D physics plane; everything you *see* is a lit 3D diorama around it.

![menu](docs/menu.png)

## Play it (macOS / Linux)

```bash
git pull
./run.sh
```

That's all. On first run `run.sh` downloads Godot 4.7.2 into `.tools/4.7.2/` (needs `curl` + `unzip`),
and it re-imports the project automatically whenever a pull changes scripts, shaders, styles or maps.
Nothing is installed system-wide. In the menu pick a map, the number of pilots (1–4 split-screen),
a style and **Effects** (High, or Low for older GPUs/laptops), then FLY.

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
| `./run.sh check` | headless smoke test: local match + loopback netplay, fails on any script error |

Already have Godot 4.7? `GODOT=/path/to/godot ./run.sh`. Engine flags after `--` (e.g. `--style=umbra`,
`--map=the-shaft`, `--players=3`, `--quality=low`) also work directly: `godot --path . -- --autostart --players=4`.

## Controls

| | turn | thrust | fire | bomb |
|---|---|---|---|---|
| P1 | A / D | W | F | G |
| P2 | ← / → | ↑ | / | . |
| P3 | J / L | I | ; | ' |
| P4 | numpad 4 / 6 | 8 | 0 | . |

Gamepad *n* drives player *n* (stick/d-pad turn, A or RT thrust, X or RB fire, B or LB bomb).
**F1–F5 / Tab** switch visual style live. **F12** screenshot. **Esc** back to menu.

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
ambient dust, ship/flame/bullet/bomb/pad materials, explosion and debris, and a light post pass.
Add one by dropping a JSON in `styles/` and listing its id in `App._load_styles()`.

**Each level has its own style.** A map names one with `"style"`; the built-ins are The Shaft → Umbra,
Twin Caverns → Luminara, Crossroads → Steel Abyss, Low-G Arena → Voxel Storm. The menu's Style picker
defaults to *Level's own*; pick a specific style there to force it on every level. F1–F5 / Tab still
switch live during a match.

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
  "format": "cavern-map/1", "id": "twin-caverns", "name": "...", "version": 1,
  "style": "luminara",          // optional: the look this level is shown in (a styles/*.json id)
  "players": [2, 4], "size": [2600, 1700],
  "physics": { "gravity": 150, "linear_damp": 0.12 },
  "pads":   [ { "pos": [350, 1420], "width": 120, "home": 0 } ],   // home -1 = neutral refuel pad
  "solids": [ [x0, y0, x1, y1, ...], ... ],   // hole-free rock polygons (collision + fill)
  "edges":  [ { "closed": true, "points": [ ... ] } ]  // outline polylines (drawn, not simulated)
}
```

- Built-in maps: `maps/index.json`. Downloaded maps land in `user://maps` and override by `id`.
- **Fetch maps** in the menu points at any `index.json` (`{"maps":[{"file":"x.json"}]}`, files relative to it).
  Try it: `cd maps && python3 -m http.server 8000`, then FETCH MAPS with the default URL.
- `tools/gen_maps.py` carves caves with Shapely and regenerates the built-ins; a future editor only needs
  to emit the same JSON.

## Not in the spike yet

Sound, destructible terrain, lag compensation / client prediction, lobby & matchmaking (needs a relay or
Steam/EOS/WebRTC for NAT traversal), a map editor, game modes beyond free-for-all.

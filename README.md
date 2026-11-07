# CAVERN — cave flyer spike

A retro-modern take on the Kopter/cave-flyer lineage (Auts, Gravity Force, Turbo Raketti):
rotate, thrust against gravity, manage fuel, land on pads to refuel/rearm/repair,
and shoot ballistic rounds that inherit your ship's velocity and fall with the map's gravity.

## Run it

```bash
git clone git@github.com:jondot/cavern.git && cd cavern
./run.sh            # first run downloads Godot 4.5.1 into .tools/ (macOS universal, Linux x86_64/arm64)
```

| command | what it does |
|---|---|
| `./run.sh` | menu |
| `./run.sh local 4 crossroads` | straight into a 4-pilot split-screen match |
| `./run.sh demo` | 4 autopilots — flip styles with F1–F5 / Tab |
| `./run.sh host` / `./run.sh join <ip>` | online play, UDP 7777 |
| `./run.sh duo` | host + client windows on one machine (netplay test) |
| `./run.sh maps` | serve `./maps` on :8000, then FETCH MAPS in the menu |
| `./run.sh editor` | open in the Godot editor |
| `./run.sh check` | headless smoke test: local match + loopback netplay |

Already have Godot? `GODOT=/path/to/godot ./run.sh`. Engine flags after `--` (e.g. `--style=2`, `--map=the-shaft`, `--players=3`) also work directly: `godot --path . -- --autostart --players=4`.

## Controls

| | turn | thrust | fire | bomb |
|---|---|---|---|---|
| P1 | A / D | W | F | G |
| P2 | ← / → | ↑ | / | . |
| P3 | J / L | I | ; | ' |
| P4 | numpad 4 / 6 | 8 | 0 | . |

Gamepad *n* drives player *n* (stick/d-pad turn, A or RT thrust, X or RB fire, B or LB bomb).
**F1–F5 / Tab** switch visual style live. **F12** screenshot. **Esc** back to menu.

## Styles (data: `styles/*.json`)

1. **Amiga '93** — chunky 3× pixels, ordered-dither palette, earthy strata. The Auts homage.
2. **Vector Arcade** — black void, beam-drawn neon walls, bloom. Gravitar energy.
3. **Phosphor CRT** — green P1 monochrome, curved tube per split-screen cell, scanlines.
4. **Neon Synth** — magenta/cyan synthwave, grid in the rock, chromatic aberration.
5. **Ink & Paper** — modern flat: paper, black ink, bold primaries. Most readable.

A style is pure data: colours, rock pattern id, edge width, ship fill/outline and a post-FX stack
(pixelate, palette levels, scanlines, curvature, bloom, chroma, mono tint, grain).

## Libraries / engine services used (nothing hand-rolled)

| Concern | Library |
|---|---|
| Rigid-body physics, CCD, contacts, blast queries | Godot Physics 2D (`RigidBody2D`, `PhysicsDirectSpaceState2D`) — swap to **Rapier** with `tools/install_rapier.sh` |
| Concave terrain collision | `CollisionPolygon2D` (engine convex decomposition) |
| Networking | Godot High-Level Multiplayer over **ENet** (`ENetMultiplayerPeer`, `MultiplayerSpawner`, `MultiplayerSynchronizer`, RPCs) |
| Map download | `HTTPRequest` |
| Map / style data | `JSON` |
| Input, gamepads | `InputMap` |
| Split-screen | `SubViewport` sharing one `World2D` |
| Particles | `CPUParticles2D` |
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

Destructible terrain, lag compensation / client prediction, lobby & matchmaking (needs a relay or
Steam/EOS/WebRTC for NAT traversal), sound, a map editor, game modes beyond free-for-all.

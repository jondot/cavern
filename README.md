# CAVERN — a 2.5D cave flyer

A modern 2.5D take on the Kopter / cave-flyer lineage (Auts, Gravity Force, Turbo Raketti):
rotate, thrust against gravity, manage fuel, land on pads to refuel/rearm/repair, shoot
ballistic rounds that inherit your ship's velocity and fall with the map's gravity, and launch
homing missiles that a good pilot can out-fly.
Gameplay is a strict 2D physics plane; everything you *see* is a lit 3D diorama around it.

![gameplay](docs/gameplay.gif)

[Watch 30 seconds with sound (mp4)](docs/gameplay.mp4)

## Download and play

Get the latest from [Releases](https://github.com/jondot/cavern/releases/latest):

| | download | then |
|---|---|---|
| **Windows** | `Cavern-…-windows-setup.exe` | run it; Cavern goes in the Start menu and on the desktop. (Or the `-windows.zip`: unzip, run `Cavern.exe`.) |
| **Mac** | `Cavern-…-macos.dmg` | open it, drag Cavern to Applications. The first time, right-click Cavern → **Open**. |
| **Linux** | `Cavern-…-linux.AppImage` | double-click it (or `chmod +x` it first). |
| **Browser** | `Cavern-…-web.zip` | put it on any web server (no online play in the browser). |

The game isn't signed with a paid certificate yet, so Windows may say *Windows protected your PC*: press
**More info → Run anyway**. Every download has a short *How to play* note.

![menu](docs/menu.png)

## Play from source (macOS / Linux)

```bash
git pull
./run.sh
```

That's all. On first run `run.sh` downloads Godot 4.7.2 into `.tools/4.7.2/` (needs `curl` + `unzip`),
and it re-imports the project automatically whenever a pull changes scripts, shaders, styles or maps.
Nothing is installed system-wide.

- **Windows from source:** double-click `run.bat` (it runs `run.ps1`, which does the same as `run.sh`).
- **Builds:** `./run.sh export [linux|windows|macos|web|all]` builds into `build/`; `tools/packaging/package.sh <tag>`
  turns those into the installers (NSIS for Windows, an AppImage for Linux; the .dmg is made on a Mac by
  `tools/packaging/make_dmg.sh`). The Release workflow does all of it.
- If Cavern crashes, the menu offers to open the log folder next time.

The menus use plain words and big targets (no dropdowns), in a quiet column over a live view of the cave:
- **Play**: pick a cave from a grid of picture tiles (each a real picture of the whole level in its own look), choose 1–4
  split-screen pilots and how many wins it takes, then **Start**. **More levels** adds levels from friends or the community pack
- **Missions**: Flight School (the tutorial) and 8 missions, alone or as two pilots.
- **Play online**: host (same cave picker), join a game listed under *Games near you*, or join a friend by
  typing their invite words (or an address), or get caves from any level server address.
- **Make a level**: the level maker (see below).
- **Rules** and **Records**: game mode and match rules; fastest races and top pilots.
- **Options**: volume / music / sounds, full screen (always drawn at your screen's real resolution), Resolution Full/75%/50% for slower computers, screen shake, graphics Fancy/Fast, no-tearing
  (v-sync), world look, breakable walls, **Change keys** (rebind every pilot; clashes swap) and **♥ Helpers**.

Everything is navigable with mouse, keyboard or gamepad and saved to `user://settings.cfg`. A match starts with a 3-2-1 countdown, ends when a pilot reaches the
score limit (or never, with *No limit*), and shows a results table with **Rematch** / **Menu**.
**Esc** / **Start** pauses (local matches freeze; online play keeps running behind the menu).

![level picker](docs/menu_local.png)

| command | what it does |
|---|---|
| `./run.sh` | menu |
| `./run.sh local 4 crossroads` | straight into a 4-pilot split-screen match |
| `./run.sh demo` | 4 autopilots — flip styles with F1–F5 / Tab |
| `./run.sh host` / `./run.sh join <ip>` | online play, UDP 7777 |
| `./run.sh duo` | host + client windows on one machine (netplay test) |
| `./run.sh maps` | serve `./maps` on :8000 for testing level downloads |
| `./run.sh shots [dir]` | render all 5 styles to PNGs (default `docs/`; uses xvfb on headless Linux) |
| `./run.sh editor` | open in the Godot editor |
| `./run.sh check` | headless smoke test: local match + loopback netplay + gameplay tests, fails on any script error |
| `./run.sh test` | just the gameplay tests (`tests/`: missile guidance/evasion, match flow, sound, power-ups) |

Already have Godot 4.7? `GODOT=/path/to/godot ./run.sh`. Engine flags after `--` (e.g. `--style=umbra`,
`--map=the-shaft`, `--players=3`, `--quality=low`) also work directly: `godot --path . -- --autostart --players=4`.

## Controls

| | turn | thrust | cannon | missile | power-up |
|---|---|---|---|---|---|
| P1 | A / D | W | F | G | S |
| P2 | ← / → | ↑ | / | . | ↓ |
| P3 | J / L | I | ; | ' | K |
| P4 | numpad 4 / 6 | 8 | 0 | . | 5 |

Keys are the defaults; rebind them under **Controls**. Controllers (Xbox, PlayStation, Switch,
Bluetooth or USB) go to pilots in the order they turn on; to choose, press a pilot's button in the **Controllers** row and then
A on that pilot's controller. A controller that switches off pauses the match and gets its pilot back when it reconnects.
Stick/d-pad turn, A or RT thrust, X or RB cannon, B or LB missile, Y or d-pad down power-up, Start pause. Controllers rumble
on hits, crashes and shots (**Rumble** in Options). Each ship has a small health bar floating over it. **F1–F5 / Tab** switch visual style live.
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
  Pads are easy to spot: a lit deck with beacon masts, a column of light in the pad's colour and a
  floating badge with its icon (house, fuel can, bullets, missile).

## Crates and power-ups

Crates lie around every cave, each with its own icon. Fly into one to grab it; it comes back after a while.

- **Ammo crate** — +30 cannon rounds. **Missile crate** — +1 missile. (Left alone if you're already full.)
- **Parachute** — held until you press *power-up*. The canopy opens, you sink gently (about a third
  of free-fall speed), the ship rights itself and any touch-down is harmless. It packs away once you're down.
- **Shield** — held until you press *power-up*. A bubble wraps your ship and blocks all damage for
  **5 seconds** (it flickers just before it pops).

- **Special weapons**, also used with *power-up*: **Mines** (3; dropped behind you, armed after 1 s),
  **Spread shot** (3; a fan of 5 bullets), **Laser** (2; a short charge, then an instant beam that rock
  stops), **Bouncy bomb** (2; 3 s fuse, big blast).
- **"?" crate** — a gamble: a power-up, or 8 s of something silly: backwards steering, a heavy ship,
  floaty flight or a hiccuping engine.

You carry one power-up at a time; the HUD shows it with the key to press, and the shield's timer.

**Ships:** each pilot picks a ship on the level page: **Dart** (fast and light), **Classic**, or **Tank**
(tough and slow).

![shield and parachute](docs/game_powerups.png)

## Game modes and rules

- **Dogfight**: most kills wins. **Teams**: red vs blue, team score; team hits can be switched off.
- **Race**: fly the rings in order, 1/3/5 laps; best lap and best race are saved in **Records**.
- **Cargo**: hover over the pod to hook it, bring it to your home pad; a hit makes you drop it.
- **Rules** changes gravity, air, cannon, missiles and crates.

![race](docs/game_race.png)

## Robot pilots

On the Play or Host page pick 0–3 robot pilots and Easy / Normal / Hard. They fly, shoot, land to refuel
and grab crates like you. They also race, carry cargo and play on teams, use every special weapon
and keep out of lava. Easy is good for little pilots. From the command line:
`./run.sh -- --bots=3 --bot_level=hard`.

## Missions

Pick **MISSIONS** on the title screen. Start with **Flight School** (step-by-step lessons that use your
own keys; Esc → *Skip this step*), then win up to 3 stars in each mission to open the next one: Treasure
Run, Ring Run, Special Delivery, Turret Trouble, Robot Rumble, Chimney Climb, Hold the Vault, Heavy Haul.
Play alone or as two pilots (pilots can't hurt each other). Missions are JSON in `missions/` (format
`cavern-mission/1`); `--mission=<id>` starts one directly.

![missions](docs/menu_missions.png)

## Breakable walls and the cave itself

- **Breakable walls:** blasts dig holes in the rock, so you can open shortcuts or drop a rival's floor.
  Pads, crates and the cave's outer wall never break. Turn it off in Options; some levels keep their walls
  on purpose.
- Some caves have **water** (you float and drift with the current), **wind** (it pushes you along the
  tunnel), **lava** (don't touch it!), **guard turrets** that shoot at everyone, and **gates** that open
  for a few seconds when you shoot their switch.

## Make a level

On the title screen choose **MAKE A LEVEL**. Start from an empty box, solid rock or any level. Dig with
the left mouse button (right fills), put down pads, crates, race rings (numbered; 3 or more make a race), a
cargo pod, water/wind/lava areas, wall turrets and gates with a switch, and choose whether blasts break the
rock. Press **TEST FLY** to try it; pause and pick *Back to the editor* to keep working. **Check** explains
in plain words if a pilot could get stuck. **SAVE** puts it in the level list (marked ✎); **SHARE** copies
it so you can send it to a friend (see below). Gamepad: stick moves, A digs or places, B does the opposite, LB/RB change
tool, Start goes to the menus.

![editor](docs/editor_hazards.png)

## Share levels

- **With a friend:** press **SHARE** in the level maker and paste into any message. Your friend copies it and
  presses **PASTE** under *Play → More levels*. A level file works too: **OPEN FILE**, or drop it on the game window.
- **With everyone:** **SHARE → SEND IT IN** opens the [level form](https://github.com/jondot/cavern/issues/new?template=level.yml).
  Once a maintainer adds the *approved* label, a workflow checks the level with the game's own checks and adds it
  to [community/](community/). Everyone gets it with **GET MORE**.
- Levels you fly online are kept too: the host sends the level, and it stays in your list.

A shared level goes through the same size and safety checks as every download, and never overwrites a newer
copy you already have.

## Helpers (accessibility)

Options → **♥ Helpers**: words size (Normal / Big / Huge), pilot colours (*Easy to tell apart* =
colour-blind safe; every ship also shows its pilot number), gentle flashing, game speed (A bit slower /
Slow), and per-pilot helpers: Stay level, Soft landings, Endless fuel, Aim line, Tap to thrust. Online,
Stay level / Soft landings / Endless fuel / game speed are off so everyone flies the same.

![helpers](docs/game_access.png)

## Languages

Options → Language. Auto follows your computer; the others are English, Español, Deutsch, Français and עברית (Hebrew shows the menus right to left).
Translators: edit `locale/<lang>.po` with Poedit or Weblate. After changing game text, run `python3 tools/gen_pot.py --check` (needs `pip install polib`).

## Minimap

Every pilot has a round, GTA-style radar in the bottom-left of their screen, centred on their ship and
north-up: open cave is light, rock is dark, pads show in their colours, other pilots are dots (or arrows
pinned to the rim when they're out of range), missiles are red, and an **H** on the rim points home.

## Levels

36 built-in caves, all generated by `tools/gen_maps.py` (Shapely): Twin Caverns, The Shaft, Crossroads,
Low-G Arena, Paper Folds, Reactor, Wiggly Worm Burrow, Crystal Racetrack, Beanstalk Tower, Shadow Twins
Maze, Bouncy Moon Park, Zig-Zag Slide, Starry Hourglass, Spider Hub, Cheese Cave, Keyhole Showdown (a
2-pilot duel), and sixteen levels built around one idea each:

| Level | The idea |
|---|---|
| King of the Hill | the only missile depot sits on the summit, a shield perch above it |
| Chimney Race | everyone starts at the bottom; race up twin chimneys to the goodies at the top |
| Parachute Plunge | grab a parachute on the rim and dive into a giant pit under heavy gravity |
| Treasure Vault | four crates and the missiles locked behind one narrow door |
| Figure-Eight Rally | two racing loops; the only fuel is at the crossing |
| Floating Islands | every pad on its own island over a deep drop |
| Thirsty Desert | a long desert with one oasis: the only fuel, and the missiles |
| Pinball Palace | 19 round bumpers on slippery air, prizes balanced on top |
| Heavy Metal Mine | super-heavy gravity: hop from gallery to gallery |
| Space Station Zero | almost no gravity, drifting through boxy rooms |
| Snail Shell | spiral in for the prize, or find the two hidden shortcuts |
| Castle Clash | two castles face off across a valley, plus a sky lane |
| Stalactite Slalom | an up-and-down race lane between rock spikes |
| Sneaky Back Door | a secret tunnel under the main hall from base to base |
| Sniper Alley | one dead-straight alley for long shots, a winding flank cave below |
| Treasure Hunt | the depot holds one missile; the rest hide in crates in secret nooks |
| Flooded Grotto | half the cave is flooded: dive in to sneak around, but the current pushes you along |
| Wind Tunnel | giant fans blow through the long tunnels: ride the wind one way, fight it the other |
| Lava Lake | a glowing lava lake fills the middle: hop across on the rocks |
| Turret Fortress | guard turrets everywhere: shoot the switch to open the gate to the missiles |

Every cave is built from chambers, tunnels and loops, and the generator **checks that it can be flown**:
it shrinks the open space by a ship's clearance (40 px) and fails unless every pad and crate is reachable,
with rock under each pad and crate, no air pocket you can't get to, and at least one loop. It also checks
the race rings, the cargo pod, lava clearance, turret mounts and that every gate switch can be shot.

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
a light post pass, and sound (`audio`: reverb, low-pass, and which music set plays). Optional extras a style can opt into:
glowing rock veins, moss on cave floors and shade under ceilings (`rock.veins`, `rock.moss`, `rock.under`),
and a `props` block that dresses the cave edges with swaying, glowing flora (grass, moss, mushrooms,
light-stalks, crystals, hanging vines and drip strands) plus soft light shafts. Props are cosmetic only,
placed the same way on every machine, kept off pads, crates, turrets, gates and water/lava/wind, and
blown away with the rock when a wall breaks. Luminara uses them all:

| | |
|---|---|
| ![Luminara, twin-caverns](docs/caves_luminara_twin-caverns.png) | ![Luminara, spider-hub](docs/caves_luminara_spider-hub.png) |

Add one by dropping a JSON in `styles/` and listing its id in `App._load_styles()`.

**Each level has its own style.** A map names one with `"style"` (every style is used by at least three
built-in caves). The *World look* option defaults to *Cave's own*; pick a specific look there to force it
on every level. F1–F5 / Tab still
switch live during a match.

## Sound and music

The music is a **playlist** of CC0 tracks played in a shuffled order that changes every lap, each one
crossfading into the next over 5 s, so there's no loop point to notice. Most styles play the **synthwave**
set (8 tracks, about 23 minutes). **Luminara has its own music**: 8 gentle orchestral, harp, piano and
fairy-tale tracks (about 19 minutes). When the look changes (another cave, the World look option, F1–F5),
the music crossfades to the new set over 2.5 s; a look that uses the same set keeps the current track. Every
style has its own room sound: Umbra's reverb is long and dark, Papercraft's is small and dry. Effects are positional. Each split-screen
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
  - A style's `"audio"` block sets the reverb and low-pass.
  - Each folder in `audio/music/` is a music set: every `.ogg` in it joins that set's playlist. A style's
    `"audio": { "music": "luminara" }` picks a set; without it the style plays `synth`.
- **Assets:** all CC0. Effects are Kenney's Sci-Fi and Interface packs; music is from OpenGameArt.
  See [`audio/CREDITS.md`](audio/CREDITS.md).
- **Ship models:** CC0 low-poly spaceships by Quaternius, recoloured per look and pilot.
  See [`models/CREDITS.md`](models/CREDITS.md).

## Libraries / engine services used (nothing hand-rolled)

| Concern | Library |
|---|---|
| Rigid-body physics, CCD, contacts, blast queries | Godot Physics 2D (`RigidBody2D`, `PhysicsDirectSpaceState2D`) — swap to **Rapier** with `tools/install_rapier.sh` |
| Concave terrain collision | `CollisionPolygon2D` (engine convex decomposition) |
| Networking | Godot High-Level Multiplayer over **ENet** (`ENetMultiplayerPeer`, `MultiplayerSpawner`, `MultiplayerSynchronizer`, RPCs) |
| Map download | `HTTPRequest` |
| Map / style data | `JSON` |
| Input, gamepads | `InputMap` |
| Menus, minimap | `Control` / `Theme` / `ButtonGroup`; Cinzel, Frank Ruhl Libre and Heebo (OFL) via `FontVariation`; radar masked with `clip_children` |
| Split-screen | `SubViewport`s sharing one `World3D`, one `Camera3D` each |
| 2.5D rendering | Forward+ (`WorldEnvironment`: glow, fog, volumetric fog, SSAO, SSIL), `StandardMaterial3D`, lights + shadows; GL fallback |
| Terrain meshes | `CSGPolygon3D` extrusion baked to static meshes; `Geometry2D.offset_polygon/offset_polyline` for parallax layers and edge trims |
| Particles, debris | `CPUParticles3D`; debris chunks are `RigidBody2D`s on the play plane |
| Audio | Godot audio: buses with `AudioEffectReverb` / `LowPassFilter` / `HardLimiter`; `AudioStreamPlaylist` for the shuffled, crossfading music; `AudioStreamRandomizer` for varied effects; `AudioStreamPlayer3D` heard by each split-screen viewport |
| Map authoring geometry | Shapely/GEOS (`tools/gen_maps.py`); the editor uses `BitMap.opaque_to_polygons` + `Geometry2D` |
| Breakable walls | `Geometry2D.clip_polygons` on rock chunks, rebuilt `CollisionPolygon2D`s |
| Water, wind, lava | `Area2D` gravity / damping space overrides |
| Robot pilots | `AStarGrid2D` paths over a clearance grid, shape-cast string pulling |
| Cargo pod rope | `PinJoint2D` |
| LAN games list | `PacketPeerUDP` broadcast |

## Multiplayer

Host-authoritative. The host simulates physics; clients send input bits (validated: a peer can only
steer its own ships) and receive ships via `MultiplayerSpawner` + `MultiplayerSynchronizer`. Your own
ship is **predicted** on your machine, so it reacts at once, and is softly corrected to the host;
other ships are drawn 100 ms in the past from a snapshot buffer, so they move smoothly. Projectiles are spawned by RPC and simulated cosmetically on clients; the host decides
hits. The host **streams the map JSON to joining clients**, who cache it — a client never needs the map
in advance. Each client can bring 1–2 local pilots, the host up to 4. Default port 7777/UDP.

Games on your network show up on the Online page under **Games near you**; press one to join.

**Across the internet, by invite.** When you host, the game shows three invite words (like
`grape-otter-lunch`, also copied to your clipboard); friends type them into the join box. No router
settings: the add-on in `native/` (Rust, [iroh](https://iroh.computer)) connects the two computers
directly when it can, and through a public relay when it can't, carrying the same game traffic.
The in-game menu shows them again. The words come from the [EFF short word list](https://www.eff.org/dice)
(CC BY 3.0 US), and both sides turn them into the same key, so no server of ours is involved. Building from source needs Rust for this:
`./run.sh native`. Without it the game still runs, and online play is by address (port forwarding of
UDP 7777, or Tailscale / ZeroTier so *Games near you* works).

How well it's tested: `./run.sh check` plays real host/client games over loopback on one machine, including
through a relay that adds ~130 ms of lag and jitter, finds the game through the LAN broadcast, and joins
by invite through iroh. Joining by invite has worked between two programs on one cloud machine, both
directly and forced through the relay; not yet between two homes.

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
  "crates": [ { "pos": [1400, 1005], "kind": "shield", "respawn": 20 } ],  // optional pick-ups
              // pos = bottom centre, resting on rock
              // kind: parachute | shield | ammo | missiles | mines | spread | laser | bomb | mystery
  "checkpoints": [ { "pos": [x, y], "radius": 90 } ],  // optional race rings, in order
  "pod": { "pos": [x, y] },                          // optional cargo pod spot (bottom centre)
  "modes": ["dogfight", "teams", "race", "cargo"],   // optional: modes this map supports
  "destructible": true,                              // optional: false keeps every wall
  "unbreakable": [ [x0, y0, ...] ],                  // optional rock that blasts never carve
  "zones":   [ { "kind": "water|wind|lava", "polygon": [ ... ], "flow": [fx, fy] } ],  // optional
  "turrets": [ { "pos": [x, y], "angle": 90, "range": 550 } ],                       // optional
  "gates":   [ { "a": [x, y], "b": [x, y], "switch": [x, y], "open_time": 7 } ],     // optional
  "solids": [ [x0, y0, x1, y1, ...], ... ],   // hole-free rock polygons (collision + fill)
  "edges":  [ { "closed": true, "points": [ ... ] } ]  // outline polylines (drawn, not simulated)
}
```

| Paper Folds (Papercraft) | Reactor (Steel Abyss) |
|---|---|
| ![Paper Folds](docs/level_paper-folds.png) | ![Reactor](docs/level_reactor.png) |

- Built-in maps (36): `maps/index.json`. Downloaded maps land in `user://maps`; a map replaces one with
  the same `id` only if its `version` is higher, so bump `version` when you change a map.
- Maps without ammo / missile pads still work: home and fuel pads then hand out both, unlimited.
- **Fetch maps** in the menu points at any `index.json` (`{"maps":[{"file":"x.json"}]}`, files relative to it).
  Try it: `cd maps && python3 -m http.server 8000`, then FETCH MAPS with the default URL.
- `tools/gen_maps.py` carves caves with Shapely and regenerates the built-ins; the in-game level maker
  emits the same JSON.
- Maps are untrusted: `App.validate_map` + `scripts/map_limits.gd` cap file size, sizes, counts and numbers.

## Contributing

See [docs/DEVELOPING.md](docs/DEVELOPING.md) for the architecture, map format, tests and known gotchas.
Run `./run.sh check` before sending a change.

## Not done yet

- An internet lobby / NAT traversal (needs a service: Steam, EOS or WebRTC with a relay).
- Rapier physics (`tools/install_rapier.sh` downloads v0.36.0 but has not been run with the game).
- Crash reports to a server (not wired in yet; the game keeps local logs instead).

## Licence

The code is MIT (see `LICENSE`). Fonts, music, sounds and models keep their own licences: `fonts/`, `audio/CREDITS.md`.

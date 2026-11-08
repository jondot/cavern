# Model credits

Everything here is **CC0 / public domain**. Credit isn't required, but it's given anyway.

## Ships (`models/ships/*.glb`)

From **LowPoly Spaceships** by **Quaternius** (quaternius.com), downloaded 2026-11-08 from
https://quaternius.itch.io/lowpoly-spaceships (file "Spaceship Pack - Jan 2018.zip").
Licence: CC0 1.0 Universal, https://creativecommons.org/publicdomain/zero/1.0/ (stated on the itch.io page).

| File | Original | Used for |
|---|---|---|
| `ships/dart.glb` | `FBX/Spaceship.fbx` | Dart hull |
| `ships/classic.glb` | `FBX/Spaceship4.fbx` | Classic hull |
| `ships/tank.glb` | `FBX/Spaceship5.fbx` | Tank hull |

Changes: the FBX files were imported by Godot 4.7 (ufbx) and written out unchanged as binary glTF with
`GLTFDocument`. Geometry and material names (`White`, `Black`, `Orange`) are as authored; the game
recolours them per style and pilot (`ship.models` / `ship.model_parts` in `styles/*.json`).

# Audio credits

Everything here is **CC0 / public domain**. Credit isn't required, but it's given anyway.

## Music: synthwave playlist (`audio/music/synth-*.ogg`)

Every `.ogg` in `audio/music/` is played as one shuffled, crossfading playlist (`scripts/sound.gd`).

All CC0 1.0 Universal (public domain dedication), https://creativecommons.org/publicdomain/zero/1.0/ ,
as stated on each OpenGameArt page (downloaded 2026-11-07). Changes for every track: leading/trailing
silence trimmed (below −60 dBFS), loudness-normalised to −16 LUFS integrated (two-pass ffmpeg `loudnorm`,
linear, true peak ≤ −1.5 dBTP before encoding), metadata stripped, re-encoded to Ogg Vorbis q5, 44.1 kHz
stereo. No edits to the music itself.

| File | Title | Author | Source | License |
|---|---|---|---|---|
| `synth-ganymede.ogg` | Ganymede | congusbongus | https://opengameart.org/content/ganymede | CC0 |
| `synth-midnight-drive.ogg` | Midnight Drive | congusbongus | https://opengameart.org/content/midnight-drive | CC0 |
| `synth-arion.ogg` | Arion | congusbongus | https://opengameart.org/content/arion | CC0 |
| `synth-slampe.ogg` | Slampe - Synthwave House | Fupi | https://opengameart.org/content/slampe-synthwave-house | CC0 |
| `synth-aerobics.ogg` | Aerobics Synth Wave | Pro Sensory | https://opengameart.org/content/aerobics-synth-wave | CC0 |
| `synth-space-adventure.ogg` | Space Adventure | MintoDog | https://opengameart.org/content/space-adventure | CC0 |
| `synth-space-synth-wave.ogg` | Space Synth Wave | Pro Sensory | https://opengameart.org/content/space-synth-wave | CC0 |
| `synth-lost-in-the-snow.ogg` | Lost in the Snow Wave | hatmix | https://opengameart.org/content/lost-in-the-snow-wave | CC0 |

## Sound effects (`audio/sfx/`, mapped to game events in `audio/sfx.json`)

- **Sci-Fi Sounds** by Kenney (www.kenney.nl), CC0: lasers, engines, thrusters, explosions, metal
  impacts, force field, doors. See `sfx/LICENSE-kenney-scifi.txt`.
- **Interface Sounds** by Kenney (www.kenney.nl), CC0: clicks, selects, confirmations, error, back,
  minimise/maximise. See `sfx/LICENSE-kenney-interface.txt`.

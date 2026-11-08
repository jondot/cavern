# Audio credits

Everything here is **CC0 / public domain**. Credit isn't required, but it's given anyway.

## Music

Each folder in `audio/music/` is a music set: its `.ogg` files play as one shuffled, crossfading
playlist (`scripts/sound.gd`). A style picks its set with `"audio": { "music": "<folder>" }`; styles
without one play `synth`.

### Synthwave set (`audio/music/synth/`, the default)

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

### Luminara set (`audio/music/luminara/`, played by the Luminara style)

Gentle orchestral / harp / piano / fairy-tale tracks for the spirit-forest look. All CC0 1.0 Universal,
as stated on each OpenGameArt page (downloaded 2026-11-08). Same processing as above: silence below
−60 dBFS trimmed, two-pass `loudnorm` to −16 LUFS integrated, linear, true peak ≤ −1.5 dBTP before
encoding, metadata stripped, Ogg Vorbis q5, 44.1 kHz stereo. Two exceptions, because linear gain to
−16 LUFS would have pushed their peaks over the ceiling: *Meadow Thoughts* got plain linear gain up to
the −1.5 dBTP ceiling (−16.2 LUFS), and *Lush, Mossy Grotto* (quiet with sharp peaks) went through
`loudnorm`'s dynamic mode. No edits to the music itself.

| File | Title | Author | Source | License |
|---|---|---|---|---|
| `lum-fantasy-orchestral-theme.ogg` | Fantasy Orchestral Theme | Joth | https://opengameart.org/content/fantasy-orchestral-theme | CC0 |
| `lum-fairy-adventure.ogg` | Fairy Adventure | MintoDog | https://opengameart.org/content/fairy-adventure | CC0 |
| `lum-fort-fairy.ogg` | Fort Fairy | iamoneabe | https://opengameart.org/content/fort-fairy | CC0 |
| `lum-lush-mossy-grotto.ogg` | Lush, Mossy Grotto | Tarush Singhal | https://opengameart.org/content/lush-mossy-grotto | CC0 |
| `lum-first-light-particles.ogg` | First Light Particles | Yoiyami | https://opengameart.org/content/first-light-particles-%E2%80%93-cc0-atmospheric-pianoambient-track | CC0 |
| `lum-meadow-thoughts.ogg` | Meadow Thoughts | Écrivain | https://opengameart.org/content/meadow-thoughts | CC0 |
| `lum-magical-kingdom.ogg` | Magical Kingdom intro | Tarush Singhal | https://opengameart.org/content/magical-kingdom-intro | CC0 |
| `lum-new-sunrise.ogg` | New Sunrise | nene | https://opengameart.org/content/new-sunrise | CC0 |

## Sound effects (`audio/sfx/`, mapped to game events in `audio/sfx.json`)

- **Sci-Fi Sounds** by Kenney (www.kenney.nl), CC0: lasers, engines, thrusters, explosions, metal
  impacts, force field, doors. See `sfx/LICENSE-kenney-scifi.txt`.
- **Interface Sounds** by Kenney (www.kenney.nl), CC0: clicks, selects, confirmations, error, back,
  minimise/maximise. See `sfx/LICENSE-kenney-interface.txt`.

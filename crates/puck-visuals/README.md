# puck-visuals: standalone terminal visualisers

Three small full-screen terminal programs for the app launcher in PhaseShift's terminal
tile. They are pieces of Cybercenter
(https://github.com/masterhej/cybercenter) turned into programs of their own.
Cybercenter itself is **not** installed or needed.

| Program | What it shows | Data |
|---|---|---|
| `puck-flights` | Live aircraft on a world map | OpenSky, else adsb.lol (free, no account), about every 15 minutes |
| `puck-satellites` | Satellites moving over the Earth | CelesTrak orbit data every 6 hours; positions worked out locally every second |
| `puck-ambient` | Plasma, starfield, Matrix rain, 3D wireframes | None; no network |

All three run until q, Esc or Ctrl+C, and Space pauses. Each draws a name line at the
top, with the data's state and the time, and a keys line at the bottom. `--help` lists
each program's options. The shared options are:
- `--demo` shows made-up data and fetches nothing;
- `--ascii` draws plain characters only;
- `--fps N` sets the frame rate (1 to 60).

- **puck-flights** `[--near LAT,LON]`: `--near` makes adsb.lol, the second source,
  look around that place. Keys:
  - ←/→ next aircraft
  - +/- zoom
  - m map style
  - v list
  - t back to touring
- **puck-satellites** `[--near LAT,LON] [--only NAMES]`:
  - `--near` turns on the radar of passes over that place;
  - `--only ISS,HUBBLE` keeps just those satellites (names or catalogue numbers).
  
  Keys are as for flights; v cycles map, radar and list.
- **puck-ambient** `[plasma|starfield|matrix|wireframe]`. Keys:
  - Tab next picture
  - ←/→ style, or 3D model
  - t reshuffle
  - wireframe only: ↑/↓ turn, +/- zoom

No place is set by default. Puck sends no location unless `--near` is given.

## Where things are

- `src/bin/`: the three programs. Each one is short: it takes data, handles keys and
  calls the copied view.
- `src/app.rs`: the terminal loop they share:
  - entering and leaving full screen, putting the terminal back even after a crash;
  - frame pacing;
  - the name and keys lines.
- `src/providers/`: the background download for flights and satellites, one thread
  per program. It retries with growing pauses after a failure. With
  `PUCK_VISUALS_LOG=FILE` set, each request's outcome is written to FILE.
- `src/boards.rs`: Cybercenter's flight and satellite views, picked out of its
  `scenes.rs`.
- `src/scenes.rs`: the cut-down settings the copied views read (`SceneState`).
- Everything else in `src/` (`holo/`, `maps*`, `plasma.rs`, `starfield.rs`,
  `matrix.rs`, `mesh.rs`, `sat_card.rs`, …): Cybercenter's drawing engine and views.
- `assets/`: Cybercenter's coastline and border outlines.

## Licence and origin

The copied files come from Cybercenter commit `6ac7154`. They are under the Mozilla
Public License 2.0 (`LICENSE`), with Cybercenter's `NOTICE`. MPL-2.0 applies file by
file: these files keep it, and the rest of Puck is unaffected. Every file in `src/`
starts with the licence notice and says where it came from and what Puck changed.
Puck's changes:
- removed what these programs do not use: Cybercenter's settings, audio, computer
  load, other channels and dashboard;
- changed the download code to one feed per program;
- removed the type, country and launch date from the satellite cards. They looked
  like facts, but most were made up from the catalogue number.

## Checks

- `cargo test -p puck-visuals`:
  - Cybercenter's own tests for the copied parts;
  - the shared options and clock;
  - `tests/render_speed.rs`, which draws 4,000 aircraft at tile size and must stay
    fast.
- `tests/alacritty_check.py PUCK_CAPTURE OUT_DIR NAME SECONDS PROGRAM [ARGS]`:
  - runs a program in a real Alacritty inside a private, headless Umbriel, first at
    tile size (380×520), then larger;
  - checks that it keeps running, and takes screenshots.
  
  OUT_DIR must be a short path, such as `/tmp/x`: Wayland socket paths are
  limited to 108 characters.
  
  Not checked: sharp (Kitty-protocol) graphics, because Alacritty uses the
  character fallback; and how the programs behave over many hours.

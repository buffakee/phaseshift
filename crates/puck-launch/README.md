# puck-launch — the app launcher in PhaseShift's terminal tile

When PhaseShift opens its terminal tile, the tile's Alacritty now shows a short menu of
terminal apps instead of a bare shell:

    Apps

    1 Shell
      Your usual terminal
    2 opencode
      AI coding assistant
    3 Flight tracker
      Live aircraft on a world map
    4 Satellite tracker
      Satellites moving over the Earth
    5 Ambient
      Plasma, stars, Matrix rain, 3D shapes
    6 Night sky · not installed
      Live planetarium (astroterm)
    …  (20 apps in all; the list scrolls)

    ↑↓ choose · Enter open · e edit list · q quit

Choosing one runs it in the same terminal. When it ends, the menu comes back with a line
saying how it ended. An app that fails within five seconds keeps its own message on
screen until Enter, so its reason can be read.

## Adding apps

Press `e` in the menu (or open `~/.config/puck/launcher.toml` in any editor). The file
explains itself; each app is:

    [[app]]
    name = "System monitor"
    description = "btop"
    command = ["btop"]

Add `wait = true` to an app that prints something and stops (like `fastfetch`), so
what it showed stays on screen until Enter.

The starting list also suggests 15 well-known terminal apps, such as
astroterm, cbonsai, asciiquarium, cava, yazi and lazygit. Each one is greyed out
until it is installed, normally with `sudo dnf install NAME`, where NAME is the first
word of its `command`.

The menu notices a saved change within a second. An app whose program is not installed
is shown greyed out. A file with a mistake is not used; the menu shows the starting list
and says what is wrong.

## Keys

| Key | Does |
|---|---|
| ↑ ↓ (or k j, Tab) | choose |
| Enter, or 1–9 | open |
| e | edit the list |
| r | read the list again |
| q, Ctrl+C | close the launcher (the tile then offers "Open the terminal") |

Esc does nothing here on purpose. While an app runs, Ctrl+C and Ctrl+Z go to the app,
not the launcher. Ctrl+Z cannot put an app in the background here, so the app simply
carries on.

## Source

- `src/lib.rs`: the list: reading, checking, `~/` and `$PUCK_CONFIG/` in commands,
  finding programs. Programs are looked for in the launcher's own folder first, so
  Puck's own programs (`puck-flights` and the others, installed beside it) need no
  PATH change; then on PATH.
- `src/view.rs`: what each key does and how the menu is drawn. It uses the terminal's
  own colours.
- `src/main.rs`: the terminal itself; runs the chosen app and waits for it.
- `apps/launcher.toml`: the starting list (also written out on the first `e`).

How it is started: `scripts/puck-live.py` gives the service
`--terminal-command "alacritty --class puck.terminal -e …/puck-launch"` when
`puck-launch` is built. `crates/puck-umbriel/src/dock.rs` puts Puck's look options
(opacity, text size) before `-e`.

## Checks

    cargo test -p puck-launch
    python3 -I crates/puck-launch/tests/pty_check.py target/debug/puck-launch
    python3 -I crates/puck-launch/tests/alacritty_check.py target/debug/puck-launch \
        target/release/puck-capture SHORT_OUT_DIR [--flights [--live]]

- `pty_check.py` sends real key presses to the real launcher through a pseudo-terminal,
  with a private HOME and small synthetic apps.
- `alacritty_check.py` uses a real Alacritty in a private headless Umbriel. With
  `--flights` it also opens the Flight tracker from the menu, ends it, and checks that
  the menu comes back. OUT_DIR must be a short path (Wayland's 108-character socket
  limit). The screenshots are in `tests/alacritty/`.
- `ui/tests/host_check.py` also checks that PhaseShift's docked terminal runs the
  launcher.

## The visualisers

Flight tracker, Satellite tracker and Ambient are Puck's own programs, in
`crates/puck-visuals`. They are built from parts of Cybercenter
(https://github.com/masterhej/cybercenter); Cybercenter itself is not installed. See
`crates/puck-visuals/README.md`.

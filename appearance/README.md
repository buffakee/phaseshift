# Puck's colours and style

Puck takes its colours from files, so the desktop (normally Noctalia) can change
them while Puck runs. Style settings are kept separately, so a colour change never
undoes them.

| File | Written by | What it holds |
|---|---|---|
| `$XDG_STATE_HOME/puck/appearance.json` | Noctalia, through Puck's template | Colours (28 roles) and light/dark mode |
| `$XDG_CONFIG_HOME/puck/style.json` | Puck Settings → Appearance, or you | Font, text size, corners, borders, transparency, gaps, theme choice |

`XDG_STATE_HOME` is normally `~/.local/state`, and `XDG_CONFIG_HOME` normally
`~/.config`. Puck watches both files and applies changes straight away.

## Where colours come from

In this order:

1. `~/.local/state/puck/appearance.json`, if it exists. It wins over everything,
   including the System theme;
2. with the **System** theme chosen in Settings: your GTK theme's colours;
3. an older 21-colour palette at `~/.local/state/noctalia/application-themes/palette.json`,
   if a Noctalia template of yours writes one;
4. otherwise Noctalia's built-in default palette, bundled with Puck
   (`defaults/`, generated into `ui/NoctaliaDefaults.js`).

A broken, incomplete or oversized file is refused and the last good colours stay.

## Following Noctalia's colour scheme

Noctalia writes `appearance.json` for Puck through a template. To set that up, after
installing Puck (`scripts/install.py` copies the template to `~/.local/lib/puck`):

```bash
cp appearance/noctalia/registration.toml ~/.config/noctalia/puck.toml
```

That file registers [`noctalia/puck.json`](noctalia/puck.json) as one of your Noctalia
templates:

```toml
[theme.templates.user.puck]
input_path = "~/.local/lib/puck/appearance/noctalia/puck.json"
output_path = "$XDG_STATE_HOME/puck/appearance.json"
```

Tested with Noctalia 5.7.0: it is listed as a user template, and rendering it
writes all 28 colours. Without it, Puck shows Noctalia's default palette, or your
GTK colours with the System theme. To stop following Noctalia, delete
`~/.config/noctalia/puck.toml` and `~/.local/state/puck/appearance.json`.

## Colour file format

```json
{
  "version": 1,
  "enabled": true,
  "mode": "dark",
  "source": "noctalia",
  "colors": { "primary": "#7aa2f7", "...": "..." },
  "status": { "success": "#9ece6a", "warning": "#e0af68" }
}
```

- `version`: 1. Other versions are refused.
- `enabled`: `false` means "use Noctalia's default palette for this mode"; `colors`
  may then be left out. With `true`, `colors` must hold all 28 roles listed in
  [`noctalia/puck.json`](noctalia/puck.json), each `#RRGGBB`. They are Noctalia's own
  colour role names.
- `mode`: `dark` or `light`.
- `status` (optional): `success` and `warning` colours.
- `source`: a description only; never run or opened.
- Unknown extra fields and roles are ignored. Files over 64 KiB are refused.

Colours are opaque; transparency comes from the style file.

## Style file format

Start from [`style.example.json`](style.example.json). `version` is required; every
other key is optional, and a missing key uses its default. Unknown keys are refused, to
catch misspellings. Puck Settings' Appearance tab writes this file, changing only the
keys you set. It won't overwrite a file it can't read: fix or remove it by hand.

| Key | Default | Values | Effect |
|---|---|---|---|
| `font_family` | desktop font | text | Font for all tiles |
| `text_scale` | 1 | 0.5–2 | Text size |
| `control_radius_scale` | 1 | 0–3 | Roundness of buttons and controls |
| `card_radius` | 0 | 0–64 px | Tile corner roundness |
| `border_width` | 1 | 0–6 px | Tile outline width |
| `background_opacity` | 0 | 0–1 | PhaseShift's background (0: the workspace shows around the tiles) |
| `card_opacity` | 0.85 | 0–1 | Tile background |
| `terminal_font_size` | Alacritty's own | 4–72 points | Docked terminal text size (from its next start) |
| `tile_gap` | 6 | 0–32 px | Space between tiles |
| `outer_margin` | 6 | 0–64 px | Space between tiles and the screen edge |
| `theme` | `default` | `default` or `system` | Colours from Noctalia, or from your GTK theme |

An invalid value refuses the whole update and keeps the current style. Removing the
file restores the defaults. Nothing in either file can run a command.

## Bundled defaults

`defaults/dark.json` and `defaults/light.json` are Noctalia's built-in "Noctalia"
palette, so Puck has colours even without Noctalia. To regenerate them from
Noctalia's source code (needs a C++ compiler):

```bash
python3 appearance/generate-defaults.py --source /path/to/noctalia --output /tmp/puck-defaults
python3 scripts/qml-defaults.py
```

`generate-defaults.py --check --output appearance/defaults` compares without
writing. `qml-defaults.py` regenerates `ui/NoctaliaDefaults.js`; `--check` reports
whether it is out of date. Noctalia's MIT licence is in `LICENSE.noctalia`.

# Puck

A desktop of small, movable tiles (notes, to-do, clipboard history, a terminal, a
mini browser, calendar, media controls and more) that you summon over your Wayland
desktop with one key, like a scratchpad. The full-screen board is called
**PhaseShift**. Windows you don't need right now can be **parked** on it: they
leave your workspaces but keep running, shown as live previews you can click to bring back.

Puck uses your desktop's colours, fonts and icons. Today it runs on the
[Umbriel](https://github.com/noctalia-dev/umbriel) Wayland compositor with the
[Noctalia](https://github.com/noctalia-dev/noctalia) shell.

> **Status: early.** Puck is used daily, but on one machine only (Fedora 45,
> Umbriel 1.0, Noctalia, Quickshell 0.2.1). Expect rough edges, and read
> [How this was made](#how-this-was-made) before you run it.

![Puck in use: summoning PhaseShift, writing a note, parking a window and bringing it back](docs/media/demo.gif)

_Everything in these images is made-up demo content, recorded on a private
headless test desktop by [`scripts/demo/make_media.py`](scripts/demo/make_media.py)._

## What's on the board

![PhaseShift with the default layout and Noctalia's colours](docs/media/01-phaseshift-noctalia.png)

| Tile | What it does |
|---|---|
| **Notes** | Sticky notes: plain Markdown files, saved as you type; pin the ones you want to keep in view |
| **To-do** | One Markdown checklist (`todo.md`) |
| **Clipboard** | Clipboard history, saved encrypted with the key in your keyring; password-manager copies kept only briefly |
| **Parked windows** | Live previews of parked windows; click to bring one back, Alt+click to use it over PhaseShift |
| **Terminal** | A real Alacritty window docked into its tile |
| **Mini browser** | A Chromium app window in its own profile, docked into its tile |
| **Calendar** | Upcoming events from iCal addresses you add (read-only) |
| **Notifications** | Recent desktop notifications |
| **Now playing** | Media controls for the active player, with a waveform like Noctalia's bar |
| **Focus timer** | A Pomodoro timer that survives restarts |
| **System** | Wi-Fi, Bluetooth, brightness, audio, night light, Do Not Disturb, power profile, caffeine, power menu; CPU, memory, disk and temperature gauges |
| **Calculator**, **Clock**, **File shelf** | A typed calculator; date and time; a shelf to drop files on and drag them off again |

Every tile is a module. Add, remove, move and resize them in **Puck Settings**,
and place most of them more than once.

## Layouts

Your layout is stored as fractions of the screen, so it fits any monitor.

| Calm | Workbench | On a 1366×768 laptop |
|---|---|---|
| ![A calm layout with few tiles](docs/media/04-layout-calm.png) | ![A workbench layout with terminal and browser](docs/media/04-layout-workbench.png) | ![The default layout on a small screen](docs/media/04-layout-laptop.png) |

## Themes

Puck follows your Noctalia colour scheme and changes with it. This takes one extra
step after installing (see [Install](#install)). These are colour schemes that come
with Noctalia:

| Tokyo Night | Catppuccin | Gruvbox |
|---|---|---|
| ![Tokyo Night](docs/media/02-theme-tokyo-night.png) | ![Catppuccin](docs/media/02-theme-catppuccin.png) | ![Gruvbox](docs/media/02-theme-gruvbox.png) |
| **Nord Aurora** | **Everforest** | **Kanagawa** |
| ![Nord Aurora](docs/media/02-theme-nord-aurora.png) | ![Everforest](docs/media/02-theme-everforest.png) | ![Kanagawa](docs/media/02-theme-kanagawa.png) |

Puck can also take its colours from your GTK theme, and tile gaps, corner
roundness, transparency and the terminal's text size can be changed in Settings.

## Puck Settings

| Layout | Appearance |
|---|---|
| ![Settings: arranging tiles](docs/media/03-settings-layout.png) | ![Settings: theme and style](docs/media/03-settings-appearance.png) |
| **Keys** | **General** |
| ![Settings: Puck's keys](docs/media/03-settings-keys.png) | ![Settings: start at login and other options](docs/media/03-settings-general.png) |

## Requirements

Puck works only where all of these are present:

- **Umbriel 1.0 or later.** Summoning, parking and docking use Umbriel's named
  scratchpads and IPC. Other compositors are not supported yet.
- **Quickshell 0.2** (the interface) and **Noctalia** (colours, icon font, system
  controls). Noctalia's icon font is read from `/usr/share/noctalia/assets`.
- **Rust 1.89 or later** with Cargo, to build the service.
- **Python 3.11 or later** and **systemd** (user services), for installing and launching.
- For some tiles: Alacritty (terminal), Chromium (mini browser), PipeWire's
  `pw-record` (waveform), `curl` (calendar, site icons), a Secret Service keyring
  such as GNOME Keyring (saved clipboard history).

It has been tested only on Fedora 45 (x86_64). Other distributions with the same
pieces should work, but nobody has checked yet.

## Install

```bash
git clone https://github.com/buffakee/phaseshift.git puck
cd puck
python3 scripts/install.py
python3 deploy/umbriel/puck-config.py preview
python3 deploy/umbriel/puck-config.py apply
cp appearance/noctalia/registration.toml ~/.config/noctalia/puck.toml
```

1. `install.py` builds Puck and installs it in your home folder
   (`~/.local/lib/puck`). It also adds a systemd user service, so Puck starts at
   login in Umbriel sessions, and a "Puck Settings" launcher entry. No root access
   is needed and no system packages are changed.
2. `puck-config.py preview` shows the exact change to your Umbriel configuration
   without making it. `apply` then backs up your `config.toml`, adds Puck's
   `puck.toml` (scratchpads, window rules, keys) and reloads Umbriel.

3. The last line registers Puck's colour template with Noctalia, so PhaseShift
   follows your colour scheme ([appearance/README.md](appearance/README.md)). Without it
   Puck uses Noctalia's default colours.

The full guide, including what changes in your Umbriel config and why, is in
[deploy/umbriel/README.md](deploy/umbriel/README.md).

### Default keys

| Key | Action |
|---|---|
| **Alt+E** | Show or hide PhaseShift |
| **Alt+Shift+E** | Park the focused window |
| **Mod+Ctrl+E** | Bring every parked window back (works even if Puck is not running) |
| **Ctrl+Comma** (on PhaseShift) | Open Puck Settings |

Change them in Puck Settings → Keys. Keys you already use are refused.

### Uninstall

```bash
python3 scripts/install.py uninstall
python3 deploy/umbriel/puck-config.py undo
```

The first command stops Puck and removes the installed copy; the second puts your
Umbriel configuration back from the backup.

Delete `~/.config/noctalia/puck.toml` too if you added it. Your notes and settings
(`~/.local/share/puck`, `~/.config/puck`) are kept; delete them yourself if you
want them gone.

## Your data

Notes are plain `.md` files in `~/.local/share/puck/notes/`. Nothing is sent
anywhere, except what you ask for: the calendar fetches the addresses you add,
the mini browser loads the pages you open, and clipboard links fetch their site's
icon (turn this off with `PUCK_SITE_ICONS=0`). The clipboard history is
stored encrypted (XChaCha20-Poly1305), with its key in your desktop keyring.

## How this was made

**Puck was written almost entirely by an AI coding assistant.** Its owner is not a
programmer: they designed Puck, decided how it should behave, and tested it on
their own desktop. Anthropic's Claude, working in Claude Code, wrote nearly all
of the code, tests and documentation under their direction.

What that means for you:

- **The code has not been reviewed line by line by an experienced human
  developer.** Treat it as you would any young project from an unknown author.
- **Testing is automated, not just visual.** There are Rust unit and integration
  tests, offscreen Qt tests for each tile, and end-to-end checks. These run the real
  service and interface in a private, invisible (headless) Umbriel session with
  made-up data, so they never touch a real desktop. See
  [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).
- **It has been used daily on one machine only.** That is the extent of real-world
  testing.
- The public history starts fresh. The private development history contains
  personal notes and isn't published.

Details are in [AI_USE.md](AI_USE.md). Bug reports and reviews are very welcome.

## Documentation

| Document | What's in it |
|---|---|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | How the pieces fit together |
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | The interface ↔ service protocol |
| [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) | Building, running and testing; source map |
| [deploy/umbriel/README.md](deploy/umbriel/README.md) | Setting Puck up on Umbriel, and undoing it |
| [appearance/README.md](appearance/README.md) | Colour and style files |
| [CONTRIBUTING.md](CONTRIBUTING.md) | How to contribute |
| [AGENTS.md](AGENTS.md) | Instructions for AI coding agents working on this repository |

## Licence

Puck is free software under the GNU General Public License, version 3 only
(`GPL-3.0-only`); see [LICENSE](LICENSE). Some colour-palette data and icon names
come from Noctalia (MIT License); see [NOTICE](NOTICE).

Puck is an independent project, not affiliated with Umbriel, Noctalia or Anthropic.

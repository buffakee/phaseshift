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

![Puck in use: summoning PhaseShift, using a parked window over it with Alt+click, bringing one back and parking it again](docs/media/demo.gif)

_Everything in these images is made-up demo content, recorded on a private
headless test desktop by [`scripts/demo/make_media.py`](scripts/demo/make_media.py). The mini
browser shows real home pages (GitHub, YouTube, Google) as they were on the day of
recording, not signed in; they belong to their owners._

## What's on the board

![PhaseShift with the default layout and Noctalia's colours](docs/media/01-phaseshift-noctalia.png)

| Tile | What it does |
|---|---|
| **Notes** | Sticky notes: plain Markdown files, saved as you type; pin the ones you want to keep in view |
| **To-do** | One Markdown checklist (`todo.md`) |
| **Clipboard** | Clipboard history, saved encrypted with the key in your keyring; password-manager copies kept only briefly |
| **Parked windows** | Live previews of parked windows; click to bring one back, Alt+click to use it over PhaseShift |
| **Terminal** | A real Alacritty window docked into its tile, opening on a menu of terminal apps |
| **Mini browser** | A Chromium app window in its own profile, docked into its tile |
| **Calendar** | Upcoming events from iCal addresses you add (read-only) |
| **Notifications** | Recent desktop notifications |
| **Now playing** | Media controls for the active player, with a waveform like Noctalia's bar |
| **Focus timer** | A Pomodoro timer that survives restarts |
| **System** | Wi-Fi, Bluetooth, brightness, audio, night light, Do Not Disturb, power profile, caffeine, power menu; CPU, memory, disk and temperature gauges |
| **Calculator**, **Clock**, **File shelf** | A typed calculator; date and time; a shelf to drop files on and drag them off again |

Every tile is a module. Add, remove, move and resize them in **Puck Settings**,
and place most of them more than once.

## Parking, and quick use with Alt+click

**Park** a window (Alt+Shift+E) and it leaves your workspaces but keeps running, with
nothing closed and no work lost. It waits on PhaseShift as a live preview. From there:

- **Click** it to bring it back to the workspace you came from.
- **Alt+click** it for **quick use**: the window opens large over PhaseShift, with the
  keyboard, so you can check something, type a line or copy a value. It's the real
  app, not a picture. **Click beside it**, or press **Escape**, and it goes straight
  back among the parked windows. Hide PhaseShift instead and it hides too, open where you left it next time.

![Quick use: a parked text editor opened over PhaseShift with Alt+click, a line being typed into it](docs/media/05-quick-use.png)

If anything ever goes wrong, **Mod+Ctrl+E** brings every parked window back, even
when Puck isn't running.

## Terminal apps

The terminal tile opens on a short menu of terminal apps: your shell, opencode, a
flight tracker, a satellite tracker, ambient visuals, a bonsai tree, lazygit, yazi and
more (20 to start with). Pick one with the arrow keys and Enter; when it ends, the menu
comes back. Apps that aren't installed are shown greyed out. Press `e` to edit the
list (`~/.config/puck/launcher.toml`).

| The menu | opencode | Flight tracker | Satellite tracker |
|---|---|---|---|
| ![The launcher's menu in the terminal tile](docs/media/06-app-menu.png) | ![opencode](docs/media/06-app-opencode.png) | ![Flight tracker, demo mode](docs/media/06-app-flights.png) | ![Satellite tracker, demo mode](docs/media/06-app-satellites.png) |
| **Ambient** | **Bonsai** (cbonsai) | **Git** (lazygit) | **Files** (yazi) |
| ![Ambient visuals](docs/media/06-app-ambient.png) | ![Bonsai](docs/media/06-app-bonsai.png) | ![lazygit on a made-up project](docs/media/06-app-lazygit.png) | ![yazi on made-up files](docs/media/06-app-yazi.png) |

The flight tracker, satellite tracker and ambient visuals are Puck's own small
programs (`puck-flights`, `puck-satellites`, `puck-ambient`), built from parts of
[Cybercenter](https://github.com/masterhej/cybercenter). In these images they run in
their `--demo` mode with made-up aircraft and orbits, and lazygit and yazi show made-up
files. Each close-up is the terminal tile, cut from a full-screen image on this page.

## Layouts

Your layout is stored as fractions of the screen, so it fits any monitor.

| Calm | Workbench | On a 1366×768 laptop |
|---|---|---|
| ![A calm layout with few tiles](docs/media/04-layout-calm.png) | ![A workbench layout with terminal and browser](docs/media/04-layout-workbench.png) | ![The default layout on a small screen](docs/media/04-layout-laptop.png) |

## Themes

Puck follows your Noctalia colour scheme and changes with it, and so does the docked
terminal, through Noctalia's own Alacritty template. This takes one extra step after
installing (see [Install](#install)). These are colour schemes that come with
Noctalia (the terminal apps above are shown in them too):

![PhaseShift cycling through Noctalia, Tokyo Night, Catppuccin, Gruvbox, Nord Aurora, Everforest and Kanagawa](docs/media/02-themes.gif)

| Noctalia (default) | Tokyo Night | Catppuccin |
|---|---|---|
| ![Noctalia](docs/media/01-phaseshift-noctalia.png) | ![Tokyo Night](docs/media/02-theme-tokyo-night.png) | ![Catppuccin](docs/media/02-theme-catppuccin.png) |
| **Gruvbox** | **Nord Aurora** | **Everforest** |
| ![Gruvbox](docs/media/02-theme-gruvbox.png) | ![Nord Aurora](docs/media/02-theme-nord-aurora.png) | ![Everforest](docs/media/02-theme-everforest.png) |
| **Kanagawa** | | |
| ![Kanagawa](docs/media/02-theme-kanagawa.png) | | |

These pictures were taken in a test environment, with made-up notes, windows and
data, so they may not match exactly how Puck looks on your system. Give it a try to
get the full idea of how it is supposed to look.

Puck can also take its colours from your GTK theme, and tile gaps, corner
roundness, transparency and the terminal's text size can be changed in Settings.
For something completely different, try [Workshop](#workshop).

## Workshop

**Workshop** is a second, hand-drawn look for PhaseShift: the same tiles, made into
objects on a wooden desk. It is optional; the Noctalia-coloured look above stays the
default.

![Summoning PhaseShift in the Workshop theme](docs/media/07-workshop.webp)

![PhaseShift in the Workshop theme: sticky notes, a cork board of parked windows, a CRT terminal with the flight tracker, and Poolsuite in the mini browser](docs/media/07-workshop.png)

| Tile | On the desk |
|---|---|
| **Notes** | Sticky notes in handwriting, each its own colour |
| **Clipboard** | A clipboard with a steel clip, the history written on its paper |
| **Parked windows** | Live previews pinned to a cork board like photos |
| **Terminal** | An old CRT monitor; Umbriel draws a curved, glowing tube over the terminal |
| **Mini browser**, **Calendar** | The browser in its own frame; a page-a-day desk calendar |
| **Notifications** | Letters with stamps in a wooden in-tray |
| **Now playing**, **Focus timer** | A bakelite radio; a red LED clock |
| **System** | Lit toggle switches and faders on a metal panel; CPU, temperature, memory and disk on panel dials |
| **To-do**, **Calculator**, **File shelf** | A ruled scratch pad with ink ticks; a desk calculator; a felt-lined tray of paper sheets |

**Turn it on** in Puck Settings → Appearance → Theme → **Workshop**, or put
`"theme": "workshop"` in `~/.config/puck/style.json`. It changes at once, and back
the same way.

Good to know:

- **Its layout is fixed.** Every object has its place on the desk, sized to your
  screen; tiles can't be dragged while it is on. Your own layout is kept and comes
  back when you switch to another theme. Tiles you have removed leave their space
  empty. It is made for 1920×1080 and larger, and fits a 1440×900 laptop screen; on
  smaller screens the objects get cramped.
- **Everything works the same.** Typing in notes, parking, Alt+click quick use,
  dragging files off the tray: only the look changes. The terminal is still a real,
  fully usable Alacritty window, in its own colours.
- **The CRT tube is drawn by Umbriel**, as a window effect that Puck installs
  (`deploy/umbriel/effects/puck-crt`). Puck puts it on its terminal while Workshop
  shows and takes it off otherwise. Without it the terminal simply has no tube.
- **Effects appear in screenshots.** So that the tube shows up in screenshots and
  screen recordings, Puck's Umbriel setup turns on `in_capture`. That is
  Umbriel-wide: any effects of your own are captured too. Set `in_capture = false`
  under `[effects]` in your own `config.toml` to keep the old behaviour.
- **Handwriting** uses the bundled [Caveat](https://github.com/googlefonts/caveat)
  font (SIL Open Font License); menus and settings keep your desktop's font.

**Already have Puck installed?** Update, then refresh Puck's Umbriel setup so it
picks up the tube:

```bash
git pull
python3 scripts/install.py
python3 deploy/umbriel/puck-config.py update
```

These pictures were recorded with made-up content on a private test desktop. The
parked browser shows this project's GitHub page and the mini browser
[Poolsuite](https://poolsuite.net), as they were on the day of recording, not
signed in; they belong to their owners.

## Puck Settings

| Layout | Appearance |
|---|---|
| ![Settings: arranging tiles](docs/media/03-settings-layout.png) | ![Settings: theme and style](docs/media/03-settings-appearance.png) |
| **Keys** | **General** |
| ![Settings: Puck's keys](docs/media/03-settings-keys.png) | ![Settings: start at login and other options](docs/media/03-settings-general.png) |

## Known issues

- **Pasting an image into a WhatsApp Web chat in the mini browser seems to do nothing.**
  WhatsApp shows the "send picture" preview in a layer that keeps part of the width for
  a side panel. In the mini browser's narrow tile, where Puck rearranges WhatsApp Web's
  page (`crates/puck-browser/src/sites/whatsapp.js`), the preview is squeezed into a
  thin strip behind the chat. Text pastes fine, and other sites aren't affected. A fix
  is expected in the next release.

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
- For the terminal menu, any of the apps you want in it (opencode, cbonsai, lazygit,
  yazi, …). Puck's own trackers and visuals are built and installed with Puck.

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
icon (turn this off with `PUCK_SITE_ICONS=0`). When you open them, the flight tracker
fetches aircraft positions from OpenSky or adsb.lol (around Denver unless you give it
`--near LAT,LON`) and the satellite tracker fetches orbit data from CelesTrak; neither
sends your location unless you set one. Apps you add to the terminal menu do whatever
they do. The clipboard history is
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
come from Noctalia (MIT License), and the trackers and visuals in `crates/puck-visuals`
are built from Cybercenter's files, which stay under the Mozilla Public License 2.0;
see [NOTICE](NOTICE).

Puck is an independent project, not affiliated with Umbriel, Noctalia or Anthropic.

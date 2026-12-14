# Architecture

Puck has three parts: a long-running **service** in Rust that owns all state and
does all the work, an **interface** in QML on Quickshell that only draws and asks, and
a **desktop adapter** that is the only code that knows about the compositor.

```text
 keys (Umbriel) ──► puckctl ─┐
                             ▼
 Quickshell + QML  ◄──JSON lines──►  puck-service  ──►  puck-umbriel  ──►  Umbriel IPC
 (ui/, PhaseShift,   private socket   (state, notes,      (adapter)
  Puck Settings)                       clipboard, …)
```

## The service (`crates/puck-service`)

A single long-running process per user, started at login by a systemd user service
(`deploy/puck.service`). It listens on a private Unix socket
(`$XDG_RUNTIME_DIR/puck/puck.sock`) and speaks the JSON-lines protocol in
[PROTOCOL.md](PROTOCOL.md). Several clients connect at once: the interface,
`puckctl` (for keys and scripts) and tests.

Why a separate service rather than part of the interface: parking from a key while
PhaseShift is hidden, collecting clipboard history, running timers and recovering
windows all need something that outlives the interface. The interface can hide, crash
or restart and reconnect without losing anything.

It owns one state folder (`~/.local/share/puck`, guarded by a lock file so only one
service writes it): the layout, the notes folder, `todo.md`, the file shelf and saved
widget state. Every layout change carries the revision it was based on; a stale
change is refused, so two clients can't overwrite each other.

Inside, it uses these crates:

| Crate | Role |
|---|---|
| `puck-core` | Layout (tiles, places, validation), the notes collection, storage, to-do, file shelf, and the `desktop` trait every adapter implements. No compositor code |
| `puck-umbriel` | The Umbriel adapter (below) |
| `puck-capture` | Images of single windows, hidden ones included, through the standard `ext-image-copy-capture` Wayland protocols; used for parked-window previews |
| `puck-clipboard` | Clipboard history through the standard `ext-data-control-v1` protocol, saved encrypted with its key in the Secret Service keyring |
| `puck-browser` | The mini browser: starts Chromium's app window in Puck's own profile and steers it over a private DevTools pipe (no network port) |
| `puck-calendar` | Reading iCal files: repeating events, time zones |
| `puck-spectrum` | The waveform under Now playing, from PipeWire's `pw-record` (a port of Noctalia's bar visualiser) |
| `fake-umbriel` | A pretend Umbriel socket for tests only |

Two crates are programs that run *inside* the docked terminal, not parts of the service:

| Crate | Role |
|---|---|
| `puck-launch` | The app menu the docked terminal opens on (`~/.config/puck/launcher.toml`); runs the chosen app in the same terminal and comes back when it ends |
| `puck-visuals` | `puck-flights`, `puck-satellites` and `puck-ambient`: full-screen terminal visualisers built from Cybercenter's files (MPL-2.0, see `crates/puck-visuals/README.md`) |

The service starts the terminal with `--terminal-command` (the launcher passes Alacritty
`-e puck-launch`); everything Puck sets for that terminal (opacity, text size) goes
before `-e`.

## The interface (`ui/`)

`ui/shell.qml` is the Quickshell entry point. It shows PhaseShift (`Dashboard.qml`),
a full-screen window, and Puck Settings (`ArrangePage.qml`, `AppearancePage.qml`,
`KeysPage.qml`, `GeneralPage.qml`). `Bridge.qml` is the socket client: it
reconnects by itself and matches replies to requests.

Each tile is its own QML file (`NoteCard.qml`, `ClipboardHistory.qml`,
`TodoList.qml`, …) on a common `Tile.qml` card. Every colour, font size and shape comes
from `Theme.qml`. By default it reads the palette that Noctalia's template writes;
it can also use the GTK theme's colours or a fallback palette (see
[appearance/README.md](../appearance/README.md)).

Layouts are stored as fractions of the screen (`left, top, right, bottom` from 0 to
1). `LayoutPlan.js` turns them into pixels for the current monitor, so one layout fits
every screen.

The interface keeps no state of its own except unsaved text, which it holds until a
save succeeds.

## The desktop adapter (`crates/puck-umbriel`)

Shared code sees only `puck_core::desktop`: a trait for capabilities, status and
retrieval, plus a listener for changes. The Umbriel adapter:

- follows Umbriel's IPC event stream (windows, workspaces, outputs) on a background
  thread, rebuilds its picture from each full snapshot, and reconnects when Umbriel
  restarts. While disconnected it reports nothing parked rather than guessing;
- **parks** windows in a named Umbriel scratchpad, `puck-parked`, separate from the
  user's ordinary scratchpad. Parking only hides a window; it keeps running;
- **summons** PhaseShift through a second scratchpad, `puck`, so showing, hiding,
  choosing the monitor and giving focus back are Umbriel's own behaviour;
- **retrieves** a window by focusing it, checking the focus, moving it to the workspace
  PhaseShift was summoned from, and waiting until Umbriel confirms;
- **docks** the terminal and the mini browser: their windows float in the `puck`
  scratchpad, sized and placed exactly over their tiles, and hide with PhaseShift;
- switches Umbriel to a key mode (`phaseshift` submap) while PhaseShift shows, so
  window-management keys can't move windows under it.

`puckctl recover-all` brings every parked window back. It works even when the service
isn't running: it then talks to Umbriel itself, using the same adapter code. As a
last resort without Puck, removing the `puck-parked` scratchpad from Umbriel's
config returns its windows, still open.

Supporting another compositor means writing another adapter crate and its own
setup files; nothing outside `crates/puck-umbriel` and `deploy/umbriel` knows about
Umbriel.

## Installing and configuring

- `scripts/install.py` builds Puck and copies it to `~/.local/lib/puck` with the
  systemd user unit and a launcher entry. It keeps the previous copy for `rollback`.
- `scripts/puck-live.py` is what the unit runs. It checks Umbriel has Puck's setup,
  then starts the service with the Umbriel adapter, and Quickshell with the interface.
- `deploy/umbriel/puck-config.py` installs Puck's part of the Umbriel configuration
  (`puck.toml`, included from the user's `config.toml`), with a backup and a one-step
  undo. Puck Settings' Keys tab uses it to change Puck's keys.

## Safety rules the design keeps

- Parking never closes an application; unsaved work stays where it is.
- Recovery never depends on the interface or the service being alive.
- Window ids are never stored across compositor sessions.
- The service exposes no command execution and no arbitrary file access; note names
  are checked so requests can't reach other files.
- Tests run against private, headless compositor sessions only (see
  [DEVELOPMENT.md](DEVELOPMENT.md)).

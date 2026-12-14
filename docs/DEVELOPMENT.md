# Development

## Build

Rust 1.89 or later (the tested toolchain is pinned in `rust-toolchain.toml` for rustup
users; distribution Cargo ignores it). Dependencies are locked in `Cargo.lock`.

```bash
cargo build --workspace --locked
```

## Run a development copy

On your normal desktop, as an ordinary window, with **no** connection to your
compositor (so it can never move your real windows):

```bash
bash scripts/dev-shell.sh
```

It keeps its state in `.dev-state/` in this folder and uses the socket
`$XDG_RUNTIME_DIR/puck/dev.sock`, so it doesn't touch an installed Puck.
`PUCK_STATE_DIR` and `PUCK_SOCKET` choose other places.

To run the development build as your real Puck instead of the installed copy:

```bash
systemctl --user stop puck
python3 scripts/puck-live.py
```

Stop it with Ctrl+C, then `systemctl --user start puck`. After changing code, update
the installed copy with `python3 scripts/install.py` (it restarts Puck).

## Test

### Rust and QML (no desktop needed)

```bash
cargo test --workspace --locked
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
```

```bash
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software /usr/lib64/qt6/bin/qmltestrunner -input ui/tests
```

The QML tests drive each tile with a pretend service. They check the interface, not
the compositor. The path to `qmltestrunner` differs between distributions.

### End to end, in a private headless Umbriel

These start the installed `umbriel` (1.0 or later) with virtual monitors, under a
temporary home folder and a private D-Bus session, and run the real service and
interface inside it with made-up windows and data. Nothing appears on your screen and
your desktop is not touched. Build first, create the folder the private bus and the
checks use, then run from the project root:

```bash
mkdir -p /tmp/puck-tests
```

| Check | Command | What it covers |
|---|---|---|
| Adapter | `/usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 crates/puck-umbriel/tests/headless_umbriel.py` | Following Umbriel, parking, retrieval, recovery with and without the service |
| Interface | `/usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 ui/tests/host_check.py` | The real PhaseShift window: layout, notes, parked windows, docking, settings, reconnection |
| Keys | `/usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 crates/puck-umbriel/tests/headless_phaseshift_keys.py` | PhaseShift's key mode, with real key presses |
| Launcher | `/usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 scripts/tests/launcher_check.py` | `puck-live.py` and the Umbriel setup |
| Notifications | `/usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 scripts/tests/notifications_check.py` | The notifications list, on a private bus |
| Clipboard | `/usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 crates/puck-clipboard/tests/keeper_check.py` | Saved, encrypted clipboard history |
| Umbriel setup | `python3 deploy/umbriel/tests/test_puck_keys.py` | `puck-config.py` on made-up config folders |
| Launcher | `python3 -I crates/puck-launch/tests/pty_check.py target/debug/puck-launch` | The terminal menu in a pseudo-terminal, with stand-in apps |
| Launcher in Alacritty | `/usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 -I crates/puck-launch/tests/alacritty_check.py target/debug/puck-launch target/debug/puck-capture /tmp/pl --flights` | The menu in a real Alacritty in a private headless Umbriel |
| Visualisers | `/usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 crates/puck-visuals/tests/alacritty_check.py …` | Each visualiser keeps running in a real Alacritty (arguments in `crates/puck-visuals/README.md`) |

Each prints PASS or FAIL per step. Most need Python's GTK 4 bindings (for the made-up
windows), plus `wl-clipboard` for some steps.

Some steps (pixel reads, virtual pointer and keyboard) build small test clients
from Umbriel's own test harness, so they need a checkout of Umbriel's source code. Set
`PUCK_UMBRIEL_SOURCE` to it (default `/tmp/puck-tests/umbriel-source`); without it,
those steps report that they couldn't run.

`tests/support/bus.conf` keeps each check's D-Bus session private. Never run these
checks, the launcher or `puckctl` without it against your own session.

### Screenshots for the README

```bash
/usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 scripts/demo/make_media.py OUT_DIR
```

Records every image and the animation in `docs/media/` from made-up content in a
private headless Umbriel (needs `wf-recorder`, `ffmpeg` and ImageMagick). `--only`
picks scenes, `--themes` picks Noctalia colour schemes. The top bar is Noctalia, run with
the demo's own settings; its only view of the real machine is read-only network and
battery status, through `xdg-dbus-proxy`. The terminal runs the launcher with a demo
list (`--demo` trackers, a made-up Git project and folder); the mini browser shows
real sites, with their cookie questions answered "reject" in a throwaway profile.

## Source map

| Where | What |
|---|---|
| `crates/puck-service/src/main.rs` | The service: socket, clients, events, options |
| `crates/puck-service/src/lib.rs` | Every request and reply ([PROTOCOL.md](PROTOCOL.md)) |
| `crates/puck-service/src/bin/puckctl.rs` | Command-line client; `park`, `recover-all` |
| `crates/puck-core/src/layout.rs`, `storage.rs` | Tiles, places, validation; saving with revisions |
| `crates/puck-core/src/notes.rs` | The notes collection and note cards |
| `crates/puck-core/src/desktop.rs` | What Puck needs from any compositor |
| `crates/puck-launch/` | The terminal's app menu; `apps/launcher.toml` is the starting list |
| `crates/puck-visuals/` | The flight and satellite trackers and ambient visuals (MPL-2.0 files from Cybercenter) |
| `crates/puck-umbriel/src/` | Umbriel adapter: `lib.rs` (following, retrieval, recovery), `model.rs` (working out state), `dock.rs` (terminal and browser over tiles), `borrow.rs` (using a parked window over PhaseShift), `keys.rs` (key mode), `settings.rs` (settings window) |
| `ui/shell.qml`, `ui/Bridge.qml` | Quickshell entry point; the socket client |
| `ui/Dashboard.qml`, `ui/LayoutPlan.js` | PhaseShift and how layouts become pixels |
| `ui/Theme.qml` | All colours and style |
| `ui/*Page.qml` | Puck Settings tabs |
| `ui/<Tile>.qml` | One file per tile |
| `scripts/install.py`, `deploy/puck.service` | Installing, and starting at login |
| `deploy/umbriel/` | Umbriel setup files and their tool |
| `appearance/` | Colour and style file formats, Noctalia template |

## Service options

| Option | Meaning |
|---|---|
| `--desktop none` | Default. No compositor; desktop requests are refused |
| `--desktop umbriel` | Follow Umbriel; enables parking, retrieval, docking, recovery |
| `--umbriel-socket PATH` | Umbriel's socket. Without it: `$UMBRIEL_SOCKET`, else `$XDG_RUNTIME_DIR/umbriel-$WAYLAND_DISPLAY.sock`, which is **your live session** |
| `--clipboard on`, `--notifications on`, `--calendar on` | Turn on those features (off by default; the launcher turns them on) |
| `--previews off` | No parked-window previews |
| `--browser off` | No mini browser |
| `--terminal-command CMD` | How the docked terminal starts (the launcher uses Alacritty with `-e puck-launch`) |

`target/debug/puck-service --help` lists them all. `--state-dir PATH` is required.

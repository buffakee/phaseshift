# Instructions for AI coding agents

These instructions are for AI coding agents (Claude Code, Codex, Cursor, Copilot and
others) working on this repository for a contributor. Follow them along with your
user's instructions; if the two conflict, ask your user.

## Read first

- [README.md](README.md): what Puck is and what it needs.
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): the parts and where the boundaries are.
- [docs/PROTOCOL.md](docs/PROTOCOL.md): before changing anything the interface and
  the service send each other.
- [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md): build and test commands, source map.

## What Puck is

- `crates/puck-service`: a long-running Rust service on a private Unix socket. It owns
  all state (layout, notes, to-do, clipboard history, calendar, docked windows).
- `ui/`: the interface, in QML on Quickshell 0.2. It only presents things and sends
  requests; it keeps no state of its own beyond unsaved drafts.
- `crates/puck-core`: layout, notes and storage, with no desktop code.
- `crates/puck-umbriel`: the only code that talks to the Umbriel compositor.
- `crates/puck-launch`: the app menu inside the docked terminal.
- `crates/puck-visuals`: the terminal visualisers (flight and satellite trackers,
  ambient). Its files come from Cybercenter and stay under MPL-2.0, each with its
  licence header; keep those headers and say in them what you changed.
- `deploy/umbriel/puck-config.py`: installs and removes Puck's part of the user's
  Umbriel configuration. `scripts/install.py`: installs Puck itself.

## Rules

### Never touch the user's real desktop in tests

- Don't run tests, the launcher (`scripts/puck-live.py`) or `puckctl` against the
  user's live Umbriel session. Without an explicit socket, they find it and act on
  real windows.
- End-to-end checks must run under the private bus config
  (`/usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- …`). They start
  their own headless Umbriel in a temporary home folder. Use them as they are.
- Don't run `puck-config.py apply/undo/set-keys` or `install.py` without
  `--config-dir`/`--lib-dir` pointing at temporary folders, unless your user asks
  you to change their own setup.
- Use made-up data in tests and screenshots. Don't read the user's notes, clipboard,
  keyring, calendar addresses or browser profile.

### Keep the boundaries

- No compositor-specific code outside `crates/puck-umbriel` (and `deploy/umbriel`). A
  new compositor gets its own adapter crate implementing `puck_core::desktop`.
- The interface reaches the service only through the protocol. If you change a
  request or reply, update `crates/puck-service/src/lib.rs`, the QML that uses it,
  the tests and `docs/PROTOCOL.md` together, and keep older clients working (new
  fields are optional; unknown ones are refused).
- Each tile is a module and must stay independent: a new tile goes in its own QML file
  (and its own Rust module or crate if it needs the service), not inside another.
- Colours, fonts and shapes come from `ui/Theme.qml` only. Don't hard-code colours in
  tiles.
- Parking must never close an application or lose unsaved work. Recovery
  (`puckctl recover-all`) must keep working even when the service is not running.

### Check your work

- Run the Rust checks and the offscreen QML tests for every change:

  ```bash
  cargo build --workspace --locked
  cargo test --workspace --locked
  cargo fmt --all -- --check
  cargo clippy --workspace --all-targets --locked -- -D warnings
  QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software /usr/lib64/qt6/bin/qmltestrunner -input ui/tests
  ```

- If you change window handling, docking, keys or the interface host, also run the
  headless checks in `docs/DEVELOPMENT.md` when the machine has Umbriel.
- In the pull request, report exactly what you ran and what you could not run. Don't
  describe something as working on a real desktop if it was only tested headless or
  offscreen.
- Say in the pull request that an AI agent wrote or helped write it.

### Code style

- Comments explain *why* in plain language; many readers are not programmers. Keep
  them accurate when you change the code.
- Match the surrounding style. Rust: `rustfmt` defaults, no new `unsafe`. Python:
  standard library only for tooling and tests, unless a check already needs GTK.
- Don't add dependencies without a clear reason given in the pull request.

### Don't

- Don't commit, push or open pull requests unless your user asks you to.
- Don't edit `LICENSE` or `NOTICE`, or add code under an incompatible licence. Puck
  is GPL-3.0-only; code adapted from Noctalia (MIT) must keep its notice in `NOTICE`.
- Don't commit build output (`target/`), test evidence or personal data.

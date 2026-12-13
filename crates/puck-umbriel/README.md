# Puck's Umbriel adapter — plain-language map

This crate is the only place where Puck talks to Umbriel. The rest of Puck asks
general questions ("which windows are parked?", "bring this one back") through
`puck-core/src/desktop.rs`; this crate answers them for Umbriel.

- **`src/lib.rs`** runs in the background inside Puck's service. It listens to
  Umbriel's stream of updates, keeps going if Umbriel is restarted, and performs a
  retrieval: reveal the window, make sure it has keyboard focus, move it to the
  right workspace, then wait until Umbriel confirms it arrived. The recovery shortcut
  (`recover_all`) does the same for every parked window, onto a new workspace at the
  end of the focused monitor. `puckctl recover-all` can run this crate by itself
  when the service is not running.
- **`src/model.rs`** works out, from each update, which windows are parked (members
  of the `puck-parked` scratchpad, oldest first), whether the dashboard (the `puck`
  scratchpad) is showing, which workspace it was summoned from, and where the
  recovery shortcut should put windows. It has no
  connection code, so its rules are easy to read and test.
- **`src/ipc.rs`** knows how to reach Umbriel's socket and what its messages look like.
- **`tests/fake_umbriel.rs`** checks Puck's logic against a pretend Umbriel
  (`crates/fake-umbriel`): refusals, unconfirmed moves, Umbriel restarting, and
  recovery (all back, one failing, fixed workspace list).
- **`tests/headless_umbriel.py`** checks the real service against a real, private,
  headless Umbriel with synthetic windows. Its latest evidence is in `tests/headless/`.

Parking itself is an Umbriel keybinding, and showing/hiding the dashboard is
Umbriel's scratchpad toggle; this crate only notices them. Nothing here changes
Umbriel's configuration; it only *reads* one setting (whether a monitor has a fixed
list of workspaces). How to run: `docs/DEVELOPMENT.md`, "Desktop adapter".

//! PhaseShift's own key set and its border.
//!
//! To Umbriel, PhaseShift is one big floating window, and the docked terminal and
//! Mini browser are two more. Window and workspace keys (Alt+R resizing, moving,
//! closing, workspace switching) therefore acted on them: Alt+R shrank PhaseShift and
//! stretched the docked browser, Puck then kept putting the browser back (each try
//! moves the keyboard, and with the user's "pointer follows focus" the pointer too),
//! and PhaseShift lost its borderless "maximised to the edges" state.
//!
//! Umbriel has no window rule that forbids resizing, but it has submaps: a named set
//! of keys that replaces all the others while it is active. `puck-config.py` writes
//! one called `phaseshift` into puck.toml: a copy of every key of the user's that is
//! not window or workspace management, plus Puck's own keys. Its Alt+E (or the summon
//! key the user chose) also leaves the submap, so the keyboard can never be
//! stuck in it, even if Puck is gone.
//!
//! This file switches it on while PhaseShift shows and off when it hides:
//! - on only if no other submap is active and Umbriel has actually loaded Puck's
//!   (an empty submap would switch off every key, the way out included);
//! - off only if the active submap is still Puck's;
//! - at connection, a `phaseshift` submap left by an earlier run while PhaseShift is
//!   hidden is switched off. (`puck-live.py` switches it off when Puck stops.)
//!
//! While a parked window is in use over PhaseShift (Alt+click), Escape puts it
//! back. That window has the keyboard, so Escape has to be
//! an Umbriel key, and only for that while: the docked terminal, the Mini browser and
//! PhaseShift's own fields need Escape the rest of the time. So the key is added to
//! the submap at run time (`config-set`, kept in Umbriel's memory only, never in a
//! file) when a window goes into use and removed when it is back; a key left by an
//! earlier run is removed at connection. While PhaseShift hides, the submap is off,
//! so Escape is the app's again.
//!
//! And while PhaseShift shows with the keyboard but is no longer maximised to the
//! edges (some key or command changed it), it is put back once, which removes the
//! border Umbriel draws around an ordinary window.

use crate::{Inner, ipc::request};
use serde_json::{Value, json};

/// The submap's name, as `puck-config.py` writes it into puck.toml.
pub const SUBMAP: &str = "phaseshift";

/// Where PhaseShift's keys are among Umbriel's loaded keys: `submap[phaseshift],<key>`.
pub const SUBMAP_PREFIX: &str = "submap[phaseshift],";

/// The run-time key that puts a window in use over PhaseShift back.
pub const ESCAPE_KEY: &str = "keybinds.\"submap[phaseshift],Escape\"";

/// Whether these loaded keys hold Puck's submap with its way out: a key of the submap
/// that leaves it (`submap = "reset"`). Alt+E by default; the user can choose another
/// summon key, so it is found by what it does, not by its name.
pub fn has_way_out(keys: &Value) -> bool {
    keys.as_object().is_some_and(|keys| {
        keys.iter().any(|(chord, value)| {
            chord.starts_with(SUBMAP_PREFIX)
                && value.get("submap").and_then(Value::as_str) == Some("reset")
        })
    })
}

/// What this file has done, so it acts on changes and never repeats itself.
#[derive(Default)]
pub(crate) struct Guard {
    /// PhaseShift was showing at the last check (`None` before the first check).
    shown: Option<bool>,
    /// Puck switched the submap on and has not switched it off since.
    entered: bool,
    /// The submap could not be used this time PhaseShift showed (said once).
    explained: bool,
    /// The border was put back for this showing already (one try per showing).
    edges_tried: bool,
    /// Whether the Escape key is added (`None` before the first check).
    escape: Option<bool>,
}

/// Look at PhaseShift after every change Umbriel reports. Cheap when nothing
/// changed: it only talks to Umbriel when PhaseShift appears or hides, or has lost
/// its borderless state.
pub(crate) fn check(inner: &Inner) {
    let (connected, shown, edges_lost, borrowed) = {
        let state = inner.state.lock().unwrap();
        let dashboard = state.model.dashboard_window(&inner.config.names);
        (
            state.connected,
            dashboard.is_some_and(|w| w.visible),
            dashboard.is_some_and(|w| w.visible && !w.maximized_to_edges),
            state.model.borrowed.is_some(),
        )
    };
    if !connected {
        return;
    }
    let mut guard = inner.keys.lock().unwrap();
    let first = guard.shown.is_none();
    if guard.shown != Some(shown) {
        guard.shown = Some(shown);
        if shown {
            guard.explained = false;
            guard.edges_tried = false;
            enter(inner, &mut guard);
        } else if guard.entered || first {
            leave(inner, &mut guard);
        }
    }
    if edges_lost && !guard.edges_tried {
        guard.edges_tried = restore_edges(inner);
    }
    if guard.escape != Some(borrowed)
        && let Some(command) = &inner.config.return_command
    {
        guard.escape = Some(borrowed);
        set_escape(inner, command, borrowed);
    }
}

/// Add (`on`) or remove the Escape key. Removing one that is not there is fine.
fn set_escape(inner: &Inner, command: &str, on: bool) {
    let message = if on {
        let action = format!("spawn {command}");
        let value = format!(
            "{{ action = \"{}\", repeat = false }}",
            action.replace('\\', "\\\\").replace('"', "\\\"")
        );
        json!({"cmd": "config-set", "args": [ESCAPE_KEY, value]})
    } else {
        json!({"cmd": "config-unset", "args": [ESCAPE_KEY]})
    };
    match request(&inner.config.socket, &message) {
        Ok(_) => {}
        Err(error) if !on && error.to_string().contains("no runtime override") => {}
        Err(error) => {
            if inner.config.log {
                let what = if on { "add" } else { "remove" };
                eprintln!("Puck: could not {what} Escape for the window in use ({error})");
            }
        }
    }
}

/// Umbriel lost: whatever it had active is gone with it (or will be checked again
/// when it is back).
pub(crate) fn forget(inner: &Inner) {
    *inner.keys.lock().unwrap() = Guard::default();
}

fn active_submap(inner: &Inner) -> Option<Option<String>> {
    match request(&inner.config.socket, &json!({"cmd": "submap"})) {
        Ok(Value::String(name)) => Some(Some(name)),
        Ok(Value::Null) => Some(None),
        _ => None,
    }
}

fn loaded(inner: &Inner) -> bool {
    crate::ipc::config_get(&inner.config.socket, "keybinds")
        .ok()
        .flatten()
        .is_some_and(|keys| has_way_out(&keys))
}

fn enter(inner: &Inner, guard: &mut Guard) {
    let why = match active_submap(inner) {
        None => Some("Umbriel did not say which key set is active".to_string()),
        Some(Some(name)) if name == SUBMAP => {
            guard.entered = true;
            None
        }
        Some(Some(other)) => Some(format!("another key set (\"{other}\") is active")),
        Some(None) if !loaded(inner) => Some(
            "the PhaseShift key set is not in Umbriel's configuration; add it with \
             deploy/umbriel/puck-config.py update"
                .to_string(),
        ),
        Some(None) => {
            let action = json!({"cmd": "action", "action": "submap", "submap": SUBMAP});
            match request(&inner.config.socket, &action) {
                Ok(_) => {
                    guard.entered = true;
                    None
                }
                Err(error) => Some(format!("Umbriel refused it ({error})")),
            }
        }
    };
    if let Some(why) = why
        && !guard.explained
    {
        guard.explained = true;
        if inner.config.log {
            eprintln!("Puck: your window and workspace keys stay active over PhaseShift: {why}");
        }
    }
}

fn leave(inner: &Inner, guard: &mut Guard) {
    guard.entered = false;
    if active_submap(inner) == Some(Some(SUBMAP.to_string())) {
        let action = json!({"cmd": "action", "action": "submap", "submap": "reset"});
        if let Err(error) = request(&inner.config.socket, &action)
            && inner.config.log
        {
            eprintln!("Puck: could not switch the PhaseShift key set off ({error})");
        }
    }
}

/// Umbriel's action works on the focused window only, so only when PhaseShift
/// itself has the keyboard (asking for the focus would move the pointer). True if
/// it was asked (then not again until PhaseShift shows anew).
fn restore_edges(inner: &Inner) -> bool {
    let names = &inner.config.names;
    let dashboard = {
        let state = inner.state.lock().unwrap();
        state.model.dashboard_window(names).map(|w| w.id.clone())
    };
    let focused = request(&inner.config.socket, &json!({"cmd": "focused-window"}))
        .ok()
        .and_then(|f| f["id"].as_str().map(str::to_owned));
    if dashboard.is_none() || focused != dashboard {
        return false;
    }
    let action = json!({"cmd": "action", "action": "window-toggle-maximize-to-edges"});
    let _ = request(&inner.config.socket, &action);
    true
}

#[cfg(test)]
mod tests {
    use super::has_way_out;
    use serde_json::json;

    #[test]
    fn the_way_out_is_found_by_what_it_does() {
        let reset = json!({"action": "scratchpad-toggle puck", "submap": "reset"});
        assert!(has_way_out(&json!({"submap[phaseshift],Alt+E": reset})));
        // The user chose another summon key.
        assert!(has_way_out(&json!({"submap[phaseshift],Super+P": reset})));
        // Not in Puck's submap, or not leaving it.
        assert!(!has_way_out(&json!({"Alt+E": reset})));
        assert!(!has_way_out(
            &json!({"submap[phaseshift],Alt+E": "scratchpad-toggle puck"})
        ));
        assert!(!has_way_out(&json!({})));
        assert!(!has_way_out(&json!(null)));
    }
}

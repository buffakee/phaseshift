//! Puck Settings over PhaseShift.
//!
//! Umbriel's window rule (deploy/umbriel/puck.toml) puts the settings window into
//! PhaseShift's scratchpad, floating, 960×660, but where a new floating window lands
//! there varies (checked in a private headless Umbriel: sometimes centred, sometimes
//! not). So each new settings window is centred over PhaseShift once, when it first
//! shows. After that it is left where it is: you may move it. Umbriel's own
//! `window-center` works only on the focused window, so the window is moved by id with
//! `window-move-to top_left`, which counts from the usable area, PhaseShift's area
//! (as in dock.rs). Then it gets the keyboard (with "pointer follows focus" the pointer
//! moves onto it too).

use crate::{Inner, ipc::request};
use serde_json::json;

/// Look after every change Umbriel reports; talks to Umbriel only for a settings
/// window not centred yet.
pub(crate) fn check(inner: &Inner) {
    let new = {
        let state = inner.state.lock().unwrap();
        if !state.connected {
            return;
        }
        let names = &inner.config.names;
        let dashboard = state.model.dashboard_window(names).filter(|d| d.visible);
        let window = state.model.settings_window(names).filter(|w| w.visible);
        dashboard.zip(window).map(|(d, w)| {
            (
                w.id.clone(),
                ((d.w - w.w) / 2).max(0),
                ((d.h - w.h) / 2).max(0),
            )
        })
    };
    let mut centred = inner.settings_centred.lock().unwrap();
    let Some((id, x, y)) = new else {
        return;
    };
    if centred.as_deref() == Some(id.as_str()) {
        return;
    }
    let outcome = request(
        &inner.config.socket,
        &json!({"cmd": "action", "action": "window-move-to", "anchor": "top_left",
                "x": x, "y": y, "window": id}),
    );
    let outcome = outcome.and_then(|_| {
        request(
            &inner.config.socket,
            &json!({"cmd": "action", "action": "window-focus", "window": id}),
        )
    });
    match outcome {
        Ok(_) => *centred = Some(id),
        Err(error) => {
            // Said once per window; it stays usable where it is.
            if inner.config.log {
                eprintln!("Puck: could not centre or focus the settings window: {error}");
            }
            *centred = Some(id);
        }
    }
}

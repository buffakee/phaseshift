//! A parked window in use over the dashboard (Alt+click on its tile): the
//! real window, large and centred over PhaseShift with the keyboard, for a quick edit,
//! without bringing it back to a workspace. Clicking PhaseShift beside it puts it back
//! among the parked windows.
//!
//! Why the trip goes through a workspace: Umbriel refuses to move a window
//! from one scratchpad straight into another, and moves only the focused *workspace*
//! window into a scratchpad. So:
//! - **borrow:** focus it (the parked scratchpad replaces PhaseShift for a moment),
//!   move it silently to the summoning workspace, focus it there, make it floating,
//!   move it into the dashboard's scratchpad, show PhaseShift again, size and centre it.
//! - **put back:** move it silently to the summoning workspace, focus it (PhaseShift
//!   hides for a moment), make it tiled again if it was, move it into the parked
//!   scratchpad, show PhaseShift again.
//!
//! PhaseShift blinks out during each trip; an accepted trade-off. Only this
//! file knows the trip, so a smoother Umbriel route can replace it later.
//!
//! Safety: the window is never closed, and it is never out of Puck's sight. From the
//! moment it leaves the parked scratchpad it is the model's `borrowed` window (still
//! listed, in its place; brought back by recovery; never taken for the dashboard),
//! and that is written to the marker file, so a restarted service or `puckctl
//! recover-all` knows it too. If a step fails, the window is put back parked.
use crate::{
    Inner,
    dock::{current, wait_for},
    ipc::request,
    model::Borrow,
    update,
};
use puck_core::{Error, Result, desktop::BorrowedWindow};
use serde_json::{Value, json};
use std::{fs, path::PathBuf, time::Duration};

/// How much of PhaseShift a borrowed window covers, each way (large, centred).
pub const SHARE: f64 = 0.85;
/// Within this many pixels it counts as in place.
const SLACK: i64 = 4;

/// What was remembered in the marker file, if anything (when the adapter starts).
pub(crate) fn load_marker(config: &crate::Config) -> Option<Borrow> {
    let path = config.borrow_marker.as_ref()?;
    serde_json::from_slice(&fs::read(path).ok()?).ok()
}

/// Write (or remove, with `None`) the marker file. Failures are logged: the borrowed
/// window is still known in memory.
pub(crate) fn save_marker(inner: &Inner, borrowed: Option<&Borrow>) {
    let Some(path) = &inner.config.borrow_marker else {
        return;
    };
    let outcome = match borrowed {
        Some(borrow) => {
            let mut temporary = path.clone().into_os_string();
            temporary.push(".new");
            let temporary = PathBuf::from(temporary);
            serde_json::to_vec(borrow)
                .map_err(std::io::Error::other)
                .and_then(|bytes| fs::write(&temporary, bytes))
                .and_then(|()| fs::rename(&temporary, path))
        }
        None => match fs::remove_file(path) {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
            other => other,
        },
    };
    if let Err(error) = outcome
        && inner.config.log
    {
        eprintln!(
            "Puck: could not update {} (the window in use over PhaseShift): {error}",
            path.display()
        );
    }
}

fn act(inner: &Inner, message: Value) -> Result<()> {
    request(&inner.config.socket, &message)
        .map(|_| ())
        .map_err(|e| Error::Conflict(format!("Umbriel refused: {e}")))
}

fn focus(inner: &Inner, window: &str) -> Result<()> {
    act(
        inner,
        json!({"cmd": "action", "action": "window-focus", "window": window}),
    )
}

/// Where the window waits between the two scratchpads: the summoning workspace (or the
/// focused one), by position number and monitor, as Umbriel's move actions want it.
fn stopover(inner: &Inner) -> Result<(String, u32, String)> {
    let state = inner.state.lock().unwrap();
    let (workspace, _) = state
        .model
        .target()
        .ok_or_else(|| Error::Conflict("no workspace to pass the window through".into()))?;
    Ok((
        workspace.id.clone(),
        workspace.index,
        workspace.output.clone(),
    ))
}

fn move_silently_to(inner: &Inner, (_, index, output): &(String, u32, String)) -> Result<()> {
    act(
        inner,
        json!({"cmd": "action", "action": "window-move-to-workspace-silent",
               "workspace": index, "output": output}),
    )
}

fn timeout(inner: &Inner) -> Duration {
    inner.config.confirm_timeout
}

/// Show parked `window` over the dashboard (see the file's comment).
pub(crate) fn borrow(inner: &Inner, window: &str) -> Result<BorrowedWindow> {
    let names = &inner.config.names;
    let _one_at_a_time = inner.retrieving.lock().unwrap();
    {
        let state = inner.state.lock().unwrap();
        if !state.connected {
            return Err(Error::Unsupported("not connected to Umbriel".into()));
        }
        if let Some(borrowed) = &state.model.borrowed {
            return Err(Error::Conflict(if borrowed.id == window {
                "that window is already in use over PhaseShift".into()
            } else {
                "another parked window is in use over PhaseShift; put it back first".into()
            }));
        }
        if state.model.window(window).map(|w| w.scratchpad.as_str()) != Some(&names.parked) {
            return Err(Error::Invalid(format!("window {window:?} is not parked")));
        }
        if !state.model.dashboard_visible() {
            return Err(Error::Conflict(
                "PhaseShift is not showing; a parked window is used over it only while it is"
                    .into(),
            ));
        }
    }
    let via = stopover(inner)?;

    // 1–2. Out of the parked scratchpad, onto the summoning workspace (silently).
    focus(inner, window).map_err(|e| {
        Error::Conflict(format!(
            "could not reveal the window ({e}); it is still parked"
        ))
    })?;
    if let Err(e) = move_silently_to(inner, &via) {
        rescue(inner, window, None, true);
        return Err(Error::Conflict(format!(
            "could not take the window out of the parked windows ({e}); it is still parked"
        )));
    }
    let Some(landed) = wait_for(inner, timeout(inner), |m| {
        m.window(window)
            .filter(|w| w.scratchpad.is_empty() && w.workspace == via.0)
            .cloned()
    }) else {
        rescue(inner, window, None, true);
        return Err(Error::Conflict(
            "Umbriel did not report the window on its way; it was put back parked".into(),
        ));
    };
    // From here on it is the borrowed window (and the marker file says so).
    let tiled = !landed.floating;
    update(inner, |state| {
        state.model.borrowed = Some(Borrow {
            id: window.to_string(),
            tiled,
        })
    });

    // 3–6. Floating, into the dashboard's scratchpad, PhaseShift shown again.
    let joined = (|| {
        focus(inner, window)?;
        if tiled {
            act(
                inner,
                json!({"cmd": "action", "action": "window-toggle-floating", "window": window}),
            )?;
        }
        act(
            inner,
            json!({"cmd": "action", "action": "window-move-to-scratchpad",
                   "scratchpad": names.dashboard}),
        )?;
        wait_for(inner, timeout(inner), |m| {
            m.window(window)
                .filter(|w| w.scratchpad == names.dashboard)
                .map(|_| ())
        })
        .ok_or_else(|| Error::Conflict("the window did not join PhaseShift".into()))?;
        let dashboard = {
            let state = inner.state.lock().unwrap();
            state.model.dashboard_window(names).map(|w| w.id.clone())
        }
        .ok_or_else(|| Error::Conflict("PhaseShift's window has gone".into()))?;
        focus(inner, &dashboard)?;
        wait_for(inner, timeout(inner), |m| {
            m.window(window).filter(|w| w.visible).map(|_| ())
        })
        .ok_or_else(|| Error::Conflict("PhaseShift did not come back with the window".into()))
    })();
    if let Err(e) = joined {
        rescue(inner, window, Some(tiled), true);
        return Err(Error::Conflict(format!(
            "could not show the window over PhaseShift ({e}); it was put back parked"
        )));
    }

    // 7. Large and centred, with the keyboard. Its own minimum size may win; that is fine.
    place(inner, window);
    focus(inner, window)?;
    let state = inner.state.lock().unwrap();
    state
        .model
        .status_for(names, state.connected)
        .borrowed
        .ok_or_else(|| Error::Conflict("the window is not over PhaseShift any more".into()))
}

/// Size the borrowed window to [`SHARE`] of PhaseShift and centre it. Umbriel sets a
/// floating window's size as a fraction of the usable area (PhaseShift's size) on the
/// focused window; positions count from the usable area too).
fn place(inner: &Inner, window: &str) {
    let names = &inner.config.names;
    let Some((dw, dh)) = ({
        let state = inner.state.lock().unwrap();
        state.model.dashboard_window(names).map(|d| (d.w, d.h))
    }) else {
        return;
    };
    if dw <= 0 || dh <= 0 {
        return;
    }
    let (w, h) = (
        (dw as f64 * SHARE).round() as i64,
        (dh as f64 * SHARE).round() as i64,
    );
    let (x, y) = ((dw - w) / 2, (dh - h) / 2);
    let in_place = |t: &crate::ipc::Window, d: &crate::ipc::Window| {
        ((t.x - d.x) - x).abs() <= SLACK
            && ((t.y - d.y) - y).abs() <= SLACK
            && (t.w - w).abs() <= SLACK
            && (t.h - h).abs() <= SLACK
    };
    for _attempt in 0..2 {
        let placed = {
            let state = inner.state.lock().unwrap();
            let target = state.model.window(window);
            let dashboard = state.model.dashboard_window(names);
            target.zip(dashboard).is_some_and(|(t, d)| in_place(t, d))
        };
        if placed {
            return;
        }
        let steps = [
            json!({"cmd": "action", "action": "window-focus", "window": window}),
            json!({"cmd": "action", "action": "window-set-primary-extent", "fraction": SHARE}),
            json!({"cmd": "action", "action": "window-set-secondary-extent", "fraction": SHARE}),
            json!({"cmd": "action", "action": "window-move-to", "anchor": "top_left",
                   "x": x, "y": y, "window": window}),
        ];
        for step in steps {
            if act(inner, step).is_err() {
                return;
            }
        }
        wait_for(inner, Duration::from_secs(2), |m| {
            m.window(window)
                .zip(m.dashboard_window(names))
                .filter(|(t, d)| in_place(t, d))
                .map(|_| ())
        });
    }
}

/// Put the borrowed window back among the parked windows (see the file's comment).
pub(crate) fn return_borrowed(inner: &Inner) -> Result<Option<String>> {
    let _one_at_a_time = inner.retrieving.lock().unwrap();
    let (borrowed, shown) = {
        let state = inner.state.lock().unwrap();
        if !state.connected {
            return Err(Error::Unsupported("not connected to Umbriel".into()));
        }
        (
            state.model.borrowed.clone(),
            state.model.dashboard_visible(),
        )
    };
    let Some(borrowed) = borrowed else {
        return Ok(None);
    };
    put_back(inner, &borrowed.id, Some(borrowed.tiled), shown)?;
    Ok(Some(borrowed.id))
}

/// After a failed borrow: put the window back parked, as far as possible. Errors are
/// logged; the window is still listed (borrowed) if this fails, so recovery finds it.
fn rescue(inner: &Inner, window: &str, tiled: Option<bool>, show_dashboard: bool) {
    if let Err(error) = put_back(inner, window, tiled, show_dashboard)
        && inner.config.log
    {
        eprintln!("Puck: could not put window {window} back among the parked windows: {error}");
    }
}

/// The return trip, from wherever the window is (with PhaseShift, on the workspace, or
/// already parked). `tiled`: make it tiled again first (`None`: leave it as it is).
/// Shows PhaseShift again afterwards if `show_dashboard` (it was showing when the trip
/// began; it hides for a moment during the trip).
fn put_back(inner: &Inner, window: &str, tiled: Option<bool>, show_dashboard: bool) -> Result<()> {
    let names = &inner.config.names;
    let (location, dashboard) = {
        let state = inner.state.lock().unwrap();
        let location = state.model.window(window).map(|w| w.scratchpad.clone());
        let dashboard = state.model.dashboard_window(names).map(|w| w.id.clone());
        (location, dashboard)
    };
    let Some(location) = location else {
        // Closed meanwhile: nothing to put back.
        update(inner, |state| state.model.borrowed = None);
        return Ok(());
    };
    if location != names.parked {
        focus(inner, window)?;
        if location == names.dashboard {
            let via = stopover(inner)?;
            move_silently_to(inner, &via)?;
            wait_for(inner, timeout(inner), |m| {
                m.window(window)
                    .filter(|w| w.scratchpad.is_empty())
                    .map(|_| ())
            })
            .ok_or_else(|| {
                Error::Conflict("Umbriel did not report the window leaving PhaseShift".into())
            })?;
            focus(inner, window)?;
        }
        if tiled == Some(true) && current(inner, window).is_some_and(|w| w.floating) {
            act(
                inner,
                json!({"cmd": "action", "action": "window-toggle-floating", "window": window}),
            )?;
        }
        act(
            inner,
            json!({"cmd": "action", "action": "window-move-to-scratchpad",
                   "scratchpad": names.parked}),
        )?;
        wait_for(inner, timeout(inner), |m| {
            m.window(window)
                .filter(|w| w.scratchpad == names.parked)
                .map(|_| ())
        })
        .ok_or_else(|| Error::Conflict("Umbriel did not report the window parked again".into()))?;
    }
    update(inner, |state| state.model.borrowed = None);
    if show_dashboard && let Some(dashboard) = dashboard {
        focus(inner, &dashboard)?;
    }
    Ok(())
}

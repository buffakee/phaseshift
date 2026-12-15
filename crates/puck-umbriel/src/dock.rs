//! Docked windows: the terminal, the user's real Alacritty, and the
//! Mini browser, Chromium's app window. Each is shown over its tile of
//! PhaseShift and hidden with it. The terminal is started here (through Umbriel);
//! the browser is started by the service (crate `puck-browser`), which says which
//! process it is, and is found by that process id (Chromium ignores `--class` in app
//! mode).
//!
//! How:
//! - The terminal is a floating window in the dashboard's own scratchpad (`puck`),
//!   so Umbriel shows and hides it together with PhaseShift.
//! - PhaseShift fills the usable area (its rule maximizes it to the edges), so
//!   a spot inside PhaseShift is the same spot for `window-move-to top_left`, which
//!   counts from the usable area. PhaseShift paints nothing over the terminal tile
//!   and lets clicks there through to the terminal.
//! - Umbriel has no "set this window's size in pixels" by id. The size is set with
//!   `window-set-primary-extent` / `-secondary-extent` (fractions of the usable
//!   area, which is PhaseShift's size) on the focused window; then focus goes back.
//! - While its tile is not fully on screen (or the layout is being edited), it is
//!   kept behind PhaseShift: PhaseShift paints over the tile and takes focus, and
//!   the focused window of a scratchpad is drawn on top. Umbriel refuses to
//!   minimize a window in a scratchpad ("needs a floating, unpinned window on a
//!   workspace"), found in the host check.
//!
//! Messages and their shapes were taken from what `umbriel msg` sends.
use crate::{Inner, ipc::Window, ipc::request};
use puck_core::{
    Error, Result,
    desktop::{Area, TerminalDock, TerminalEffect, TerminalLook, TerminalPalette},
};
use serde_json::json;
use std::time::{Duration, Instant};

/// Within this many pixels the terminal counts as in place (the probe measured 4).
const SLACK: i64 = 4;

/// Which docked window.
#[derive(Clone, Copy)]
pub(crate) enum Docked {
    /// The terminal; its look is applied when Puck starts it.
    Terminal(TerminalLook),
    /// The Mini browser, by the process id the service started.
    Browser(u32),
}

impl Docked {
    fn name(self) -> &'static str {
        match self {
            Docked::Terminal(_) => "terminal",
            Docked::Browser(_) => "Mini browser",
        }
    }
    fn find(self, model: &crate::model::Model, names: &crate::model::Names) -> Option<Window> {
        match self {
            Docked::Terminal(_) => model.terminal_window(names).cloned(),
            Docked::Browser(pid) => model.browser_window(i64::from(pid)).cloned(),
        }
    }
}

/// The command that starts the docked terminal: the configured one, plus Alacritty's
/// background opacity when PhaseShift asked for one (it follows the tiles' card
/// opacity; programs in it with a transparent theme, such as opencode,
/// show through too). Alacritty normally keeps cells a program colours itself opaque;
/// opencode's theme colours its own background, so `transparent_background_colors` is
/// turned on as well, or opencode would stay solid. With a text size (the style file's `terminal_font_size`) it always starts at that size, whatever
/// Alacritty's own setting says. Only this terminal gets these; the user's own
/// Alacritty settings are untouched. Applied when it starts: a change takes effect at
/// its next start.
///
/// With a palette it starts with that fixed set of colours and a little padding,
/// whatever Alacritty's own colours are. With an effect and no palette (the
/// Workshop tube) it gets only the padding. Umbriel runs the command through `/bin/sh -c`,
/// so each option is single-quoted; the values come only from [`palette_options`].
///
/// A command with ` -e ` (Alacritty runs a program, such as Puck's launcher)
/// gets these options before it: everything after `-e` belongs to that program.
pub(crate) fn terminal_command(base: &str, look: TerminalLook) -> String {
    if !base
        .split_whitespace()
        .next()
        .is_some_and(|p| p.ends_with("alacritty"))
    {
        return base.to_string();
    }
    let (base, program) = base.find(" -e ").map_or((base, ""), |i| base.split_at(i));
    let mut command = base.to_string();
    if let Some(o) = look.opacity.filter(|o| o.is_finite()) {
        command += &format!(
            " -o window.opacity={:.2} -o colors.transparent_background_colors=true",
            o.clamp(0.0, 1.0)
        );
    }
    // The user's chosen text size, whatever Alacritty's own setting says.
    if let Some(size) = look.font_size.filter(|s| s.is_finite()) {
        command += &format!(
            " -o font.size={}",
            (size.clamp(4.0, 72.0) * 100.0).round() / 100.0
        );
    }
    if let Some(palette) = look.palette {
        for option in palette_options(palette) {
            command += &format!(" -o '{option}'");
        }
    } else if look.effect.is_some() {
        // Under the tube's curved glass the text keeps clear of the edge, as with
        // a palette; the terminal's own colours are kept.
        command += " -o window.padding.x=10 -o window.padding.y=8";
    }
    command + program
}

/// Alacritty's settings for each palette: its 16 colours, the text, cursor and
/// selection colours, and padding so the text keeps clear of the glass's edge.
pub(crate) fn palette_options(palette: TerminalPalette) -> Vec<String> {
    match palette {
        // Every colour a shade of green, so programs stay readable in one phosphor.
        TerminalPalette::GreenPhosphor => {
            let normal = [
                "#06140a", "#3fbf63", "#5fe082", "#8dffa8", "#2f9e52", "#4fcf73", "#6ff094",
                "#9dffb5",
            ];
            let bright = [
                "#2a6e3e", "#6ff094", "#9dffb5", "#c6ffd4", "#4fcf73", "#8dffa8", "#b0ffc4",
                "#e0ffe8",
            ];
            let names = [
                "black", "red", "green", "yellow", "blue", "magenta", "cyan", "white",
            ];
            let mut options = vec![
                "colors.primary.background=\"#06140a\"".to_string(),
                "colors.primary.foreground=\"#7dffa0\"".to_string(),
                "colors.cursor.text=\"#06140a\"".to_string(),
                "colors.cursor.cursor=\"#9dffb5\"".to_string(),
                "colors.selection.text=\"#06140a\"".to_string(),
                "colors.selection.background=\"#5fe082\"".to_string(),
                "window.padding.x=10".to_string(),
                "window.padding.y=8".to_string(),
            ];
            for (i, name) in names.iter().enumerate() {
                options.push(format!("colors.normal.{name}=\"{}\"", normal[i]));
                options.push(format!("colors.bright.{name}=\"{}\"", bright[i]));
            }
            options
        }
    }
}

pub(crate) fn dock(inner: &Inner, area: Option<Area>, which: Docked) -> Result<TerminalDock> {
    let names = &inner.config.names;
    let socket = &inner.config.socket;
    let _one_at_a_time = inner.retrieving.lock().unwrap();
    if let Docked::Browser(pid) = which {
        // From now on its window is the browser, never the dashboard.
        crate::update(inner, |state| {
            state.model.browser_pid = Some(i64::from(pid))
        });
    }
    let (dashboard, existing) = {
        let state = inner.state.lock().unwrap();
        if !state.connected {
            return Err(Error::Unsupported("not connected to Umbriel".into()));
        }
        let dashboard = state
            .model
            .dashboard_window(names)
            .filter(|w| w.visible)
            .cloned()
            .ok_or_else(|| {
                Error::Conflict(format!(
                    "PhaseShift is not showing; the {} is placed when it is",
                    which.name()
                ))
            })?;
        (dashboard, which.find(&state.model, names))
    };
    let act = |message: serde_json::Value| {
        request(socket, &message).map_err(|e| Error::Conflict(format!("Umbriel refused: {e}")))
    };
    let mut done = TerminalDock::default();

    // Out of sight: PhaseShift paints over the tile when it is not docked there, and
    // the focused window of a scratchpad is drawn on top, so focusing PhaseShift
    // covers the docked window. (Umbriel cannot minimize a window in a scratchpad.)
    let Some(area) = area else {
        if let Some(window) = existing {
            let focused = request(socket, &json!({"cmd": "focused-window"}))
                .ok()
                .and_then(|f| f["id"].as_str().map(str::to_owned));
            if window.scratchpad == names.dashboard
                && window.visible
                && focused.as_deref() != Some(dashboard.id.as_str())
            {
                act(json!({"cmd": "action", "action": "window-focus", "window": dashboard.id}))?;
            }
            done.covered = window.scratchpad == names.dashboard;
            done.window = Some(window.id);
        }
        return Ok(done);
    };
    if area.width < 80 || area.height < 60 || dashboard.w <= 0 || dashboard.h <= 0 {
        return Err(Error::Invalid(format!(
            "the {} area is too small",
            which.name()
        )));
    }

    let focused_before = request(socket, &json!({"cmd": "focused-window"}))
        .ok()
        .and_then(|f| f["id"].as_str().map(str::to_owned));

    // Start the terminal if it is not open; wait for a browser that has only just
    // been started to show its window.
    let window = match (existing, which) {
        (Some(window), _) => window,
        (None, Docked::Terminal(look)) => {
            act(json!({"cmd": "action", "action": "spawn-floating",
                       "command": terminal_command(&inner.config.terminal_command, look)}))?;
            done.opened = true;
            wait_for(inner, Duration::from_secs(8), |m| which.find(m, names)).ok_or_else(|| {
                Error::Conflict(format!(
                    "the terminal did not open (ran “{}”); is Alacritty installed?",
                    inner.config.terminal_command
                ))
            })?
        }
        (None, Docked::Browser(_)) => {
            wait_for(inner, Duration::from_secs(15), |m| which.find(m, names))
                .ok_or_else(|| Error::Conflict("the Mini browser's window did not appear".into()))?
        }
    };
    let id = window.id.clone();
    done.window = Some(id.clone());

    // With PhaseShift, floating.
    if window.scratchpad != names.dashboard || !window.floating {
        act(json!({"cmd": "action", "action": "window-focus", "window": id}))?;
        if !window.floating {
            act(json!({"cmd": "action", "action": "window-toggle-floating", "window": id}))?;
        }
        if window.scratchpad != names.dashboard {
            act(
                json!({"cmd": "action", "action": "window-move-to-scratchpad",
                       "scratchpad": names.dashboard}),
            )?;
            // A window that opened on the workspace and took the focus (Chromium without
            // Puck's Umbriel rule) put PhaseShift's modal scratchpad away; focusing
            // PhaseShift brings it back (harmless when it is showing), with the window
            // now in it.
            act(json!({"cmd": "action", "action": "window-focus", "window": dashboard.id}))?;
        }
        wait_for(inner, Duration::from_secs(3), |m| {
            which
                .find(m, names)
                .filter(|t| t.id == id && t.scratchpad == names.dashboard && t.visible)
                .map(|_| ())
        })
        .ok_or_else(|| Error::Conflict(format!("the {} did not join PhaseShift", which.name())))?;
        done.moved = true;
    }

    // Size and place, unless it is already there. A window that has just opened
    // may still apply its own first size after ours, so check and try once more.
    let (x, y) = (i64::from(area.x), i64::from(area.y));
    let (want_x, want_y) = (dashboard.x + x, dashboard.y + y);
    let off = |a: i64, b: i64| (a - b).abs() > SLACK;
    let in_place = |t: &Window| {
        !off(t.x, want_x)
            && !off(t.y, want_y)
            && !off(t.w, i64::from(area.width))
            && !off(t.h, i64::from(area.height))
    };
    let fraction = |part: u32, whole: i64| (f64::from(part) / whole as f64).clamp(0.05, 1.0);
    for _attempt in 0..2 {
        if current(inner, &id).is_some_and(|t| in_place(&t)) {
            break;
        }
        act(json!({"cmd": "action", "action": "window-focus", "window": id}))?;
        act(
            json!({"cmd": "action", "action": "window-set-primary-extent",
                   "fraction": fraction(area.width, dashboard.w)}),
        )?;
        act(
            json!({"cmd": "action", "action": "window-set-secondary-extent",
                   "fraction": fraction(area.height, dashboard.h)}),
        )?;
        act(
            json!({"cmd": "action", "action": "window-move-to", "anchor": "top_left",
                   "x": x, "y": y, "window": id}),
        )?;
        wait_for(inner, Duration::from_secs(2), |m| {
            which.find(m, names).filter(|t| in_place(t)).map(|_| ())
        });
        done.moved = true;
    }

    // The effect over the terminal: put on or taken off each time it is placed.
    if let Docked::Terminal(look) = which {
        apply_effect(inner, &id, look.effect);
    }

    // Give focus back to whatever had it: normally PhaseShift, or the docked window
    // itself when it had it (the Mini browser's page, when Alt opened its bar: handing
    // the keyboard to PhaseShift then made Umbriel, set to move the pointer with focus,
    // throw the pointer to the screen's centre). A window that took the focus as
    // it opened (Chromium does) had it "before" without being given it: then PhaseShift
    // gets it.
    if done.moved || done.opened {
        let back = focused_before
            .filter(|before| !done.opened || *before != id)
            .or_else(|| {
                let state = inner.state.lock().unwrap();
                state.model.dashboard_window(names).map(|w| w.id.clone())
            });
        if let Some(back) = back {
            let _ = act(json!({"cmd": "action", "action": "window-focus", "window": back}));
        }
    }
    Ok(done)
}

/// The name of Umbriel's preset for each effect: Puck's own, installed with Puck and
/// included from its `puck.toml` (`deploy/umbriel/effects/`).
pub(crate) fn effect_preset(effect: TerminalEffect) -> &'static str {
    match effect {
        TerminalEffect::Crt => "puck-crt",
    }
}

/// The Umbriel request that puts `effect` on window `id`, or takes Puck's off (`None`:
/// Umbriel's own choice for the window again, normally none).
pub(crate) fn effect_request(id: &str, effect: Option<TerminalEffect>) -> serde_json::Value {
    match effect {
        Some(effect) => json!({"cmd": "action", "action": "effect-window-set",
                               "effect": effect_preset(effect), "window": id}),
        None => json!({"cmd": "action", "action": "effect-window-reset", "window": id}),
    }
}

/// Put the effect over the docked terminal's window, or take it off. Asks
/// Umbriel only when the window or the effect changed since the last time. A refusal
/// (Puck's preset not installed, say) is logged, not an error: the terminal works
/// without its effect, and the next placing tries again.
fn apply_effect(inner: &Inner, id: &str, effect: Option<TerminalEffect>) {
    let mut last = inner.terminal_effect.lock().unwrap();
    if last
        .as_ref()
        .is_some_and(|(window, shown)| window == id && *shown == effect)
    {
        return;
    }
    match request(&inner.config.socket, &effect_request(id, effect)) {
        Ok(_) => *last = Some((id.to_owned(), effect)),
        Err(e) if inner.config.log => eprintln!("Puck: the terminal's effect was not changed: {e}"),
        Err(_) => {}
    }
}

/// Give the keyboard to the Mini browser's page (`page`) or to the dashboard. Inside
/// one scratchpad the focused window is drawn on top, so this also decides whether
/// Puck's URL bar (painted by the dashboard) shows over the page.
pub(crate) fn focus_browser(inner: &Inner, pid: u32, page: bool) -> Result<()> {
    let names = &inner.config.names;
    let target = {
        let state = inner.state.lock().unwrap();
        if !state.connected {
            return Err(Error::Unsupported("not connected to Umbriel".into()));
        }
        let window = if page {
            state.model.browser_window(i64::from(pid))
        } else {
            state.model.dashboard_window(names)
        };
        window
            .filter(|w| w.visible)
            .map(|w| w.id.clone())
            .ok_or_else(|| {
                Error::Conflict(if page {
                    "the Mini browser is not showing".into()
                } else {
                    "PhaseShift is not showing".to_string()
                })
            })?
    };
    request(
        &inner.config.socket,
        &json!({"cmd": "action", "action": "window-focus", "window": target}),
    )
    .map(|_| ())
    .map_err(|e| Error::Conflict(format!("Umbriel refused: {e}")))
}

pub(crate) fn current(inner: &Inner, id: &str) -> Option<Window> {
    inner.state.lock().unwrap().model.window(id).cloned()
}

/// Wait until `probe` finds what it looks for in Umbriel's reported state.
pub(crate) fn wait_for<T>(
    inner: &Inner,
    timeout: Duration,
    mut probe: impl FnMut(&crate::model::Model) -> Option<T>,
) -> Option<T> {
    let deadline = Instant::now() + timeout;
    let mut state = inner.state.lock().unwrap();
    loop {
        if let Some(found) = probe(&state.model) {
            return Some(found);
        }
        let now = Instant::now();
        if !state.connected || now >= deadline {
            return None;
        }
        state = inner.changed.wait_timeout(state, deadline - now).unwrap().0;
    }
}

#[cfg(test)]
mod tests {
    use super::TerminalLook;
    use super::terminal_command;
    use super::{TerminalPalette, palette_options};

    #[test]
    fn alacritty_gets_the_requested_opacity_and_size_only() {
        let base = "alacritty --class puck.terminal";
        let look = |opacity, font_size| TerminalLook {
            opacity,
            font_size,
            palette: None,
            effect: None,
        };
        assert_eq!(
            terminal_command(base, look(Some(0.85), None)),
            "alacritty --class puck.terminal -o window.opacity=0.85 \
             -o colors.transparent_background_colors=true"
        );
        assert_eq!(
            terminal_command(base, look(Some(3.0), None)),
            format!("{base} -o window.opacity=1.00 -o colors.transparent_background_colors=true")
        );
        assert_eq!(terminal_command(base, look(None, None)), base);
        assert_eq!(terminal_command(base, look(Some(f64::NAN), None)), base);
        assert_eq!(
            terminal_command("foot --app-id x", look(Some(0.5), Some(14.0))),
            "foot --app-id x"
        );
        // The chosen size, kept within 4–72 points.
        assert_eq!(
            terminal_command(base, look(None, Some(13.5))),
            format!("{base} -o font.size=13.5")
        );
        assert_eq!(
            terminal_command(base, look(Some(0.85), Some(200.0))),
            format!(
                "{base} -o window.opacity=0.85 -o colors.transparent_background_colors=true \
                 -o font.size=72"
            )
        );
        assert_eq!(terminal_command(base, look(None, Some(f64::NAN))), base);
    }

    #[test]
    fn options_go_before_the_program_alacritty_runs() {
        // The launcher runs inside the docked Alacritty; its look is Alacritty's.
        let base = "alacritty --class puck.terminal -e /lib/puck/bin/puck-launch";
        let look = TerminalLook {
            opacity: Some(0.85),
            font_size: Some(12.0),
            palette: None,
            effect: None,
        };
        assert_eq!(
            terminal_command(base, look),
            "alacritty --class puck.terminal -o window.opacity=0.85 \
             -o colors.transparent_background_colors=true -o font.size=12 \
             -e /lib/puck/bin/puck-launch"
        );
        let plain = TerminalLook {
            opacity: None,
            font_size: None,
            palette: None,
            effect: None,
        };
        assert_eq!(terminal_command(base, plain), base);
    }

    // Under the tube without a palette, only the padding is added: the
    // terminal's own colours stay.
    #[test]
    fn the_tube_alone_adds_padding_and_keeps_the_colours() {
        use super::TerminalEffect;
        let look = TerminalLook {
            opacity: Some(1.0),
            font_size: None,
            palette: None,
            effect: Some(TerminalEffect::Crt),
        };
        let command = terminal_command("alacritty --class puck.terminal -e /x/launch", look);
        assert!(command.contains(" -o window.padding.x=10 -o window.padding.y=8"));
        assert!(!command.contains("colors.primary"));
        assert!(command.ends_with(" -e /x/launch"));
    }

    // The CRT tube is Puck's own preset, put on one window by its id; no effect
    // takes Puck's off again, back to Umbriel's own choice for the window.
    #[test]
    fn the_crt_effect_is_asked_for_by_preset_and_window() {
        use super::{TerminalEffect, effect_request};
        assert_eq!(
            effect_request("w1", Some(TerminalEffect::Crt)),
            serde_json::json!({"cmd": "action", "action": "effect-window-set",
                               "effect": "puck-crt", "window": "w1"})
        );
        assert_eq!(
            effect_request("w1", None),
            serde_json::json!({"cmd": "action", "action": "effect-window-reset", "window": "w1"})
        );
    }

    #[test]
    fn the_green_phosphor_palette_is_quoted_and_comes_before_the_program() {
        // Every option single-quoted for /bin/sh, before `-e`.
        let base = "alacritty --class puck.terminal -e /lib/puck/bin/puck-launch";
        let look = TerminalLook {
            opacity: Some(1.0),
            font_size: None,
            palette: Some(TerminalPalette::GreenPhosphor),
            effect: None,
        };
        let command = terminal_command(base, look);
        assert!(command.starts_with(
            "alacritty --class puck.terminal -o window.opacity=1.00 \
             -o colors.transparent_background_colors=true \
             -o 'colors.primary.background=\"#06140a\"' -o 'colors.primary.foreground=\"#7dffa0\"'"
        ));
        assert!(command.ends_with(" -e /lib/puck/bin/puck-launch"));
        let options = palette_options(TerminalPalette::GreenPhosphor);
        assert_eq!(options.len(), 8 + 16);
        for option in &options {
            assert!(command.contains(&format!(" -o '{option}'")));
            // Nothing that could end the quoting or start another command.
            assert!(!option.contains('\'') && !option.contains(';') && !option.contains('$'));
        }
        // Not for other terminals.
        assert_eq!(terminal_command("foot --app-id x", look), "foot --app-id x");
    }
}

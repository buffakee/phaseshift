//! Puck's picture of Umbriel, rebuilt from event-stream snapshots. No sockets here,
//! so every rule below can be tested on its own.
//!
//! Rules:
//! - A window is parked while Umbriel lists it in the parked scratchpad.
//! - The dashboard is showing while a window of the dashboard scratchpad is visible.
//! - The summoning workspace ("origin") is the workspace shown on the dashboard's
//!   monitor at the moment the dashboard appears. A scratchpad covers workspaces
//!   without switching them, so that workspace stays active underneath. It is kept
//!   by stable id, because position numbers change when workspaces come and go.
use crate::ipc::{Event, Output, Window, Workspace};
use puck_core::desktop::{
    BorrowedWindow, DesktopStatus, ParkedWindow, TerminalWindow, WorkspaceRef,
};
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// A parked window in use over the dashboard (Alt+click). While borrowed it
/// is in the dashboard's scratchpad (or on its way there and back, briefly on the
/// summoning workspace), yet it is still one of Puck's parked windows: listed in its
/// place, never taken for the dashboard, and brought back by recovery.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Borrow {
    pub id: String,
    /// It was tiled before it was borrowed, so it is made tiled again when it goes
    /// back (Umbriel then remembers that for a later retrieval).
    pub tiled: bool,
}

/// The scratchpad names Puck uses, and the app id of the docked
/// terminal, which shares the dashboard's scratchpad.
#[derive(Clone, Debug)]
pub struct Names {
    pub dashboard: String,
    pub parked: String,
    pub terminal: String,
}

impl Default for Names {
    fn default() -> Self {
        Self {
            dashboard: "puck".into(),
            parked: "puck-parked".into(),
            terminal: "puck.terminal".into(),
        }
    }
}

#[derive(Debug, Default)]
pub struct Model {
    windows: Option<Vec<Window>>,
    workspaces: Option<Vec<Workspace>>,
    outputs: Option<Vec<Output>>,
    /// Parked window ids, oldest first. Umbriel's list order is not parking order.
    parked_order: Vec<String>,
    dashboard_visible: bool,
    /// Stable id of the summoning workspace, while the dashboard is showing.
    origin: Option<String>,
    /// The Mini browser's process, once the service has asked for it to be
    /// docked. Its window shares the dashboard's scratchpad but is not the dashboard.
    pub browser_pid: Option<i64>,
    /// The parked window in use over the dashboard, if any. Forgotten
    /// when that window closes.
    pub borrowed: Option<Borrow>,
}

/// Chromium names an app window's Wayland app id after its address
/// ("chrome-<host>__<path>-<profile>") and ignores `--class`;
/// such a window is never the dashboard.
const CHROMIUM_APP_PREFIX: &str = "chrome-";

/// The settings window is opened over PhaseShift in its scratchpad. It
/// comes from the same Quickshell process as PhaseShift, so only its title tells them
/// apart (ui/shell.qml `settingsWindow`, and the window rule in deploy/umbriel/puck.toml).
pub const SETTINGS_TITLE: &str = "Puck Settings";

impl Model {
    /// A fresh picture that already knows the borrowed window (from the marker file,
    /// or kept across a reconnection).
    pub fn with_borrowed(borrowed: Option<Borrow>) -> Self {
        Self {
            borrowed,
            ..Self::default()
        }
    }

    /// All three families have arrived at least once.
    pub fn ready(&self) -> bool {
        self.windows.is_some() && self.workspaces.is_some() && self.outputs.is_some()
    }

    pub fn apply(&mut self, names: &Names, event: Event) {
        match event {
            Event::Windows(windows) => self.windows = Some(windows),
            Event::Workspaces(workspaces) => self.workspaces = Some(workspaces),
            Event::Outputs(outputs) => self.outputs = Some(outputs),
            Event::Other => return,
        }
        if self.ready() {
            self.update(names);
        }
    }

    fn windows(&self) -> &[Window] {
        self.windows.as_deref().unwrap_or_default()
    }

    fn update(&mut self, names: &Names) {
        if let Some(borrow) = &self.borrowed
            && self.window(&borrow.id).is_none()
        {
            self.borrowed = None;
        }
        let parked: Vec<String> = self
            .windows()
            .iter()
            .filter(|w| w.scratchpad == names.parked || self.is_borrowed(&w.id))
            .map(|w| w.id.clone())
            .collect();
        self.parked_order.retain(|id| parked.contains(id));
        for id in parked {
            if !self.parked_order.contains(&id) {
                self.parked_order.push(id);
            }
        }

        let dashboard = self
            .windows()
            .iter()
            .find(|w| self.is_dashboard(names, w) && w.visible)
            .map(|w| w.output.clone());
        match dashboard {
            Some(output) => {
                // Remember the origin when the dashboard appears (or as soon as it
                // can be worked out, if workspaces were not known at that moment).
                if !self.dashboard_visible || self.origin.is_none() {
                    self.origin = self.active_workspace_on(&output);
                }
                self.dashboard_visible = true;
            }
            None => {
                self.dashboard_visible = false;
                self.origin = None;
            }
        }
    }

    fn active_workspace_on(&self, output: &str) -> Option<String> {
        let from_outputs = self
            .outputs
            .iter()
            .flatten()
            .find(|o| o.name == output)
            .and_then(|o| o.active_workspace.clone());
        from_outputs.or_else(|| {
            self.workspaces
                .iter()
                .flatten()
                .find(|w| w.output == output && w.active)
                .map(|w| w.id.clone())
        })
    }

    pub fn workspace(&self, id: &str) -> Option<&Workspace> {
        self.workspaces.iter().flatten().find(|w| w.id == id)
    }

    pub fn window(&self, id: &str) -> Option<&Window> {
        self.windows().iter().find(|w| w.id == id)
    }

    /// Parked, or borrowed (still Puck's: listed, recovered).
    pub fn is_parked(&self, id: &str) -> bool {
        self.parked_order.iter().any(|p| p == id)
    }

    /// The window is the one in use over the dashboard.
    pub fn is_borrowed(&self, id: &str) -> bool {
        self.borrowed.as_ref().is_some_and(|b| b.id == id)
    }

    /// Where a retrieved window goes now, and whether that is the summoning
    /// workspace. While the dashboard is hidden (a retrieval from `puckctl`, say)
    /// or the origin has disappeared, the focused workspace is used instead.
    pub fn target(&self) -> Option<(&Workspace, bool)> {
        // A workspace on no monitor (Umbriel 1.0 lists those, without an index) cannot
        // be addressed, so the focused one is used instead.
        if self.dashboard_visible
            && let Some(origin) = self.origin.as_deref().and_then(|id| self.workspace(id))
            && !origin.output.is_empty()
        {
            return Some((origin, true));
        }
        self.workspaces
            .iter()
            .flatten()
            .find(|w| w.focused)
            .map(|w| (w, false))
    }

    /// The dashboard (PhaseShift) is showing.
    pub fn dashboard_visible(&self) -> bool {
        self.dashboard_visible
    }

    /// The workspace keyboard focus is on.
    pub fn focused_workspace(&self) -> Option<&Workspace> {
        self.workspaces.iter().flatten().find(|w| w.focused)
    }

    /// Parked windows, oldest first.
    pub fn parked(&self) -> Vec<&Window> {
        self.parked_order
            .iter()
            .filter_map(|id| self.window(id))
            .collect()
    }

    /// Where the recovery shortcut puts every parked window, whether
    /// that is a new workspace, and an explanation when it is not.
    ///
    /// A monitor with dynamic workspaces always keeps an empty workspace at its end
    /// and adds another as soon as that one gains a window (Umbriel's
    /// `docs/user/workspaces.md`), so that empty last workspace *is* the new one.
    /// `fixed` says the focused monitor has a fixed list instead (see
    /// [`is_fixed_inventory`]): there is no spare workspace, so the current one is
    /// used and the reply says so. If a dynamic monitor's last workspace is somehow
    /// not empty, the current one is used too, rather than mixing windows into it.
    pub fn recovery_target(&self, fixed: bool) -> Option<(&Workspace, bool, Option<String>)> {
        let focused = self.focused_workspace()?;
        if fixed {
            return Some((
                focused,
                false,
                Some(format!(
                    "monitor {} has a fixed list of workspaces, so there is no new one to \
                     open; the windows came back to the workspace you are on",
                    focused.output
                )),
            ));
        }
        let last = self
            .workspaces
            .iter()
            .flatten()
            .filter(|w| w.output == focused.output)
            .max_by_key(|w| w.index)?;
        if last.window_count == 0 {
            Some((last, true, None))
        } else {
            Some((
                focused,
                false,
                Some(format!(
                    "monitor {} had no empty workspace at its end, so the windows came \
                     back to the workspace you are on",
                    focused.output
                )),
            ))
        }
    }

    /// The window is out of every scratchpad and on the given workspace.
    pub fn arrived(&self, window: &str, workspace: &str) -> bool {
        self.window(window)
            .is_some_and(|w| w.scratchpad.is_empty() && w.workspace == workspace)
    }

    /// Whether a window is the dashboard's own: in its scratchpad, and neither the
    /// docked terminal, the Mini browser, the settings window nor a borrowed parked window.
    fn is_dashboard(&self, names: &Names, w: &Window) -> bool {
        w.scratchpad == names.dashboard
            && w.title != SETTINGS_TITLE
            && !self.is_borrowed(&w.id)
            && w.app_id != names.terminal
            && !w.app_id.starts_with(CHROMIUM_APP_PREFIX)
            && self.browser_pid.is_none_or(|pid| w.pid != pid)
    }

    /// The settings window, the newest one, while it is in the dashboard's
    /// scratchpad.
    pub fn settings_window(&self, names: &Names) -> Option<&Window> {
        self.windows()
            .iter()
            .rev()
            .find(|w| w.scratchpad == names.dashboard && w.title == SETTINGS_TITLE)
    }

    /// The dashboard's own window (in its scratchpad, not a docked window).
    pub fn dashboard_window(&self, names: &Names) -> Option<&Window> {
        self.windows().iter().find(|w| self.is_dashboard(names, w))
    }

    /// The Mini browser's window: the newest one of the given process.
    pub fn browser_window(&self, pid: i64) -> Option<&Window> {
        self.windows().iter().rev().find(|w| w.pid == pid)
    }

    /// The docked terminal's window: the newest one with the terminal's app id.
    pub fn terminal_window(&self, names: &Names) -> Option<&Window> {
        self.windows()
            .iter()
            .rev()
            .find(|w| w.app_id == names.terminal)
    }

    pub fn status_for(&self, names: &Names, connected: bool) -> DesktopStatus {
        let mut status = self.status(connected);
        if status.connected {
            let docked = |w: &Window| TerminalWindow {
                id: w.id.clone(),
                x: w.x,
                y: w.y,
                width: w.w.max(0) as u32,
                height: w.h.max(0) as u32,
                visible: w.visible,
                minimized: w.minimized,
                docked: w.scratchpad == names.dashboard,
            };
            status.terminal = self.terminal_window(names).map(docked);
            status.browser = self
                .browser_pid
                .and_then(|pid| self.browser_window(pid))
                .map(docked);
            status.borrowed = self.borrowed_status(names);
            status.settings = self.settings_status(names);
        }
        status
    }

    pub fn status(&self, connected: bool) -> DesktopStatus {
        if !connected || !self.ready() {
            return DesktopStatus::default();
        }
        let parked = self
            .parked_order
            .iter()
            .filter_map(|id| self.window(id))
            .map(|w| ParkedWindow {
                id: w.id.clone(),
                app_id: w.app_id.clone(),
                title: w.title.clone(),
                pid: (w.pid > 0).then_some(w.pid),
                width: w.w.max(0) as u32,
                height: w.h.max(0) as u32,
                parent: (!w.parent.is_empty()).then(|| w.parent.clone()),
                urgent: w.urgent,
                preview: None,
                borrowed: self.is_borrowed(&w.id),
            })
            .collect();
        DesktopStatus {
            connected: true,
            dashboard_visible: self.dashboard_visible,
            parked,
            origin: self
                .origin
                .as_deref()
                .and_then(|id| self.workspace(id))
                .map(workspace_ref),
            terminal: None,
            browser: None,
            borrowed: None,
            settings: None,
        }
    }

    /// The settings window, while it is in the dashboard's scratchpad, positioned
    /// inside the dashboard window like the borrowed one.
    fn settings_status(&self, names: &Names) -> Option<BorrowedWindow> {
        let dashboard = self.dashboard_window(names)?;
        let window = self.settings_window(names)?;
        Some(BorrowedWindow {
            id: window.id.clone(),
            x: window.x - dashboard.x,
            y: window.y - dashboard.y,
            width: window.w.max(0) as u32,
            height: window.h.max(0) as u32,
            visible: window.visible,
        })
    }

    /// The borrowed window, once it is with the dashboard, positioned inside the
    /// dashboard window (where the dashboard leaves its hole).
    fn borrowed_status(&self, names: &Names) -> Option<BorrowedWindow> {
        let window = self.window(&self.borrowed.as_ref()?.id)?;
        let dashboard = self.dashboard_window(names)?;
        (window.scratchpad == names.dashboard).then(|| BorrowedWindow {
            id: window.id.clone(),
            x: window.x - dashboard.x,
            y: window.y - dashboard.y,
            width: window.w.max(0) as u32,
            height: window.h.max(0) as u32,
            visible: window.visible,
        })
    }
}

/// Whether a monitor's `workspaces` setting (from `config-get`) is a fixed list:
/// a count such as `5` or a list of names. `"dynamic"` or no setting (Umbriel's
/// default, reported as an unknown key, so `None`) means dynamic.
pub fn is_fixed_inventory(setting: Option<&Value>) -> bool {
    match setting {
        Some(Value::Number(_) | Value::Array(_)) => true,
        Some(Value::String(text)) => {
            let text = text.trim();
            text.parse::<u32>().is_ok() || text.starts_with('[')
        }
        _ => false,
    }
}

pub fn workspace_ref(w: &Workspace) -> WorkspaceRef {
    WorkspaceRef {
        id: w.id.clone(),
        name: w.name.clone(),
        output: w.output.clone(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn window(id: &str, pad: &str, workspace: &str, output: &str, visible: bool) -> Window {
        Window {
            id: id.into(),
            app_id: format!("app.{id}"),
            title: id.into(),
            pid: -1,
            w: 800,
            h: 600,
            scratchpad: pad.into(),
            workspace: workspace.into(),
            output: output.into(),
            visible,
            ..Window::default()
        }
    }
    fn ws(id: &str, index: u32, output: &str, active: bool, focused: bool) -> Workspace {
        Workspace {
            id: id.into(),
            name: index.to_string(),
            index,
            output: output.into(),
            active,
            focused,
            window_count: 0,
            named: false,
        }
    }
    fn output(name: &str, active: &str) -> Output {
        Output {
            name: name.into(),
            enabled: true,
            focused: false,
            active_workspace: Some(active.into()),
        }
    }
    fn model(windows: Vec<Window>) -> Model {
        let names = Names::default();
        let mut m = Model::default();
        m.apply(
            &names,
            Event::Workspaces(vec![
                ws("A:1", 1, "A", false, false),
                ws("A:2", 2, "A", true, true),
                ws("B:1", 1, "B", true, false),
            ]),
        );
        m.apply(
            &names,
            Event::Outputs(vec![output("A", "A:2"), output("B", "B:1")]),
        );
        m.apply(&names, Event::Windows(windows));
        m
    }

    #[test]
    fn nothing_is_reported_until_every_family_arrived() {
        let names = Names::default();
        let mut m = Model::default();
        m.apply(
            &names,
            Event::Windows(vec![window("p", "puck-parked", "", "A", false)]),
        );
        assert_eq!(m.status(true), DesktopStatus::default());
        assert!(!m.is_parked("p"));
    }

    #[test]
    fn only_puck_parked_windows_are_listed_in_parking_order() {
        let names = Names::default();
        let mut m = model(vec![
            window("second", "puck-parked", "", "A", false),
            window("ordinary", "ordinary", "", "A", false),
            window("work", "", "A:2", "A", true),
        ]);
        let mut windows = m.windows().to_vec();
        windows.insert(0, window("third", "puck-parked", "", "A", false));
        m.apply(&names, Event::Windows(windows));
        let ids: Vec<_> = m.status(true).parked.into_iter().map(|p| p.id).collect();
        assert_eq!(ids, ["second", "third"]);
        assert!(!m.is_parked("ordinary") && !m.is_parked("work"));
        assert!(
            m.status(false).parked.is_empty(),
            "disconnected means unknown"
        );
    }

    #[test]
    fn origin_is_the_workspace_under_the_dashboard_and_survives_renumbering() {
        let names = Names::default();
        let mut m = model(vec![window("dash", "puck", "", "B", false)]);
        assert_eq!(
            m.target().map(|(w, o)| (w.id.as_str(), o)),
            Some(("A:2", false))
        );

        // Summoned on monitor B while keyboard focus was on A.
        m.apply(
            &names,
            Event::Windows(vec![window("dash", "puck", "", "B", true)]),
        );
        let status = m.status(true);
        assert!(status.dashboard_visible);
        assert_eq!(status.origin.unwrap().id, "B:1");

        // Monitor B switches workspace underneath (cannot happen visibly, but the
        // origin must not follow) and a workspace before it is removed.
        m.apply(
            &names,
            Event::Workspaces(vec![
                ws("A:2", 1, "A", true, true),
                ws("B:1", 2, "B", false, false),
            ]),
        );
        m.apply(
            &names,
            Event::Outputs(vec![output("A", "A:2"), output("B", "B:9")]),
        );
        let (target, to_origin) = m.target().unwrap();
        assert_eq!(
            (target.id.as_str(), target.index, to_origin),
            ("B:1", 2, true)
        );

        // Dismissed: no origin; retrieval goes to the focused workspace.
        m.apply(
            &names,
            Event::Windows(vec![window("dash", "puck", "", "B", false)]),
        );
        assert_eq!(m.status(true).origin, None);
        assert_eq!(
            m.target().map(|(w, o)| (w.id.as_str(), o)),
            Some(("A:2", false))
        );
    }

    #[test]
    fn a_vanished_origin_falls_back_to_the_focused_workspace() {
        let names = Names::default();
        let mut m = model(vec![window("dash", "puck", "", "B", true)]);
        m.apply(
            &names,
            Event::Workspaces(vec![ws("A:2", 1, "A", true, true)]),
        );
        assert_eq!(
            m.target().map(|(w, o)| (w.id.as_str(), o)),
            Some(("A:2", false))
        );
    }

    #[test]
    fn arrival_means_out_of_the_pad_and_on_the_workspace() {
        let names = Names::default();
        let mut m = model(vec![window("p", "puck-parked", "", "A", true)]);
        assert!(!m.arrived("p", "A:2"));
        m.apply(
            &names,
            Event::Windows(vec![window("p", "", "A:2", "A", true)]),
        );
        assert!(m.arrived("p", "A:2") && !m.is_parked("p"));
        let mut parked = window("q", "puck-parked", "", "A", false);
        parked.pid = 42;
        parked.parent = "p".into();
        m.apply(&names, Event::Windows(vec![parked]));
        let entry = &m.status(true).parked[0];
        assert_eq!((entry.pid, entry.parent.as_deref()), (Some(42), Some("p")));
    }

    #[test]
    fn recovery_goes_to_the_empty_last_workspace_of_the_focused_monitor() {
        // Focus is on A:2 (the last on A); B:1 is shown on B.
        let names = Names::default();
        let mut m = model(vec![window("p", "puck-parked", "", "A", false)]);
        // Dynamic monitor A: its last workspace (A:2) is empty, so it is the new one.
        let (target, new, note) = m.recovery_target(false).unwrap();
        assert_eq!((target.id.as_str(), new, note), ("A:2", true, None));

        // A:2 holds a window and Umbriel has not added a spare yet: current one, with a reason.
        let mut workspaces = m.workspaces.clone().unwrap();
        workspaces[1].window_count = 1;
        workspaces.push(ws("A:7", 3, "A", false, false));
        workspaces[3].window_count = 2;
        m.apply(&names, Event::Workspaces(workspaces.clone()));
        let (target, new, note) = m.recovery_target(false).unwrap();
        assert_eq!((target.id.as_str(), new), ("A:2", false));
        assert!(note.unwrap().contains("no empty workspace"));

        // Umbriel added the spare (A:8): that one is used, not B's.
        workspaces.push(ws("A:8", 4, "A", false, false));
        m.apply(&names, Event::Workspaces(workspaces));
        let (target, new, _) = m.recovery_target(false).unwrap();
        assert_eq!((target.id.as_str(), new), ("A:8", true));

        // A fixed list: the workspace you are on, and the reply says why.
        let (target, new, note) = m.recovery_target(true).unwrap();
        assert_eq!((target.id.as_str(), new), ("A:2", false));
        assert!(note.unwrap().contains("fixed list"));
        assert_eq!(
            m.parked().iter().map(|w| w.id.as_str()).collect::<Vec<_>>(),
            ["p"]
        );
    }

    #[test]
    fn reads_the_workspace_model_setting() {
        use serde_json::json;
        assert!(!is_fixed_inventory(None));
        assert!(!is_fixed_inventory(Some(&json!("dynamic"))));
        assert!(is_fixed_inventory(Some(&json!(5))));
        assert!(is_fixed_inventory(Some(&json!("5"))));
        assert!(is_fixed_inventory(Some(&json!(["web", "code"]))));
    }

    #[test]
    fn the_mini_browser_is_never_taken_for_the_dashboard() {
        let names = Names::default();
        // The browser's window comes first in the dashboard's scratchpad, visible.
        let mut browser = window("web", "puck", "", "A", true);
        browser.app_id = "chrome-example.org__-Default".into();
        browser.pid = 4242;
        let dash = window("dash", "puck", "", "A", false);
        let mut m = model(vec![browser.clone(), dash.clone()]);
        assert_eq!(
            m.dashboard_window(&names).map(|w| w.id.as_str()),
            Some("dash")
        );
        assert!(
            !m.status(true).dashboard_visible,
            "the browser alone is not PhaseShift"
        );

        // Recognised by process id too, whatever its app id.
        browser.app_id = "org.chromium.Chromium".into();
        m.browser_pid = Some(4242);
        m.apply(&names, Event::Windows(vec![browser, dash]));
        assert_eq!(
            m.dashboard_window(&names).map(|w| w.id.as_str()),
            Some("dash")
        );
        let status = m.status_for(&names, true);
        let docked = status.browser.expect("browser window reported");
        assert_eq!((docked.id.as_str(), docked.docked), ("web", true));
        assert!(status.terminal.is_none());
    }

    #[test]
    fn the_settings_window_is_never_taken_for_the_dashboard() {
        let names = Names::default();
        // Same process and app id as PhaseShift, first in its scratchpad, visible.
        let mut settings = window("set", "puck", "", "A", true);
        settings.app_id = "org.quickshell".into();
        settings.title = SETTINGS_TITLE.into();
        let mut dash = window("dash", "puck", "", "A", false);
        dash.app_id = "org.quickshell".into();
        dash.title = "Puck".into();
        let m = model(vec![settings, dash]);
        assert_eq!(
            m.dashboard_window(&names).map(|w| w.id.as_str()),
            Some("dash")
        );
        assert!(
            !m.status(true).dashboard_visible,
            "the settings window alone is not PhaseShift"
        );
        // Reported inside the dashboard window, for its see-through spot.
        let mut windows = m.windows().to_vec();
        windows[0].x = 300;
        windows[0].y = 140;
        windows[1].x = 0;
        windows[1].y = 40;
        let m = model(windows);
        let spot = m
            .status_for(&names, true)
            .settings
            .expect("settings reported");
        assert_eq!((spot.id.as_str(), spot.x, spot.y), ("set", 300, 100));
    }

    #[test]
    fn a_borrowed_window_stays_listed_in_its_place_and_is_never_the_dashboard() {
        let names = Names::default();
        let mut dash = window("dash", "puck", "", "A", true);
        (dash.x, dash.y, dash.w, dash.h) = (0, 40, 1280, 760);
        let older = window("old", "puck-parked", "", "A", false);
        let parked = window("ed", "puck-parked", "", "A", false);
        let newer = window("new", "puck-parked", "", "A", false);
        let mut m = model(vec![
            dash.clone(),
            older.clone(),
            parked.clone(),
            newer.clone(),
        ]);
        let order = |m: &Model| {
            m.status(true)
                .parked
                .into_iter()
                .map(|w| w.id)
                .collect::<Vec<_>>()
        };
        assert_eq!(order(&m), ["old", "ed", "new"]);

        // On its way: briefly on the summoning workspace. Still listed, in its place.
        m.borrowed = Some(Borrow {
            id: "ed".into(),
            tiled: true,
        });
        let mut moving = parked.clone();
        (moving.scratchpad, moving.workspace) = (String::new(), "A:1".into());
        m.apply(
            &names,
            Event::Windows(vec![dash.clone(), older.clone(), moving, newer.clone()]),
        );
        assert_eq!(order(&m), ["old", "ed", "new"]);
        assert!(
            m.status_for(&names, true).borrowed.is_none(),
            "not with PhaseShift yet"
        );

        // Over PhaseShift: in the dashboard's scratchpad, listed, marked, not the dashboard.
        let mut over = window("ed", "puck", "", "A", true);
        (over.x, over.y, over.w, over.h) = (96, 97, 1088, 646);
        m.apply(
            &names,
            Event::Windows(vec![over, dash.clone(), older.clone(), newer.clone()]),
        );
        assert_eq!(order(&m), ["old", "ed", "new"]);
        assert!(m.is_parked("ed"));
        assert_eq!(
            m.dashboard_window(&names).map(|w| w.id.as_str()),
            Some("dash")
        );
        let status = m.status_for(&names, true);
        assert!(status.dashboard_visible);
        assert!(status.parked[1].borrowed && !status.parked[0].borrowed);
        let hole = status.borrowed.expect("reported over PhaseShift");
        // Inside the dashboard window, not on screen.
        assert_eq!(
            (hole.x, hole.y, hole.width, hole.height, hole.visible),
            (96, 57, 1088, 646, true)
        );

        // It closes: forgotten.
        m.apply(&names, Event::Windows(vec![dash, older, newer]));
        assert!(m.borrowed.is_none());
        assert_eq!(order(&m), ["old", "new"]);
    }
}

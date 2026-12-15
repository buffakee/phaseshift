//! What Puck needs from the desktop, independent of any particular compositor.
//!
//! Shared code (the service, its protocol, the dashboard) only talks to a
//! [`DesktopBackend`]. Compositor-specific adapters live in their own crates; the
//! first is `puck-umbriel`. An adapter reports only what it actually does, and
//! [`Unconnected`] (used when no adapter is configured) reports nothing.
use crate::{Error, Result};
use serde::{Deserialize, Serialize};

/// What the configured adapter can do. Fixed for the adapter; whether it is
/// reachable right now is [`DesktopStatus::connected`].
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Capabilities {
    /// `"none"` or the adapter's name, for example `"umbriel"`.
    pub backend: &'static str,
    /// Parked windows live in a collection of their own, separate from the
    /// desktop's ordinary scratchpad.
    pub independent_parking: bool,
    /// The service knows which windows are parked and announces changes.
    pub parked_list: bool,
    /// The service remembers which workspace the dashboard was summoned from.
    pub summon_origin: bool,
    /// The service can bring a parked window back to an ordinary workspace.
    pub retrieve: bool,
    /// Real images of parked windows, including hidden ones, for previews.
    /// Set by the service when its preview keeper can capture windows.
    pub hidden_capture: bool,
}

/// A window that is currently parked. Identifiers belong to the running compositor
/// session; they are never stored and must not be reused after it restarts.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct ParkedWindow {
    pub id: String,
    pub app_id: String,
    pub title: String,
    /// Process id, when the application reports one.
    pub pid: Option<i64>,
    /// Last known size in logical pixels (the preview's aspect ratio).
    pub width: u32,
    pub height: u32,
    /// The window this one belongs to, for example a save prompt's main window.
    pub parent: Option<String>,
    /// The application asked for attention.
    pub urgent: bool,
    /// A real image of the window, when one has been captured. Adapters leave
    /// it `None`; the service's preview keeper fills it in.
    pub preview: Option<Preview>,
    /// It is in use over the dashboard right now (Alt+click): out of the
    /// parked collection for the moment, but still Puck's and still listed, in its
    /// place, so it goes back there.
    pub borrowed: bool,
}

/// A captured image of a parked window, as a PNG file the dashboard can show.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Preview {
    /// Absolute path of the PNG, in the service's private runtime folder. The file
    /// is replaced whole on each refresh, never written in place.
    pub path: String,
    /// Size of the image in pixels (a scaled-down copy of the window).
    pub width: u32,
    pub height: u32,
    /// Increases with every new image of this window, so a client knows to reload.
    pub serial: u64,
}

/// An ordinary workspace, by the compositor's stable id plus how to show it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct WorkspaceRef {
    /// Stable id: survives renumbering and moving to another monitor.
    pub id: String,
    /// What the user sees, for example `"2"` or `"Web"`.
    pub name: String,
    /// The monitor it is on right now.
    pub output: String,
}

/// Puck's current view of the desktop, sent to clients in `desktop` events.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct DesktopStatus {
    /// The adapter is following the compositor right now.
    pub connected: bool,
    /// The dashboard is showing.
    pub dashboard_visible: bool,
    /// Parked windows, in the order they were parked (as far as Puck saw).
    pub parked: Vec<ParkedWindow>,
    /// While the dashboard is showing: the workspace it was summoned from, where a
    /// retrieved window goes. `None` while it is hidden.
    pub origin: Option<WorkspaceRef>,
    /// The docked terminal's window, while it is open.
    pub terminal: Option<TerminalWindow>,
    /// The Mini browser's window, once Puck has docked it, while it is open.
    pub browser: Option<TerminalWindow>,
    /// The parked window in use over the dashboard, while it is with it.
    pub borrowed: Option<BorrowedWindow>,
    /// Puck's own settings window over the dashboard, while it is there, in
    /// the same form (`id` is the compositor's window id): the dashboard leaves a hole.
    pub settings: Option<BorrowedWindow>,
}

/// A parked window in use over the dashboard (Alt+click). The dashboard
/// leaves a see-through, click-through hole where it is.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct BorrowedWindow {
    pub id: String,
    /// Position **inside the dashboard window** (not on screen) and size, in
    /// logical pixels, so the dashboard can leave its hole there directly.
    pub x: i64,
    pub y: i64,
    pub width: u32,
    pub height: u32,
    /// Shown (with the dashboard).
    pub visible: bool,
}

/// A docked window (the terminal or the Mini browser) as the compositor
/// reports it.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct TerminalWindow {
    pub id: String,
    /// Position on screen and size, in logical pixels.
    pub x: i64,
    pub y: i64,
    pub width: u32,
    pub height: u32,
    pub visible: bool,
    pub minimized: bool,
    /// It is with the dashboard (shown and hidden with it).
    pub docked: bool,
}

/// A rectangle inside the dashboard window, in logical pixels from its top-left.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Area {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
}

/// What [`DesktopBackend::dock_terminal`] or [`DesktopBackend::dock_browser`] did.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct TerminalDock {
    /// The terminal's window id; `None` when it was asked to stay out of sight and
    /// none is open.
    pub window: Option<String>,
    /// It had to be started first (the terminal; the browser is started by the
    /// service, so always `false` there).
    pub opened: bool,
    /// It was moved or resized (`false` when it was already in place).
    pub moved: bool,
    /// It was put out of sight behind the dashboard (asked with no area).
    pub covered: bool,
}

/// The confirmed result of a retrieval.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Retrieved {
    pub window: String,
    pub workspace: WorkspaceRef,
    /// `true` when it went to the summoning workspace; `false` when the dashboard
    /// was not showing (or that workspace had gone) and the focused one was used.
    pub to_origin: bool,
}

/// A window named in a [`Recovery`] report.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct RecoveredWindow {
    pub window: String,
    pub app_id: String,
    pub title: String,
    /// Why it could not be brought back (it is still parked), or `None` if it came back.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// The result of bringing every parked window back at once (the recovery shortcut).
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Recovery {
    /// Where the windows went; `None` when nothing was parked.
    pub workspace: Option<WorkspaceRef>,
    /// `true` when that is a fresh, empty workspace at the end of the focused monitor;
    /// `false` when it is the workspace the user is on.
    pub new_workspace: bool,
    /// Plain-language explanation when the windows could not go to a new workspace.
    pub note: Option<String>,
    /// Windows brought back, in the order they were moved.
    pub recovered: Vec<RecoveredWindow>,
    /// Windows that could not be brought back; they are still parked.
    pub failed: Vec<RecoveredWindow>,
}

/// Called by an adapter whenever [`DesktopStatus`] changes.
pub type StatusListener = Box<dyn Fn(&DesktopStatus) + Send + Sync>;

/// How the docked terminal looks when Puck starts it (applied only then), and the
/// effect over its window (applied each time it is placed).
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct TerminalLook {
    /// How see-through its background is, 0–1; `None`: the terminal's own.
    pub opacity: Option<f64>,
    /// Its text size in points; `None`: the terminal's own.
    pub font_size: Option<f64>,
    /// A fixed set of colours for the screen (the Workshop theme's CRT monitor);
    /// `None`: the terminal's own.
    pub palette: Option<TerminalPalette>,
    /// A picture effect the desktop draws over the terminal's window (the
    /// Workshop theme's CRT tube); `None`: none, and one shown before is taken off.
    /// Unlike the rest, applied every time the terminal is placed.
    pub effect: Option<TerminalEffect>,
}

/// The effects the desktop can draw over the docked terminal. A fixed list, like the
/// palettes: only Puck's own effects are ever asked for.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TerminalEffect {
    /// The curved glass, glow and scanlines of an old monitor's tube.
    Crt,
}

/// The docked terminal's colour sets. A fixed list, so nothing but Puck's own
/// colours ever reaches the command line that starts the terminal.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TerminalPalette {
    /// Green text glowing on a near-black screen, every colour a shade of green, like
    /// an old monochrome monitor.
    GreenPhosphor,
}

/// The boundary between shared Puck code and one compositor's integration.
pub trait DesktopBackend: Send + Sync {
    fn capabilities(&self) -> Capabilities;
    fn status(&self) -> DesktopStatus;
    /// Bring a parked window back and confirm it arrived. Blocks briefly.
    fn retrieve(&self, window: &str) -> Result<Retrieved>;
    /// Bring every parked window back, one after another, onto one workspace.
    /// A window that fails stays parked and is named in [`Recovery::failed`].
    fn recover_all(&self) -> Result<Recovery>;
    /// Put the docked terminal over `area` of the dashboard window, starting it
    /// if needed; with `None`, keep it out of sight behind the dashboard while it
    /// shows. Only while the dashboard is showing. Blocks briefly.
    fn dock_terminal(&self, _area: Option<Area>, _look: TerminalLook) -> Result<TerminalDock> {
        Err(Error::Unsupported(
            "this desktop adapter cannot dock a terminal".into(),
        ))
    }
    /// Put the Mini browser's window, the one belonging to process `pid` (the
    /// service started it), over `area` of the dashboard window; with `None`, keep it
    /// out of sight behind the dashboard. Waits briefly for a window that has only
    /// just been started. Only while the dashboard is showing.
    fn dock_browser(&self, _area: Option<Area>, _pid: u32) -> Result<TerminalDock> {
        Err(Error::Unsupported(
            "this desktop adapter cannot dock the Mini browser".into(),
        ))
    }
    /// Give the keyboard to the Mini browser's page (`page`), or to the dashboard
    /// (while Puck's URL bar is open over the page). The focused window of the
    /// dashboard's scratchpad is also drawn on top.
    fn focus_browser(&self, _pid: u32, _page: bool) -> Result<()> {
        Err(Error::Unsupported(
            "this desktop adapter cannot move focus to the Mini browser".into(),
        ))
    }
    /// Show a parked window over the dashboard, large and centred, with the keyboard,
    /// without bringing it back to a workspace (Alt+click). It stays Puck's
    /// and goes back with [`DesktopBackend::return_borrowed`]. One at a time; only
    /// while the dashboard is showing. Blocks briefly.
    fn borrow(&self, _window: &str) -> Result<BorrowedWindow> {
        Err(Error::Unsupported(
            "this desktop adapter cannot show a parked window over the dashboard".into(),
        ))
    }
    /// Put the window in use over the dashboard back among the parked windows. Returns
    /// its id, or `None` when none was in use. Blocks briefly.
    fn return_borrowed(&self) -> Result<Option<String>> {
        Err(Error::Unsupported(
            "this desktop adapter cannot show a parked window over the dashboard".into(),
        ))
    }
}

/// No adapter configured: honest "can't do that" answers.
pub struct Unconnected;
impl DesktopBackend for Unconnected {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            backend: "none",
            ..Capabilities::default()
        }
    }
    fn status(&self) -> DesktopStatus {
        DesktopStatus::default()
    }
    fn retrieve(&self, _: &str) -> Result<Retrieved> {
        Err(no_adapter())
    }
    fn recover_all(&self) -> Result<Recovery> {
        Err(no_adapter())
    }
    fn dock_terminal(&self, _: Option<Area>, _: TerminalLook) -> Result<TerminalDock> {
        Err(no_adapter())
    }
    fn dock_browser(&self, _: Option<Area>, _: u32) -> Result<TerminalDock> {
        Err(no_adapter())
    }
    fn focus_browser(&self, _: u32, _: bool) -> Result<()> {
        Err(no_adapter())
    }
    fn borrow(&self, _: &str) -> Result<BorrowedWindow> {
        Err(no_adapter())
    }
    fn return_borrowed(&self) -> Result<Option<String>> {
        Err(no_adapter())
    }
}

fn no_adapter() -> Error {
    Error::Unsupported(
        "no desktop adapter is configured (start the service with --desktop umbriel)".into(),
    )
}

//! Puck's Umbriel adapter. Everything Umbriel-specific lives in this crate; shared
//! Puck code only sees the `DesktopBackend` trait from `puck_core::desktop`.
//!
//! - `ipc.rs`: Umbriel's socket, its message shapes and the event stream.
//! - `model.rs`: the parked list and summoning workspace, worked out from events.
//! - this file: a background thread that follows Umbriel (and reconnects when it
//!   restarts), plus retrieval and the recovery shortcut (`recover_all`).
//! - `dock.rs`: the docked terminal and Mini browser over their tiles.
//! - `borrow.rs`: a parked window in use over the dashboard (Alt+click).
//! - `keys.rs`: PhaseShift's own key set while it shows, and its border.
//!
//! The service uses this crate, and so does `puckctl recover-all` on its own when
//! the service is not running, so the recovery shortcut never depends on the service.
//!
//! Parking is started by an Umbriel keybinding. The key runs
//! `puckctl park`, which calls [`park_focused`]: it asks Umbriel which window has
//! focus and refuses while that is Puck's dashboard, so a window hidden behind Puck
//! is never parked by accident. Puck notices parking through the event stream
//! either way. The dashboard is shown and hidden by Umbriel (`scratchpad-toggle
//! puck`).
mod borrow;
mod dock;
pub mod ipc;
pub mod keys;
pub mod model;
mod settings;

use ipc::{Subscription, config_get, request};
use model::{Model, Names, is_fixed_inventory, workspace_ref};
use puck_core::{
    Error, Result,
    desktop::{
        Area, BorrowedWindow, Capabilities, DesktopBackend, DesktopStatus, RecoveredWindow,
        Recovery, Retrieved, StatusListener, TerminalDock, TerminalEffect, TerminalLook,
        WorkspaceRef,
    },
};
use serde_json::{Value, json};
use std::{
    net::Shutdown,
    os::unix::net::UnixStream,
    path::{Path, PathBuf},
    sync::{
        Arc, Condvar, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

/// How the adapter finds Umbriel and which scratchpads are Puck's.
#[derive(Clone, Debug)]
pub struct Config {
    pub socket: PathBuf,
    pub names: Names,
    /// How long to wait for Umbriel to report that a retrieved window arrived.
    pub confirm_timeout: Duration,
    /// Pause between reconnection attempts while Umbriel is unreachable.
    pub retry: Duration,
    /// Write connection changes to stderr (the service does; one-shot tools don't).
    pub log: bool,
    /// How the docked terminal is started; its window must get the app id
    /// in [`Names::terminal`].
    pub terminal_command: String,
    /// A small file saying which parked window is in use over the dashboard,
    /// so that a restarted service, or `puckctl recover-all` without the service,
    /// still knows it is a parked window and not the dashboard. `None`: kept in
    /// memory only. The service puts it next to its socket (in the runtime folder,
    /// which lasts as long as the login, like the window ids in it).
    pub borrow_marker: Option<PathBuf>,
    /// Switch Umbriel to PhaseShift's own key set while it shows and keep it
    /// borderless (`keys.rs`). The service does; one-shot tools (`puckctl
    /// recover-all`) must not.
    pub phaseshift_keys: bool,
    /// The shell command that puts a window in use over PhaseShift back
    /// (`puckctl return_borrowed`). With it, Escape does that while a window is in use
    /// (`keys.rs`); `None`: only a click beside it does.
    pub return_command: Option<String>,
}

impl Config {
    pub fn new(socket: PathBuf) -> Self {
        Self {
            socket,
            names: Names::default(),
            confirm_timeout: Duration::from_secs(3),
            retry: Duration::from_secs(1),
            log: true,
            terminal_command: "alacritty --class puck.terminal".into(),
            borrow_marker: None,
            phaseshift_keys: false,
            return_command: None,
        }
    }
}

struct State {
    connected: bool,
    model: Model,
    /// Advances on every applied snapshot; retrieval waits on it.
    generation: u64,
    last_sent: DesktopStatus,
}

struct Inner {
    config: Config,
    state: Mutex<State>,
    changed: Condvar,
    listener: StatusListener,
    stop: AtomicBool,
    /// The live event-stream connection, so `Drop` can interrupt a blocking read.
    live: Mutex<Option<UnixStream>>,
    /// One retrieval at a time: each one moves keyboard focus.
    retrieving: Mutex<()>,
    /// PhaseShift's key set and border (`keys.rs`).
    keys: Mutex<keys::Guard>,
    /// The settings window last centred over PhaseShift (`settings.rs`).
    settings_centred: Mutex<Option<String>>,
    /// The effect last put on the docked terminal's window, and that window (/// `dock.rs`), so placing it again asks Umbriel only when something changed.
    terminal_effect: Mutex<Option<(String, Option<TerminalEffect>)>>,
}

/// Follows Umbriel in a background thread from `start` until dropped.
pub struct UmbrielBackend {
    inner: Arc<Inner>,
    thread: Option<JoinHandle<()>>,
}

impl UmbrielBackend {
    /// Start following Umbriel. Returns at once; `listener` is called from the
    /// background thread whenever the reported status changes (including
    /// connecting and disconnecting). Umbriel need not be running yet.
    pub fn start(config: Config, listener: StatusListener) -> Self {
        let borrowed = borrow::load_marker(&config);
        let inner = Arc::new(Inner {
            config,
            state: Mutex::new(State {
                connected: false,
                model: Model::with_borrowed(borrowed),
                generation: 0,
                last_sent: DesktopStatus::default(),
            }),
            changed: Condvar::new(),
            listener,
            stop: AtomicBool::new(false),
            live: Mutex::new(None),
            retrieving: Mutex::new(()),
            keys: Mutex::new(keys::Guard::default()),
            settings_centred: Mutex::new(None),
            terminal_effect: Mutex::new(None),
        });
        let follower = Arc::clone(&inner);
        let thread = thread::Builder::new()
            .name("puck-umbriel".into())
            .spawn(move || follow(&follower))
            .expect("start the Umbriel follower thread");
        Self {
            inner,
            thread: Some(thread),
        }
    }
}

impl UmbrielBackend {
    /// Wait until the adapter has a complete picture of Umbriel (or `timeout`
    /// passes). For one-shot callers such as `puckctl recover-all`.
    pub fn wait_connected(&self, timeout: Duration) -> bool {
        let state = self.inner.state.lock().unwrap();
        let (state, _) = self
            .inner
            .changed
            .wait_timeout_while(state, timeout, |state| !state.connected)
            .unwrap();
        state.connected
    }
}

impl Drop for UmbrielBackend {
    fn drop(&mut self) {
        self.inner.stop.store(true, Ordering::SeqCst);
        if let Some(stream) = self.inner.live.lock().unwrap().take() {
            let _ = stream.shutdown(Shutdown::Both);
        }
        {
            // Notify under the lock so a reconnection pause cannot miss it.
            let _state = self.inner.state.lock().unwrap();
            self.inner.changed.notify_all();
        }
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

/// `eprintln!` unless the caller asked for quiet (`Config::log`).
macro_rules! log {
    ($inner:expr, $($arg:tt)*) => {
        if $inner.config.log {
            eprintln!($($arg)*);
        }
    };
}

/// Apply a change to the state, wake waiting retrievals and tell the listener if
/// the visible status changed. The listener runs after the lock is released.
fn update(inner: &Inner, change: impl FnOnce(&mut State)) {
    let (announce, marker) = {
        let mut state = inner.state.lock().unwrap();
        let borrowed_before = state.model.borrowed.clone();
        change(&mut state);
        state.generation += 1;
        let status = state.model.status_for(&inner.config.names, state.connected);
        let announce = (status != state.last_sent).then(|| status.clone());
        state.last_sent = status;
        let marker =
            (state.model.borrowed != borrowed_before).then(|| state.model.borrowed.clone());
        (announce, marker)
    };
    inner.changed.notify_all();
    if let Some(borrowed) = marker {
        borrow::save_marker(inner, borrowed.as_ref());
    }
    if let Some(status) = announce {
        (inner.listener)(&status);
    }
}

/// The background thread: subscribe, apply snapshots, and reconnect when the
/// stream ends (Umbriel restarted or quit). Logs only transitions.
fn follow(inner: &Inner) {
    let mut reachable = true;
    while !inner.stop.load(Ordering::SeqCst) {
        match Subscription::open(&inner.config.socket) {
            Ok(mut subscription) => {
                if let Ok(handle) = subscription.handle() {
                    *inner.live.lock().unwrap() = Some(handle);
                }
                // Dropped while connecting: the handle above was not there to shut.
                if inner.stop.load(Ordering::SeqCst) {
                    break;
                }
                reachable = true;
                let reason = loop {
                    match subscription.next_event() {
                        Ok(Some(event)) => {
                            update(inner, |state| {
                                state.model.apply(&inner.config.names, event);
                                if !state.connected && state.model.ready() {
                                    state.connected = true;
                                    log!(
                                        inner,
                                        "Puck: following Umbriel at {}",
                                        inner.config.socket.display()
                                    );
                                }
                            });
                            if inner.config.phaseshift_keys {
                                keys::check(inner);
                            }
                            settings::check(inner);
                        }
                        Ok(None) => break "Umbriel closed the connection".to_string(),
                        Err(error) => break error.to_string(),
                    }
                };
                inner.live.lock().unwrap().take();
                keys::forget(inner);
                update(inner, |state| {
                    if state.connected {
                        log!(inner, "Puck: lost Umbriel ({reason}); reconnecting");
                    }
                    state.connected = false;
                    // The borrowed window is remembered until a fresh snapshot shows
                    // it gone (Umbriel restarted: every window id is new).
                    state.model = Model::with_borrowed(state.model.borrowed.take());
                });
            }
            Err(error) => {
                if reachable {
                    log!(
                        inner,
                        "Puck: cannot reach Umbriel at {} ({error}); retrying",
                        inner.config.socket.display()
                    );
                    reachable = false;
                }
            }
        }
        // Interruptible pause before the next attempt.
        let state = inner.state.lock().unwrap();
        let _ = inner
            .changed
            .wait_timeout_while(state, inner.config.retry, |_| {
                !inner.stop.load(Ordering::SeqCst)
            });
    }
}

impl DesktopBackend for UmbrielBackend {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            backend: "umbriel",
            // Given the named scratchpads in Umbriel's config; Umbriel
            // offers no query to check that they are defined.
            independent_parking: true,
            parked_list: true,
            summon_origin: true,
            retrieve: true,
            hidden_capture: false,
        }
    }

    fn status(&self) -> DesktopStatus {
        let state = self.inner.state.lock().unwrap();
        state
            .model
            .status_for(&self.inner.config.names, state.connected)
    }

    fn dock_terminal(&self, area: Option<Area>, look: TerminalLook) -> Result<TerminalDock> {
        dock::dock(&self.inner, area, dock::Docked::Terminal(look))
    }

    fn dock_browser(&self, area: Option<Area>, pid: u32) -> Result<TerminalDock> {
        dock::dock(&self.inner, area, dock::Docked::Browser(pid))
    }

    fn focus_browser(&self, pid: u32, page: bool) -> Result<()> {
        dock::focus_browser(&self.inner, pid, page)
    }

    fn borrow(&self, window: &str) -> Result<BorrowedWindow> {
        borrow::borrow(&self.inner, window)
    }

    fn return_borrowed(&self) -> Result<Option<String>> {
        borrow::return_borrowed(&self.inner)
    }

    /// The tested sequence (see [`bring_back`]) to the summoning workspace
    /// while the dashboard is showing, else to the focused workspace.
    fn retrieve(&self, window: &str) -> Result<Retrieved> {
        let inner = &self.inner;
        let _one_at_a_time = inner.retrieving.lock().unwrap();
        let (target_id, to_origin) = {
            let state = inner.state.lock().unwrap();
            if !state.connected {
                return Err(Error::Unsupported("not connected to Umbriel".into()));
            }
            if !state.model.is_parked(window) {
                return Err(Error::Invalid(format!("window {window:?} is not parked")));
            }
            let (target, to_origin) = state
                .model
                .target()
                .ok_or_else(|| Error::Conflict("no workspace to retrieve the window to".into()))?;
            (target.id.clone(), to_origin)
        };
        let workspace = bring_back(inner, window, &target_id)?;
        Ok(Retrieved {
            window: window.to_string(),
            workspace,
            to_origin,
        })
    }

    /// The recovery shortcut: every parked window, one after another,
    /// with the same confirmed steps as `retrieve`, onto one workspace: the empty
    /// last workspace of the focused monitor (a new workspace, on dynamic monitors),
    /// else the current one with a note saying why. Windows that fail stay parked
    /// and are listed with the reason; the others still come back.
    fn recover_all(&self) -> Result<Recovery> {
        let inner = &self.inner;
        let _one_at_a_time = inner.retrieving.lock().unwrap();
        let (windows, output) = {
            let state = inner.state.lock().unwrap();
            if !state.connected {
                return Err(Error::Unsupported("not connected to Umbriel".into()));
            }
            let windows: Vec<RecoveredWindow> = state
                .model
                .parked()
                .into_iter()
                .map(|w| RecoveredWindow {
                    window: w.id.clone(),
                    app_id: w.app_id.clone(),
                    title: w.title.clone(),
                    error: None,
                })
                .collect();
            let output = state.model.focused_workspace().map(|w| w.output.clone());
            (windows, output)
        };
        if windows.is_empty() {
            return Ok(Recovery::default());
        }
        let output = output.ok_or_else(|| {
            Error::Conflict("Umbriel reports no focused workspace; nothing was moved".into())
        })?;
        // Read-only question to Umbriel: does this monitor use a fixed workspace list?
        // A monitor name is quoted because names such as DP-1 contain punctuation.
        let setting = config_get(
            &inner.config.socket,
            &format!("output.\"{}\".workspaces", output.replace('"', "")),
        )
        .unwrap_or(None);
        let fixed = is_fixed_inventory(setting.as_ref());
        let (target_id, new_workspace, note, mut workspace) = {
            let state = inner.state.lock().unwrap();
            let (target, new, note) = state.model.recovery_target(fixed).ok_or_else(|| {
                Error::Conflict("no workspace to bring the windows to; nothing was moved".into())
            })?;
            (target.id.clone(), new, note, workspace_ref(target))
        };
        let mut recovery = Recovery {
            workspace: None,
            new_workspace,
            note,
            recovered: Vec::new(),
            failed: Vec::new(),
        };
        for mut item in windows {
            // It may have been closed or brought back some other way meanwhile.
            let still_parked = inner.state.lock().unwrap().model.is_parked(&item.window);
            let outcome = if still_parked {
                bring_back(inner, &item.window, &target_id)
            } else {
                Err(Error::Conflict(
                    "it was no longer parked when its turn came (closed or already back)".into(),
                ))
            };
            match outcome {
                Ok(arrived) => {
                    workspace = arrived;
                    recovery.recovered.push(item);
                }
                Err(error) => {
                    item.error = Some(error.to_string());
                    recovery.failed.push(item);
                }
            }
        }
        recovery.workspace = Some(workspace);
        Ok(recovery)
    }
}

/// Bring one parked window to a workspace (by stable id) and confirm it arrived.
/// The caller holds the `retrieving` lock.
///
/// The tested sequence: focus the window (Umbriel reveals the parked
/// scratchpad, which replaces the dashboard on that monitor), check that it really
/// holds keyboard focus, move it to the target workspace by its current position
/// number and monitor, then wait for Umbriel to report it there.
///
/// Not atomic: Umbriel moves only the focused window, so if focus changed between
/// the check and the move, the wrong window could move. The check keeps that window
/// of time to one round trip.
fn bring_back(inner: &Inner, window: &str, target_id: &str) -> Result<WorkspaceRef> {
    let socket = &inner.config.socket;
    request(
        socket,
        &json!({"cmd": "action", "action": "window-focus", "window": window}),
    )
    .map_err(|e| Error::Conflict(format!("could not reveal the window: {e}")))?;
    let focused = request(socket, &json!({"cmd": "focused-window"})).ok();
    if focused.as_ref().and_then(|f| f["id"].as_str()) != Some(window) {
        return Err(Error::Conflict(
            "the window was revealed but did not take keyboard focus, so it was not \
             moved; it is still parked"
                .into(),
        ));
    }

    // Look the workspace up again: its position number may have changed.
    let (index, output) = {
        let state = inner.state.lock().unwrap();
        let workspace = state.model.workspace(target_id).ok_or_else(|| {
            Error::Conflict("the target workspace disappeared; the window is still parked".into())
        })?;
        (workspace.index, workspace.output.clone())
    };
    request(
        socket,
        &json!({"cmd": "action", "action": "window-move-to-workspace",
                "workspace": index, "output": output}),
    )
    .map_err(|e| {
        Error::Conflict(format!(
            "the window was revealed but could not be moved ({e}); it is still parked"
        ))
    })?;

    let deadline = Instant::now() + inner.config.confirm_timeout;
    let mut state = inner.state.lock().unwrap();
    loop {
        if state.model.arrived(window, target_id) {
            if let Some(borrow) = state.model.borrowed.clone().filter(|b| b.id == window) {
                // A borrowed window brought back for good, or by recovery. It was
                // made floating to sit over PhaseShift; a tiled one is made tiled again.
                let floating = state.model.window(window).is_some_and(|w| w.floating);
                drop(state);
                if borrow.tiled && floating {
                    let _ = request(
                        socket,
                        &json!({"cmd": "action", "action": "window-toggle-floating",
                                "window": window}),
                    );
                }
                update(inner, |state| state.model.borrowed = None);
                state = inner.state.lock().unwrap();
            }
            return state
                .model
                .workspace(target_id)
                .map(workspace_ref)
                .ok_or_else(|| Error::Conflict("the target workspace disappeared".into()));
        }
        if !state.connected {
            return Err(Error::Conflict("lost Umbriel during retrieval".into()));
        }
        if state.model.window(window).is_none() {
            return Err(Error::Conflict("the window closed during retrieval".into()));
        }
        let now = Instant::now();
        if now >= deadline {
            return Err(Error::Conflict(
                "Umbriel accepted the move but did not report the window on the \
                 workspace in time"
                    .into(),
            ));
        }
        state = inner.changed.wait_timeout(state, deadline - now).unwrap().0;
    }
}

/// What [`park_focused`] did.
#[derive(Clone, Debug, PartialEq)]
pub enum Park {
    /// The focused window was moved into the parked scratchpad.
    Parked(ipc::Window),
    /// Nothing was parked; the reason, in plain language.
    NotParked(String),
}

/// The park shortcut: park the window that has keyboard focus,
/// unless that is Puck's dashboard.
///
/// While the dashboard has focus, Umbriel's own `window-move-to-scratchpad` would
/// park the last-focused workspace window hidden behind it.
/// So this asks Umbriel first which window has focus, and parks only an ordinary
/// window. Two quick requests; no Puck service needed, so it works whether or not
/// Puck is running.
///
/// Not atomic, like retrieval: Umbriel parks whatever has focus when the second
/// request arrives. The check keeps that gap to one round trip.
pub fn park_focused(socket: &Path, names: &Names) -> Result<Park> {
    let focused = match request(socket, &json!({"cmd": "focused-window"})) {
        Ok(value) => value,
        // Umbriel answers with an error when no window has focus.
        Err(Error::Invalid(message)) | Err(Error::Conflict(message))
            if message.contains("no focused window") =>
        {
            Value::Null
        }
        Err(error) => return Err(error),
    };
    let window: ipc::Window = if focused.is_null() {
        ipc::Window::default()
    } else {
        serde_json::from_value(focused)
            .map_err(|e| Error::Invalid(format!("unexpected focused-window reply: {e}")))?
    };
    if window.id.is_empty() {
        return Ok(Park::NotParked(
            "no window has keyboard focus, so there is nothing to park".into(),
        ));
    }
    if window.scratchpad == names.dashboard {
        return Ok(Park::NotParked(
            "Puck is showing; dismiss it first, then park the window".into(),
        ));
    }
    if window.scratchpad == names.parked {
        return Ok(Park::NotParked("that window is already parked".into()));
    }
    request(
        socket,
        &json!({"cmd": "action", "action": "window-move-to-scratchpad",
                "scratchpad": names.parked}),
    )
    .map_err(|e| Error::Conflict(format!("Umbriel did not park the window: {e}")))?;
    Ok(Park::Parked(window))
}

//! The private request/response protocol, independent of how bytes arrive.
//!
//! [`parse`] reads one JSON request line; [`run_store`] and [`run_desktop`] answer
//! it. The daemon (`main.rs`) owns sockets and clients and decides which lock a
//! request needs; `puckctl` is a small command-line client. Wire format and
//! history: docs/PROTOCOL.md.
use puck_core::{
    Error, Result,
    desktop::{Area, DesktopBackend, DesktopStatus, TerminalEffect, TerminalLook, TerminalPalette},
    layout::{
        ModuleInstance, NOTES_KIND, NOTES_MAX, OPTIONS_SETTING, Place, Placement, RECENT_NOTE_KIND,
        registry,
    },
    storage::Store,
    todo::TodoChange,
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::path::PathBuf;
use uuid::Uuid;

pub mod calendar;
pub mod clipboard;
pub mod notifications;
pub mod previews;

/// Version 3 added the desktop: parked windows, retrieval and `desktop` events.
/// Version 4 added `add_module`, for built-in tiles other than notes.
/// Version 5 added `recover_all`, the recovery shortcut.
/// Version 6 added `preview` to each parked window (real images).
/// Version 7 added the clipboard history: `clipboard` in the snapshot, `clipboard_*`
/// requests and `clipboard` events.
/// Version 8 added automatic recent-note cards: `create_note`, `pin_note`,
/// `open_note`, the `recent_note` module kind, and `opened`/`recent`/`pinned` in
/// `list_notes`.
/// Version 9: notes stay on the card where they were written: `cards` and
/// `preview` in `list_notes`, `create_note` takes the card and the typed text,
/// `free_card` ("+"), `open_note` puts the note on a card, date-and-time names.
/// Version 10: widgets: the `clock` kind via `add_module`, `category` in
/// the module list, widget sizes from 80×32.
/// Version 11: the `system_toggles` and `terminal` kinds, both added
/// once at start; `dock_terminal {area}` and `terminal` in the desktop status;
/// `arrange {revision, placements}` moves several tiles in one change.
/// 12: `widget_state {module}` and `save_widget_state {module, state}`.
/// 13: the Mini browser: the `mini_browser` kind (added once at start),
/// `browser` in the snapshot and `browser` events, `browser_dock {area}`,
/// `browser_go {address}`, `browser_back`, `browser_forward`, `browser_reload`,
/// `browser_focus {page}`, and `browser` in the desktop status.
/// 14: the last zones: kinds `system_monitor`, `calculator`, `todo`,
/// `file_shelf` (modules) and `notifications`, `calendar` (widgets), added once at
/// start; `todo_*` and `shelf_*` requests with `todo` and `shelf` events and snapshot
/// fields; `notifications_*` (`--notifications on`) and `calendar_*` (`--calendar on`)
/// with their events and snapshot fields.
/// 15: `title_note {note, title}` and `title` in `list_notes`.
/// Version 17: the user's own layout, from the settings window: `place` in
/// `arrange` and `add_module`, and `reset_layout`.
/// Version 18: the Notes collection (`notes` kind, `count` in `add_module`,
/// `set_notes_count`); most modules may be placed several times; `settings` in the
/// desktop status.
/// Version 19: `set_options`, one tile's own settings (`settings.options`); the
/// parked-windows area may be removed (added once, not forced back).
pub const PROTOCOL_VERSION: u32 = 19;
/// Longest accepted request line, in bytes. Longer lines close that connection.
pub const MAX_FRAME: usize = 2 * 1024 * 1024;

/// Every request a client can make. Unknown methods and fields are refused.
#[derive(Deserialize)]
#[serde(tag = "method", rename_all = "snake_case", deny_unknown_fields)]
pub enum Command {
    Snapshot {},
    ListNotes {},
    AddNote {
        revision: u64,
        placement: Placement,
    },
    ShowNote {
        revision: u64,
        note: String,
        placement: Placement,
    },
    /// Place a built-in tile that is not a note (parked windows, clipboard, note
    /// card) or a widget (clock).
    AddModule {
        revision: u64,
        kind: String,
        placement: Placement,
        /// Where it goes in the user's own layout (version 17); absent: Puck's layout.
        #[serde(default)]
        place: Option<Place>,
        /// For a Notes collection (version 18): how many stickies; 3 if absent.
        #[serde(default)]
        count: Option<usize>,
    },
    /// One tile's own options (version 19), replacing the ones it had; `{}` goes
    /// back to the module's defaults. See `puck_core::layout::check_options`.
    SetOptions {
        revision: u64,
        module: Uuid,
        options: serde_json::Map<String, Value>,
    },
    /// How many stickies a Notes collection holds (version 18).
    SetNotesCount {
        revision: u64,
        module: Uuid,
        count: usize,
    },
    /// Forget the user's own layout: every tile goes back to Puck's layout, which the
    /// dashboard then applies (version 17).
    ResetLayout {
        revision: u64,
    },
    Place {
        revision: u64,
        module: Uuid,
        placement: Placement,
    },
    Remove {
        revision: u64,
        module: Uuid,
    },
    /// Move several tiles at once, as one layout change (no overlap in between).
    Arrange {
        revision: u64,
        placements: Vec<Moved>,
    },
    /// Create a note from text typed into an empty note card (`slot`; none: the
    /// front card). Named by the local date and time.
    CreateNote {
        #[serde(default)]
        slot: Option<u64>,
        #[serde(default)]
        text: String,
    },
    /// Make a note card free for a new note ("+"): the leftmost empty card, else the
    /// leftmost card whose note is not pinned (that note becomes an older note).
    FreeCard {},
    /// Pin a note (it moves to the rightmost cards), or unpin it (all stickies but one
    /// can hold a pinned note).
    PinNote {
        note: String,
        pinned: bool,
    },
    /// Give a note its own title, or (with "") let it follow its first line again.
    TitleNote {
        note: String,
        title: String,
    },
    /// Bring a note back from the older notes onto the front card.
    OpenNote {
        note: String,
    },
    ReadNote {
        note: String,
    },
    /// What a widget saved about itself (the focus timer); `{}` when nothing.
    WidgetState {
        module: Uuid,
    },
    /// Save a widget's own state (a JSON object, at most 4 KiB). Not a layout change.
    SaveWidgetState {
        module: Uuid,
        state: Value,
    },
    SaveNote {
        note: String,
        expected: Option<String>,
        text: String,
    },
    /// Parked windows and where a retrieved window would go.
    ListParked {},
    /// Bring a parked window back; replies once the compositor confirms it.
    Retrieve {
        window: String,
    },
    /// Bring every parked window back onto one workspace (the recovery shortcut).
    RecoverAll {},
    /// Show a parked window over the dashboard, large and centred (Alt+click);
    /// it stays parked in Puck's list. Version 16.
    Borrow {
        window: String,
    },
    /// Put the window in use over the dashboard back among the parked windows. Version 16.
    ReturnBorrowed {},
    /// Put the docked terminal over this area of the dashboard window, or keep
    /// it out of sight with `null`. Sent by the dashboard while it shows.
    DockTerminal {
        area: Option<Area>,
        /// How see-through the terminal's background is when Puck starts it (0–1,
        /// the dashboard's card opacity); absent: Alacritty's own setting.
        #[serde(default)]
        opacity: Option<f64>,
        /// Its text size in points when Puck starts it (from the style file's
        /// `terminal_font_size`); absent: Alacritty's own setting.
        #[serde(default)]
        font_size: Option<f64>,
        /// Its colours when Puck starts it (`"green_phosphor"` for the Workshop
        /// theme's CRT monitor); absent: Alacritty's own.
        #[serde(default)]
        palette: Option<TerminalPalette>,
        /// The effect drawn over its window (`"crt"` for the Workshop theme's
        /// tube); absent: none (one shown before is taken off).
        #[serde(default)]
        effect: Option<TerminalEffect>,
    },
    /// The clipboard history: on/off, saving, problem, items newest first.
    ClipboardList {},
    /// Put a history item back on the clipboard (it moves to the top).
    ClipboardCopy {
        item: String,
    },
    ClipboardPin {
        item: String,
        pinned: bool,
    },
    ClipboardDelete {
        item: String,
    },
    /// Remove every item, or every unpinned one.
    ClipboardClear {
        keep_pinned: bool,
    },
    /// Put the Mini browser over this area of the dashboard window, starting it if
    /// needed, or keep it out of sight with `null`. Sent while the dashboard shows.
    BrowserDock {
        area: Option<Area>,
    },
    /// Open what was typed into Puck's URL bar: an address, a site name or a search.
    BrowserGo {
        address: String,
    },
    BrowserBack {},
    BrowserForward {},
    BrowserReload {},
    /// Give the keyboard to the page (`true`) or to the dashboard, whose URL bar is
    /// then drawn over the page (`false`).
    BrowserFocus {
        page: bool,
    },
    /// The To-do list's items, in the order of `todo.md`.
    TodoList {},
    /// A new item at the end of the list.
    TodoAdd {
        text: String,
    },
    /// Tick or untick the item at `index`. `expected`: its text as shown, so a list
    /// changed elsewhere meanwhile is not changed in the wrong place.
    TodoDone {
        index: usize,
        done: bool,
        #[serde(default)]
        expected: Option<String>,
    },
    TodoEdit {
        index: usize,
        text: String,
        #[serde(default)]
        expected: Option<String>,
    },
    TodoDelete {
        index: usize,
        #[serde(default)]
        expected: Option<String>,
    },
    /// Remove every ticked item.
    TodoClearDone {},
    /// What is on the file shelf.
    ShelfList {},
    /// Shelve files: paths or `file://` addresses. Nothing is copied or moved.
    ShelfAdd {
        files: Vec<String>,
    },
    /// Take one off the shelf (the file stays where it is).
    ShelfRemove {
        item: Uuid,
    },
    ShelfClear {},
    /// Recent desktop notifications: on/off, problem, items newest first.
    NotificationsList {},
    /// Take one off Puck's list.
    NotificationsDismiss {
        item: String,
    },
    NotificationsClear {},
    /// The Calendar's calendars (names and sites only) and upcoming events.
    CalendarStatus {},
    /// Add a calendar by its private iCal address (`https://`, `webcal://` or a file).
    CalendarAdd {
        address: String,
        #[serde(default)]
        name: Option<String>,
    },
    CalendarRemove {
        index: usize,
    },
    /// Fetch every calendar again now.
    CalendarRefresh {},
}

/// One tile's new place in an `arrange` request.
#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Moved {
    pub module: Uuid,
    pub placement: Placement,
    /// Its place in the user's own layout (version 17); absent: left as it was.
    #[serde(default)]
    pub place: Option<Place>,
}

impl Command {
    /// Desktop requests never touch notes or the layout, so they run without the
    /// store lock: a retrieval waiting for the compositor does not hold up notes.
    /// Clipboard requests go to the clipboard thread, also without the store lock.
    pub fn is_clipboard(&self) -> bool {
        matches!(
            self,
            Command::ClipboardList {}
                | Command::ClipboardCopy { .. }
                | Command::ClipboardPin { .. }
                | Command::ClipboardDelete { .. }
                | Command::ClipboardClear { .. }
        )
    }

    /// Mini browser requests need the browser and the desktop adapter, not the store.
    pub fn is_browser(&self) -> bool {
        matches!(
            self,
            Command::BrowserDock { .. }
                | Command::BrowserGo { .. }
                | Command::BrowserBack {}
                | Command::BrowserForward {}
                | Command::BrowserReload {}
                | Command::BrowserFocus { .. }
        )
    }

    /// Notification and calendar requests go to their own threads, not the store.
    pub fn is_notifications(&self) -> bool {
        matches!(
            self,
            Command::NotificationsList {}
                | Command::NotificationsDismiss { .. }
                | Command::NotificationsClear {}
        )
    }

    pub fn is_calendar(&self) -> bool {
        matches!(
            self,
            Command::CalendarStatus {}
                | Command::CalendarAdd { .. }
                | Command::CalendarRemove { .. }
                | Command::CalendarRefresh {}
        )
    }

    pub fn is_desktop(&self) -> bool {
        matches!(
            self,
            Command::ListParked {}
                | Command::Retrieve { .. }
                | Command::RecoverAll {}
                | Command::Borrow { .. }
                | Command::ReturnBorrowed {}
                | Command::DockTerminal { .. }
        )
    }
}

/// One handled store request: the reply for the sender, and whether other clients
/// should be told that the dashboard changed.
pub struct Outcome {
    pub reply: Value,
    pub dashboard_changed: bool,
    /// Sent to the other clients as well: the To-do list or the shelf changed.
    pub event: Option<Value>,
}

/// The event sent to other clients after a committed layout change.
pub fn dashboard_event(store: &Store) -> Value {
    json!({"event": "dashboard", "dashboard": store.dashboard()})
}

/// The event sent to every client when the desktop adapter's status changes.
pub fn desktop_event(status: &DesktopStatus) -> Value {
    json!({"event": "desktop", "desktop": status})
}

fn failure(id: Value, error: String) -> Value {
    json!({"id": id, "ok": false, "error": error})
}

fn reply(id: Value, result: Result<Value>) -> Value {
    match result {
        Ok(result) => json!({"id": id, "ok": true, "result": result}),
        Err(error) => failure(id, error.to_string()),
    }
}

/// Read one request line: `Ok((id, command))`, or `Err(reply)` for a request that
/// cannot run. Echoes the request `id` whenever one can be read, so a client never
/// waits forever for an answer.
pub fn parse(line: &[u8]) -> std::result::Result<(Value, Command), Value> {
    let mut fields = match serde_json::from_slice::<Value>(line) {
        Ok(Value::Object(fields)) => fields,
        Ok(_) => {
            return Err(failure(
                Value::Null,
                "invalid request: expected a JSON object".into(),
            ));
        }
        Err(e) => return Err(failure(Value::Null, format!("invalid request: {e}"))),
    };
    let id = fields.remove("id").unwrap_or(Value::Null);
    if !id.is_u64() {
        return Err(failure(
            id,
            "invalid request: `id` must be a non-negative integer".into(),
        ));
    }
    match Command::deserialize(Value::Object(fields)) {
        Ok(command) => Ok((id, command)),
        Err(e) => Err(failure(id, format!("invalid request: {e}"))),
    }
}

/// Answer a desktop request (see [`Command::is_desktop`]).
pub fn run_desktop(desktop: &dyn DesktopBackend, id: Value, command: Command) -> Value {
    let result = match command {
        Command::ListParked {} => Ok(json!(desktop.status())),
        Command::Retrieve { window } => desktop.retrieve(&window).map(|r| json!(r)),
        Command::RecoverAll {} => desktop.recover_all().map(|r| json!(r)),
        Command::Borrow { window } => desktop.borrow(&window).map(|r| json!(r)),
        Command::ReturnBorrowed {} => desktop
            .return_borrowed()
            .map(|window| json!({"window": window})),
        Command::DockTerminal {
            area,
            opacity,
            font_size,
            palette,
            effect,
        } => desktop
            .dock_terminal(
                area,
                TerminalLook {
                    opacity,
                    font_size,
                    palette,
                    effect,
                },
            )
            .map(|r| json!(r)),
        _ => Err(Error::Invalid("not a desktop request".into())),
    };
    reply(id, result)
}

/// The event sent to every client when the clipboard history changes.
pub fn clipboard_event(status: &Value) -> Value {
    json!({"event": "clipboard", "clipboard": status})
}

/// Answer a clipboard request (see [`Command::is_clipboard`]).
pub fn run_clipboard(clipboard: &clipboard::Clipboard, id: Value, command: Command) -> Value {
    let result = match command {
        Command::ClipboardList {} => Ok(clipboard.status()),
        Command::ClipboardCopy { item } => clipboard.copy(&item),
        Command::ClipboardPin { item, pinned } => clipboard.pin(&item, pinned),
        Command::ClipboardDelete { item } => clipboard.delete(&item),
        Command::ClipboardClear { keep_pinned } => clipboard.clear(keep_pinned),
        _ => Err(Error::Invalid("not a clipboard request".into())),
    };
    reply(id, result)
}

/// The event sent to every client when the Mini browser's status changes.
pub fn browser_event(status: &Value) -> Value {
    json!({"event": "browser", "browser": status})
}

/// Answer a Mini browser request (see [`Command::is_browser`]).
pub fn run_browser(
    browser: &puck_browser::Browser,
    desktop: &dyn DesktopBackend,
    id: Value,
    command: Command,
) -> Value {
    // The browser is only useful docked: without a desktop adapter it is not started.
    if matches!(command, Command::BrowserDock { area: Some(_) })
        && desktop.capabilities().backend == "none"
    {
        return failure(
            id,
            "the Mini browser is placed by the desktop adapter, which is not configured \
             (start the service with --desktop umbriel)"
                .into(),
        );
    }
    let result = match command {
        Command::BrowserDock { area: Some(area) } => browser
            .ensure_running()
            .and_then(|pid| desktop.dock_browser(Some(area), pid))
            .map(|done| json!(done)),
        Command::BrowserDock { area: None } => match browser.pid() {
            Some(pid) => desktop.dock_browser(None, pid).map(|done| json!(done)),
            None => Ok(json!(puck_core::desktop::TerminalDock::default())),
        },
        Command::BrowserGo { address } => browser.go(&address),
        Command::BrowserBack {} => browser.back(),
        Command::BrowserForward {} => browser.forward(),
        Command::BrowserReload {} => browser.reload(),
        Command::BrowserFocus { page } => browser
            .pid()
            .ok_or_else(|| Error::Conflict("the Mini browser is not open".into()))
            .and_then(|pid| desktop.focus_browser(pid, page))
            .map(|()| Value::Null),
        _ => Err(Error::Invalid("not a Mini browser request".into())),
    };
    reply(id, result)
}

/// The event sent to every client when the notifications list changes.
pub fn notifications_event(status: &Value) -> Value {
    json!({"event": "notifications", "notifications": status})
}

/// Answer a notifications request (see [`Command::is_notifications`]).
pub fn run_notifications(
    notifications: &notifications::Notifications,
    id: Value,
    command: Command,
) -> Value {
    let result = match command {
        Command::NotificationsList {} => Ok(notifications.status()),
        Command::NotificationsDismiss { item } => notifications.dismiss(&item),
        Command::NotificationsClear {} => notifications.clear(),
        _ => Err(Error::Invalid("not a notifications request".into())),
    };
    reply(id, result)
}

/// The event sent to every client when the calendar's status changes.
pub fn calendar_event(status: &Value) -> Value {
    json!({"event": "calendar", "calendar": status})
}

/// Answer a calendar request (see [`Command::is_calendar`]).
pub fn run_calendar(calendar: &calendar::Calendar, id: Value, command: Command) -> Value {
    let result = match command {
        Command::CalendarStatus {} => Ok(calendar.status()),
        Command::CalendarAdd { address, name } => calendar.add(&address, name),
        Command::CalendarRemove { index } => calendar.remove(index),
        Command::CalendarRefresh {} => calendar.refresh(),
        _ => Err(Error::Invalid("not a calendar request".into())),
    };
    reply(id, result)
}

/// Add another part's status to a successful `snapshot` reply under `key`.
pub fn add_to_snapshot(reply: &mut Value, key: &str, status: Value) {
    if let Some(result) = reply.get_mut("result").and_then(Value::as_object_mut)
        && result.contains_key("protocol_version")
    {
        result.insert(key.into(), status);
    }
}

/// Add the Mini browser's status to a successful `snapshot` reply.
pub fn add_browser_to_snapshot(reply: &mut Value, browser: &puck_browser::Browser) {
    if let Some(result) = reply.get_mut("result").and_then(Value::as_object_mut)
        && result.contains_key("protocol_version")
    {
        result.insert("browser".into(), browser.status());
    }
}

/// Add the clipboard status to a successful `snapshot` reply. The snapshot itself is
/// answered with the store; the clipboard lives on its own thread.
pub fn add_clipboard_to_snapshot(reply: &mut Value, clipboard: &clipboard::Clipboard) {
    if let Some(result) = reply.get_mut("result").and_then(Value::as_object_mut)
        && result.contains_key("protocol_version")
    {
        result.insert("clipboard".into(), clipboard.status());
    }
}

/// Answer any other request, which needs the store.
pub fn run_store(
    store: &mut Store,
    desktop: &dyn DesktopBackend,
    id: Value,
    command: Command,
) -> Outcome {
    let mutates = matches!(
        command,
        Command::AddNote { .. }
            | Command::ShowNote { .. }
            | Command::AddModule { .. }
            | Command::SetNotesCount { .. }
            | Command::SetOptions { .. }
            | Command::Place { .. }
            | Command::Arrange { .. }
            | Command::ResetLayout { .. }
            | Command::Remove { .. }
    );
    let todo_change = matches!(
        command,
        Command::TodoAdd { .. }
            | Command::TodoDone { .. }
            | Command::TodoEdit { .. }
            | Command::TodoDelete { .. }
            | Command::TodoClearDone {}
    );
    let shelf_change = matches!(
        command,
        Command::ShelfAdd { .. } | Command::ShelfRemove { .. } | Command::ShelfClear {}
    );
    let result = dispatch(store, desktop, command);
    let ok = result.is_ok();
    let event = match &result {
        Ok(value) if todo_change => Some(json!({"event": "todo", "todo": value})),
        Ok(value) if shelf_change => Some(json!({"event": "shelf", "shelf": value})),
        _ => None,
    };
    Outcome {
        reply: reply(id, result),
        dashboard_changed: mutates && ok,
        event,
    }
}

/// Convenience for tests and simple callers: parse and answer with one lock held.
pub fn handle_line(store: &mut Store, desktop: &dyn DesktopBackend, line: &[u8]) -> Outcome {
    match parse(line) {
        Err(reply) => Outcome {
            reply,
            dashboard_changed: false,
            event: None,
        },
        Ok((id, command)) if command.is_desktop() => Outcome {
            reply: run_desktop(desktop, id, command),
            dashboard_changed: false,
            event: None,
        },
        // Simple callers have no browser, notifications or calendar.
        Ok((id, command)) if command.is_browser() => Outcome {
            reply: failure(id, "the Mini browser is off in this Puck service".into()),
            dashboard_changed: false,
            event: None,
        },
        Ok((id, command)) if command.is_notifications() || command.is_calendar() => Outcome {
            reply: failure(id, "that part is off in this Puck service".into()),
            dashboard_changed: false,
            event: None,
        },
        Ok((id, command)) => run_store(store, desktop, id, command),
    }
}

fn dispatch(store: &mut Store, desktop: &dyn DesktopBackend, command: Command) -> Result<Value> {
    match command {
        Command::Snapshot {} => Ok(json!({
            "protocol_version": PROTOCOL_VERSION,
            "dashboard": store.dashboard(),
            "modules": registry(),
            "capabilities": desktop.capabilities(),
            "desktop": desktop.status(),
            // A to-do file that cannot be read shows as a problem in its tile.
            "todo": todo_status(store.todo_items()),
            "shelf": {"items": store.shelf_items()},
        })),
        Command::TodoList {} => Ok(todo_status(store.todo_items())),
        Command::TodoAdd { text } => store
            .change_todo(TodoChange::Add { text }, None)
            .map(|items| json!({"items": items})),
        Command::TodoDone {
            index,
            done,
            expected,
        } => store
            .change_todo(TodoChange::Done { index, done }, expected.as_deref())
            .map(|items| json!({"items": items})),
        Command::TodoEdit {
            index,
            text,
            expected,
        } => store
            .change_todo(TodoChange::Edit { index, text }, expected.as_deref())
            .map(|items| json!({"items": items})),
        Command::TodoDelete { index, expected } => store
            .change_todo(TodoChange::Delete { index }, expected.as_deref())
            .map(|items| json!({"items": items})),
        Command::TodoClearDone {} => store
            .change_todo(TodoChange::ClearDone, None)
            .map(|items| json!({"items": items})),
        Command::ShelfList {} => Ok(json!({"items": store.shelf_items()})),
        Command::ShelfAdd { files } => {
            let added = store.shelf_add(&files)?;
            Ok(json!({"added": added, "items": store.shelf_items()}))
        }
        Command::ShelfRemove { item } => {
            store.shelf_remove(item)?;
            Ok(json!({"items": store.shelf_items()}))
        }
        Command::ShelfClear {} => {
            store.shelf_clear()?;
            Ok(json!({"items": store.shelf_items()}))
        }
        Command::ListNotes {} => {
            let notes = store.list_notes()?;
            // Pinned notes in the order they were pinned (pins of vanished notes dropped).
            let pinned: Vec<String> = store
                .notes_meta()
                .pinned
                .into_iter()
                .filter(|n| notes.iter().any(|s| &s.name == n))
                .collect();
            Ok(json!({"notes": notes, "pinned": pinned, "cards": store.card_notes()?}))
        }
        Command::CreateNote { slot, text } => {
            let (name, slot) = store.create_note_on_card(slot, &text)?;
            Ok(json!({"note": name, "slot": slot}))
        }
        Command::FreeCard {} => Ok(json!({"slot": store.free_card()?})),
        Command::PinNote { note, pinned } => Ok(json!({
            "pinned": store.pin_note(&note, pinned)?,
            "cards": store.card_notes()?,
        })),
        Command::TitleNote { note, title } => Ok(json!({
            "note": note,
            "title": store.set_note_title(&note, &title)?,
        })),
        Command::OpenNote { note } => Ok(json!({"opened": note, "cards": store.open_note(&note)?})),
        Command::AddNote {
            revision,
            placement,
        } => {
            // Check the layout first so a refused request leaves no new file behind.
            let name = store.next_dated_name()?;
            let mut next = store.dashboard().clone();
            next.modules
                .push(ModuleInstance::note_tile(&name, placement));
            store.check(revision, &next)?;
            store.create_note(&name)?;
            Ok(json!(store.commit(revision, next)?))
        }
        Command::ShowNote {
            revision,
            note,
            placement,
        } => {
            if !store.note_exists(&note)? {
                return Err(Error::Invalid(format!("no note named {note:?}")));
            }
            let mut next = store.dashboard().clone();
            next.modules
                .push(ModuleInstance::note_tile(&note, placement));
            Ok(json!(store.commit(revision, next)?))
        }
        Command::AddModule {
            revision,
            kind,
            placement,
            place,
            count,
        } => {
            let mut module = if kind == RECENT_NOTE_KIND {
                ModuleInstance::recent_note(store.free_note_slot(), placement)
            } else if kind == NOTES_KIND {
                let count = count.unwrap_or(3);
                if !(1..=NOTES_MAX).contains(&count) {
                    return Err(Error::Invalid(format!(
                        "a Notes tile holds 1 to {NOTES_MAX} stickies"
                    )));
                }
                ModuleInstance::notes(&store.free_note_slots(count), placement)
            } else {
                ModuleInstance::builtin(&kind, placement)?
            };
            module.set_place(place);
            let mut next = store.dashboard().clone();
            next.modules.push(module);
            Ok(json!(store.commit(revision, next)?))
        }
        Command::Arrange {
            revision,
            placements,
        } => {
            let mut next = store.dashboard().clone();
            for moved in placements {
                let module = next
                    .modules
                    .iter_mut()
                    .find(|m| m.id == moved.module)
                    .ok_or_else(|| Error::Invalid("unknown module".into()))?;
                module.placement = moved.placement;
                if moved.place.is_some() {
                    module.set_place(moved.place);
                }
            }
            Ok(json!(store.commit(revision, next)?))
        }
        Command::SetOptions {
            revision,
            module,
            options,
        } => {
            let mut next = store.dashboard().clone();
            let tile = next
                .modules
                .iter_mut()
                .find(|m| m.id == module)
                .ok_or_else(|| Error::Invalid("unknown module".into()))?;
            if options.is_empty() {
                tile.settings.remove(OPTIONS_SETTING);
            } else {
                tile.settings
                    .insert(OPTIONS_SETTING.into(), Value::Object(options));
            }
            Ok(json!(store.commit(revision, next)?))
        }
        Command::SetNotesCount {
            revision,
            module,
            count,
        } => {
            store.set_notes_count(revision, module, count)?;
            Ok(json!(store.dashboard()))
        }
        Command::ResetLayout { revision } => {
            let mut next = store.dashboard().clone();
            for module in &mut next.modules {
                module.set_place(None);
            }
            Ok(json!(store.commit(revision, next)?))
        }
        Command::Place {
            revision,
            module,
            placement,
        } => {
            let mut next = store.dashboard().clone();
            let item = next
                .modules
                .iter_mut()
                .find(|m| m.id == module)
                .ok_or_else(|| Error::Invalid("unknown module".into()))?;
            item.placement = placement;
            Ok(json!(store.commit(revision, next)?))
        }
        Command::Remove { revision, module } => {
            let mut next = store.dashboard().clone();
            // Any tile, the parked-windows area too: parked windows stay
            // parked; Mod+Ctrl+E (`recover_all`) still brings them back.
            if !next.modules.iter().any(|m| m.id == module) {
                return Err(Error::Invalid("unknown module".into()));
            }
            next.modules.retain(|m| m.id != module);
            // Removing a tile never deletes the note it showed.
            Ok(json!(store.commit(revision, next)?))
        }
        Command::ReadNote { note } => Ok(json!({"text": store.read_note(&note)?})),
        Command::WidgetState { module } => Ok(json!({"state": store.widget_state(module)?})),
        Command::SaveWidgetState { module, state } => {
            store.save_widget_state(module, state)?;
            Ok(json!({"saved": true}))
        }
        Command::SaveNote {
            note,
            expected,
            text,
        } => {
            store.save_note(&note, expected.as_deref(), &text)?;
            Ok(json!({"saved": true}))
        }
        Command::ListParked {}
        | Command::Retrieve { .. }
        | Command::RecoverAll {}
        | Command::Borrow { .. }
        | Command::ReturnBorrowed {}
        | Command::DockTerminal { .. } => {
            Err(Error::Invalid("desktop request sent to the store".into()))
        }
        Command::BrowserDock { .. }
        | Command::BrowserGo { .. }
        | Command::BrowserBack {}
        | Command::BrowserForward {}
        | Command::BrowserReload {}
        | Command::BrowserFocus { .. } => Err(Error::Invalid(
            "Mini browser request sent to the store".into(),
        )),
        Command::NotificationsList {}
        | Command::NotificationsDismiss { .. }
        | Command::NotificationsClear {}
        | Command::CalendarStatus {}
        | Command::CalendarAdd { .. }
        | Command::CalendarRemove { .. }
        | Command::CalendarRefresh {} => Err(Error::Invalid(
            "notifications and calendar requests are not answered by the store".into(),
        )),
        // Only `handle_line` (tests, simple callers) gets here: it has no clipboard.
        Command::ClipboardList {}
        | Command::ClipboardCopy { .. }
        | Command::ClipboardPin { .. }
        | Command::ClipboardDelete { .. }
        | Command::ClipboardClear { .. } => Err(Error::Invalid(
            "clipboard history is off in this Puck service (start it with --clipboard on)".into(),
        )),
    }
}

/// The To-do list as the snapshot and `todo_list` give it: the items, or a problem.
fn todo_status(items: Result<Vec<puck_core::todo::TodoItem>>) -> Value {
    match items {
        Ok(items) => json!({"items": items}),
        Err(e) => json!({"items": [], "problem": e.to_string()}),
    }
}

/// `$XDG_RUNTIME_DIR/puck/puck.sock`: private to this user's login session.
/// Where the Umbriel adapter notes which parked window is in use over the dashboard
///: next to the service's socket, so `puckctl recover-all` finds it without
/// the service, and gone at logout, with the window ids it names.
pub fn borrow_marker_path(socket: &std::path::Path) -> PathBuf {
    let mut name = socket.file_name().unwrap_or_default().to_os_string();
    name.push(".borrowed");
    socket.with_file_name(name)
}

pub fn default_socket_path() -> Result<PathBuf> {
    std::env::var_os("XDG_RUNTIME_DIR")
        .filter(|dir| !dir.is_empty())
        .map(|dir| PathBuf::from(dir).join("puck").join("puck.sock"))
        .ok_or_else(|| Error::Invalid("XDG_RUNTIME_DIR is not set; pass --socket PATH".into()))
}

#[cfg(test)]
mod tests {
    use super::{Command, TerminalEffect, TerminalPalette, parse};

    // The Workshop theme asks for the green phosphor; an unknown palette is refused
    // with an answer, never passed on.
    #[test]
    fn dock_terminal_reads_a_known_palette_only() {
        let line =
            br#"{"id": 1, "method": "dock_terminal", "area": null, "palette": "green_phosphor"}"#;
        match parse(line) {
            Ok((_, Command::DockTerminal { palette, .. })) => {
                assert_eq!(palette, Some(TerminalPalette::GreenPhosphor))
            }
            Ok(_) => panic!("not dock_terminal"),
            Err(reply) => panic!("refused: {reply}"),
        }
        let plain = br#"{"id": 2, "method": "dock_terminal", "area": null}"#;
        assert!(matches!(
            parse(plain),
            Ok((_, Command::DockTerminal { palette: None, .. }))
        ));
        let unknown =
            br#"{"id": 3, "method": "dock_terminal", "area": null, "palette": "'; rm -rf ~"}"#;
        let Err(refused) = parse(unknown) else {
            panic!("an unknown palette was accepted")
        };
        assert_eq!(refused["id"], 3);
        assert!(
            refused["error"]
                .as_str()
                .unwrap()
                .contains("invalid request")
        );
    }

    // The Workshop theme asks for the CRT tube; absent means none; an unknown
    // effect is refused, never passed on to the desktop.
    #[test]
    fn dock_terminal_reads_a_known_effect_only() {
        let line = br#"{"id": 1, "method": "dock_terminal", "area": null, "effect": "crt"}"#;
        assert!(matches!(
            parse(line),
            Ok((
                _,
                Command::DockTerminal {
                    effect: Some(TerminalEffect::Crt),
                    ..
                }
            ))
        ));
        let plain = br#"{"id": 2, "method": "dock_terminal", "area": null}"#;
        assert!(matches!(
            parse(plain),
            Ok((_, Command::DockTerminal { effect: None, .. }))
        ));
        let unknown =
            br#"{"id": 3, "method": "dock_terminal", "area": null, "effect": "puck-crt; x"}"#;
        assert!(parse(unknown).is_err(), "an unknown effect was accepted");
    }
}

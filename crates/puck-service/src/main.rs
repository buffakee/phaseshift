//! Puck's long-running background service (daemon).
//!
//! It owns Puck's state and keeps running while the dashboard is hidden, closed
//! or has crashed. Interfaces connect to it as clients over a private Unix socket:
//! the Quickshell dashboard, `puckctl` (shortcuts, scripts, recovery) and tests.
//! One JSON request per line in, one JSON reply per line out; see docs/PROTOCOL.md.
//!
//! With `--desktop umbriel` it also follows Umbriel (crate `puck-umbriel`) and
//! tells every client when parked windows or the summoning workspace change, and
//! keeps real images of parked windows for previews (`previews.rs`; `--previews off`
//! turns that off). With `--clipboard on` it keeps the clipboard history
//! (`clipboard.rs`), saved encrypted in STATE/clipboard/. It also runs the Mini
//! browser (crate `puck-browser`): Chromium in Puck's own profile in
//! STATE/browser/, started only when the dashboard asks to dock it (`--browser off`
//! turns it off; `--browser-command` names the Chromium program). With
//! `--notifications on` it lists the desktop notifications apps send
//! (`notifications.rs`, this session only), and with `--calendar on` it reads the
//! user's calendars for the Calendar widget (`calendar.rs`).
use puck_browser::{Browser, Config as BrowserConfig, find_chromium};
use puck_core::{
    Error, Result,
    desktop::{DesktopBackend, Unconnected},
    storage::Store,
};
use puck_service::{
    MAX_FRAME, add_browser_to_snapshot, add_clipboard_to_snapshot, add_to_snapshot, browser_event,
    calendar::Calendar,
    calendar_event,
    clipboard::Clipboard,
    clipboard_event, dashboard_event, default_socket_path, desktop_event,
    notifications::Notifications,
    notifications_event, parse,
    previews::{self, Previews, WithPreviews},
    run_browser, run_calendar, run_clipboard, run_desktop, run_notifications, run_store,
};
use puck_umbriel::{Config as UmbrielConfig, UmbrielBackend, ipc::resolve_socket};
use serde_json::{Value, json};
use std::{
    fs::{self, DirBuilder},
    io::{BufRead, BufReader, Read, Write},
    os::unix::{
        fs::{DirBuilderExt, FileTypeExt},
        net::{UnixListener, UnixStream},
    },
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    thread,
    time::Duration,
};

const MAX_CLIENTS: usize = 32;
/// A client that stops reading is disconnected rather than stalling everyone.
const WRITE_TIMEOUT: Duration = Duration::from_secs(2);

/// Connected clients. Lock order: the store before this list, always.
#[derive(Default)]
struct Clients(Mutex<Vec<(u64, UnixStream)>>);

impl Clients {
    fn send(&self, to: u64, message: &Value) {
        let mut clients = self.0.lock().unwrap();
        clients.retain_mut(|(id, stream)| *id != to || write_line(stream, message));
    }
    fn broadcast_except(&self, from: u64, message: &Value) {
        let mut clients = self.0.lock().unwrap();
        clients.retain_mut(|(id, stream)| *id == from || write_line(stream, message));
    }
    fn broadcast(&self, message: &Value) {
        let mut clients = self.0.lock().unwrap();
        clients.retain_mut(|(_, stream)| write_line(stream, message));
    }
    fn forget(&self, client: u64) {
        self.0.lock().unwrap().retain(|(id, _)| *id != client);
    }
}

struct Shared {
    store: Mutex<Store>,
    desktop: Arc<dyn DesktopBackend>,
    clipboard: Arc<Clipboard>,
    browser: Arc<Browser>,
    notifications: Arc<Notifications>,
    calendar: Arc<Calendar>,
    clients: Arc<Clients>,
}

/// Returns false when the client can no longer be written to.
fn write_line(stream: &mut UnixStream, message: &Value) -> bool {
    let mut line = message.to_string();
    line.push('\n');
    stream.write_all(line.as_bytes()).is_ok() && stream.flush().is_ok()
}

fn serve(shared: Arc<Shared>, client: u64, stream: UnixStream) {
    let mut reader = BufReader::new(stream);
    loop {
        let mut line = Vec::new();
        let count = match (&mut reader)
            .take(MAX_FRAME as u64 + 1)
            .read_until(b'\n', &mut line)
        {
            Ok(count) => count,
            Err(_) => break,
        };
        if count == 0 {
            break;
        }
        if count > MAX_FRAME {
            let error =
                json!({"id": null, "ok": false, "error": "request exceeds 2 MiB; disconnecting"});
            shared.clients.send(client, &error);
            break;
        }
        if line.iter().all(u8::is_ascii_whitespace) {
            continue;
        }
        let clients = &shared.clients;
        match parse(&line) {
            Err(reply) => clients.send(client, &reply),
            // No store lock: a retrieval waiting on the compositor blocks nobody else.
            Ok((id, command)) if command.is_desktop() => {
                clients.send(client, &run_desktop(&*shared.desktop, id, command));
            }
            Ok((id, command)) if command.is_clipboard() => {
                clients.send(client, &run_clipboard(&shared.clipboard, id, command));
            }
            Ok((id, command)) if command.is_notifications() => {
                clients.send(
                    client,
                    &run_notifications(&shared.notifications, id, command),
                );
            }
            Ok((id, command)) if command.is_calendar() => {
                clients.send(client, &run_calendar(&shared.calendar, id, command));
            }
            // On a thread of its own: the first start of Chromium can take seconds, and
            // the client's other requests (the terminal, the timer) must not wait for it.
            // Replies carry the request's id, so their order does not matter.
            Ok((id, command)) if command.is_browser() => {
                let shared = Arc::clone(&shared);
                thread::spawn(move || {
                    let reply = run_browser(&shared.browser, &*shared.desktop, id, command);
                    shared.clients.send(client, &reply);
                });
            }
            Ok((id, command)) => {
                // Hold the store while replying and broadcasting so every client
                // sees dashboard changes in the order they were committed.
                let mut store = shared.store.lock().unwrap();
                let mut outcome = run_store(&mut store, &*shared.desktop, id, command);
                add_clipboard_to_snapshot(&mut outcome.reply, &shared.clipboard);
                add_browser_to_snapshot(&mut outcome.reply, &shared.browser);
                add_to_snapshot(
                    &mut outcome.reply,
                    "notifications",
                    shared.notifications.status(),
                );
                add_to_snapshot(&mut outcome.reply, "calendar", shared.calendar.status());
                clients.send(client, &outcome.reply);
                if outcome.dashboard_changed {
                    clients.broadcast_except(client, &dashboard_event(&store));
                }
                if let Some(event) = &outcome.event {
                    clients.broadcast_except(client, event);
                }
            }
        }
    }
    shared.clients.forget(client);
}

/// Bind the socket, replacing only a stale socket file left by a stopped daemon.
fn bind(path: &Path) -> Result<UnixListener> {
    if let Some(parent) = path.parent() {
        // A freshly created folder is private to this user.
        DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(parent)?;
    }
    if let Ok(metadata) = fs::symlink_metadata(path) {
        if UnixStream::connect(path).is_ok() {
            return Err(Error::Conflict(format!(
                "another Puck service is already listening on {}",
                path.display()
            )));
        }
        if !metadata.file_type().is_socket() {
            return Err(Error::Conflict(format!(
                "{} exists and is not a socket; not replacing it",
                path.display()
            )));
        }
        fs::remove_file(path)?;
    }
    Ok(UnixListener::bind(path)?)
}

const USAGE: &str = "usage: puck-service --state-dir PATH [--socket PATH]\n\
     \x20      [--desktop none|umbriel] [--umbriel-socket PATH]\n\
     \x20      [--dashboard-scratchpad NAME] [--parked-scratchpad NAME]\n\
     \x20      [--terminal-command COMMAND]\n\
     \x20      [--previews on|off] [--clipboard on|off]\n\
     \x20      [--browser on|off] [--browser-command PROGRAM]\n\
     \x20      [--notifications on|off] [--notifications-command PROGRAM]\n\
     \x20      [--calendar on|off] [--calendar-config PATH]";

fn usage() -> Error {
    Error::Invalid(USAGE.into())
}

/// The desktop adapter chosen on the command line. Off unless asked for, so tests
/// and development runs never touch a live session by accident. With Umbriel, the
/// preview keeper (images of parked windows) runs too unless `previews_dir` is None.
fn start_desktop(
    kind: &str,
    mut config: Option<UmbrielConfig>,
    previews_dir: Option<PathBuf>,
    clients: &Arc<Clients>,
) -> Result<Arc<dyn DesktopBackend>> {
    match kind {
        "none" => Ok(Arc::new(Unconnected)),
        "umbriel" => {
            let config = config.take().expect("built for umbriel");
            let Some(dir) = previews_dir else {
                let clients = Arc::clone(clients);
                let listener =
                    Box::new(move |status: &_| clients.broadcast(&desktop_event(status)));
                return Ok(Arc::new(UmbrielBackend::start(config, listener)));
            };
            let images = Previews::new(dir.clone()).map_err(|e| {
                Error::Invalid(format!(
                    "cannot use the previews folder {}: {e}",
                    dir.display()
                ))
            })?;
            // Status changes from Umbriel go out with the current images filled in.
            let listener = {
                let clients = Arc::clone(clients);
                let images = Arc::clone(&images);
                Box::new(move |status: &puck_core::desktop::DesktopStatus| {
                    let mut status = status.clone();
                    images.apply(&mut status);
                    clients.broadcast(&desktop_event(&status));
                })
            };
            let backend = Arc::new(WithPreviews {
                inner: Arc::new(UmbrielBackend::start(config, listener)),
                previews: Arc::clone(&images),
            });
            let clients = Arc::clone(clients);
            previews::start(images, Arc::downgrade(&backend), move |status| {
                clients.broadcast(&desktop_event(status))
            });
            Ok(backend)
        }
        other => Err(Error::Invalid(format!(
            "unknown desktop {other:?}: use none or umbriel"
        ))),
    }
}

fn run() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let (mut state_dir, mut socket): (Option<PathBuf>, Option<PathBuf>) = (None, None);
    let mut desktop = "none".to_string();
    let mut umbriel_socket: Option<PathBuf> = None;
    let (mut dashboard_pad, mut parked_pad): (Option<String>, Option<String>) = (None, None);
    let mut terminal_command: Option<String> = None;
    let mut previews_on: Option<bool> = None;
    let mut clipboard_on = false;
    let mut browser_on = true;
    let mut browser_command: Option<String> = None;
    let mut notifications_on = false;
    let mut notifications_command = "busctl".to_string();
    let mut calendar_on = false;
    let mut calendar_config: Option<PathBuf> = None;
    let on_off = |value: Option<String>| match value.as_deref() {
        Some("on") => Ok(true),
        Some("off") => Ok(false),
        _ => Err(usage()),
    };
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--help" => {
                eprintln!(
                    "{USAGE}\n\n\
                     Puck's background service. Default socket: $XDG_RUNTIME_DIR/puck/puck.sock.\n\
                     --desktop umbriel follows Umbriel (socket: --umbriel-socket, else\n\
                     $UMBRIEL_SOCKET, else $XDG_RUNTIME_DIR/umbriel-$WAYLAND_DISPLAY.sock)\n\
                     using the scratchpads puck and puck-parked. Default: --desktop none.\n\
                     --terminal-command is how the docked terminal starts (default\n\
                     \"alacritty --class puck.terminal\"; the live launcher adds\n\
                     \"-e .../puck-launch\" for the app launcher).\n\
                     With Umbriel it keeps images of parked windows for previews, in\n\
                     SOCKET.previews/ next to the socket (--previews off to disable).\n\
                     --clipboard on keeps the clipboard history (default off), saved\n\
                     encrypted in STATE/clipboard/ with its key in the desktop keyring.\n\
                     The Mini browser (default on) is Chromium in Puck's own profile in\n\
                     STATE/browser/, started when PhaseShift asks to dock it; the program\n\
                     is chromium-browser or chromium on PATH, or --browser-command.\n\
                     --notifications on lists desktop notifications apps send (this\n\
                     session only), watching the session bus with busctl\n\
                     (--notifications-command for another program). Default off.\n\
                     --calendar on reads the iCal addresses in\n\
                     ~/.config/puck/calendars.json (--calendar-config PATH) for the\n\
                     Calendar widget. Default off.\n\
                     Stop it with Ctrl+C or a normal kill."
                );
                return Ok(());
            }
            "--state-dir" => state_dir = Some(args.next().ok_or_else(usage)?.into()),
            "--socket" => socket = Some(args.next().ok_or_else(usage)?.into()),
            "--desktop" => desktop = args.next().ok_or_else(usage)?,
            "--umbriel-socket" => umbriel_socket = Some(args.next().ok_or_else(usage)?.into()),
            "--dashboard-scratchpad" => dashboard_pad = Some(args.next().ok_or_else(usage)?),
            "--parked-scratchpad" => parked_pad = Some(args.next().ok_or_else(usage)?),
            "--terminal-command" => terminal_command = Some(args.next().ok_or_else(usage)?),
            "--previews" => {
                previews_on = match args.next().as_deref() {
                    Some("on") => Some(true),
                    Some("off") => Some(false),
                    _ => return Err(usage()),
                }
            }
            "--clipboard" => {
                clipboard_on = match args.next().as_deref() {
                    Some("on") => true,
                    Some("off") => false,
                    _ => return Err(usage()),
                }
            }
            "--browser" => {
                browser_on = match args.next().as_deref() {
                    Some("on") => true,
                    Some("off") => false,
                    _ => return Err(usage()),
                }
            }
            "--browser-command" => browser_command = Some(args.next().ok_or_else(usage)?),
            "--notifications" => notifications_on = on_off(args.next())?,
            "--notifications-command" => notifications_command = args.next().ok_or_else(usage)?,
            "--calendar" => calendar_on = on_off(args.next())?,
            "--calendar-config" => calendar_config = Some(args.next().ok_or_else(usage)?.into()),
            _ => return Err(usage()),
        }
    }
    let umbriel = if desktop == "umbriel" {
        let mut config = UmbrielConfig::new(resolve_socket(umbriel_socket)?);
        if let Some(name) = dashboard_pad {
            config.names.dashboard = name;
        }
        if let Some(name) = parked_pad {
            config.names.parked = name;
        }
        if let Some(command) = terminal_command {
            config.terminal_command = command;
        }
        if config.names.dashboard == config.names.parked {
            return Err(Error::Invalid(
                "the dashboard and parked scratchpads must differ".into(),
            ));
        }
        Some(config)
    } else if umbriel_socket.is_some()
        || dashboard_pad.is_some()
        || parked_pad.is_some()
        || terminal_command.is_some()
        || previews_on.is_some()
    {
        return Err(Error::Invalid(
            "Umbriel options need --desktop umbriel".into(),
        ));
    } else {
        None
    };
    // Take the state lock before touching the socket: one service per state folder.
    let state_dir = state_dir.ok_or_else(usage)?;
    let mut store = Store::open(state_dir.clone())?;
    // Every dashboard has the parked-windows area. If it cannot be added (for
    // example the layout file was changed outside Puck) the service still starts.
    match store.ensure_parked_area() {
        Ok(true) => eprintln!("Puck: added the parked-windows area to the dashboard"),
        Ok(false) => {}
        Err(e) => eprintln!("Puck: could not add the parked-windows area: {e}"),
    }
    match store.ensure_recent_note_cards() {
        Ok(true) => eprintln!("Puck: added the recent-note cards to the dashboard"),
        Ok(false) => {}
        Err(e) => eprintln!("Puck: could not add the recent-note cards: {e}"),
    }
    // Notes stay on their cards: remember the first fill when upgrading.
    if let Err(e) = store.ensure_cards_remembered() {
        eprintln!("Puck: could not fill the note cards: {e}");
    }
    // A row of note cards becomes one Notes collection, once.
    match store.ensure_notes_collection() {
        Ok(true) => eprintln!("Puck: the note cards are now one Notes tile"),
        Ok(false) => {}
        Err(e) => eprintln!("Puck: could not make the Notes tile: {e}"),
    }
    // The clipboard, system toggles, terminal and Mini browser tiles and the bottom
    // strip's widgets are added once, so no one has to add them.
    match store.ensure_setup_tiles() {
        Ok(added) if !added.is_empty() => {
            eprintln!("Puck: added to the dashboard: {}", added.join(", "))
        }
        Ok(_) => {}
        Err(e) => eprintln!("Puck: could not add the starting tiles: {e}"),
    }
    let socket = match socket {
        Some(path) => path,
        None => default_socket_path()?,
    };
    let listener = bind(&socket)?;
    eprintln!("Puck service listening on {}", socket.display());
    let previews_dir = (desktop == "umbriel" && previews_on != Some(false)).then(|| {
        let mut name = socket.file_name().unwrap_or_default().to_os_string();
        name.push(".previews");
        socket.with_file_name(name)
    });
    let clients = Arc::new(Clients::default());
    let clipboard = if clipboard_on {
        let mut name = socket.file_name().unwrap_or_default().to_os_string();
        name.push(".clipboard");
        // The source guess asks the same Umbriel the adapter follows, if any.
        let umbriel_socket = umbriel.as_ref().map(|c| c.socket.clone());
        let announce = {
            let clients = Arc::clone(&clients);
            move |status: &Value| clients.broadcast(&clipboard_event(status))
        };
        Clipboard::start(
            Some(state_dir.join("clipboard")),
            socket.with_file_name(name),
            move || match &umbriel_socket {
                Some(s) => puck_clipboard::keeper::umbriel_guess(s.clone()),
                None => puck_clipboard::keeper::no_guess(),
            },
            announce,
        )?
    } else {
        Clipboard::off()
    };
    let browser = match (browser_on, browser_command.or_else(find_chromium)) {
        (false, _) => Browser::off("the Mini browser is off in this Puck service (--browser off)"),
        (true, None) => Browser::off(
            "Chromium was not found (install it, or start Puck with --browser-command PROGRAM)",
        ),
        (true, Some(program)) => {
            let announce = {
                let clients = Arc::clone(&clients);
                move |status: &Value| clients.broadcast(&browser_event(status))
            };
            Browser::new(
                BrowserConfig::new(program, state_dir.join("browser")),
                announce,
            )?
        }
    };
    let notifications = if notifications_on {
        let clients = Arc::clone(&clients);
        Notifications::start(notifications_command, move |status: &Value| {
            clients.broadcast(&notifications_event(status))
        })
    } else {
        Notifications::off()
    };
    let calendar = if calendar_on {
        let path = match calendar_config {
            Some(path) => path,
            None => std::env::var_os("XDG_CONFIG_HOME")
                .filter(|d| !d.is_empty())
                .map(PathBuf::from)
                .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")))
                .ok_or_else(|| Error::Invalid("HOME is not set; pass --calendar-config".into()))?
                .join("puck")
                .join("calendars.json"),
        };
        let clients = Arc::clone(&clients);
        Calendar::start(path, move |status: &Value| {
            clients.broadcast(&calendar_event(status))
        })
    } else {
        Calendar::off()
    };
    let umbriel = umbriel.map(|mut config| {
        config.borrow_marker = Some(puck_service::borrow_marker_path(&socket));
        // PhaseShift's own key set while it shows and its border.
        config.phaseshift_keys = true;
        // Escape puts a window in use over PhaseShift back: `puckctl`, next to this
        // program, asks this service.
        config.return_command = std::env::current_exe()
            .ok()
            .map(|exe| exe.with_file_name("puckctl"))
            .filter(|puckctl| puckctl.exists())
            .map(|puckctl| {
                format!(
                    "{} --socket {} return_borrowed",
                    shell_quote(&puckctl.to_string_lossy()),
                    shell_quote(&socket.to_string_lossy())
                )
            });
        config
    });
    let shared = Arc::new(Shared {
        store: Mutex::new(store),
        desktop: start_desktop(&desktop, umbriel, previews_dir, &clients)?,
        clipboard,
        browser,
        notifications,
        calendar,
        clients,
    });
    for (client, stream) in (1u64..).zip(listener.incoming()) {
        let Ok(stream) = stream else { continue };
        let Ok(writer) = stream.try_clone() else {
            continue;
        };
        if writer.set_write_timeout(Some(WRITE_TIMEOUT)).is_err() {
            continue;
        }
        {
            let mut clients = shared.clients.0.lock().unwrap();
            if clients.len() >= MAX_CLIENTS {
                let mut refused = writer;
                write_line(
                    &mut refused,
                    &json!({"id": null, "ok": false, "error": "too many Puck clients"}),
                );
                continue;
            }
            clients.push((client, writer));
        }
        let shared = Arc::clone(&shared);
        thread::spawn(move || serve(shared, client, stream));
    }
    Ok(())
}

fn main() {
    if let Err(error) = run() {
        eprintln!("Puck: {error}");
        std::process::exit(1);
    }
}

/// Quote a word for `/bin/sh` (Umbriel runs `spawn` commands with it).
fn shell_quote(word: &str) -> String {
    format!("'{}'", word.replace('\'', "'\\''"))
}

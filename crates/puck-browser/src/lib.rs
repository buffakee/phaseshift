//! The Mini browser: Chromium's app window (no tabs, no toolbar),
//! started and steered by Puck. Compositor-independent: placing its window over the
//! tile is the desktop adapter's job (`puck-umbriel`'s `dock.rs`), given the process
//! id this crate reports.
//!
//! - `address.rs`: what the URL bar does with typed text.
//! - `devtools.rs`: the private control pipe (`--remote-debugging-pipe`).
//! - this file: starting Chromium in Puck's own profile, the page helper, the page
//!   it remembers, and the status sent to the dashboard.
//!
//!
//!
//! **The page helper.** Puck adds a few lines of script to every page, in a
//! world of their own that the site's scripts cannot see. They tell Puck when the
//! pointer comes onto the page or leaves it, and when Alt is held while it is there;
//! the dashboard then opens Puck's URL bar over the page. Pages where it cannot run
//! (Chromium's own error pages) are reported as `failed`, and the dashboard shows the
//! bar by itself.
//!
//! **Lifetime.** Chromium is started from one long-lived thread of this crate and asked
//! to receive SIGTERM if that thread (the service) goes away, so a stopped or crashed
//! service does not leave a browser holding the profile. A Chromium from an earlier
//! run that still holds it anyway is stopped before a new one starts (only one whose
//! command line names Puck's profile folder). Closing its window (for example Alt+Q)
//! quits it; it starts again the next time the dashboard asks.
pub mod address;
pub mod devtools;

use devtools::Connection;
use puck_core::{Error, Result};
use serde_json::{Value, json};
use std::{
    fs::{self, DirBuilder, File},
    os::{
        fd::{FromRawFd, OwnedFd, RawFd},
        unix::{fs::DirBuilderExt, process::CommandExt},
    },
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::{
        Arc, Mutex,
        mpsc::{self, Receiver, Sender},
    },
    thread,
    time::{Duration, Instant},
};

/// Script added to every page that makes WhatsApp Web behave like the phone app in the
/// narrow tile. It does nothing on any other site.
const WHATSAPP: &str = include_str!("sites/whatsapp.js");

/// Script added to every page (see the module notes). It reports through the binding
/// `puckTell`, which exists only in the world named `puck`.
const HELPER: &str = r#"(() => {
  if (window.__puckHelper) return;
  window.__puckHelper = true;
  let inside = false, altSent = false;
  const tell = what => { try { puckTell(what); } catch (e) {} };
  const alt = held => {
    if (held && inside && !altSent) { altSent = true; tell('alt'); }
    if (!held) altSent = false;
  };
  addEventListener('mousemove', e => {
    if (!inside) { inside = true; tell('inside'); }
    alt(e.altKey);
  }, true);
  document.documentElement.addEventListener('mouseleave', () => {
    inside = false; altSent = false; tell('outside');
  }, true);
  addEventListener('keydown', e => { if (e.key === 'Alt') alt(true); }, true);
  addEventListener('keyup', e => { if (e.key === 'Alt') alt(false); }, true);
})();"#;

/// The name of the profile inside Puck's Chromium folder. Chromium names an app
/// window's Wayland app id after its address and this name
/// ("chrome-<host>__<path>-PuckMiniBrowser"; it ignores `--class` and CHROME_DESKTOP in
/// app mode), so the ending tells the Mini browser apart from any other Chromium app:
/// deploy/umbriel/puck.toml has a rule for it.
pub const PROFILE_NAME: &str = "PuckMiniBrowser";

const CALL: Duration = Duration::from_secs(10);
const START: Duration = Duration::from_secs(20);

/// How the Mini browser is started and where it keeps its things.
#[derive(Clone, Debug)]
pub struct Config {
    /// The Chromium program, for example `chromium-browser` (Fedora) or `chromium`.
    pub program: String,
    /// Puck's browser folder (`STATE/browser`): the profile (`profile/`), the
    /// remembered page (`browser.json`) and Chromium's own messages (`chromium.log`).
    pub dir: PathBuf,
    /// Search address used for typed text that is not an address; the text follows it.
    pub search: String,
}

impl Config {
    pub fn new(program: impl Into<String>, dir: PathBuf) -> Self {
        Self {
            program: program.into(),
            dir,
            search: address::DEFAULT_SEARCH.into(),
        }
    }

    fn profile(&self) -> PathBuf {
        self.dir.join("profile")
    }
}

/// The first Chromium program found on `PATH` (`chromium-browser`, then `chromium`).
pub fn find_chromium() -> Option<String> {
    let path = std::env::var_os("PATH")?;
    ["chromium-browser", "chromium"]
        .into_iter()
        .find_map(|name| {
            std::env::split_paths(&path)
                .map(|dir| dir.join(name))
                .find(|candidate| candidate.is_file())
                .map(|found| found.to_string_lossy().into_owned())
        })
}

/// What the dashboard is told (`browser` in the snapshot and in `browser` events).
#[derive(Clone, Debug, Default, PartialEq)]
struct Status {
    enabled: bool,
    running: bool,
    pid: Option<u32>,
    /// The page's address, or `None` for an empty page (nothing opened yet).
    address: Option<String>,
    title: String,
    /// The last page could not be loaded (Chromium shows its own error page).
    failed: bool,
    pointer_on_page: bool,
    /// Counts each time Alt was held with the pointer on the page.
    bar_requests: u64,
    problem: Option<String>,
}

impl Status {
    fn to_json(&self) -> Value {
        json!({
            "enabled": self.enabled, "running": self.running, "pid": self.pid,
            "address": self.address, "title": self.title, "failed": self.failed,
            "pointer_on_page": self.pointer_on_page, "bar_requests": self.bar_requests,
            "problem": self.problem,
        })
    }
}

type Announce = Arc<dyn Fn(&Value) + Send + Sync>;

/// The shared status and who to tell when it changes.
struct Shared {
    status: Mutex<Status>,
    announce: Announce,
    /// Where the page to come back to is kept (`browser.json`); none when off.
    dir: Option<PathBuf>,
}

impl Shared {
    fn change(&self, change: impl FnOnce(&mut Status)) {
        let message = {
            let mut status = self.status.lock().unwrap();
            let before = status.clone();
            change(&mut status);
            (*status != before).then(|| status.to_json())
        };
        if let Some(message) = message {
            (self.announce)(&message);
        }
    }
}

enum Job {
    /// Start Chromium if it is not running; replies with its process id.
    Ensure,
    Go(String),
    Back,
    Forward,
    Reload,
}

type Reply = std::result::Result<Value, String>;
/// A request for the browser thread and where its answer goes.
type Jobs = Sender<(Job, Sender<Reply>)>;

/// The service's handle on the Mini browser.
pub struct Browser {
    jobs: Option<Mutex<Jobs>>,
    shared: Arc<Shared>,
}

impl Browser {
    /// The Mini browser turned off: requests are refused with a clear message.
    pub fn off(reason: &str) -> Arc<Self> {
        Arc::new(Self {
            jobs: None,
            shared: Arc::new(Shared {
                status: Mutex::new(Status {
                    problem: Some(reason.into()),
                    ..Status::default()
                }),
                announce: Arc::new(|_: &Value| {}),
                dir: None,
            }),
        })
    }

    /// Ready to start Chromium when first asked (nothing runs until then).
    /// `announce` gets the whole status whenever it changes.
    pub fn new(
        config: Config,
        announce: impl Fn(&Value) + Send + Sync + 'static,
    ) -> Result<Arc<Self>> {
        let shared = Arc::new(Shared {
            status: Mutex::new(Status {
                enabled: true,
                address: read_address(&config.dir),
                ..Status::default()
            }),
            announce: Arc::new(announce),
            dir: Some(config.dir.clone()),
        });
        let (tx, rx) = mpsc::channel();
        let worker = Arc::clone(&shared);
        // Chromium is started from this thread, which lives as long as the service:
        // its "stop when the parent goes" signal is tied to the starting thread.
        thread::Builder::new()
            .name("puck-browser".into())
            .spawn(move || Worker::new(config, worker).run(rx))
            .map_err(|e| Error::Invalid(format!("cannot start the browser thread: {e}")))?;
        Ok(Arc::new(Self {
            jobs: Some(Mutex::new(tx)),
            shared,
        }))
    }

    pub fn status(&self) -> Value {
        self.shared.status.lock().unwrap().to_json()
    }

    /// The running Chromium's process id, if any (without starting it).
    pub fn pid(&self) -> Option<u32> {
        let status = self.shared.status.lock().unwrap();
        status.running.then_some(status.pid).flatten()
    }

    fn ask(&self, job: Job, timeout: Duration) -> Result<Value> {
        let Some(jobs) = &self.jobs else {
            let problem = self.shared.status.lock().unwrap().problem.clone();
            return Err(Error::Unsupported(
                problem.unwrap_or_else(|| "the Mini browser is off".into()),
            ));
        };
        let (tx, rx) = mpsc::channel();
        jobs.lock()
            .unwrap()
            .send((job, tx))
            .map_err(|_| Error::Conflict("the Mini browser has stopped".into()))?;
        match rx.recv_timeout(timeout) {
            Ok(Ok(value)) => Ok(value),
            Ok(Err(message)) => Err(Error::Conflict(message)),
            Err(_) => Err(Error::Conflict("the Mini browser did not answer".into())),
        }
    }

    /// Start Chromium if needed; its process id.
    pub fn ensure_running(&self) -> Result<u32> {
        let reply = self.ask(Job::Ensure, START + CALL)?;
        reply["pid"]
            .as_u64()
            .map(|pid| pid as u32)
            .ok_or_else(|| Error::Conflict("the Mini browser reported no process".into()))
    }

    /// Open what was typed into the URL bar (an address, a site name or a search).
    pub fn go(&self, typed: &str) -> Result<Value> {
        self.ask(Job::Go(typed.into()), CALL * 2)
    }

    pub fn back(&self) -> Result<Value> {
        self.ask(Job::Back, CALL * 2)
    }

    pub fn forward(&self) -> Result<Value> {
        self.ask(Job::Forward, CALL * 2)
    }

    pub fn reload(&self) -> Result<Value> {
        self.ask(Job::Reload, CALL * 2)
    }
}

/// The running Chromium.
struct Running {
    child: Arc<Mutex<Option<Child>>>,
    pid: u32,
    connection: Arc<Connection>,
    /// The page's DevTools session.
    session: String,
}

/// Owns Chromium; runs on the browser thread.
struct Worker {
    config: Config,
    shared: Arc<Shared>,
    running: Option<Running>,
}

impl Worker {
    fn new(config: Config, shared: Arc<Shared>) -> Self {
        Self {
            config,
            shared,
            running: None,
        }
    }

    fn run(mut self, jobs: Receiver<(Job, Sender<Reply>)>) {
        while let Ok((job, reply)) = jobs.recv() {
            let result = self.handle(job).map_err(|e| match e {
                Error::Conflict(m) | Error::Invalid(m) | Error::Unsupported(m) => m,
                other => other.to_string(),
            });
            let _ = reply.send(result);
        }
        // The service is going away: let Chromium close properly (cookies saved).
        if let Some(running) = self.running.take() {
            stop(running);
        }
    }

    fn handle(&mut self, job: Job) -> Result<Value> {
        if let Job::Ensure = job {
            let pid = self.ensure()?;
            return Ok(json!({"pid": pid}));
        }
        if self.live().is_none() {
            return Err(Error::Conflict(
                "the Mini browser is not open (it opens with PhaseShift)".into(),
            ));
        }
        let running = self.running.as_ref().expect("checked just above");
        let page = |method: &str, params: Value| {
            running
                .connection
                .call(method, params, Some(&running.session), CALL)
        };
        match job {
            Job::Ensure => unreachable!(),
            Job::Go(typed) => {
                let url = address::address_for(&typed, &self.config.search).ok_or_else(|| {
                    Error::Invalid("type an address or something to search for".into())
                })?;
                let result = page("Page.navigate", json!({"url": url}))?;
                let error = result["errorText"].as_str().filter(|e| !e.is_empty());
                if error.is_some() {
                    self.shared.change(|s| {
                        s.failed = true;
                        s.address = Some(url.clone());
                    });
                }
                Ok(json!({"address": url, "error": error}))
            }
            Job::Back | Job::Forward => {
                let history = page("Page.getNavigationHistory", json!({}))?;
                let current = history["currentIndex"].as_i64().unwrap_or(0);
                let step = if matches!(job, Job::Back) { -1 } else { 1 };
                let entry = history["entries"]
                    .as_array()
                    .and_then(|entries| entries.get(usize::try_from(current + step).ok()?))
                    .and_then(|entry| entry["id"].as_i64());
                match entry {
                    Some(id) => {
                        page("Page.navigateToHistoryEntry", json!({"entryId": id}))?;
                        Ok(json!({"moved": true}))
                    }
                    None => Ok(json!({"moved": false})),
                }
            }
            Job::Reload => {
                page("Page.reload", json!({}))?;
                Ok(json!({"reloaded": true}))
            }
        }
    }

    /// The running Chromium, if it is still there (forgotten once it has quit).
    fn live(&mut self) -> Option<&Running> {
        if self.running.as_ref().is_some_and(|r| !r.connection.alive())
            && let Some(running) = self.running.take()
        {
            reap(&running.child);
        }
        self.running.as_ref()
    }

    fn ensure(&mut self) -> Result<u32> {
        if let Some(running) = self.live() {
            return Ok(running.pid);
        }
        match self.start() {
            Ok(running) => {
                let pid = running.pid;
                self.running = Some(running);
                Ok(pid)
            }
            Err(e) => {
                let message = e.to_string();
                self.shared.change(|s| {
                    s.running = false;
                    s.pid = None;
                    s.problem = Some(message);
                });
                Err(e)
            }
        }
    }

    fn start(&mut self) -> Result<Running> {
        let profile = self.config.profile();
        DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&profile)
            .map_err(|e| Error::Invalid(format!("cannot use {}: {e}", profile.display())))?;
        stop_earlier_chromium(&profile);
        mark_closed_cleanly(&profile);
        // Chromium opens an app window only for a web or file address: given anything
        // else (about:blank, say) it opens an ordinary window with tabs and a toolbar.
        // So it starts on the remembered page, or on Puck's own empty page, which is
        // a file; any other remembered address is opened once it is running.
        let empty = empty_page(&self.config.dir)?;
        let remembered = self.shared.status.lock().unwrap().address.clone();
        let app_address = |u: &str| {
            let lower = u.to_ascii_lowercase();
            ["http://", "https://", "file://"]
                .iter()
                .any(|s| lower.starts_with(s))
        };
        let start_at = remembered
            .clone()
            .filter(|u| app_address(u))
            .unwrap_or_else(|| empty.clone());
        let open_later = remembered.filter(|u| !app_address(u));

        let (child_reads, puck_writes) = pipe()?;
        let (puck_reads, child_writes) = pipe()?;
        let log = File::create(self.config.dir.join("chromium.log"))?;
        let mut command = Command::new(&self.config.program);
        command
            .arg(format!("--user-data-dir={}", profile.display()))
            .arg(format!("--profile-directory={PROFILE_NAME}"))
            .arg(format!("--app={start_at}"))
            .args([
                // Puck runs on Wayland compositors only; never fall back to X11.
                "--ozone-platform=wayland",
                "--remote-debugging-pipe",
                "--no-first-run",
                "--no-default-browser-check",
            ])
            // Inherited from whatever started Puck, this would rename an ordinary
            // (non-app) Chromium window after that program.
            .env_remove("CHROME_DESKTOP")
            .stdin(Stdio::null())
            .stdout(log.try_clone()?)
            .stderr(log);
        let (read_fd, write_fd) = (raw(&child_reads), raw(&child_writes));
        // SAFETY: only async-signal-safe calls (fcntl, dup2, prctl) between fork and exec.
        unsafe {
            command.pre_exec(move || {
                // Copy both ends above 9 first so moving them to 3 and 4 cannot clash.
                let r = libc::fcntl(read_fd, libc::F_DUPFD_CLOEXEC, 10);
                let w = libc::fcntl(write_fd, libc::F_DUPFD_CLOEXEC, 10);
                if r < 0 || w < 0 || libc::dup2(r, 3) < 0 || libc::dup2(w, 4) < 0 {
                    return Err(std::io::Error::last_os_error());
                }
                libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);
                Ok(())
            });
        }
        let child = command.spawn().map_err(|e| {
            Error::Conflict(format!(
                "could not start the Mini browser ({}): {e}; is Chromium installed?",
                self.config.program
            ))
        })?;
        drop((child_reads, child_writes));
        let pid = child.id();
        let child = Arc::new(Mutex::new(Some(child)));

        let on_event = {
            let shared = Arc::clone(&self.shared);
            move |event: &Value| handle_event(&shared, event)
        };
        let on_end = {
            let shared = Arc::clone(&self.shared);
            let child = Arc::clone(&child);
            move || {
                reap(&child);
                shared.change(|s| {
                    s.running = false;
                    s.pid = None;
                    s.pointer_on_page = false;
                });
            }
        };
        let connection = Connection::start(
            File::from(puck_writes),
            File::from(puck_reads),
            on_event,
            on_end,
        )?;
        match self.prepare(&connection, &empty) {
            Ok((session, url)) => {
                if let Some(address) = &open_later {
                    let _ = connection.call(
                        "Page.navigate",
                        json!({"url": address}),
                        Some(&session),
                        CALL,
                    );
                }
                self.shared.change(|s| {
                    s.running = true;
                    s.pid = Some(pid);
                    s.problem = None;
                    if let Some(url) = url.filter(|u| !is_empty_page(u)) {
                        s.address = Some(url);
                    }
                });
                Ok(Running {
                    child,
                    pid,
                    connection,
                    session,
                })
            }
            Err(e) => {
                stop(Running {
                    child,
                    pid,
                    connection,
                    session: String::new(),
                });
                Err(Error::Conflict(format!(
                    "the Mini browser started but could not be set up ({e}); Chromium's messages are in {}",
                    self.config.dir.join("chromium.log").display()
                )))
            }
        }
    }

    /// Find the page, add the helper, and listen for its news. Returns the page's
    /// session and its current address.
    fn prepare(&self, connection: &Connection, empty: &str) -> Result<(String, Option<String>)> {
        connection.call(
            "Target.setDiscoverTargets",
            json!({"discover": true}),
            None,
            CALL,
        )?;
        let deadline = Instant::now() + START;
        let target = loop {
            let targets = connection.call("Target.getTargets", json!({}), None, CALL)?;
            let page = targets["targetInfos"]
                .as_array()
                .and_then(|all| all.iter().find(|t| t["type"] == "page").cloned());
            if let Some(page) = page {
                break page;
            }
            if Instant::now() > deadline {
                return Err(Error::Conflict("no page appeared".into()));
            }
            thread::sleep(Duration::from_millis(100));
        };
        let target_id = target["targetId"].as_str().unwrap_or_default().to_string();
        let attached = connection.call(
            "Target.attachToTarget",
            json!({"targetId": target_id, "flatten": true}),
            None,
            CALL,
        )?;
        let session = attached["sessionId"]
            .as_str()
            .ok_or_else(|| Error::Conflict("no page session".into()))?
            .to_string();
        let page =
            |method: &str, params: Value| connection.call(method, params, Some(&session), CALL);
        page("Runtime.enable", json!({}))?;
        page("Page.enable", json!({}))?;
        // Chromium may open its new-tab page instead of an empty one: in a tiny window
        // that is a search box and shortcuts, so show the plain empty page instead.
        let mut url = target["url"].as_str().map(str::to_owned);
        if url.as_deref().is_some_and(|u| u.starts_with("chrome://")) {
            page("Page.navigate", json!({"url": empty}))?;
            url = Some(empty.into());
        }
        page(
            "Runtime.addBinding",
            json!({"name": "puckTell", "executionContextName": "puck"}),
        )?;
        page(
            "Page.addScriptToEvaluateOnNewDocument",
            json!({"source": HELPER, "worldName": "puck", "runImmediately": true}),
        )?;
        page(
            "Page.addScriptToEvaluateOnNewDocument",
            json!({"source": WHATSAPP, "worldName": "puck", "runImmediately": true}),
        )?;
        self.shared
            .change(|s| s.title = target["title"].as_str().unwrap_or("").into());
        Ok((session, url))
    }
}

/// News from Chromium: the helper's reports, pages loaded, titles.
fn handle_event(shared: &Shared, event: &Value) {
    let params = &event["params"];
    match event["method"].as_str().unwrap_or("") {
        "Runtime.bindingCalled" if params["name"] == "puckTell" => {
            match params["payload"].as_str().unwrap_or("") {
                "inside" => shared.change(|s| s.pointer_on_page = true),
                "outside" => shared.change(|s| s.pointer_on_page = false),
                "alt" => shared.change(|s| {
                    s.pointer_on_page = true;
                    s.bar_requests += 1;
                }),
                _ => {}
            }
        }
        // A page loaded in the main frame (frames inside pages have a parent).
        "Page.frameNavigated" if params["frame"]["parentId"].is_null() => {
            let frame = &params["frame"];
            match frame["unreachableUrl"].as_str() {
                Some(unreachable) => shared.change(|s| {
                    s.failed = true;
                    s.address = Some(unreachable.into());
                }),
                None => {
                    let url = frame["url"].as_str().unwrap_or("").to_string();
                    remember(shared, url);
                }
            }
        }
        // The address changed without a new page (sites that update it themselves).
        "Page.navigatedWithinDocument" => {
            if let Some(url) = params["url"].as_str() {
                remember(shared, url.to_string());
            }
        }
        "Target.targetInfoChanged" if params["targetInfo"]["type"] == "page" => {
            let title = params["targetInfo"]["title"]
                .as_str()
                .unwrap_or("")
                .to_string();
            shared.change(|s| s.title = title);
        }
        _ => {}
    }
}

/// The file name of Puck's empty page, shown before anything is opened.
const EMPTY_PAGE: &str = "puck-empty-page.html";

/// Puck's empty page (blank, in the desktop's light or dark), written into the
/// browser folder; its `file://` address.
fn empty_page(dir: &Path) -> Result<String> {
    let path = dir.join(EMPTY_PAGE);
    fs::write(
        &path,
        "<!doctype html><meta charset=\"utf-8\">\
         <meta name=\"color-scheme\" content=\"light dark\"><title>Mini browser</title>\n",
    )
    .map_err(|e| Error::Invalid(format!("cannot write {}: {e}", path.display())))?;
    Ok(format!("file://{}", path.display()).replace(' ', "%20"))
}

/// Nothing opened yet: Puck's empty page, a blank one, or one of Chromium's own (its
/// new-tab page).
fn is_empty_page(url: &str) -> bool {
    url.is_empty()
        || url == "about:blank"
        || url.starts_with("chrome://")
        || (url.starts_with("file://") && url.ends_with(&format!("/{EMPTY_PAGE}")))
}

/// A page loaded: show its address and keep it for next time (empty pages are not
/// kept, so an empty start does not forget the last real page).
fn remember(shared: &Shared, url: String) {
    let real = !is_empty_page(&url);
    shared.change(|s| {
        s.failed = false;
        s.address = real.then(|| url.clone());
    });
    if real && let Some(dir) = &shared.dir {
        let _ = write_address(dir, &url);
    }
}

fn read_address(dir: &Path) -> Option<String> {
    let bytes = fs::read(dir.join("browser.json")).ok()?;
    let value: Value = serde_json::from_slice(&bytes).ok()?;
    value["address"].as_str().map(str::to_owned)
}

fn write_address(dir: &Path, url: &str) -> std::io::Result<()> {
    let temporary = dir.join("browser.json.new");
    fs::write(
        &temporary,
        serde_json::to_vec_pretty(&json!({"address": url}))?,
    )?;
    fs::rename(temporary, dir.join("browser.json"))
}

/// Ask Chromium to close (it saves cookies and the like), then make sure it has gone.
fn stop(running: Running) {
    let _ = running
        .connection
        .call("Browser.close", json!({}), None, Duration::from_secs(3));
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let gone = {
            let mut child = running.child.lock().unwrap();
            match child.as_mut() {
                None => true,
                Some(c) => matches!(c.try_wait(), Ok(Some(_))),
            }
        };
        if gone || Instant::now() > deadline {
            break;
        }
        thread::sleep(Duration::from_millis(100));
    }
    if let Some(mut child) = running.child.lock().unwrap().take() {
        let _ = child.kill();
        let _ = child.wait();
    }
}

/// Collect a Chromium that has quit, so it does not linger as a zombie.
fn reap(child: &Mutex<Option<Child>>) {
    if let Some(mut c) = child.lock().unwrap().take() {
        let _ = c.wait();
    }
}

/// A Chromium from an earlier run of Puck still holding Puck's profile (for example
/// after the service was killed) would take the new start over without its control
/// pipe. Chromium's lock names the process; it is stopped only if its command line
/// names this exact profile folder.
fn stop_earlier_chromium(profile: &Path) {
    let Ok(target) = fs::read_link(profile.join("SingletonLock")) else {
        return;
    };
    let Some(pid) = target
        .to_string_lossy()
        .rsplit('-')
        .next()
        .and_then(|p| p.parse::<i32>().ok())
    else {
        return;
    };
    let wanted = format!("--user-data-dir={}", profile.display());
    let ours = fs::read(format!("/proc/{pid}/cmdline"))
        .map(|line| line.split(|b| *b == 0).any(|arg| arg == wanted.as_bytes()))
        .unwrap_or(false);
    if !ours {
        return;
    }
    // SAFETY: plain signals to a process checked above.
    unsafe { libc::kill(pid, libc::SIGTERM) };
    let deadline = Instant::now() + Duration::from_secs(5);
    while Path::new(&format!("/proc/{pid}")).exists() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(100));
    }
    if Path::new(&format!("/proc/{pid}")).exists() {
        unsafe { libc::kill(pid, libc::SIGKILL) };
    }
}

/// After Puck stopped Chromium the hard way, Chromium would offer to "restore pages"
/// in a bubble. Puck restores its one page itself, so mark the last exit as clean.
fn mark_closed_cleanly(profile: &Path) {
    let path = profile.join(PROFILE_NAME).join("Preferences");
    let Ok(bytes) = fs::read(&path) else { return };
    let Ok(mut preferences) = serde_json::from_slice::<Value>(&bytes) else {
        return;
    };
    if let Some(profile) = preferences
        .get_mut("profile")
        .and_then(Value::as_object_mut)
    {
        profile.insert("exit_type".into(), json!("Normal"));
        profile.insert("exited_cleanly".into(), json!(true));
        if let Ok(bytes) = serde_json::to_vec(&preferences) {
            let _ = fs::write(&path, bytes);
        }
    }
}

/// A pipe with both ends closed on exec (the child gets its copies via `pre_exec`).
fn pipe() -> Result<(OwnedFd, OwnedFd)> {
    let mut fds = [0 as RawFd; 2];
    // SAFETY: pipe2 fills both entries on success.
    if unsafe { libc::pipe2(fds.as_mut_ptr(), libc::O_CLOEXEC) } != 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    // SAFETY: freshly created, owned by nothing else.
    Ok(unsafe { (OwnedFd::from_raw_fd(fds[0]), OwnedFd::from_raw_fd(fds[1])) })
}

fn raw(fd: &OwnedFd) -> RawFd {
    use std::os::fd::AsRawFd;
    fd.as_raw_fd()
}

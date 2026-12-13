//! The preview keeper: real images of parked windows for the dashboard.
//!
//! Wraps the desktop adapter. A background thread watches the adapter's status and,
//! using `puck-capture` (standard Wayland capture protocols, not Umbriel-specific):
//! - captures each window once as soon as it is parked, so there is always an image
//!   of how it looked when it was put away;
//! - while the dashboard is showing, refreshes every parked window about once a
//!   second, so the images follow windows that keep drawing;
//! - while the dashboard is hidden, captures nothing (no cost in the background);
//! - deletes a window's image when it is no longer parked.
//!
//! Images are scaled-down PNGs in a private folder next to the service's socket
//! (normally `$XDG_RUNTIME_DIR/puck/puck.sock.previews/`, which lives in memory). The
//! status sent to clients gains `preview: {path, width, height, serial}` per window.
//! If capturing is impossible (no Wayland session, compositor lacks the protocols) the
//! keeper says why once and the dashboard keeps its labelled tiles.
use puck_capture::Capturer;
use puck_core::{
    Result,
    desktop::{
        Area, BorrowedWindow, Capabilities, DesktopBackend, DesktopStatus, Preview, Recovery,
        Retrieved, TerminalDock, TerminalLook,
    },
};
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, Ordering},
    },
    thread,
    time::{Duration, Instant},
};

/// How often parked windows are refreshed while the dashboard is showing.
pub const REFRESH: Duration = Duration::from_secs(1);
/// How long to wait before trying again a window whose first capture failed.
const RETRY_FAILED: Duration = Duration::from_secs(5);
/// How often the keeper looks at the desktop status.
const TICK: Duration = Duration::from_millis(200);
/// Longest wait for one frame of one window.
const CAPTURE_TIMEOUT: Duration = Duration::from_millis(1500);
/// Largest preview image; windows are scaled down to fit, keeping their proportions.
pub const MAX_SIZE: (u32, u32) = (800, 800);

struct Entry {
    preview: Preview,
    taken: Instant,
}

/// Images by window id, shared between the keeper thread and status readers.
pub struct Previews {
    dir: PathBuf,
    images: Mutex<HashMap<String, Entry>>,
    /// The keeper has connected to the compositor's capture protocols.
    enabled: AtomicBool,
}

impl Previews {
    /// A keeper that writes into `dir` (created, and emptied of old images).
    pub fn new(dir: PathBuf) -> std::io::Result<Arc<Self>> {
        std::fs::create_dir_all(&dir)?;
        for old in std::fs::read_dir(&dir)?.flatten() {
            let _ = std::fs::remove_file(old.path());
        }
        Ok(Arc::new(Self {
            dir,
            images: Mutex::new(HashMap::new()),
            enabled: AtomicBool::new(false),
        }))
    }

    /// Fill in the `preview` of every parked window that has an image.
    pub fn apply(&self, status: &mut DesktopStatus) {
        let images = self.images.lock().unwrap();
        for window in &mut status.parked {
            window.preview = images
                .get(&window.id)
                .filter(|e| e.preview.serial > 0)
                .map(|e| e.preview.clone());
        }
    }

    fn path_for(&self, id: &str) -> PathBuf {
        // Window ids are compositor-made; keep only safe characters for a file name.
        let safe: String = id
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || *c == '-')
            .collect();
        self.dir.join(format!("{safe}.png"))
    }
}

/// The adapter plus previews: what the service actually serves.
pub struct WithPreviews {
    pub inner: Arc<dyn DesktopBackend>,
    pub previews: Arc<Previews>,
}

impl DesktopBackend for WithPreviews {
    fn capabilities(&self) -> Capabilities {
        let mut caps = self.inner.capabilities();
        caps.hidden_capture = self.previews.enabled.load(Ordering::SeqCst);
        caps
    }
    fn status(&self) -> DesktopStatus {
        let mut status = self.inner.status();
        self.previews.apply(&mut status);
        status
    }
    fn retrieve(&self, window: &str) -> Result<Retrieved> {
        self.inner.retrieve(window)
    }
    fn recover_all(&self) -> Result<Recovery> {
        self.inner.recover_all()
    }
    fn dock_terminal(&self, area: Option<Area>, look: TerminalLook) -> Result<TerminalDock> {
        self.inner.dock_terminal(area, look)
    }
    fn dock_browser(&self, area: Option<Area>, pid: u32) -> Result<TerminalDock> {
        self.inner.dock_browser(area, pid)
    }
    fn focus_browser(&self, pid: u32, page: bool) -> Result<()> {
        self.inner.focus_browser(pid, page)
    }
    fn borrow(&self, window: &str) -> Result<BorrowedWindow> {
        self.inner.borrow(window)
    }
    fn return_borrowed(&self) -> Result<Option<String>> {
        self.inner.return_borrowed()
    }
}

/// Start the keeper thread. `announce` is called with the merged status whenever an
/// image appears, changes or goes. The thread stops when `backend` is dropped.
pub fn start(
    previews: Arc<Previews>,
    backend: Weak<WithPreviews>,
    announce: impl Fn(&DesktopStatus) + Send + 'static,
) {
    thread::Builder::new()
        .name("puck-previews".into())
        .spawn(move || keep(&previews, &backend, announce))
        .expect("start the preview thread");
}

fn keep(previews: &Previews, backend: &Weak<WithPreviews>, announce: impl Fn(&DesktopStatus)) {
    let mut capturer: Option<Capturer> = None;
    let mut last_problem = String::new();
    let mut retry_at = Instant::now();
    loop {
        thread::sleep(TICK);
        let Some(backend) = backend.upgrade() else {
            return;
        };
        let status = backend.inner.status();
        let parked: Vec<&str> = status.parked.iter().map(|w| w.id.as_str()).collect();
        let mut changed = false;

        // Forget images of windows that are no longer parked.
        {
            let mut images = previews.images.lock().unwrap();
            let gone: Vec<String> = images
                .keys()
                .filter(|id| !parked.contains(&id.as_str()))
                .cloned()
                .collect();
            for id in gone {
                images.remove(&id);
                let _ = std::fs::remove_file(previews.path_for(&id));
                changed = true;
            }
        }

        // Which windows need an image now: new ones always; all, while showing.
        let due: Vec<String> = {
            let images = previews.images.lock().unwrap();
            parked
                .iter()
                .filter(|id| match images.get(**id) {
                    None => true,
                    // A first capture failed: try again now and then.
                    Some(e) if e.preview.serial == 0 => e.taken.elapsed() >= RETRY_FAILED,
                    Some(e) => status.dashboard_visible && e.taken.elapsed() >= REFRESH,
                })
                .map(|id| id.to_string())
                .collect()
        };
        if !due.is_empty() && status.connected {
            if capturer.is_none() && Instant::now() >= retry_at {
                match Capturer::connect() {
                    Ok(c) => {
                        capturer = Some(c);
                        last_problem.clear();
                        previews.enabled.store(true, Ordering::SeqCst);
                    }
                    Err(e) => {
                        previews.enabled.store(false, Ordering::SeqCst);
                        report(&mut last_problem, format!("cannot capture windows: {e}"));
                        retry_at = Instant::now() + Duration::from_secs(5);
                    }
                }
            }
            if let Some(c) = capturer.as_mut() {
                for id in due {
                    match capture_one(previews, c, &id) {
                        Ok(()) => changed = true,
                        Err(e) => {
                            report(
                                &mut last_problem,
                                format!("no preview for window {id}: {e}"),
                            );
                            // A broken connection (compositor restarted) is rebuilt.
                            if c.toplevels().is_err() {
                                capturer = None;
                                break;
                            }
                            // Do not retry this window on every tick.
                            mark_tried(previews, &id);
                        }
                    }
                }
            }
        }

        if changed {
            let mut merged = backend.inner.status();
            previews.apply(&mut merged);
            announce(&merged);
        }
    }
}

fn capture_one(previews: &Previews, capturer: &mut Capturer, id: &str) -> puck_capture::Result<()> {
    let frame = capturer
        .capture(id, CAPTURE_TIMEOUT)?
        .fit(MAX_SIZE.0, MAX_SIZE.1);
    let path = previews.path_for(id);
    frame.write_png(&path)?;
    let mut images = previews.images.lock().unwrap();
    let serial = images.get(id).map_or(1, |e| e.preview.serial + 1);
    images.insert(
        id.to_string(),
        Entry {
            preview: Preview {
                path: path_string(&path),
                width: frame.width,
                height: frame.height,
                serial,
            },
            taken: Instant::now(),
        },
    );
    Ok(())
}

/// After a failed first capture, wait a refresh period before trying that window again,
/// without pretending an image exists (an entry with serial 0 and no file).
fn mark_tried(previews: &Previews, id: &str) {
    let mut images = previews.images.lock().unwrap();
    let entry = images.entry(id.to_string()).or_insert_with(|| Entry {
        preview: Preview {
            path: String::new(),
            width: 0,
            height: 0,
            serial: 0,
        },
        taken: Instant::now(),
    });
    entry.taken = Instant::now();
}

fn path_string(path: &Path) -> String {
    path.to_string_lossy().into_owned()
}

/// Log a problem once, not on every tick.
fn report(last: &mut String, problem: String) {
    if *last != problem {
        eprintln!("Puck: {problem}");
        *last = problem;
    }
}

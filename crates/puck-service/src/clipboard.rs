//! The clipboard history inside the service: one background thread runs
//! a `puck_clipboard::keeper::Keeper` and the socket threads talk to it through a
//! channel. Off unless the service is started with `--clipboard on`.
//!
//! Every change of the history goes to every client as a `clipboard` event with the
//! whole list. Images are handed to the dashboard as files in a private runtime
//! folder (`SOCKET.clipboard/`, in `$XDG_RUNTIME_DIR`, which lives in memory and is
//! emptied at logout); only the newest [`IMAGE_FILES`] image items get one. The saved
//! history itself stays encrypted (see `puck-clipboard`).
use puck_clipboard::{
    history::{DEFAULT_LIMIT, Entry, Kind},
    keeper::{Keeper, SourceGuess},
};
use puck_core::{Error, Result};
use serde_json::{Value, json};
use std::{
    collections::HashSet,
    fs::{self, DirBuilder, OpenOptions},
    io::Write,
    os::unix::fs::{DirBuilderExt, OpenOptionsExt},
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex,
        mpsc::{self, Receiver, Sender},
    },
    thread,
    time::{Duration, Instant},
};

/// How many of the newest image items get a file the dashboard can show.
pub const IMAGE_FILES: usize = 60;
const STEP: Duration = Duration::from_millis(100);
const RETRY: Duration = Duration::from_secs(5);
const REPLY_TIMEOUT: Duration = Duration::from_secs(10);

enum Request {
    Copy(String),
    Pin(String, bool),
    Delete(String),
    Clear(bool),
}

type Job = (Request, Sender<std::result::Result<Value, String>>);

/// The service's handle on the clipboard history.
pub struct Clipboard {
    jobs: Option<Mutex<Sender<Job>>>,
    status: Arc<Mutex<Value>>,
}

fn off_status() -> Value {
    json!({"enabled": false, "running": false, "saving": false,
           "problem": "clipboard history is off in this Puck service (start it with --clipboard on)",
           "limit": DEFAULT_LIMIT, "items": []})
}

impl Clipboard {
    /// Clipboard history turned off: every request is refused with a clear message.
    pub fn off() -> Arc<Self> {
        Arc::new(Self {
            jobs: None,
            status: Arc::new(Mutex::new(off_status())),
        })
    }

    /// Start the history thread. `dir`: where the encrypted history is saved (None:
    /// this session only). `images`: the private runtime folder for image files.
    /// `guess`: makes a fresh "probably copied from" guesser (once per (re)start). `announce` gets every new status.
    pub fn start(
        dir: Option<PathBuf>,
        images: PathBuf,
        guess: impl Fn() -> SourceGuess + Send + 'static,
        announce: impl Fn(&Value) + Send + 'static,
    ) -> Result<Arc<Self>> {
        DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&images)
            .map_err(|e| Error::Invalid(format!("cannot use {}: {e}", images.display())))?;
        let (tx, rx) = mpsc::channel();
        let status = Arc::new(Mutex::new(json!({
            "enabled": true, "running": false, "saving": false,
            "problem": "starting", "limit": DEFAULT_LIMIT, "items": []})));
        let shared = Arc::clone(&status);
        thread::Builder::new()
            .name("clipboard".into())
            .spawn(move || run(dir, images, guess, rx, shared, announce))
            .map_err(|e| Error::Invalid(format!("cannot start the clipboard thread: {e}")))?;
        Ok(Arc::new(Self {
            jobs: Some(Mutex::new(tx)),
            status,
        }))
    }

    /// The current status: on/off, saving, any problem, and the items (newest first).
    pub fn status(&self) -> Value {
        self.status.lock().unwrap().clone()
    }

    fn ask(&self, request: Request) -> Result<Value> {
        let Some(jobs) = &self.jobs else {
            return Err(Error::Invalid(
                off_status()["problem"].as_str().unwrap_or("").into(),
            ));
        };
        let (tx, rx) = mpsc::channel();
        jobs.lock()
            .unwrap()
            .send((request, tx))
            .map_err(|_| Error::Invalid("the clipboard history has stopped".into()))?;
        match rx.recv_timeout(REPLY_TIMEOUT) {
            Ok(Ok(v)) => Ok(v),
            Ok(Err(e)) => Err(Error::Invalid(e)),
            Err(_) => Err(Error::Invalid(
                "the clipboard history did not answer".into(),
            )),
        }
    }

    pub fn copy(&self, item: &str) -> Result<Value> {
        self.ask(Request::Copy(item.into()))
    }
    pub fn pin(&self, item: &str, pinned: bool) -> Result<Value> {
        self.ask(Request::Pin(item.into(), pinned))
    }
    pub fn delete(&self, item: &str) -> Result<Value> {
        self.ask(Request::Delete(item.into()))
    }
    pub fn clear(&self, keep_pinned: bool) -> Result<Value> {
        self.ask(Request::Clear(keep_pinned))
    }
}

fn extension(mime: &str) -> &'static str {
    match mime {
        "image/png" => "png",
        "image/jpeg" => "jpg",
        "image/webp" => "webp",
        "image/gif" => "gif",
        "image/bmp" => "bmp",
        _ => "img",
    }
}

fn write_private(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let part = path.with_extension("part");
    let mut f = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&part)?;
    f.write_all(bytes)?;
    fs::rename(part, path)
}

/// Make sure the newest image items have a file, remove files of anything else, and
/// return the item list as clients see it (each image item with its `image` file).
fn items(keeper: &Keeper, images: &Path) -> Vec<Value> {
    let wanted: Vec<&Entry> = keeper
        .entries()
        .iter()
        .filter(|e| e.kind == Kind::Image)
        .take(IMAGE_FILES)
        .collect();
    let mut keep = HashSet::new();
    let mut files = std::collections::HashMap::new();
    for e in wanted {
        let Ok(contents) = keeper.contents(&e.id) else {
            continue;
        };
        let Some(image) = contents.iter().find(|c| c.mime.starts_with("image/")) else {
            continue;
        };
        let name = format!("{}.{}", e.id, extension(&image.mime));
        let path = images.join(&name);
        if path.exists() || write_private(&path, &image.bytes).is_ok() {
            keep.insert(name);
            files.insert(e.id.clone(), path);
        }
    }
    if let Ok(dir) = fs::read_dir(images) {
        for f in dir.flatten() {
            if !keep.contains(&f.file_name().to_string_lossy().to_string()) {
                let _ = fs::remove_file(f.path());
            }
        }
    }
    keeper
        .entries()
        .iter()
        .map(|e| {
            let mut v = serde_json::to_value(e).unwrap_or(Value::Null);
            if let Some(o) = v.as_object_mut() {
                o.remove("fingerprint");
                if let Some(path) = files.get(&e.id) {
                    o.insert("image".into(), json!(path.to_string_lossy()));
                }
            }
            v
        })
        .collect()
}

fn publish(
    keeper: Option<&Keeper>,
    problem: Option<String>,
    images: &Path,
    status: &Mutex<Value>,
    announce: &impl Fn(&Value),
) {
    let next = match keeper {
        Some(k) => json!({"enabled": true, "running": true, "saving": k.persistent(),
                          "problem": problem.or_else(|| k.problem().map(String::from)),
                          "limit": DEFAULT_LIMIT, "items": items(k, images)}),
        None => json!({"enabled": true, "running": false, "saving": false, "problem": problem,
                       "limit": DEFAULT_LIMIT, "items": []}),
    };
    *status.lock().unwrap() = next.clone();
    announce(&next);
}

fn run(
    dir: Option<PathBuf>,
    images: PathBuf,
    guess: impl Fn() -> SourceGuess,
    rx: Receiver<Job>,
    status: Arc<Mutex<Value>>,
    announce: impl Fn(&Value),
) {
    let mut keeper: Option<Keeper> = None;
    let mut retry_at = Instant::now();
    let mut last_problem = String::new();
    loop {
        if keeper.is_none() && Instant::now() >= retry_at {
            match Keeper::open(dir.as_deref(), DEFAULT_LIMIT, guess()) {
                Ok(k) => {
                    if let Some(p) = k.problem() {
                        eprintln!("Puck: clipboard history kept for this session only: {p}");
                    }
                    last_problem.clear();
                    keeper = Some(k);
                    publish(keeper.as_ref(), None, &images, &status, &announce);
                }
                Err(e) => {
                    let problem = format!("cannot watch the clipboard: {e}");
                    if problem != last_problem {
                        eprintln!("Puck: {problem}");
                        last_problem = problem.clone();
                    }
                    publish(None, Some(problem), &images, &status, &announce);
                    retry_at = Instant::now() + RETRY;
                }
            }
        }
        match keeper.as_mut() {
            Some(k) => match k.step(STEP) {
                Ok(true) => publish(Some(k), None, &images, &status, &announce),
                Ok(false) => {}
                Err(e) => {
                    let problem = format!("lost the clipboard ({e}); trying again");
                    eprintln!("Puck: {problem}");
                    keeper = None;
                    retry_at = Instant::now() + RETRY;
                    publish(None, Some(problem), &images, &status, &announce);
                }
            },
            None => thread::sleep(STEP),
        }
        loop {
            let (request, reply) = match rx.try_recv() {
                Ok(job) => job,
                Err(mpsc::TryRecvError::Empty) => break,
                Err(mpsc::TryRecvError::Disconnected) => return,
            };
            let Some(k) = keeper.as_mut() else {
                let _ = reply.send(Err("the clipboard is not being watched right now".into()));
                continue;
            };
            let result = match request {
                Request::Copy(id) => k.copy(&id).map(|_| Value::Null),
                Request::Pin(id, pinned) => k.pin(&id, pinned).map(|_| Value::Null),
                Request::Delete(id) => k.delete(&id).map(|_| Value::Null),
                Request::Clear(keep) => k.clear(keep).map(|n| json!({"removed": n})),
            };
            let ok = result.is_ok();
            let _ = reply.send(result.map_err(|e| e.0));
            if ok {
                publish(Some(k), None, &images, &status, &announce);
            }
        }
    }
}

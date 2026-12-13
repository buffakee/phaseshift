//! The clipboard history at work: watches the clipboard, keeps the history, saves
//! it, and copies items back. One `Keeper` runs on one thread; Puck's service will
//! owns one (`crates/puck-service/src/clipboard.rs`), and `puck-clipboard keep` runs
//! one for checks.
use crate::{
    Error, Result, Watcher,
    history::{DEFAULT_LIMIT, Entry, History, Kind, Recorded, Source},
    key,
    store::{self, Encrypted, Memory, Store},
};
use serde_json::json;
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

/// Guesses where a copy came from (Puck asks the window manager for the focused window).
pub type SourceGuess = Box<dyn FnMut() -> Option<Source> + Send>;

/// The usual guess on Umbriel: the window it reports as focused right now.
pub fn umbriel_guess(socket: PathBuf) -> SourceGuess {
    Box::new(move || {
        let w = puck_umbriel::ipc::request(&socket, &json!({"cmd": "focused-window"})).ok()?;
        let text = |k: &str| w[k].as_str().unwrap_or("").to_string();
        Some(Source {
            window: text("id"),
            app_id: text("app_id"),
            title: text("title"),
            how_known: "inferred: the focused window when the copy arrived".into(),
        })
    })
}

/// No guess (no window manager to ask).
pub fn no_guess() -> SourceGuess {
    Box::new(|| None)
}

pub struct Keeper {
    watcher: Watcher,
    history: History,
    store: Box<dyn Store>,
    limit: usize,
    guess: SourceGuess,
    /// Why the history is not being saved, if it is not.
    problem: Option<String>,
    /// The contents of secret items (passwords): only here, in memory, never in
    /// the store, and gone with the item a minute after it was last copied.
    secrets: HashMap<String, Vec<crate::Content>>,
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

impl Keeper {
    /// Start watching. With `dir`, history is saved there, encrypted with the key from
    /// the desktop keyring; if that key cannot be had, history is kept for this
    /// session only and [`Keeper::problem`] says why. With no `dir`, session only.
    pub fn open(dir: Option<&Path>, limit: usize, guess: SourceGuess) -> Result<Self> {
        let watcher = Watcher::connect()?;
        let (store, problem): (Box<dyn Store>, Option<String>) = match dir {
            None => (
                Box::new(Memory::default()),
                Some("saving is turned off".into()),
            ),
            Some(dir) => match key::load_or_create(!store::has_data(dir))
                .and_then(|k| Encrypted::open(dir, &k))
            {
                Ok(s) => (Box::new(s), None),
                Err(e) => (Box::new(Memory::default()), Some(e.0)),
            },
        };
        // Unreadable saved history is never overwritten: this session stays in memory.
        let (mut history, store, problem) = match store.load() {
            Ok(h) => (h, store, problem),
            Err(e) => (
                History::default(),
                Box::new(Memory::default()) as Box<dyn Store>,
                Some(format!(
                    "saved history could not be opened ({e}); left untouched"
                )),
            ),
        };
        history.tidy();
        Ok(Self {
            watcher,
            history,
            store,
            limit: if limit == 0 { DEFAULT_LIMIT } else { limit },
            guess,
            problem,
            secrets: HashMap::new(),
        })
    }

    /// The full stored contents of an item.
    pub fn contents(&self, id: &str) -> Result<Vec<crate::Content>> {
        match self.secrets.get(id) {
            Some(c) => Ok(c.clone()),
            None => self.store.get(id),
        }
    }

    /// Forget removed items' contents, wherever they are kept.
    fn forget(&mut self, ids: &[String]) {
        for id in ids {
            if self.secrets.remove(id).is_none() {
                self.store.remove(id);
            }
        }
    }

    pub fn entries(&self) -> &[Entry] {
        &self.history.entries
    }

    pub fn persistent(&self) -> bool {
        self.store.persistent()
    }

    pub fn problem(&self) -> Option<&str> {
        self.problem.as_deref()
    }

    /// Wait up to `timeout` for a clipboard change and take it in. Returns whether
    /// the history changed. Call it in a loop; it also answers pastes of Puck's copy.
    pub fn step(&mut self, timeout: Duration) -> Result<bool> {
        let expired = self.history.expire(now_ms());
        self.forget(&expired);
        let Some(clip) = self.watcher.next(timeout)? else {
            return Ok(!expired.is_empty());
        };
        // A copy that was already there when Puck started has no known source.
        let source = if clip.existing { None } else { (self.guess)() };
        match self.history.record(&clip, now_ms(), source) {
            Recorded::New(id) => {
                if clip.secret {
                    self.secrets.insert(id.clone(), clip.contents.clone());
                } else if let Err(e) = self.store.put(&id, &clip.contents) {
                    self.history.delete(&id);
                    self.problem = Some(format!("could not save a copy: {e}"));
                    return Ok(!expired.is_empty());
                }
                let gone = self.history.trim(self.limit);
                self.forget(&gone);
                self.save()?;
                Ok(true)
            }
            Recorded::Repeated(_) => {
                self.save()?;
                Ok(true)
            }
            Recorded::Ignored(_) => Ok(!expired.is_empty()),
        }
    }

    /// Put an item back on the clipboard and move it to the top.
    pub fn copy(&mut self, id: &str) -> Result<()> {
        if self.history.get(id).is_none() {
            return Err(Error(format!("no clipboard item {id}")));
        }
        let mut contents = self.contents(id)?;
        // A password goes back with the password manager's mark, so other clipboard
        // keepers (Noctalia's) treat it as secret too.
        if self.history.get(id).is_some_and(|e| e.kind == Kind::Secret) {
            contents.push(crate::Content {
                mime: crate::SECRET_HINT.into(),
                bytes: b"secret".to_vec(),
                truncated: false,
            });
        }
        self.watcher.copy(contents)?;
        self.history.touch(id, now_ms());
        self.save()
    }

    pub fn pin(&mut self, id: &str, pinned: bool) -> Result<()> {
        if self.history.get(id).is_some_and(|e| e.kind == Kind::Secret) {
            return Err(Error("a password cannot be pinned".into()));
        }
        if !self.history.pin(id, pinned, now_ms()) {
            return Err(Error(format!("no clipboard item {id}")));
        }
        if !pinned {
            let gone = self.history.trim(self.limit);
            self.forget(&gone);
        }
        self.save()
    }

    pub fn delete(&mut self, id: &str) -> Result<()> {
        if !self.history.delete(id) {
            return Err(Error(format!("no clipboard item {id}")));
        }
        self.forget(&[id.to_string()]);
        self.save()
    }

    pub fn clear(&mut self, keep_pinned: bool) -> Result<usize> {
        let gone = self.history.clear(keep_pinned);
        self.forget(&gone);
        self.save()?;
        Ok(gone.len())
    }

    /// Saves the history without its secret items (they are never written anywhere).
    fn save(&mut self) -> Result<()> {
        self.store.save(&self.history.without_secrets())
    }
}

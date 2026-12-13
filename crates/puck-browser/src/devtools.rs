//! Chromium's DevTools protocol over `--remote-debugging-pipe`: Chromium reads
//! requests on its file descriptor 3 and writes replies and events on 4, each a JSON
//! object ended by a NUL byte. Only the program that started Chromium holds the other
//! ends, so nothing else on the computer can steer it (no network port is opened;
//!
//!
//! [`Connection::call`] sends a request and waits for its reply; a reader thread
//! started by [`Connection::start`] hands replies to the waiting caller and every
//! event to a callback.
use puck_core::{Error, Result};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    fs::File,
    io::{BufRead, BufReader, Write},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
        mpsc::{self, Sender},
    },
    thread,
    time::Duration,
};

type Pending = Arc<Mutex<HashMap<u64, Sender<Value>>>>;

/// One running Chromium's control pipe.
pub struct Connection {
    writer: Mutex<File>,
    next_id: AtomicU64,
    pending: Pending,
    alive: Arc<AtomicBool>,
}

impl Connection {
    /// Start reading `from_browser` on a thread of its own. `on_event` gets every
    /// event (a message without an `id`); `on_end` runs once when the pipe closes
    /// (Chromium has quit).
    pub fn start(
        to_browser: File,
        from_browser: File,
        on_event: impl Fn(&Value) + Send + 'static,
        on_end: impl FnOnce() + Send + 'static,
    ) -> Result<Arc<Self>> {
        let connection = Arc::new(Self {
            writer: Mutex::new(to_browser),
            next_id: AtomicU64::new(1),
            pending: Arc::default(),
            alive: Arc::new(AtomicBool::new(true)),
        });
        let pending = Arc::clone(&connection.pending);
        let alive = Arc::clone(&connection.alive);
        thread::Builder::new()
            .name("puck-browser-pipe".into())
            .spawn(move || {
                let mut reader = BufReader::new(from_browser);
                loop {
                    let mut message = Vec::new();
                    match reader.read_until(0, &mut message) {
                        Ok(0) | Err(_) => break,
                        Ok(_) => {}
                    }
                    if message.last() == Some(&0) {
                        message.pop();
                    }
                    let Ok(value) = serde_json::from_slice::<Value>(&message) else {
                        continue;
                    };
                    match value.get("id").and_then(Value::as_u64) {
                        Some(id) => {
                            if let Some(waiting) = pending.lock().unwrap().remove(&id) {
                                let _ = waiting.send(value);
                            }
                        }
                        None => on_event(&value),
                    }
                }
                alive.store(false, Ordering::SeqCst);
                // Wake every caller still waiting: their replies will never come.
                pending.lock().unwrap().clear();
                on_end();
            })
            .map_err(|e| Error::Invalid(format!("cannot start the browser pipe reader: {e}")))?;
        Ok(connection)
    }

    /// Chromium is still at the other end.
    pub fn alive(&self) -> bool {
        self.alive.load(Ordering::SeqCst)
    }

    /// Send `method` (to the page when `session` is given) and wait for the result.
    pub fn call(
        &self,
        method: &str,
        params: Value,
        session: Option<&str>,
        timeout: Duration,
    ) -> Result<Value> {
        if !self.alive() {
            return Err(Error::Conflict("the Mini browser has quit".into()));
        }
        let id = self.next_id.fetch_add(1, Ordering::SeqCst);
        let mut message = json!({"id": id, "method": method, "params": params});
        if let Some(session) = session {
            message["sessionId"] = json!(session);
        }
        let (tx, rx) = mpsc::channel();
        self.pending.lock().unwrap().insert(id, tx);
        let mut bytes = serde_json::to_vec(&message)?;
        bytes.push(0);
        let sent = {
            let mut writer = self.writer.lock().unwrap();
            writer.write_all(&bytes).and_then(|_| writer.flush())
        };
        if let Err(e) = sent {
            self.pending.lock().unwrap().remove(&id);
            return Err(Error::Conflict(format!(
                "the Mini browser stopped listening: {e}"
            )));
        }
        let reply = rx.recv_timeout(timeout).map_err(|_| {
            self.pending.lock().unwrap().remove(&id);
            Error::Conflict(format!("the Mini browser did not answer ({method})"))
        })?;
        match reply.get("error") {
            Some(error) => Err(Error::Conflict(format!(
                "the Mini browser refused {method}: {}",
                error["message"].as_str().unwrap_or("no reason given")
            ))),
            None => Ok(reply.get("result").cloned().unwrap_or(Value::Null)),
        }
    }
}

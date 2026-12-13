//! Recent desktop notifications: the notifications apps send while Puck
//! runs, for the bottom strip's widget. This session only; nothing is saved to disk
//!. Off unless the service is started with `--notifications on`.
//!
//! The desktop's own notification service (Noctalia here) keeps showing its pop-ups;
//! Puck does not replace it (only one program can be that service). Instead Puck
//! listens on the session bus, through the standard D-Bus monitoring interface, for
//! the messages apps send to `org.freedesktop.Notifications`:
//!
//! * a `Notify` call (app name, icon, title, text, hints), and the service's reply,
//!   which gives the notification's number;
//! * a later `Notify` that names an earlier number replaces that notification;
//! * `NotificationClosed` from the service marks one as closed there (kept here).
//!
//! The listening is done by `busctl --user monitor --json=short`, part of systemd,
//! which prints each message as one JSON line. Checked against a private bus with a
//! pretend notification service (see docs/DEVELOPMENT.md); it keeps working when the
//! notification service restarts. Puck cannot act on a notification for the app
//! (that belongs to the notification service); dismissing here only takes it off
//! Puck's list.
use puck_core::{Error, Result};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    io::{BufRead, BufReader},
    process::{Command, Stdio},
    sync::{Arc, Mutex},
    thread,
    time::Duration,
};

/// Most notifications kept (newest first).
pub const KEPT: usize = 50;
const RETRY: Duration = Duration::from_secs(5);

/// One notification as the widget shows it.
#[derive(Clone, Debug, PartialEq)]
pub struct Item {
    /// Puck's own number for it (stable while Puck runs).
    pub id: u64,
    /// The notification service's number, once its reply was seen.
    pub server_id: Option<u32>,
    pub app: String,
    /// An icon name or file path, as the app gave it (`app_icon`, else the
    /// `image-path` hint), else the app's desktop entry name.
    pub icon: String,
    pub summary: String,
    pub body: String,
    /// 0 low, 1 normal, 2 critical.
    pub urgency: u8,
    /// Seconds since 1970 when it arrived.
    pub time: f64,
    /// Whether the notification service has closed it (expired or dismissed there).
    pub closed: bool,
}

impl Item {
    fn to_json(&self) -> Value {
        json!({"id": self.id.to_string(), "app": self.app, "icon": self.icon,
               "summary": self.summary, "body": self.body, "urgency": self.urgency,
               "time": self.time, "closed": self.closed})
    }
}

/// What the watcher knows, built from monitored messages (pure, unit-tested).
#[derive(Default)]
pub struct Log {
    pub items: Vec<Item>,
    next_id: u64,
    /// `Notify` calls waiting for the service's reply: (sender, cookie) → (Puck id,
    /// number to replace).
    pending: HashMap<(String, u64), (u64, u32)>,
}

/// Simple notification markup (`<b>`, `<i>`, `<u>`, `<a href>`, `<img>`) taken out, and
/// the five XML entities turned back into characters, for plain display.
pub fn plain_text(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut in_tag = false;
    for c in text.chars() {
        match c {
            '<' => in_tag = true,
            '>' if in_tag => in_tag = false,
            c if !in_tag => out.push(c),
            _ => {}
        }
    }
    out.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&#39;", "'")
        .replace("&amp;", "&")
        .trim()
        .to_string()
}

fn text_at(data: &[Value], index: usize) -> String {
    data.get(index)
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_string()
}

/// A hint's value from busctl's `{"type": "s", "data": ...}` form.
fn hint<'a>(hints: Option<&'a Value>, name: &str) -> Option<&'a Value> {
    hints?.get(name)?.get("data")
}

impl Log {
    /// Read one line of `busctl monitor --json=short`. Returns whether the list changed.
    pub fn read_line(&mut self, line: &str, now: f64) -> bool {
        let Ok(message) = serde_json::from_str::<Value>(line) else {
            return false;
        };
        let kind = message.get("type").and_then(Value::as_str).unwrap_or("");
        let member = message.get("member").and_then(Value::as_str).unwrap_or("");
        let interface = message.get("interface").and_then(Value::as_str);
        let data = message
            .pointer("/payload/data")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        let sender = message
            .get("sender")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        match kind {
            "method_call"
                if member == "Notify"
                    && interface == Some("org.freedesktop.Notifications")
                    && data.len() >= 7 =>
            {
                let hints = data.get(6);
                // Transient notifications (volume levels and the like) are not history.
                if hint(hints, "transient").and_then(Value::as_bool) == Some(true) {
                    return false;
                }
                let summary = plain_text(&text_at(&data, 3));
                let body = plain_text(&text_at(&data, 4));
                if summary.is_empty() && body.is_empty() {
                    return false;
                }
                let replaces = data.get(1).and_then(Value::as_u64).unwrap_or(0) as u32;
                let mut icon = text_at(&data, 2);
                for name in ["image-path", "image_path", "desktop-entry"] {
                    if icon.is_empty() {
                        icon = hint(hints, name)
                            .and_then(Value::as_str)
                            .unwrap_or("")
                            .to_string();
                    }
                }
                let urgency = hint(hints, "urgency")
                    .and_then(Value::as_u64)
                    .unwrap_or(1)
                    .min(2) as u8;
                let item = Item {
                    id: 0,
                    server_id: None,
                    app: text_at(&data, 0),
                    icon,
                    summary,
                    body,
                    urgency,
                    time: now,
                    closed: false,
                };
                // Replacing one already listed: update it in place.
                if replaces != 0
                    && let Some(existing) = self
                        .items
                        .iter_mut()
                        .find(|i| i.server_id == Some(replaces))
                {
                    let id = existing.id;
                    *existing = Item {
                        id,
                        server_id: Some(replaces),
                        ..item
                    };
                    return true;
                }
                self.next_id += 1;
                let id = self.next_id;
                if let Some(cookie) = message.get("cookie").and_then(Value::as_u64) {
                    self.pending.insert((sender, cookie), (id, replaces));
                    // A sender that never got a reply must not grow this forever.
                    if self.pending.len() > 256 {
                        self.pending.clear();
                    }
                }
                self.items.insert(0, Item { id, ..item });
                self.items.truncate(KEPT);
                true
            }
            "method_return" => {
                let destination = message
                    .get("destination")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string();
                let Some(cookie) = message.get("reply_cookie").and_then(Value::as_u64) else {
                    return false;
                };
                let Some((id, _)) = self.pending.remove(&(destination, cookie)) else {
                    return false;
                };
                let number = data.first().and_then(Value::as_u64).map(|n| n as u32);
                if let Some(item) = self.items.iter_mut().find(|i| i.id == id) {
                    item.server_id = number;
                }
                false
            }
            "signal"
                if member == "NotificationClosed"
                    && interface == Some("org.freedesktop.Notifications") =>
            {
                let number = data.first().and_then(Value::as_u64).map(|n| n as u32);
                match self
                    .items
                    .iter_mut()
                    .find(|i| number.is_some() && i.server_id == number && !i.closed)
                {
                    Some(item) => {
                        item.closed = true;
                        true
                    }
                    None => false,
                }
            }
            _ => false,
        }
    }
}

struct State {
    enabled: bool,
    running: bool,
    problem: String,
    log: Log,
}

/// The service's handle on recent notifications.
pub struct Notifications {
    state: Mutex<State>,
    announce: Box<dyn Fn(&Value) + Send + Sync>,
}

fn now() -> f64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0)
}

impl Notifications {
    /// Turned off: the widget says so.
    pub fn off() -> Arc<Self> {
        Arc::new(Self {
            state: Mutex::new(State {
                enabled: false,
                running: false,
                problem: "desktop notifications are off in this Puck service \
                          (start it with --notifications on)"
                    .into(),
                log: Log::default(),
            }),
            announce: Box::new(|_| {}),
        })
    }

    /// Start listening with `program` (normally `busctl`). Restarted after a few
    /// seconds if it stops. `announce` gets every new status.
    pub fn start(program: String, announce: impl Fn(&Value) + Send + Sync + 'static) -> Arc<Self> {
        let me = Arc::new(Self {
            state: Mutex::new(State {
                enabled: true,
                running: false,
                problem: String::new(),
                log: Log::default(),
            }),
            announce: Box::new(announce),
        });
        let weak = Arc::downgrade(&me);
        thread::spawn(move || {
            loop {
                let Some(me) = weak.upgrade() else { return };
                let child = Command::new(&program)
                    .args([
                        "--user",
                        "monitor",
                        "--json=short",
                        "org.freedesktop.Notifications",
                    ])
                    .stdin(Stdio::null())
                    .stdout(Stdio::piped())
                    .stderr(Stdio::piped())
                    .spawn();
                match child {
                    Err(e) => {
                        me.set_problem(format!("cannot watch notifications ({program}: {e})"))
                    }
                    Ok(mut child) => {
                        let stdout = child.stdout.take().expect("piped");
                        let stderr = child.stderr.take().expect("piped");
                        let errors = thread::spawn(move || {
                            let mut last = String::new();
                            for line in BufReader::new(stderr).lines().map_while(|l| l.ok()) {
                                last = line;
                            }
                            last
                        });
                        me.set_running(true);
                        drop(me);
                        for line in BufReader::new(stdout).lines() {
                            let Ok(line) = line else { break };
                            let Some(me) = weak.upgrade() else {
                                let _ = child.kill();
                                return;
                            };
                            me.read(&line);
                        }
                        let _ = child.wait();
                        let last = errors.join().unwrap_or_default();
                        let Some(me) = weak.upgrade() else { return };
                        me.set_problem(if last.is_empty() {
                            "watching notifications stopped; trying again".into()
                        } else {
                            format!("watching notifications stopped: {last}")
                        });
                    }
                }
                thread::sleep(RETRY);
            }
        });
        me
    }

    fn read(&self, line: &str) {
        let changed = self.state.lock().unwrap().log.read_line(line, now());
        if changed {
            self.announce_now();
        }
    }

    fn set_running(&self, running: bool) {
        {
            let mut state = self.state.lock().unwrap();
            state.running = running;
            state.problem.clear();
        }
        self.announce_now();
    }

    fn set_problem(&self, problem: String) {
        {
            let mut state = self.state.lock().unwrap();
            state.running = false;
            state.problem = problem;
        }
        self.announce_now();
    }

    fn announce_now(&self) {
        let status = self.status();
        (self.announce)(&status);
    }

    /// On/off, listening, problem, and the notifications, newest first.
    pub fn status(&self) -> Value {
        let state = self.state.lock().unwrap();
        json!({"enabled": state.enabled, "running": state.running, "problem": state.problem,
               "items": state.log.items.iter().map(Item::to_json).collect::<Vec<_>>()})
    }

    /// Take one off Puck's list (the notification service is not told).
    pub fn dismiss(&self, item: &str) -> Result<Value> {
        {
            let mut state = self.state.lock().unwrap();
            if !state.enabled {
                return Err(Error::Invalid(state.problem.clone()));
            }
            let before = state.log.items.len();
            state.log.items.retain(|i| i.id.to_string() != item);
            if state.log.items.len() == before {
                return Err(Error::Invalid("no such notification".into()));
            }
        }
        self.announce_now();
        Ok(self.status())
    }

    /// Empty Puck's list.
    pub fn clear(&self) -> Result<Value> {
        {
            let mut state = self.state.lock().unwrap();
            if !state.enabled {
                return Err(Error::Invalid(state.problem.clone()));
            }
            state.log.items.clear();
        }
        self.announce_now();
        Ok(self.status())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // Lines as busctl 259 prints them (captured on a private bus).
    fn notify(
        cookie: u64,
        replaces: u32,
        app: &str,
        summary: &str,
        body: &str,
        hints: &str,
    ) -> String {
        format!(
            r#"{{"type":"method_call","cookie":{cookie},"sender":":1.2","destination":":1.0","path":"/org/freedesktop/Notifications","interface":"org.freedesktop.Notifications","member":"Notify","payload":{{"type":"susssasa{{sv}}i","data":["{app}",{replaces},"","{summary}","{body}",[],{hints},-1]}}}}"#
        )
    }
    fn reply(cookie: u64, number: u32) -> String {
        format!(
            r#"{{"type":"method_return","cookie":5,"reply_cookie":{cookie},"sender":":1.0","destination":":1.2","payload":{{"type":"u","data":[{number}]}}}}"#
        )
    }

    #[test]
    fn notifications_are_listed_newest_first_with_plain_text() {
        let mut log = Log::default();
        let hints = r#"{"image-path":{"type":"s","data":"dialog-information"},"urgency":{"type":"y","data":2}}"#;
        assert!(log.read_line(
            &notify(9, 0, "Mail", "Hello", "Body <b>bold</b> &amp; more", hints),
            1.0
        ));
        log.read_line(&reply(9, 41), 1.0);
        assert!(log.read_line(&notify(10, 0, "Chat", "Second", "", "{}"), 2.0));
        assert_eq!(log.items.len(), 2);
        assert_eq!(log.items[0].summary, "Second");
        let first = &log.items[1];
        assert_eq!(first.body, "Body bold & more");
        assert_eq!(first.icon, "dialog-information");
        assert_eq!(first.urgency, 2);
        assert_eq!(first.server_id, Some(41));
    }

    #[test]
    fn a_replacement_updates_the_listed_one_and_closing_marks_it() {
        let mut log = Log::default();
        log.read_line(&notify(9, 0, "Copy", "Copying 1 of 3", "", "{}"), 1.0);
        log.read_line(&reply(9, 7), 1.0);
        assert!(log.read_line(&notify(11, 7, "Copy", "Copying 3 of 3", "", "{}"), 2.0));
        assert_eq!(log.items.len(), 1);
        assert_eq!(log.items[0].summary, "Copying 3 of 3");
        let closed = r#"{"type":"signal","sender":":1.0","path":"/org/freedesktop/Notifications","interface":"org.freedesktop.Notifications","member":"NotificationClosed","payload":{"type":"uu","data":[7,2]}}"#;
        assert!(log.read_line(closed, 3.0));
        assert!(log.items[0].closed);
        assert!(!log.read_line(closed, 3.0), "already closed");
    }

    #[test]
    fn transient_empty_and_unrelated_messages_are_ignored() {
        let mut log = Log::default();
        let transient = r#"{"transient":{"type":"b","data":true}}"#;
        assert!(!log.read_line(&notify(1, 0, "Vol", "Volume 40%", "", transient), 1.0));
        assert!(!log.read_line(&notify(2, 0, "X", "", "", "{}"), 1.0));
        assert!(!log.read_line("not json", 1.0));
        assert!(!log.read_line(r#"{"type":"method_call","member":"GetCapabilities","interface":"org.freedesktop.Notifications","payload":{"type":"","data":[]}}"#, 1.0));
        assert!(log.items.is_empty());
        for n in 0..(KEPT as u64 + 5) {
            log.read_line(&notify(100 + n, 0, "A", "s", "", "{}"), 1.0);
        }
        assert_eq!(log.items.len(), KEPT);
    }
}

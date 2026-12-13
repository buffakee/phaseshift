//! `puck-clipboard`: watch or set the clipboard, for checks and development.
//!
//!   puck-clipboard watch [--count N] [--seconds S] [--umbriel-socket PATH]
//!   puck-clipboard copy-text TEXT [--seconds S]
//!   puck-clipboard keep [--dir DIR] [--limit N] [--umbriel-socket PATH]
//!
//! `watch` prints one JSON line per clipboard change: the formats offered, a short
//! summary of what was read (sizes, a text excerpt, a checksum), and, when an Umbriel
//! socket is given, the window that had focus when the change arrived. That window
//! is a guess at the source, not proof (the clipboard never says who copied), and the
//! line says so. It stops after N changes or S seconds.
//!
//! `copy-text` puts TEXT on the clipboard as Puck's own copy, answers pastes for up
//! to S seconds or until something else is copied, then prints one JSON line saying
//! whether its own copy came back recognised as Puck's.
//!
//! `keep` runs the whole clipboard history (watch, merge repeats, limit, save
//! encrypted in DIR with the key from the desktop keyring; session only without
//! DIR). It reads one JSON command per line on its input — `{"cmd":"list"}`,
//! `{"cmd":"copy","id":ID}`, `{"cmd":"pin","id":ID,"pinned":true}`,
//! `{"cmd":"delete","id":ID}`, `{"cmd":"clear","keep_pinned":true}`, `{"cmd":"quit"}`
//! — and prints one JSON line per reply and per change of the history. A stand-in
//! for the service part, which is not built yet.
//!
//! Talks to the compositor of the session it runs in (`WAYLAND_DISPLAY`). Exit status
//! 1 on any failure. For development checks use a private session and synthetic copies.
use puck_clipboard::{
    Clip, Content, Watcher,
    keeper::{Keeper, no_guess, umbriel_guess},
};
use serde_json::{Value, json};
use std::{
    path::PathBuf,
    time::{Duration, Instant, UNIX_EPOCH},
};

/// FNV-1a, 64-bit: lets a check compare what was read with what was copied.
fn checksum(bytes: &[u8]) -> String {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in bytes {
        h ^= *b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    format!("{h:016x}")
}

fn summary(c: &Content) -> Value {
    let text = c.mime.starts_with("text/") || c.mime.ends_with("STRING") || c.mime == "TEXT";
    let mut v = json!({"mime": c.mime, "bytes": c.bytes.len(), "truncated": c.truncated,
                       "checksum": checksum(&c.bytes)});
    if text {
        let s = String::from_utf8_lossy(&c.bytes);
        v["excerpt"] = json!(s.chars().take(200).collect::<String>());
    }
    v
}

fn focused(socket: &Option<PathBuf>) -> Value {
    let Some(socket) = socket else {
        return Value::Null;
    };
    match puck_umbriel::ipc::request(socket, &json!({"cmd": "focused-window"})) {
        Ok(w) => json!({"id": w["id"], "app_id": w["app_id"], "title": w["title"],
                        "how_known": "inferred: the focused window when the change arrived"}),
        Err(_) => Value::Null,
    }
}

fn line(clip: &Clip, focus: Value) -> Value {
    json!({
        "at_ms": clip.at.duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0),
        "formats": clip.formats, "cleared": clip.cleared, "secret": clip.secret,
        "from_puck": clip.from_puck, "existing": clip.existing,
        "contents": clip.contents.iter().map(summary).collect::<Vec<_>>(),
        "focused": focus,
    })
}

fn flag(rest: &[String], name: &str) -> Option<String> {
    rest.iter()
        .position(|a| a == name)
        .and_then(|i| rest.get(i + 1))
        .cloned()
}

fn run() -> Result<(), String> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let seconds = |rest: &[String], default: u64| -> Result<Duration, String> {
        Ok(Duration::from_secs(match flag(rest, "--seconds") {
            Some(s) => s.parse().map_err(|_| "bad --seconds")?,
            None => default,
        }))
    };
    match args.first().map(String::as_str) {
        Some("watch") => {
            let rest = &args[1..];
            let count: usize = match flag(rest, "--count") {
                Some(n) => n.parse().map_err(|_| "bad --count")?,
                None => usize::MAX,
            };
            let until = Instant::now() + seconds(rest, 3600)?;
            let socket = flag(rest, "--umbriel-socket").map(PathBuf::from);
            let mut w = Watcher::connect().map_err(|e| e.to_string())?;
            let mut seen = 0;
            while seen < count {
                let left = until.saturating_duration_since(Instant::now());
                if left.is_zero() {
                    break;
                }
                if let Some(clip) = w.next(left).map_err(|e| e.to_string())? {
                    let focus = focused(&socket);
                    println!("{}", line(&clip, focus));
                    seen += 1;
                }
            }
        }
        Some("keep") => {
            let rest = &args[1..];
            let limit: usize = match flag(rest, "--limit") {
                Some(n) => n.parse().map_err(|_| "bad --limit")?,
                None => 0,
            };
            let dir = flag(rest, "--dir").map(PathBuf::from);
            let socket = flag(rest, "--umbriel-socket").map(PathBuf::from);
            let guess = match socket {
                Some(socket) => umbriel_guess(socket),
                None => no_guess(),
            };
            let mut k = Keeper::open(dir.as_deref(), limit, guess).map_err(|e| e.to_string())?;
            let state = |k: &Keeper, event: &str| {
                let entries: Vec<Value> = k
                    .entries()
                    .iter()
                    .map(|e| {
                        let mut v = serde_json::to_value(e).unwrap_or(Value::Null);
                        v.as_object_mut().map(|o| o.remove("fingerprint"));
                        v
                    })
                    .collect();
                println!(
                    "{}",
                    json!({"event": event, "persistent": k.persistent(),
                                      "problem": k.problem(), "entries": entries})
                );
            };
            state(&k, "opened");
            let (tx, rx) = std::sync::mpsc::channel::<String>();
            std::thread::spawn(move || {
                for line in std::io::stdin().lines().map_while(Result::ok) {
                    if tx.send(line).is_err() {
                        break;
                    }
                }
            });
            loop {
                if k.step(Duration::from_millis(100))
                    .map_err(|e| e.to_string())?
                {
                    state(&k, "changed");
                }
                let line = match rx.try_recv() {
                    Ok(line) => line,
                    Err(std::sync::mpsc::TryRecvError::Empty) => continue,
                    Err(_) => break, // input closed
                };
                let cmd: Value = serde_json::from_str(&line).unwrap_or(Value::Null);
                let id = cmd["id"].as_str().unwrap_or("");
                let result = match cmd["cmd"].as_str().unwrap_or("") {
                    "list" => Ok(json!(null)),
                    "copy" => k.copy(id).map(|_| json!(null)),
                    "pin" => k
                        .pin(id, cmd["pinned"].as_bool().unwrap_or(true))
                        .map(|_| json!(null)),
                    "delete" => k.delete(id).map(|_| json!(null)),
                    "clear" => k
                        .clear(cmd["keep_pinned"].as_bool().unwrap_or(true))
                        .map(|n| json!(n)),
                    "quit" => break,
                    other => Err(puck_clipboard::Error(format!("unknown command {other:?}"))),
                };
                match result {
                    Ok(v) => {
                        println!("{}", json!({"reply": cmd["cmd"], "ok": true, "result": v}));
                        state(&k, "state");
                    }
                    Err(e) => println!(
                        "{}",
                        json!({"reply": cmd["cmd"], "ok": false, "error": e.0})
                    ),
                }
            }
        }
        Some("copy-text") if args.len() >= 2 => {
            let rest = &args[2..];
            let until = Instant::now() + seconds(rest, 10)?;
            let mut w = Watcher::connect().map_err(|e| e.to_string())?;
            w.copy(vec![
                Content {
                    mime: "text/plain;charset=utf-8".into(),
                    bytes: args[1].as_bytes().to_vec(),
                    truncated: false,
                },
                Content {
                    mime: "text/plain".into(),
                    bytes: args[1].as_bytes().to_vec(),
                    truncated: false,
                },
            ])
            .map_err(|e| e.to_string())?;
            let mut echo = None;
            let mut replaced = false;
            loop {
                let left = until.saturating_duration_since(Instant::now());
                if left.is_zero() {
                    break;
                }
                match w
                    .next(left.min(Duration::from_millis(200)))
                    .map_err(|e| e.to_string())?
                {
                    Some(c) if c.from_puck && echo.is_none() => echo = Some(true),
                    Some(c) if !c.existing && !c.from_puck => {
                        replaced = true;
                        break;
                    }
                    _ => {}
                }
                if !w.serving() {
                    replaced = true;
                    break;
                }
            }
            println!(
                "{}",
                json!({"echo_recognised_as_puck": echo.unwrap_or(false),
                                  "ended": if replaced { "something else was copied" } else { "time up" }})
            );
        }
        _ => {
            return Err(
                "usage: puck-clipboard watch [--count N] [--seconds S] [--umbriel-socket PATH] \
                         | puck-clipboard copy-text TEXT [--seconds S] \
                         | puck-clipboard keep [--dir DIR] [--limit N] [--umbriel-socket PATH]"
                    .into(),
            );
        }
    }
    Ok(())
}

fn main() {
    if let Err(e) = run() {
        eprintln!("puck-clipboard: {e}");
        std::process::exit(1);
    }
}

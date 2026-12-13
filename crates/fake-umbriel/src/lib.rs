//! A pretend Umbriel IPC socket for Puck's tests. It is **not** a compositor and
//! proves nothing about real Umbriel; the headless test in
//! `crates/puck-umbriel/tests/headless_umbriel.py` does that. It lets Rust tests
//! check Puck's own logic quickly: event handling, retrieval steps, refused or
//! unconfirmed actions, and Umbriel going away and coming back.
//!
//! It speaks the same JSON lines as Umbriel 4681043 for the few requests Puck
//! sends: `subscribe`, `focused-window`, `config-get`, and the `window-focus` and
//! `window-move-to-workspace` actions. Window behaviour imitates what real Umbriel
//! does: focusing a scratchpad window reveals its pad and hides other pads on
//! that monitor; moving the focused window takes it out of its pad and the user
//! follows it there. With [`World::dynamic`], a monitor gains a new empty last
//! workspace when its last one gains a window, as Umbriel's dynamic workspaces do.
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    io::{BufRead, BufReader, Write},
    net::Shutdown,
    os::unix::net::{UnixListener, UnixStream},
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    thread,
};

/// The pretend desktop. Tests change it through [`FakeUmbriel::change`].
#[derive(Clone, Debug, Default)]
pub struct World {
    pub windows: Vec<Value>,
    pub workspaces: Vec<Value>,
    pub outputs: Vec<Value>,
    /// The window holding keyboard focus.
    pub focused: Option<String>,
    /// Actions that answer with this error instead of running.
    pub refuse: HashMap<String, String>,
    /// Accept `window-move-to-workspace` but do nothing (an unconfirmed move).
    pub ignore_moves: bool,
    /// After `window-focus`, give focus to this window instead (a focus race).
    pub steal_focus: Option<String>,
    /// Every action request received, in order.
    pub actions: Vec<Value>,
    /// Imitate dynamic workspaces: keep an empty workspace at the end of each monitor.
    pub dynamic: bool,
    /// Answers to `config-get`, by key; other keys are "unknown config key", which
    /// is what Umbriel says for a setting the configuration does not set.
    pub config: HashMap<String, Value>,
    /// Refuse `window-focus` for this one window (one window failing among others).
    pub refuse_focus_of: Option<String>,
}

impl World {
    /// Two monitors: A with workspaces 1 (shown, focused) and 2; B with workspace 1.
    pub fn two_monitors() -> Self {
        Self {
            workspaces: vec![
                workspace("A:1", 1, "A", true, true),
                workspace("A:2", 2, "A", false, false),
                workspace("B:1", 1, "B", true, false),
            ],
            outputs: vec![output("A", "A:1", true), output("B", "B:1", false)],
            ..Self::default()
        }
    }

    pub fn add_window(&mut self, id: &str, scratchpad: &str, workspace: &str, output: &str) {
        let visible = scratchpad.is_empty();
        self.windows.push(json!({
            "id": id, "app_id": format!("org.example.{id}"), "title": id, "pid": -1,
            "w": 800, "h": 600, "x": 0, "y": 0, "scratchpad": scratchpad,
            "workspace": workspace, "output": output, "visible": visible,
            "floating": !scratchpad.is_empty(), "fullscreen": false, "focused": false,
            "parent": "", "urgent": false, "xwayland": false
        }));
    }

    pub fn window_mut(&mut self, id: &str) -> Option<&mut Value> {
        self.windows.iter_mut().find(|w| w["id"] == id)
    }

    pub fn window(&self, id: &str) -> Option<&Value> {
        self.windows.iter().find(|w| w["id"] == id)
    }

    pub fn remove_window(&mut self, id: &str) {
        self.windows.retain(|w| w["id"] != id);
    }

    /// Show or hide every window of a scratchpad, as `scratchpad-toggle` would.
    pub fn set_pad_visible(&mut self, pad: &str, output: &str, visible: bool) {
        for w in self.windows.iter_mut().filter(|w| w["scratchpad"] == pad) {
            w["visible"] = json!(visible);
            w["output"] = json!(output);
        }
    }

    /// Renumber: remove a workspace, shifting later indexes on its output down.
    pub fn remove_workspace(&mut self, id: &str) {
        let Some(pos) = self.workspaces.iter().position(|w| w["id"] == id) else {
            return;
        };
        let gone = self.workspaces.remove(pos);
        for w in self
            .workspaces
            .iter_mut()
            .filter(|w| w["output"] == gone["output"])
        {
            if w["index"].as_u64() > gone["index"].as_u64() {
                w["index"] = json!(w["index"].as_u64().unwrap() - 1);
            }
        }
    }

    fn action(&mut self, request: &Value) -> Value {
        self.actions.push(request.clone());
        let name = request["action"].as_str().unwrap_or_default();
        if let Some(error) = self.refuse.get(name) {
            return json!({"err": error});
        }
        match name {
            "window-focus" => {
                let id = request["window"].as_str().unwrap_or_default().to_string();
                if self.refuse_focus_of.as_deref() == Some(id.as_str()) {
                    return json!({"err": "refused by the test"});
                }
                let Some(target) = self.window(&id).cloned() else {
                    return json!({"err": format!("unknown window: {id}")});
                };
                let pad = target["scratchpad"].clone();
                if pad != "" {
                    // One visible pad per monitor: revealing this one hides the others.
                    for w in self.windows.iter_mut() {
                        if w["scratchpad"] != "" && w["output"] == target["output"] {
                            w["visible"] = json!(w["scratchpad"] == pad);
                        }
                    }
                }
                self.focused = Some(self.steal_focus.clone().unwrap_or(id));
                json!({"ok": null})
            }
            "window-move-to-workspace" => {
                let Some(id) = self.focused.clone() else {
                    return json!({"err": "no focused window"});
                };
                let Some(target) = self
                    .workspaces
                    .iter()
                    .find(|w| {
                        w["index"] == request["workspace"] && w["output"] == request["output"]
                    })
                    .cloned()
                else {
                    return json!({"err": "no such workspace"});
                };
                if !self.ignore_moves {
                    let w = self.window_mut(&id).unwrap();
                    w["scratchpad"] = json!("");
                    w["workspace"] = target["id"].clone();
                    w["output"] = target["output"].clone();
                    w["visible"] = json!(true);
                    w["floating"] = json!(false);
                    self.follow_to(&target);
                }
                json!({"ok": null})
            }
            "window-move-to-scratchpad" => {
                let Some(id) = self.focused.clone() else {
                    return json!({"err": "no focused window"});
                };
                let pad = request["scratchpad"].clone();
                if let Some(w) = self.window_mut(&id) {
                    w["scratchpad"] = pad;
                    w["workspace"] = json!("");
                    w["visible"] = json!(false);
                    w["floating"] = json!(true);
                }
                self.focused = None;
                json!({"ok": null})
            }
            _ => json!({"err": format!("fake Umbriel does not know action {name}")}),
        }
    }

    /// A non-silent move takes the user along: the target becomes the active and
    /// focused workspace. On a dynamic monitor a new empty last workspace appears.
    fn follow_to(&mut self, target: &Value) {
        let output = target["output"].clone();
        for w in self.workspaces.iter_mut() {
            w["focused"] = json!(w["id"] == target["id"]);
            if w["output"] == output {
                w["active"] = json!(w["id"] == target["id"]);
            }
        }
        for o in self.outputs.iter_mut() {
            o["focused"] = json!(o["name"] == output);
            if o["name"] == output {
                o["active_workspace"] = target["id"].clone();
            }
        }
        if self.dynamic {
            let last = self
                .workspaces
                .iter()
                .filter(|w| w["output"] == output)
                .filter_map(|w| w["index"].as_u64())
                .max()
                .unwrap_or(0);
            if target["index"].as_u64() == Some(last) {
                let name = output.as_str().unwrap_or_default();
                let next = last as u32 + 1;
                self.workspaces.push(workspace(
                    &format!("{name}:new{next}"),
                    next,
                    name,
                    false,
                    false,
                ));
            }
        }
    }

    fn snapshots(&self) -> [Value; 3] {
        // Occupancy is worked out from the windows, as Umbriel reports it.
        let workspaces: Vec<Value> = self
            .workspaces
            .iter()
            .map(|ws| {
                let count = self
                    .windows
                    .iter()
                    .filter(|w| w["scratchpad"] == "" && w["workspace"] == ws["id"])
                    .count();
                let mut ws = ws.clone();
                ws["window_count"] = json!(count);
                ws["occupied"] = json!(count > 0);
                ws
            })
            .collect();
        [
            json!({"event": "windows", "data": self.windows}),
            json!({"event": "workspaces", "data": workspaces}),
            json!({"event": "outputs", "data": self.outputs}),
        ]
    }
}

pub fn workspace(id: &str, index: u32, output: &str, active: bool, focused: bool) -> Value {
    json!({"id": id, "name": index.to_string(), "index": index, "output": output,
           "active": active, "focused": focused, "named": false, "layout": "scrolling",
           "occupied": false, "window_count": 0, "focused_window": "", "urgent": false,
           "previous": false, "layout_override": false})
}

pub fn output(name: &str, active_workspace: &str, focused: bool) -> Value {
    json!({"name": name, "enabled": true, "powered": true, "focused": focused,
           "active_workspace": active_workspace})
}

struct Inner {
    world: Mutex<World>,
    subscribers: Mutex<Vec<UnixStream>>,
    connections: Mutex<Vec<UnixStream>>,
    stopped: AtomicBool,
}

/// A running pretend Umbriel listening on a socket path.
pub struct FakeUmbriel {
    inner: Arc<Inner>,
    path: PathBuf,
}

impl FakeUmbriel {
    pub fn start(path: &Path, world: World) -> Self {
        let _ = std::fs::remove_file(path);
        let listener = UnixListener::bind(path).expect("bind fake Umbriel socket");
        let inner = Arc::new(Inner {
            world: Mutex::new(world),
            subscribers: Mutex::new(Vec::new()),
            connections: Mutex::new(Vec::new()),
            stopped: AtomicBool::new(false),
        });
        let acceptor = Arc::clone(&inner);
        thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(stream) = stream else { break };
                // `stop` connects once to wake this loop; the listener closes here.
                if acceptor.stopped.load(Ordering::SeqCst) {
                    break;
                }
                acceptor
                    .connections
                    .lock()
                    .unwrap()
                    .push(stream.try_clone().unwrap());
                let inner = Arc::clone(&acceptor);
                thread::spawn(move || serve(&inner, stream));
            }
        });
        Self {
            inner,
            path: path.to_path_buf(),
        }
    }

    /// Change the world, then send fresh snapshots to subscribers (as Umbriel does).
    pub fn change(&self, f: impl FnOnce(&mut World)) {
        let mut world = self.inner.world.lock().unwrap();
        f(&mut world);
        broadcast(&self.inner, &world);
    }

    /// A copy of the current world.
    pub fn world(&self) -> World {
        self.inner.world.lock().unwrap().clone()
    }

    /// Number of live subscriptions.
    pub fn subscribers(&self) -> usize {
        self.inner.subscribers.lock().unwrap().len()
    }

    /// Go away like a crashed compositor: close every connection and the socket.
    pub fn stop(self) {
        self.inner.stopped.store(true, Ordering::SeqCst);
        let _ = UnixStream::connect(&self.path);
        let _ = std::fs::remove_file(&self.path);
        for stream in self.inner.connections.lock().unwrap().drain(..) {
            let _ = stream.shutdown(Shutdown::Both);
        }
        self.inner.subscribers.lock().unwrap().clear();
    }
}

fn broadcast(inner: &Inner, world: &World) {
    let lines: String = world.snapshots().iter().map(|s| format!("{s}\n")).collect();
    inner
        .subscribers
        .lock()
        .unwrap()
        .retain_mut(|s| s.write_all(lines.as_bytes()).is_ok());
}

fn serve(inner: &Inner, stream: UnixStream) {
    let mut writer = stream.try_clone().unwrap();
    for line in BufReader::new(stream).lines() {
        let Ok(line) = line else { return };
        let Ok(request) = serde_json::from_str::<Value>(&line) else {
            let _ = writeln!(writer, "{}", json!({"err": "malformed request"}));
            continue;
        };
        let mut world = inner.world.lock().unwrap();
        let reply = match request["cmd"].as_str() {
            Some("subscribe") => {
                for snapshot in world.snapshots() {
                    let _ = writeln!(writer, "{snapshot}");
                }
                inner
                    .subscribers
                    .lock()
                    .unwrap()
                    .push(writer.try_clone().unwrap());
                continue;
            }
            Some("focused-window") => match world
                .focused
                .clone()
                .and_then(|id| world.window(&id).cloned())
            {
                Some(entry) => json!({"ok": entry}),
                None => json!({"err": "no focused window"}),
            },
            Some("config-get") => {
                let key = request["args"][0].as_str().unwrap_or_default();
                match world.config.get(key) {
                    Some(value) => json!({"ok": value}),
                    None => json!({"err": format!("unknown config key: {key}")}),
                }
            }
            Some("action") => {
                let reply = world.action(&request);
                broadcast(inner, &world);
                reply
            }
            _ => json!({"err": "unknown command"}),
        };
        let _ = writeln!(writer, "{reply}");
    }
}

//! The real service with `--desktop umbriel`, pointed at a pretend Umbriel socket
//! (`fake-umbriel`), driven over Puck's own socket like the dashboard would.
use fake_umbriel::{FakeUmbriel, World};
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Write},
    os::unix::net::UnixStream,
    path::PathBuf,
    process::{Child, Command, Stdio},
    thread::sleep,
    time::{Duration, Instant},
};

struct Daemon {
    child: Child,
    socket: PathBuf,
}
impl Drop for Daemon {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn start(dir: &std::path::Path, umbriel: &std::path::Path) -> Daemon {
    let socket = dir.join("run/puck.sock");
    let child = Command::new(env!("CARGO_BIN_EXE_puck-service"))
        .args(["--state-dir", dir.join("state").to_str().unwrap()])
        .args(["--socket", socket.to_str().unwrap()])
        .args([
            "--desktop",
            "umbriel",
            "--umbriel-socket",
            umbriel.to_str().unwrap(),
        ])
        .env_remove("UMBRIEL_SOCKET")
        .env_remove("WAYLAND_DISPLAY")
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let daemon = Daemon { child, socket };
    for _ in 0..200 {
        if UnixStream::connect(&daemon.socket).is_ok() {
            return daemon;
        }
        sleep(Duration::from_millis(25));
    }
    panic!("daemon did not start");
}

struct Client {
    writer: UnixStream,
    reader: BufReader<UnixStream>,
    events: Vec<Value>,
}
impl Client {
    fn connect(daemon: &Daemon) -> Self {
        let writer = UnixStream::connect(&daemon.socket).unwrap();
        writer
            .set_read_timeout(Some(Duration::from_secs(8)))
            .unwrap();
        let reader = BufReader::new(writer.try_clone().unwrap());
        Self {
            writer,
            reader,
            events: Vec::new(),
        }
    }
    fn read(&mut self) -> Value {
        let mut line = String::new();
        self.reader.read_line(&mut line).unwrap();
        serde_json::from_str(&line).unwrap()
    }
    /// Send a request and return its reply, keeping any events that arrive first.
    fn call(&mut self, request: Value) -> Value {
        writeln!(self.writer, "{request}").unwrap();
        loop {
            let message = self.read();
            if message.get("event").is_some() {
                self.events.push(message);
            } else {
                return message;
            }
        }
    }
    /// Wait for a `desktop` event matching `check`.
    fn desktop_event(&mut self, check: impl Fn(&Value) -> bool) -> Value {
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            if let Some(pos) = self
                .events
                .iter()
                .position(|e| e["event"] == "desktop" && check(&e["desktop"]))
            {
                return self.events.remove(pos)["desktop"].clone();
            }
            assert!(Instant::now() < deadline, "no matching desktop event");
            let message = self.read();
            self.events.push(message);
        }
    }
}

fn ids(status: &Value) -> Vec<String> {
    status["parked"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| p["id"].as_str().unwrap().to_string())
        .collect()
}

#[test]
fn parked_list_retrieval_and_events_over_the_protocol() {
    let dir = tempfile::tempdir().unwrap();
    let umbriel = dir.path().join("umbriel.sock");
    let mut world = World::two_monitors();
    world.add_window("work", "", "A:1", "A");
    world.add_window("p1", "puck-parked", "", "A");
    world.add_window("dash", "puck", "", "B");
    let fake = FakeUmbriel::start(&umbriel, world);
    let daemon = start(dir.path(), &umbriel);
    let mut ui = Client::connect(&daemon);

    // Wait until the service follows Umbriel, then check the snapshot.
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let listed = ui.call(json!({"id":1,"method":"list_parked"}));
        if listed["result"]["connected"] == true {
            assert_eq!(ids(&listed["result"]), ["p1"]);
            break;
        }
        assert!(
            Instant::now() < deadline,
            "service never connected: {listed}"
        );
        sleep(Duration::from_millis(20));
    }
    let snapshot = ui.call(json!({"id":2,"method":"snapshot"}));
    let caps = &snapshot["result"]["capabilities"];
    assert_eq!(
        (caps["backend"].as_str(), caps["retrieve"].as_bool()),
        (Some("umbriel"), Some(true))
    );
    assert_eq!(caps["hidden_capture"], false);
    assert_eq!(ids(&snapshot["result"]["desktop"]), ["p1"]);

    // Parking (done by an Umbriel keybinding) reaches every client as an event.
    fake.change(|w| w.window_mut("work").unwrap()["scratchpad"] = "puck-parked".into());
    let status = ui.desktop_event(|d| d["parked"].as_array().unwrap().len() == 2);
    assert_eq!(ids(&status), ["p1", "work"]);

    // Summon on monitor B: the origin is B's workspace, by stable id.
    fake.change(|w| w.set_pad_visible("puck", "B", true));
    let status = ui.desktop_event(|d| d["dashboard_visible"] == true);
    assert_eq!(status["origin"]["id"], "B:1");

    // Retrieval from another client; the UI hears the parked list shrink.
    let mut ctl = Client::connect(&daemon);
    let retrieved = ctl.call(json!({"id":3,"method":"retrieve","window":"p1"}));
    assert_eq!(retrieved["ok"], true, "{retrieved}");
    assert_eq!(retrieved["result"]["workspace"]["id"], "B:1");
    assert_eq!(retrieved["result"]["to_origin"], true);
    let status = ui.desktop_event(|d| d["parked"].as_array().unwrap().len() == 1);
    assert_eq!(ids(&status), ["work"]);
    let p1 = fake.world().window("p1").cloned().unwrap();
    assert_eq!(
        (p1["workspace"].as_str(), p1["output"].as_str()),
        (Some("B:1"), Some("B"))
    );

    // Errors come back as ordinary error replies.
    let refused = ctl.call(json!({"id":4,"method":"retrieve","window":"p1"}));
    assert_eq!(
        (refused["id"].clone(), refused["ok"].clone()),
        (json!(4), json!(false))
    );
    let missing = ctl.call(json!({"id":5,"method":"retrieve"}));
    assert_eq!(missing["ok"], false);

    // Umbriel going away is announced, and the service keeps answering.
    fake.stop();
    let status = ui.desktop_event(|d| d["connected"] == false);
    assert!(status["parked"].as_array().unwrap().is_empty());
    assert_eq!(ui.call(json!({"id":6,"method":"list_notes"}))["ok"], true);
}

#[test]
fn umbriel_options_are_refused_without_the_umbriel_desktop() {
    let dir = tempfile::tempdir().unwrap();
    let status = Command::new(env!("CARGO_BIN_EXE_puck-service"))
        .args(["--state-dir", dir.path().join("s").to_str().unwrap()])
        .args(["--socket", dir.path().join("p.sock").to_str().unwrap()])
        .args(["--umbriel-socket", "/nonexistent"])
        .stderr(Stdio::null())
        .status()
        .unwrap();
    assert!(!status.success());
}

/// A dynamic desktop with two parked windows and one ordinary-scratchpad window.
fn parked_world() -> World {
    let mut world = World::two_monitors();
    world.dynamic = true;
    world.add_window("work", "", "A:1", "A");
    world.add_window("mine", "ordinary", "", "A");
    world.add_window("p1", "puck-parked", "", "A");
    world.add_window("p2", "puck-parked", "", "A");
    world
}

/// Run `puckctl --socket PUCK recover-all --json --umbriel-socket UMBRIEL`.
fn recover_all(puck: &std::path::Path, umbriel: &std::path::Path) -> (bool, Value) {
    let out = Command::new(env!("CARGO_BIN_EXE_puckctl"))
        .args(["--socket", puck.to_str().unwrap(), "recover-all", "--json"])
        .args(["--umbriel-socket", umbriel.to_str().unwrap()])
        .env_remove("UMBRIEL_SOCKET")
        .env_remove("WAYLAND_DISPLAY")
        .output()
        .unwrap();
    let report = serde_json::from_slice(&out.stdout)
        .unwrap_or_else(|_| json!({"stderr": String::from_utf8_lossy(&out.stderr)}));
    (out.status.success(), report)
}

fn wait_connected(daemon: &Daemon) {
    let mut ctl = Client::connect(daemon);
    let deadline = Instant::now() + Duration::from_secs(5);
    while ctl.call(json!({"id":1,"method":"list_parked"}))["result"]["connected"] != true {
        assert!(Instant::now() < deadline, "service never connected");
        sleep(Duration::from_millis(20));
    }
}

fn assert_all_back_on_new_workspace(fake: &FakeUmbriel, ok: bool, report: &Value) {
    assert!(ok, "{report}");
    assert_eq!(report["new_workspace"], true, "{report}");
    assert_eq!(report["workspace"]["id"], "A:2");
    assert_eq!(report["recovered"].as_array().unwrap().len(), 2);
    assert!(report["failed"].as_array().unwrap().is_empty());
    let world = fake.world();
    for id in ["p1", "p2"] {
        assert_eq!(world.window(id).unwrap()["workspace"], "A:2");
    }
    assert_eq!(world.window("mine").unwrap()["scratchpad"], "ordinary");
}

#[test]
fn recover_all_through_the_running_service() {
    let dir = tempfile::tempdir().unwrap();
    let umbriel = dir.path().join("umbriel.sock");
    let fake = FakeUmbriel::start(&umbriel, parked_world());
    let daemon = start(dir.path(), &umbriel);
    wait_connected(&daemon);
    let mut ui = Client::connect(&daemon);

    // Over the protocol directly.
    let reply = ui.call(json!({"id":7,"method":"recover_all"}));
    assert_eq!(reply["ok"], true, "{reply}");
    assert_eq!(reply["result"]["recovered"].as_array().unwrap().len(), 2);
    ui.desktop_event(|d| d["parked"].as_array().unwrap().is_empty());

    // Through puckctl, which uses the service when it answers.
    fake.change(|w| {
        for id in ["p1", "p2"] {
            let win = w.window_mut(id).unwrap();
            win["scratchpad"] = "puck-parked".into();
            win["workspace"] = "".into();
        }
    });
    ui.desktop_event(|d| d["parked"].as_array().unwrap().len() == 2);
    let (ok, report) = recover_all(&daemon.socket, &umbriel);
    assert_eq!(report["via"], "service", "{report}");
    assert!(ok, "{report}");
    assert_eq!(report["recovered"].as_array().unwrap().len(), 2);
    // A failure is named, exit status 1, and it stays parked.
    fake.change(|w| {
        w.window_mut("p1").unwrap()["scratchpad"] = "puck-parked".into();
        w.refuse_focus_of = Some("p1".into());
    });
    ui.desktop_event(|d| d["parked"].as_array().unwrap().len() == 1);
    let (ok, report) = recover_all(&daemon.socket, &umbriel);
    assert!(!ok);
    assert_eq!(report["failed"][0]["window"], "p1", "{report}");
    assert_eq!(
        fake.world().window("p1").unwrap()["scratchpad"],
        "puck-parked"
    );
}

#[test]
fn recover_all_without_the_service_talks_to_umbriel_directly() {
    let dir = tempfile::tempdir().unwrap();
    let umbriel = dir.path().join("umbriel.sock");
    let fake = FakeUmbriel::start(&umbriel, parked_world());
    // No service at all.
    let (ok, report) = recover_all(&dir.path().join("absent.sock"), &umbriel);
    assert_eq!(report["via"], "direct", "{report}");
    assert!(
        report["fallback_reason"]
            .as_str()
            .unwrap()
            .contains("cannot reach")
    );
    assert_all_back_on_new_workspace(&fake, ok, &report);
}

#[test]
fn recover_all_falls_back_when_the_service_is_stopped_hung_or_blind() {
    let dir = tempfile::tempdir().unwrap();
    let umbriel = dir.path().join("umbriel.sock");

    // Stopped: the service ran and was killed, leaving its socket file behind.
    let fake = FakeUmbriel::start(&umbriel, parked_world());
    let daemon = start(dir.path(), &umbriel);
    wait_connected(&daemon);
    let socket = daemon.socket.clone();
    drop(daemon);
    let (ok, report) = recover_all(&socket, &umbriel);
    assert_eq!(report["via"], "direct", "{report}");
    assert_all_back_on_new_workspace(&fake, ok, &report);
    fake.stop();

    // Hung: something holds the socket but never answers.
    let fake = FakeUmbriel::start(&umbriel, parked_world());
    let hung = dir.path().join("hung.sock");
    let listener = std::os::unix::net::UnixListener::bind(&hung).unwrap();
    let held = std::thread::spawn(move || {
        let _conn = listener.accept();
        sleep(Duration::from_secs(6));
    });
    let started = Instant::now();
    let (ok, report) = recover_all(&hung, &umbriel);
    assert_eq!(report["via"], "direct", "{report}");
    assert!(
        report["fallback_reason"]
            .as_str()
            .unwrap()
            .contains("did not answer")
    );
    assert!(
        started.elapsed() < Duration::from_secs(5),
        "gave up on the hung service quickly"
    );
    assert_all_back_on_new_workspace(&fake, ok, &report);
    fake.stop();
    drop(held);

    // Blind: the service runs but is not following Umbriel (here: no adapter).
    let fake = FakeUmbriel::start(&umbriel, parked_world());
    let socket = dir.path().join("run/blind.sock");
    let mut child = Command::new(env!("CARGO_BIN_EXE_puck-service"))
        .args(["--state-dir", dir.path().join("blind").to_str().unwrap()])
        .args(["--socket", socket.to_str().unwrap()])
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    for _ in 0..200 {
        if UnixStream::connect(&socket).is_ok() {
            break;
        }
        sleep(Duration::from_millis(25));
    }
    let (ok, report) = recover_all(&socket, &umbriel);
    let _ = child.kill();
    let _ = child.wait();
    assert_eq!(report["via"], "direct", "{report}");
    assert!(
        report["fallback_reason"]
            .as_str()
            .unwrap()
            .contains("not following Umbriel")
    );
    assert_all_back_on_new_workspace(&fake, ok, &report);
}

/// Run `puckctl park --json --umbriel-socket UMBRIEL` (no Puck service involved).
fn park(umbriel: &std::path::Path) -> (bool, Value) {
    let out = Command::new(env!("CARGO_BIN_EXE_puckctl"))
        .args([
            "park",
            "--json",
            "--umbriel-socket",
            umbriel.to_str().unwrap(),
        ])
        .env_remove("UMBRIEL_SOCKET")
        .env_remove("WAYLAND_DISPLAY")
        .output()
        .unwrap();
    let report = serde_json::from_slice(&out.stdout)
        .unwrap_or_else(|_| json!({"stderr": String::from_utf8_lossy(&out.stderr)}));
    (out.status.success(), report)
}

#[test]
fn puckctl_park_parks_the_focused_window_but_not_while_puck_is_showing() {
    let dir = tempfile::tempdir().unwrap();
    let umbriel = dir.path().join("umbriel.sock");
    let mut world = parked_world();
    world.add_window("dash", "puck", "", "A");
    world.set_pad_visible("puck", "A", true);
    world.focused = Some("dash".into());
    let fake = FakeUmbriel::start(&umbriel, world);

    // Dashboard focused: refused, nothing sent, exit status 1.
    let (ok, report) = park(&umbriel);
    assert!(!ok, "{report}");
    assert_eq!(report["parked"], false, "{report}");
    assert!(
        report["reason"]
            .as_str()
            .unwrap()
            .contains("Puck is showing")
    );
    assert!(fake.world().actions.is_empty());

    // Dashboard dismissed, work window focused: parked, exit status 0.
    fake.change(|w| {
        w.set_pad_visible("puck", "A", false);
        w.focused = Some("work".into());
    });
    let (ok, report) = park(&umbriel);
    assert!(ok, "{report}");
    assert_eq!(report["window"], "work", "{report}");
    assert_eq!(
        fake.world().window("work").unwrap()["scratchpad"],
        "puck-parked"
    );

    // Umbriel absent: an error, exit status 1.
    drop(fake);
    let (ok, report) = park(&dir.path().join("absent.sock"));
    assert!(!ok);
    assert!(
        report["stderr"].as_str().unwrap().contains("puckctl:"),
        "{report}"
    );
}

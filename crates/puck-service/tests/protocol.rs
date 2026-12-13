//! Runs the real daemon on a disposable socket and talks to it like the UI would.
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Write},
    os::unix::net::UnixStream,
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    thread::sleep,
    time::Duration,
};

struct Daemon {
    child: Child,
    socket: PathBuf,
    _dir: tempfile::TempDir,
}
impl Drop for Daemon {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn start() -> Daemon {
    start_with(&[])
}

/// Start the real service with extra arguments. The environment's Umbriel variables
/// are removed so a test can never reach the live desktop session.
fn start_with(extra: &[&str]) -> Daemon {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("run/puck.sock");
    let child = Command::new(env!("CARGO_BIN_EXE_puck-service"))
        .args(["--state-dir", dir.path().join("state").to_str().unwrap()])
        .args(["--socket", socket.to_str().unwrap()])
        .args(extra)
        .env_remove("UMBRIEL_SOCKET")
        .env_remove("WAYLAND_DISPLAY")
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    // Owned by `Daemon` at once, so the process is stopped even if startup fails.
    let daemon = Daemon {
        child,
        socket,
        _dir: dir,
    };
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
}
impl Client {
    fn connect(socket: &Path) -> Self {
        let writer = UnixStream::connect(socket).unwrap();
        writer
            .set_read_timeout(Some(Duration::from_secs(5)))
            .unwrap();
        let reader = BufReader::new(writer.try_clone().unwrap());
        Self { writer, reader }
    }
    fn send_raw(&mut self, line: &str) -> Value {
        writeln!(self.writer, "{line}").unwrap();
        self.next()
    }
    fn call(&mut self, request: Value) -> Value {
        self.send_raw(&request.to_string())
    }
    fn next(&mut self) -> Value {
        let mut line = String::new();
        self.reader.read_line(&mut line).unwrap();
        serde_json::from_str(&line).unwrap()
    }
}

// Below what every new dashboard starts with: the parked-windows area (0,0 720×420),
// the five note cards under it (y 436, 280 high) and the clipboard tile under those
// (y 732, 440 high).
const PLACE: &str = r#"{"x":0,"y":1200,"width":320,"height":240}"#;

/// "2026-12-05 14.32.md", or with seconds and a number when that is taken.
fn dated(name: &str) -> bool {
    let b = name.as_bytes();
    name.ends_with(".md")
        && b.len() >= 19
        && b[4] == b'-'
        && b[7] == b'-'
        && b[10] == b' '
        && b[13] == b'.'
        && name[..4].chars().all(|c| c.is_ascii_digit())
}

fn note_tile(dashboard: &Value) -> Value {
    dashboard["modules"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["kind"] == "note")
        .cloned()
        .unwrap()
}

#[test]
fn notes_survive_tile_removal_and_clients_hear_layout_changes() {
    let daemon = start();
    let mut ui = Client::connect(&daemon.socket);
    let mut other = Client::connect(&daemon.socket);
    let placement: Value = serde_json::from_str(PLACE).unwrap();

    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    assert_eq!(snapshot["ok"], true, "{snapshot}");
    assert_eq!(snapshot["result"]["protocol_version"], 19);
    assert_eq!(snapshot["result"]["capabilities"]["backend"], "none");
    assert_eq!(
        snapshot["result"]["capabilities"]["independent_parking"],
        false
    );
    assert_eq!(snapshot["result"]["desktop"]["connected"], false);
    let refused = ui.call(json!({"id":9,"method":"retrieve","window":"x"}));
    assert_eq!(refused["ok"], false);
    assert!(
        refused["error"]
            .as_str()
            .unwrap()
            .contains("--desktop umbriel")
    );
    // Version 16: using a parked window over PhaseShift needs an adapter too.
    for request in [
        json!({"id":9,"method":"borrow","window":"x"}),
        json!({"id":9,"method":"return_borrowed"}),
    ] {
        let refused = ui.call(request);
        assert_eq!(refused["ok"], false);
        assert!(
            refused["error"]
                .as_str()
                .unwrap()
                .contains("--desktop umbriel")
        );
    }

    // A fresh dashboard already holds the parked-windows area (revision 1), the
    // note cards (revision 2) and the clipboard tile (revision 3).
    assert_eq!(snapshot["result"]["dashboard"]["revision"], 3);
    assert_eq!(
        snapshot["result"]["dashboard"]["modules"][0]["kind"],
        "parked_windows"
    );
    let added = other.call(json!({"id":2,"method":"add_note","revision":3,"placement":placement}));
    assert_eq!(added["ok"], true, "{added}");
    let tile = note_tile(&added["result"]);
    // Named by the local date and time, for example "2026-12-05 14.32.md".
    let name = tile["settings"]["note"].as_str().unwrap().to_string();
    assert!(dated(&name), "{name}");
    // The UI is told about a change it did not make.
    let event = ui.next();
    assert_eq!(event["event"], "dashboard");
    assert_eq!(event["dashboard"]["revision"], 4);

    let saved =
        ui.call(json!({"id":3,"method":"save_note","note":name,"expected":"","text":"# Test\n"}));
    assert_eq!(saved["ok"], true, "{saved}");
    let stale =
        ui.call(json!({"id":4,"method":"save_note","note":name,"expected":"","text":"oops"}));
    assert_eq!(stale["ok"], false);

    let removed = ui.call(json!({"id":5,"method":"remove","revision":4,"module":tile["id"]}));
    assert_eq!(removed["ok"], true, "{removed}");
    assert_eq!(other.next()["event"], "dashboard");
    let listed = ui.call(json!({"id":6,"method":"list_notes"}));
    assert_eq!(listed["result"]["notes"][0]["name"], name.as_str());
    assert_eq!(listed["result"]["notes"][0]["preview"], "Test");
    let shown = ui
        .call(json!({"id":7,"method":"show_note","revision":5,"note":name,"placement":placement}));
    assert_eq!(shown["ok"], true, "{shown}");
    let read = ui.call(json!({"id":8,"method":"read_note","note":name}));
    assert_eq!(read["result"]["text"], "# Test\n");
}

#[test]
fn parked_windows_area_is_removable_movable_and_single() {
    let daemon = start();
    let mut ui = Client::connect(&daemon.socket);
    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    let areas: Vec<Value> = snapshot["result"]["dashboard"]["modules"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|m| m["kind"] == "parked_windows")
        .cloned()
        .collect();
    assert_eq!(areas.len(), 1, "{snapshot}");
    let area = &areas[0];
    let elsewhere = json!({"x":800,"y":0,"width":400,"height":300});

    // A second copy is refused, which does not move the revision.
    let twice = ui.call(json!({"id":3,"method":"add_module","revision":3,"kind":"parked_windows","placement":elsewhere}));
    assert_eq!(twice["ok"], false);
    assert!(twice["error"].as_str().unwrap().contains("already"));
    for kind in ["note", "web_viewer"] {
        let refused = ui.call(
            json!({"id":4,"method":"add_module","revision":3,"kind":kind,"placement":elsewhere}),
        );
        assert_eq!(refused["ok"], false, "{refused}");
    }
    // It can be moved and resized.
    let moved = ui.call(
        json!({"id":5,"method":"place","revision":3,"module":area["id"],"placement":elsewhere}),
    );
    assert_eq!(moved["ok"], true, "{moved}");
    assert_eq!(moved["result"]["revision"], 4);
    // it can be removed, and it is not forced back on the next start.
    let removed = ui.call(json!({"id":6,"method":"remove","revision":4,"module":area["id"]}));
    assert_eq!(removed["ok"], true, "{removed}");
    assert!(
        snapshot["result"]["modules"]
            .as_array()
            .unwrap()
            .iter()
            .any(|d| d["kind"] == "parked_windows")
    );
}

#[test]
fn parked_area_added_once_to_an_existing_dashboard_on_start() {
    // An older layout: one note tile, no parked-windows area.
    let dir = tempfile::tempdir().unwrap();
    let state = dir.path().join("state");
    std::fs::create_dir_all(&state).unwrap();
    std::fs::write(
        state.join("layout.json"),
        r#"{"schema_version":1,"revision":7,"modules":[{"id":"6f1c1b4e-1111-4222-8333-944445555666","kind":"note","placement":{"x":0,"y":0,"width":520,"height":440},"settings":{"note":"Old.md"}}]}"#,
    )
    .unwrap();
    for start in 0..2 {
        let socket = dir.path().join(format!("run{start}/puck.sock"));
        let mut child = Command::new(env!("CARGO_BIN_EXE_puck-service"))
            .args(["--state-dir", state.to_str().unwrap()])
            .args(["--socket", socket.to_str().unwrap()])
            .env_remove("UMBRIEL_SOCKET")
            .env_remove("WAYLAND_DISPLAY")
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        let mut tries = 0;
        while UnixStream::connect(&socket).is_err() && tries < 200 {
            sleep(Duration::from_millis(25));
            tries += 1;
        }
        let mut client = Client::connect(&socket);
        let dashboard =
            client.call(json!({"id":1,"method":"snapshot"}))["result"]["dashboard"].clone();
        let _ = child.kill();
        let _ = child.wait();
        let modules = dashboard["modules"].as_array().unwrap();
        // Added below the note on the first start only; the note is untouched. The
        // note cards (revision 9), then the clipboard, toggles, terminal and Mini
        // browser tiles, the bottom strip's widgets and the last zones (10), follow.
        // The note cards are one Notes tile holding five stickies.
        assert_eq!(dashboard["revision"], 10, "start {start}: {dashboard}");
        assert_eq!(modules.len(), 15);
        assert_eq!(modules[0]["settings"]["note"], "Old.md");
        assert_eq!(modules[1]["kind"], "parked_windows");
        assert_eq!(modules[1]["placement"]["y"], 456);
    }
}

#[test]
fn bad_requests_get_answers_with_their_id() {
    let daemon = start();
    let mut client = Client::connect(&daemon.socket);
    let unknown = client.call(json!({"id":5,"method":"run_command","command":"never"}));
    assert_eq!(
        (unknown["id"].clone(), unknown["ok"].clone()),
        (json!(5), json!(false))
    );
    let extra = client.call(json!({"id":6,"method":"snapshot","bogus":1}));
    assert_eq!(
        (extra["id"].clone(), extra["ok"].clone()),
        (json!(6), json!(false))
    );
    let missing = client.call(json!({"id":7,"method":"read_note"}));
    assert_eq!(missing["id"], 7);
    let traversal = client.call(json!({"id":8,"method":"read_note","note":"../layout.json"}));
    assert_eq!(
        (traversal["id"].clone(), traversal["ok"].clone()),
        (json!(8), json!(false))
    );
    let garbage = client.send_raw("not json");
    assert_eq!(
        (garbage["id"].clone(), garbage["ok"].clone()),
        (Value::Null, json!(false))
    );
    // The connection is still usable afterwards.
    assert_eq!(client.call(json!({"id":9,"method":"snapshot"}))["ok"], true);
}

#[test]
fn second_service_and_puckctl() {
    let daemon = start();
    let second = Command::new(env!("CARGO_BIN_EXE_puck-service"))
        .args([
            "--state-dir",
            daemon._dir.path().join("other").to_str().unwrap(),
        ])
        .args(["--socket", daemon.socket.to_str().unwrap()])
        .stderr(Stdio::null())
        .status()
        .unwrap();
    assert!(!second.success(), "a live socket must not be replaced");

    let ctl = Command::new(env!("CARGO_BIN_EXE_puckctl"))
        .args(["--socket", daemon.socket.to_str().unwrap(), "add_note"])
        .arg(format!(r#"{{"revision":3,"placement":{PLACE}}}"#))
        .output()
        .unwrap();
    assert!(
        ctl.status.success(),
        "{}",
        String::from_utf8_lossy(&ctl.stderr)
    );
    let result: Value = serde_json::from_slice(&ctl.stdout).unwrap();
    assert_eq!(result["revision"], 4);
    let refused = Command::new(env!("CARGO_BIN_EXE_puckctl"))
        .args(["--socket", daemon.socket.to_str().unwrap(), "read_note"])
        .arg(r#"{"note":"../x.md"}"#)
        .output()
        .unwrap();
    assert!(!refused.status.success());
}

#[test]
fn clipboard_is_off_unless_asked_and_its_tile_is_added_once() {
    let daemon = start();
    let mut ui = Client::connect(&daemon.socket);
    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    assert_eq!(
        snapshot["result"]["clipboard"]["enabled"], false,
        "{snapshot}"
    );
    let listed = ui.call(json!({"id":2,"method":"clipboard_list"}));
    assert_eq!(listed["ok"], true, "{listed}");
    assert_eq!(listed["result"]["items"], json!([]));
    let refused = ui.call(json!({"id":3,"method":"clipboard_copy","item":"ab"}));
    assert_eq!(refused["ok"], false);
    assert!(
        refused["error"]
            .as_str()
            .unwrap()
            .contains("--clipboard on")
    );
    // The tile is already there: nobody has to add it.
    let tiles: Vec<Value> = snapshot["result"]["dashboard"]["modules"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|m| m["kind"] == "clipboard")
        .cloned()
        .collect();
    assert_eq!(tiles.len(), 1, "{snapshot}");
    let tile = &tiles[0];
    assert_eq!(tile["placement"]["y"], 732);
    // The system toggles arrive in the same change, beside it.
    let toggles: Vec<&Value> = snapshot["result"]["dashboard"]["modules"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|m| m["kind"] == "system_toggles")
        .collect();
    assert_eq!(toggles.len(), 1, "{snapshot}");
    assert_eq!(
        toggles[0]["placement"],
        json!({"x":536,"y":732,"width":240,"height":600})
    );
    // A second copy may be placed, as may a second clipboard tile.
    let second = ui.call(
        json!({"id":4,"method":"add_module","revision":3,"kind":"system_toggles",
        "placement":{"x":2000,"y":0,"width":240,"height":600}}),
    );
    assert_eq!(second["ok"], true, "{second}");
    let elsewhere = json!({"x":1400,"y":1400,"width":400,"height":300});
    let twice = ui.call(
        json!({"id":5,"method":"add_module","revision":4,"kind":"clipboard","placement":elsewhere}),
    );
    assert_eq!(twice["ok"], true, "{twice}");
    // Unlike the parked-windows area, it can be removed.
    let removed = ui.call(json!({"id":6,"method":"remove","revision":5,"module":tile["id"]}));
    assert_eq!(removed["ok"], true, "{removed}");
}

#[test]
fn clipboard_without_a_wayland_session_says_so_and_keeps_serving() {
    let daemon = start_with(&["--clipboard", "on"]);
    let mut ui = Client::connect(&daemon.socket);
    let mut status = Value::Null;
    for _ in 0..40 {
        status = ui.call(json!({"id":1,"method":"clipboard_list"}))["result"].clone();
        if status["problem"]
            .as_str()
            .unwrap_or("")
            .contains("cannot watch")
        {
            break;
        }
        sleep(Duration::from_millis(50));
    }
    assert_eq!(status["enabled"], true, "{status}");
    assert_eq!(status["running"], false, "{status}");
    assert!(
        status["problem"]
            .as_str()
            .unwrap()
            .contains("cannot watch the clipboard"),
        "{status}"
    );
    let refused = ui.call(json!({"id":2,"method":"clipboard_clear","keep_pinned":true}));
    assert_eq!(refused["ok"], false);
    let snapshot = ui.call(json!({"id":3,"method":"snapshot"}));
    assert_eq!(snapshot["ok"], true);
}

fn cards(listed: &Value) -> Value {
    listed["result"]["cards"].clone()
}

#[test]
fn note_cards_stay_where_written_with_pins_on_the_right() {
    let daemon = start();
    let mut ui = Client::connect(&daemon.socket);
    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    let slots: Vec<u64> = snapshot["result"]["dashboard"]["modules"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|m| m["kind"] == "notes")
        .flat_map(|m| m["settings"]["slots"].as_array().unwrap().clone())
        .map(|s| s.as_u64().unwrap())
        .collect();
    // One Notes tile holding five stickies.
    assert_eq!(slots, [0, 1, 2, 3, 4], "{snapshot}");
    let listed = ui.call(json!({"id":2,"method":"list_notes"}));
    assert_eq!(cards(&listed), json!({}), "{listed}");

    // Typing into any empty card creates the note there, named by date and time.
    let mut names = Vec::new();
    for (i, slot) in [2u64, 0, 4, 1, 3].iter().enumerate() {
        let made = ui
            .call(json!({"id":3,"method":"create_note","slot":slot,"text":format!("note {i}\n")}));
        assert_eq!(made["ok"], true, "{made}");
        assert_eq!(made["result"]["slot"], *slot);
        let name = made["result"]["note"].as_str().unwrap().to_string();
        assert!(dated(&name), "{name}");
        names.push(name);
    }
    assert_eq!(
        names
            .iter()
            .collect::<std::collections::BTreeSet<_>>()
            .len(),
        5
    );
    let read = ui.call(json!({"id":4,"method":"read_note","note":names[0]}));
    assert_eq!(read["result"]["text"], "note 0\n");
    let listed = ui.call(json!({"id":5,"method":"list_notes"}));
    let expect = json!({"2": names[0], "0": names[1], "4": names[2], "1": names[3], "3": names[4]});
    assert_eq!(cards(&listed), expect);
    // A card that already shows a note refuses new text (nothing is created).
    let taken = ui.call(json!({"id":6,"method":"create_note","slot":2,"text":"x"}));
    assert_eq!(taken["ok"], false);
    // Saving changes nothing about where notes are; creating notes leaves the layout.
    let saved = ui.call(
        json!({"id":7,"method":"save_note","note":names[1],"expected":"note 1\n","text":"edited"}),
    );
    assert_eq!(saved["ok"], true, "{saved}");
    assert_eq!(
        cards(&ui.call(json!({"id":8,"method":"list_notes"}))),
        expect
    );
    assert_eq!(
        ui.call(json!({"id":9,"method":"snapshot"}))["result"]["dashboard"]["revision"],
        3
    );

    // Pinning moves a note to the far right; the note there swaps into its card.
    // Note 1 is on card 0 (leftmost), note 2 on card 4 (rightmost).
    let pinned = ui.call(json!({"id":10,"method":"pin_note","note":names[1],"pinned":true}));
    assert_eq!(pinned["ok"], true, "{pinned}");
    assert_eq!(pinned["result"]["cards"]["4"], names[1].as_str());
    assert_eq!(pinned["result"]["cards"]["0"], names[2].as_str());
    // The second pin goes left of the first.
    let pinned = ui.call(json!({"id":11,"method":"pin_note","note":names[0],"pinned":true}));
    assert_eq!(pinned["result"]["cards"]["4"], names[1].as_str());
    assert_eq!(pinned["result"]["cards"]["3"], names[0].as_str());
    assert_eq!(pinned["result"]["cards"]["2"], names[4].as_str());
    // Unpinning the far-right note: the other pin moves right, the unpinned note
    // stays next to where it was.
    let unpinned = ui.call(json!({"id":12,"method":"pin_note","note":names[1],"pinned":false}));
    assert_eq!(unpinned["result"]["pinned"], json!([names[0]]));
    assert_eq!(unpinned["result"]["cards"]["4"], names[0].as_str());
    assert_eq!(unpinned["result"]["cards"]["3"], names[1].as_str());
    let before = cards(&ui.call(json!({"id":13,"method":"list_notes"})));

    // "+": every card is full, so the leftmost note goes to the older notes and that
    // card is free. Nothing is created until text is typed.
    let free = ui.call(json!({"id":14,"method":"free_card"}));
    assert_eq!(free["result"]["slot"], 0, "{free}");
    let listed = ui.call(json!({"id":15,"method":"list_notes"}));
    assert_eq!(cards(&listed).get("0"), None);
    assert_eq!(listed["result"]["notes"].as_array().unwrap().len(), 5);
    let hidden = before["0"].as_str().unwrap().to_string();
    // "+" again while a card is empty uses that card and hides nothing.
    let free = ui.call(json!({"id":16,"method":"free_card"}));
    assert_eq!(free["result"]["slot"], 0);
    assert_eq!(
        cards(&ui.call(json!({"id":17,"method":"list_notes"})))
            .as_object()
            .unwrap()
            .len(),
        4
    );

    // Bringing back an older note puts it on the front card (the empty one).
    let opened = ui.call(json!({"id":18,"method":"open_note","note":hidden}));
    assert_eq!(opened["ok"], true, "{opened}");
    assert_eq!(opened["result"]["cards"]["0"], hidden.as_str());
    let listed = ui.call(json!({"id":19,"method":"list_notes"}));
    assert_eq!(listed["result"]["notes"][0]["name"], hidden.as_str());

    // Four pins at most.
    for name in &names[1..4] {
        let r = ui.call(json!({"id":20,"method":"pin_note","note":name,"pinned":true}));
        assert_eq!(r["ok"], true, "{r}");
    }
    let fifth = ui.call(json!({"id":21,"method":"pin_note","note":names[4],"pinned":true}));
    assert_eq!(fifth["ok"], false);
    assert!(
        fifth["error"].as_str().unwrap().contains("up to 4"),
        "{fifth}"
    );
    let listed = ui.call(json!({"id":22,"method":"list_notes"}));
    assert_eq!(
        listed["result"]["pinned"],
        json!([names[0], names[1], names[2], names[3]])
    );
    let c = cards(&listed);
    assert_eq!(
        (
            c["4"].clone(),
            c["3"].clone(),
            c["2"].clone(),
            c["1"].clone()
        ),
        (
            json!(names[0]),
            json!(names[1]),
            json!(names[2]),
            json!(names[3])
        )
    );

    // Another card can be added; it takes the next free place.
    let spot = json!({"x":1300,"y":1200,"width":240,"height":280});
    let added = ui.call(
        json!({"id":23,"method":"add_module","revision":3,"kind":"recent_note","placement":spot}),
    );
    assert_eq!(added["ok"], true, "{added}");
    assert!(
        added["result"]["modules"]
            .as_array()
            .unwrap()
            .iter()
            .any(|m| m["settings"]["slot"] == 5)
    );
    // It is now the rightmost card, so the first pin moves onto it.
    let c = cards(&ui.call(json!({"id":24,"method":"list_notes"})));
    assert_eq!(c["5"], names[0].as_str(), "{c}");
    let missing = ui.call(json!({"id":25,"method":"pin_note","note":"Nope.md","pinned":true}));
    assert_eq!(missing["ok"], false);
}

#[test]
fn cards_are_filled_once_with_recent_notes_when_upgrading() {
    // Notes from an older version and no remembered cards: filled with the newest notes
    // from the left once, then they stay.
    let dir = tempfile::tempdir().unwrap();
    let state = dir.path().join("state");
    std::fs::create_dir_all(state.join("notes")).unwrap();
    for (i, n) in ["Old.md", "Mid.md", "New.md"].iter().enumerate() {
        std::fs::write(state.join("notes").join(n), format!("{n}\n")).unwrap();
        if i < 2 {
            sleep(Duration::from_millis(1100)); // modification times are whole seconds
        }
    }
    for start in 0..2 {
        let socket = dir.path().join(format!("run{start}/puck.sock"));
        let mut child = Command::new(env!("CARGO_BIN_EXE_puck-service"))
            .args(["--state-dir", state.to_str().unwrap()])
            .args(["--socket", socket.to_str().unwrap()])
            .env_remove("UMBRIEL_SOCKET")
            .env_remove("WAYLAND_DISPLAY")
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        let mut tries = 0;
        while UnixStream::connect(&socket).is_err() && tries < 200 {
            sleep(Duration::from_millis(25));
            tries += 1;
        }
        let mut client = Client::connect(&socket);
        let c = cards(&client.call(json!({"id":1,"method":"list_notes"})));
        assert_eq!(
            c,
            json!({"0": "New.md", "1": "Mid.md", "2": "Old.md"}),
            "start {start}"
        );
        if start == 0 {
            // Editing the oldest note does not move it.
            let r = client.call(json!({"id":2,"method":"save_note","note":"Old.md","expected":"Old.md\n","text":"changed"}));
            assert_eq!(r["ok"], true, "{r}");
        }
        let _ = child.kill();
        let _ = child.wait();
    }
}

#[test]
fn removed_note_cards_are_not_added_again() {
    let dir = tempfile::tempdir().unwrap();
    let state = dir.path().join("state");
    let mut revision = 0;
    for start in 0..2 {
        let socket = dir.path().join(format!("run{start}/puck.sock"));
        let mut child = Command::new(env!("CARGO_BIN_EXE_puck-service"))
            .args(["--state-dir", state.to_str().unwrap()])
            .args(["--socket", socket.to_str().unwrap()])
            .env_remove("UMBRIEL_SOCKET")
            .env_remove("WAYLAND_DISPLAY")
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        let mut tries = 0;
        while UnixStream::connect(&socket).is_err() && tries < 200 {
            sleep(Duration::from_millis(25));
            tries += 1;
        }
        let mut client = Client::connect(&socket);
        let dashboard =
            client.call(json!({"id":1,"method":"snapshot"}))["result"]["dashboard"].clone();
        let card_tiles: Vec<Value> = dashboard["modules"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|m| m["kind"] == "recent_note" || m["kind"] == "notes")
            .cloned()
            .collect();
        if start == 0 {
            assert_eq!(card_tiles.len(), 1, "one Notes tile");
            revision = dashboard["revision"].as_u64().unwrap();
            for card in &card_tiles {
                let r = client.call(
                    json!({"id":2,"method":"remove","revision":revision,"module":card["id"]}),
                );
                assert_eq!(r["ok"], true, "{r}");
                revision += 1;
            }
            // The clipboard tile too: a removed tile is not forced back.
            let clip = dashboard["modules"]
                .as_array()
                .unwrap()
                .iter()
                .find(|m| m["kind"] == "clipboard")
                .cloned()
                .unwrap();
            let r = client
                .call(json!({"id":3,"method":"remove","revision":revision,"module":clip["id"]}));
            assert_eq!(r["ok"], true, "{r}");
            revision += 1;
        } else {
            assert!(card_tiles.is_empty(), "{dashboard}");
            assert!(
                !dashboard["modules"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .any(|m| m["kind"] == "clipboard")
            );
            assert_eq!(dashboard["revision"], revision);
        }
        let _ = child.kill();
        let _ = child.wait();
    }
}

#[test]
fn clock_widgets_are_small_free_and_may_repeat() {
    let daemon = start();
    let mut ui = Client::connect(&daemon.socket);
    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    let widgets = [
        "clock",
        "focus_timer",
        "now_playing",
        "notifications",
        "calendar",
    ];
    let clock = snapshot["result"]["modules"]
        .as_array()
        .unwrap()
        .iter()
        .find(|d| d["kind"] == "clock")
        .cloned()
        .unwrap();
    assert_eq!(clock["category"], "widget");
    assert!(
        snapshot["result"]["modules"]
            .as_array()
            .unwrap()
            .iter()
            .all(|d| (d["category"] == "widget") == widgets.contains(&d["kind"].as_str().unwrap()))
    );
    // Far smaller than any module may be, and more than one.
    let first = ui.call(
        json!({"id":2,"method":"add_module","revision":3,"kind":"clock",
                               "placement":{"x":800,"y":0,"width":160,"height":64}}),
    );
    assert_eq!(first["ok"], true, "{first}");
    let second = ui.call(
        json!({"id":3,"method":"add_module","revision":4,"kind":"clock",
                                "placement":{"x":800,"y":80,"width":80,"height":32}}),
    );
    assert_eq!(second["ok"], true, "{second}");
    // Too small, or on top of something, is refused.
    let tiny = ui.call(
        json!({"id":4,"method":"add_module","revision":5,"kind":"clock",
                              "placement":{"x":1000,"y":0,"width":60,"height":20}}),
    );
    assert_eq!(tiny["ok"], false);
    let over = ui.call(
        json!({"id":5,"method":"add_module","revision":5,"kind":"clock",
                              "placement":{"x":700,"y":0,"width":160,"height":64}}),
    );
    assert_eq!(over["ok"], false);
    assert!(
        over["error"].as_str().unwrap().contains("overlaps"),
        "{over}"
    );
    // A module still cannot be that small.
    let small_tile = ui.call(
        json!({"id":6,"method":"add_module","revision":5,"kind":"recent_note",
                                    "placement":{"x":1000,"y":0,"width":160,"height":64}}),
    );
    assert_eq!(small_tile["ok"], false);
    // A widget moves like anything else; nothing is created on disk for it.
    let id = second["result"]["modules"]
        .as_array()
        .unwrap()
        .last()
        .unwrap()["id"]
        .clone();
    let moved = ui.call(json!({"id":7,"method":"place","revision":5,"module":id,
                               "placement":{"x":1000,"y":8,"width":120,"height":48}}));
    assert_eq!(moved["ok"], true, "{moved}");
}

#[test]
fn arrange_moves_several_tiles_in_one_change() {
    let daemon = start();
    let mut ui = Client::connect(&daemon.socket);
    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    let modules = snapshot["result"]["dashboard"]["modules"]
        .as_array()
        .unwrap();
    let id_of = |kind: &str| modules.iter().find(|m| m["kind"] == kind).unwrap()["id"].clone();
    let (clipboard, toggles) = (id_of("clipboard"), id_of("system_toggles"));
    // Swapped: moved one at a time, the first move would overlap the other tile.
    let swapped = ui.call(json!({"id":2,"method":"arrange","revision":3,"placements":[
        {"module":clipboard,"placement":{"x":256,"y":732,"width":520,"height":440}},
        {"module":toggles,"placement":{"x":0,"y":732,"width":240,"height":600}}]}));
    assert_eq!(swapped["ok"], true, "{swapped}");
    assert_eq!(swapped["result"]["revision"], 4);
    // An arrangement that overlaps is refused as a whole; nothing moves.
    let refused = ui.call(json!({"id":3,"method":"arrange","revision":4,"placements":[
        {"module":clipboard,"placement":{"x":0,"y":732,"width":520,"height":440}}]}));
    assert_eq!(refused["ok"], false);
    assert!(
        refused["error"].as_str().unwrap().contains("overlaps"),
        "{refused}"
    );
    let after = ui.call(json!({"id":4,"method":"snapshot"}));
    assert_eq!(after["result"]["dashboard"]["revision"], 4);
}

// The user's own layout: places are kept with the tiles, survive the
// dashboard's own pixel moves, and `reset_layout` forgets them.
#[test]
fn own_layout_places_are_kept_checked_and_reset() {
    let daemon = start();
    let mut ui = Client::connect(&daemon.socket);
    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    let find = |reply: &Value, kind: &str| {
        let d = if reply["result"]["dashboard"].is_object() {
            &reply["result"]["dashboard"]
        } else {
            &reply["result"]
        };
        d["modules"]
            .as_array()
            .unwrap()
            .iter()
            .find(|m| m["kind"] == kind)
            .unwrap()
            .clone()
    };
    let toggles = find(&snapshot, "system_toggles");
    let place = json!({"left":0.0,"top":0.25,"right":0.123457,"bottom":1.0});
    let set = ui.call(json!({"id":2,"method":"arrange","revision":3,"placements":[
        {"module":toggles["id"],"placement":toggles["placement"],"place":place}]}));
    assert_eq!(set["ok"], true, "{set}");
    assert_eq!(find(&set, "system_toggles")["settings"]["place"], place);
    // Moving it in pixels only (another screen size) keeps its place.
    let moved = ui.call(json!({"id":3,"method":"arrange","revision":4,"placements":[
        {"module":toggles["id"],"placement":toggles["placement"]}]}));
    assert_eq!(find(&moved, "system_toggles")["settings"]["place"], place);
    // Places outside the screen or inside out are refused, and change nothing.
    for bad in [
        json!({"left":0.5,"top":0.0,"right":0.4,"bottom":1.0}),
        json!({"left":0.0,"top":0.0,"right":1.5,"bottom":1.0}),
    ] {
        let refused = ui.call(json!({"id":4,"method":"arrange","revision":5,"placements":[
            {"module":toggles["id"],"placement":toggles["placement"],"place":bad}]}));
        assert_eq!(refused["ok"], false, "{refused}");
    }
    let added = ui.call(
        json!({"id":5,"method":"add_module","revision":5,"kind":"clock",
        "placement":{"x":4000,"y":8,"width":120,"height":48},"place":place}),
    );
    assert_eq!(added["ok"], true, "{added}");
    assert_eq!(find(&added, "clock")["settings"]["place"], place);
    let reset = ui.call(json!({"id":6,"method":"reset_layout","revision":6}));
    assert_eq!(reset["ok"], true, "{reset}");
    for module in reset["result"]["modules"].as_array().unwrap() {
        assert!(module["settings"]["place"].is_null(), "{module}");
    }
}

#[test]
fn widget_state_is_kept_without_changing_the_layout() {
    let daemon = start();
    let mut ui = Client::connect(&daemon.socket);
    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    let dashboard = &snapshot["result"]["dashboard"];
    let modules = dashboard["modules"].as_array().unwrap();
    let id_of = |kind: &str| modules.iter().find(|m| m["kind"] == kind).unwrap()["id"].clone();
    let timer = id_of("focus_timer");
    assert!(modules.iter().any(|m| m["kind"] == "now_playing"));
    let empty = ui.call(json!({"id":2,"method":"widget_state","module":timer}));
    assert_eq!(empty["result"]["state"], json!({}), "{empty}");
    let state = json!({"version":1,"phase":"short_break","running":false,"remaining":300000.0});
    let saved = ui.call(json!({"id":3,"method":"save_widget_state","module":timer,"state":state}));
    assert_eq!(saved["ok"], true, "{saved}");
    let back = ui.call(json!({"id":4,"method":"widget_state","module":timer}));
    assert_eq!(back["result"]["state"], state);
    let after = ui.call(json!({"id":5,"method":"snapshot"}));
    assert_eq!(
        after["result"]["dashboard"]["revision"],
        dashboard["revision"]
    );
    // Only widgets keep a state.
    let toggles = id_of("system_toggles");
    let refused = ui.call(json!({"id":6,"method":"save_widget_state","module":toggles,"state":{}}));
    assert_eq!(refused["ok"], false);
}

#[test]
fn the_mini_browser_waits_for_a_desktop_adapter_and_says_so() {
    // A program that does not exist: nothing may start a real browser in this test.
    let daemon = start_with(&["--browser-command", "/nonexistent/chromium"]);
    let mut ui = Client::connect(&daemon.socket);
    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    let browser = &snapshot["result"]["browser"];
    assert_eq!(browser["enabled"], true, "{snapshot}");
    assert_eq!(browser["running"], false);
    let modules = snapshot["result"]["dashboard"]["modules"]
        .as_array()
        .unwrap();
    assert_eq!(
        modules
            .iter()
            .filter(|m| m["kind"] == "mini_browser")
            .count(),
        1
    );

    let area = json!({"x": 10, "y": 10, "width": 240, "height": 400});
    let dock = ui.call(json!({"id":2,"method":"browser_dock","area":area}));
    assert_eq!(dock["ok"], false);
    assert!(
        dock["error"]
            .as_str()
            .unwrap()
            .contains("--desktop umbriel"),
        "{dock}"
    );
    let hidden = ui.call(json!({"id":3,"method":"browser_dock","area":null}));
    assert_eq!(hidden["ok"], true, "nothing to hide: {hidden}");
    for (id, request) in [
        (4, json!({"method":"browser_go","address":"example.org"})),
        (5, json!({"method":"browser_back"})),
        (6, json!({"method":"browser_focus","page":true})),
    ] {
        let mut request = request;
        request["id"] = json!(id);
        let reply = ui.call(request);
        assert_eq!(reply["ok"], false, "{reply}");
        assert!(
            reply["error"].as_str().unwrap().contains("not open"),
            "{reply}"
        );
    }
    let unknown = ui.call(json!({"id":7,"method":"browser_go","address":"x","extra":1}));
    assert_eq!(unknown["ok"], false);

    let off = start_with(&["--browser", "off"]);
    let mut ui = Client::connect(&off.socket);
    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    assert_eq!(snapshot["result"]["browser"]["enabled"], false);
    assert!(
        snapshot["result"]["browser"]["problem"]
            .as_str()
            .unwrap()
            .contains("--browser off")
    );
}

impl Client {
    /// The reply to request `id`, skipping events that arrive first.
    fn reply_to(&mut self, request: Value) -> Value {
        let id = request["id"].clone();
        writeln!(self.writer, "{request}").unwrap();
        loop {
            let message = self.next();
            if message.get("event").is_none() && message["id"] == id {
                return message;
            }
        }
    }
    /// The next event of a kind, skipping others.
    fn event(&mut self, kind: &str) -> Value {
        loop {
            let message = self.next();
            if message["event"] == kind {
                return message;
            }
        }
    }
}

#[test]
fn todo_and_shelf_changes_reach_every_client() {
    let daemon = start();
    let mut ui = Client::connect(&daemon.socket);
    let mut other = Client::connect(&daemon.socket);
    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    assert_eq!(snapshot["result"]["todo"]["items"], json!([]));
    assert_eq!(snapshot["result"]["shelf"]["items"], json!([]));
    let added = ui.call(json!({"id":2,"method":"todo_add","text":"Buy stamps"}));
    assert_eq!(added["result"]["items"][0]["text"], "Buy stamps", "{added}");
    let heard = other.next();
    assert_eq!(heard["event"], "todo");
    assert_eq!(heard["todo"]["items"][0]["done"], false);
    let done =
        ui.call(json!({"id":3,"method":"todo_done","index":0,"done":true,"expected":"Buy stamps"}));
    assert_eq!(done["result"]["items"][0]["done"], true, "{done}");
    let stale = ui.call(json!({"id":4,"method":"todo_delete","index":0,"expected":"Other"}));
    assert_eq!(stale["ok"], false);
    other.next();
    let file = daemon._dir.path().join("a file.txt");
    std::fs::write(&file, b"x").unwrap();
    let shelved = ui.call(json!({"id":5,"method":"shelf_add","files":[format!("file://{}", file.display()).replace(' ', "%20")]}));
    assert_eq!(shelved["result"]["added"], 1, "{shelved}");
    let item = shelved["result"]["items"][0].clone();
    assert_eq!(item["name"], "a file.txt");
    assert_eq!(other.next()["event"], "shelf");
    let removed = ui.call(json!({"id":6,"method":"shelf_remove","item":item["id"]}));
    assert_eq!(removed["result"]["items"], json!([]));
    assert!(file.exists(), "taking it off the shelf leaves the file");
    // Off unless asked for: said plainly.
    let off = ui.call(json!({"id":7,"method":"notifications_list"}));
    assert_eq!(off["result"]["enabled"], false);
    let off = ui.call(json!({"id":8,"method":"calendar_add","address":"https://x/y.ics"}));
    assert_eq!(off["ok"], false);
}

#[test]
fn calendars_are_added_by_address_and_their_events_listed() {
    let dir = tempfile::tempdir().unwrap();
    let config = dir.path().join("calendars.json");
    let ics = dir.path().join("cal.ics");
    // An event an hour from now, written in UTC.
    let start = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64
        + 3600;
    let stamp = |t: i64| {
        let c = puck_calendar::time::Civil::from_seconds(t);
        format!(
            "{:04}{:02}{:02}T{:02}{:02}{:02}Z",
            c.year, c.month, c.day, c.hour, c.minute, c.second
        )
    };
    std::fs::write(
        &ics,
        format!(
            "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nSUMMARY:Dentist\nDTSTART:{}\nDTEND:{}\nEND:VEVENT\nEND:VCALENDAR\n",
            stamp(start),
            stamp(start + 1800)
        ),
    )
    .unwrap();
    let daemon = start_with(&[
        "--calendar",
        "on",
        "--calendar-config",
        config.to_str().unwrap(),
    ]);
    let mut ui = Client::connect(&daemon.socket);
    let status = ui.reply_to(json!({"id":1,"method":"calendar_status"}));
    assert_eq!(status["result"]["enabled"], true, "{status}");
    let added = ui.reply_to(
        json!({"id":2,"method":"calendar_add","address":ics.to_str().unwrap(),"name":"Home"}),
    );
    assert_eq!(added["ok"], true, "{added}");
    // Fetched in the background; the event arrives as a `calendar` event.
    let mut events = Value::Null;
    for _ in 0..20 {
        let heard = ui.event("calendar");
        if heard["calendar"]["events"]
            .as_array()
            .is_some_and(|e| !e.is_empty())
        {
            events = heard["calendar"]["events"].clone();
            break;
        }
    }
    assert_eq!(events[0]["title"], "Dentist", "{events}");
    assert_eq!(events[0]["calendar"], "Home");
    assert_eq!(events[0]["start"], start);
    let status = ui.reply_to(json!({"id":3,"method":"calendar_status"}));
    assert_eq!(status["result"]["calendars"][0]["site"], "cal.ics");
    assert!(
        !status.to_string().contains(dir.path().to_str().unwrap()),
        "address kept private"
    );
    let bad = ui.reply_to(json!({"id":4,"method":"calendar_add","address":"ftp://x"}));
    assert_eq!(bad["ok"], false);
    let removed = ui.reply_to(json!({"id":5,"method":"calendar_remove","index":0}));
    assert_eq!(removed["ok"], true, "{removed}");
    assert!(std::fs::read_to_string(&config).unwrap().contains("[]"));
}

#[test]
fn a_note_keeps_the_title_given_to_it_until_cleared() {
    let daemon = start();
    let mut ui = Client::connect(&daemon.socket);
    let made = ui.call(json!({"id":1,"method":"create_note", "text":"Shopping\nmilk"}));
    let name = made["result"]["note"]
        .as_str()
        .unwrap_or_else(|| panic!("{made}"))
        .to_string();
    let titled = ui
        .call(json!({"id":2,"method":"title_note", "note": name, "title": "  Weekend   errands "}));
    assert_eq!(titled["result"]["title"], "Weekend errands", "{titled}");
    // Editing the note does not change the title given to it.
    let saved = ui.call(json!({"id":3,"method":"save_note", "note": name, "expected": "Shopping\nmilk", "text": "Groceries\nmilk"}));
    assert_eq!(saved["result"]["saved"], true, "{saved}");
    let listed = ui.call(json!({"id":4,"method":"list_notes"}));
    let note = listed["result"]["notes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|n| n["name"] == name.as_str())
        .unwrap()
        .clone();
    assert_eq!(note["title"], "Weekend errands", "{listed}");
    assert_eq!(note["preview"], "Groceries", "{listed}");
    // An empty title lets it follow its first line again.
    let cleared = ui.call(json!({"id":5,"method":"title_note", "note": name, "title": " "}));
    assert!(cleared["result"]["title"].is_null(), "{cleared}");
    let listed = ui.call(json!({"id":6,"method":"list_notes"}));
    assert!(
        listed["result"]["notes"]
            .as_array()
            .unwrap()
            .iter()
            .any(|n| n["name"] == name.as_str() && n["title"].is_null()),
        "{listed}"
    );
    let long = "x".repeat(81);
    let refused = ui.call(json!({"id":7,"method":"title_note", "note": name, "title": long}));
    assert_eq!(refused["ok"], false, "{refused}");
    let missing = ui.call(json!({"id":8,"method":"title_note", "note":"nope.md","title":"x"}));
    assert_eq!(missing["ok"], false, "{missing}");
}

/// A Notes tile is added with a number of stickies, which can be changed.
#[test]
fn notes_tile_added_with_a_count_which_can_change() {
    let daemon = start();
    let mut ui = Client::connect(&daemon.socket);
    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    let revision = snapshot["result"]["dashboard"]["revision"]
        .as_u64()
        .unwrap();
    let added = ui.call(
        json!({"id":2,"method":"add_module","revision":revision,"kind":"notes",
        "count":2,"placement":{"x":0,"y":3000,"width":500,"height":280}}),
    );
    assert_eq!(added["ok"], true, "{added}");
    let tile = added["result"]["modules"]
        .as_array()
        .unwrap()
        .iter()
        .rfind(|m| m["kind"] == "notes")
        .unwrap()
        .clone();
    // The first Notes tile holds 0 to 4; this one takes the next free places.
    assert_eq!(tile["settings"]["slots"], json!([5, 6]), "{tile}");
    let changed = ui.call(
        json!({"id":3,"method":"set_notes_count","revision":revision + 1,
        "module":tile["id"],"count":4}),
    );
    assert_eq!(changed["ok"], true, "{changed}");
    let tile = changed["result"]["modules"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == tile["id"])
        .unwrap()
        .clone();
    assert_eq!(tile["settings"]["slots"], json!([5, 6, 7, 8]));
    let refused = ui.call(
        json!({"id":4,"method":"set_notes_count","revision":revision + 2,
        "module":tile["id"],"count":20}),
    );
    assert_eq!(refused["ok"], false, "{refused}");
    // A new note goes on the leftmost empty sticky.
    let free = ui.call(json!({"id":5,"method":"free_card"}));
    assert_eq!(free["result"]["slot"], 0, "{free}");
}

/// With the parked-windows area removed, the park key parks nothing and says why,
/// without touching Umbriel (the socket given here does not exist).
#[test]
fn park_key_refuses_without_a_parked_area() {
    let daemon = start();
    let mut ui = Client::connect(&daemon.socket);
    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    let dashboard = &snapshot["result"]["dashboard"];
    let area = dashboard["modules"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["kind"] == "parked_windows")
        .unwrap()
        .clone();
    let removed = ui.call(
        json!({"id":2,"method":"remove","revision":dashboard["revision"],
        "module":area["id"]}),
    );
    assert_eq!(removed["ok"], true, "{removed}");
    let out = Command::new(env!("CARGO_BIN_EXE_puckctl"))
        .args(["--socket", daemon.socket.to_str().unwrap()])
        .args([
            "park",
            "--json",
            "--no-notify",
            "--umbriel-socket",
            "/nonexistent/umbriel.sock",
        ])
        .output()
        .unwrap();
    let report: Value = serde_json::from_slice(&out.stdout).unwrap();
    assert_eq!(report["parked"], false, "{report}");
    assert!(
        report["reason"]
            .as_str()
            .unwrap()
            .contains("no Parked windows area"),
        "{report}"
    );
}

/// A tile's own options are checked for its module, kept, and cleared with `{}`.
#[test]
fn tile_options_are_checked_kept_and_cleared() {
    let daemon = start();
    let mut ui = Client::connect(&daemon.socket);
    let snapshot = ui.call(json!({"id":1,"method":"snapshot"}));
    let dashboard = &snapshot["result"]["dashboard"];
    let mut revision = dashboard["revision"].as_u64().unwrap();
    let id_of = |kind: &str| {
        dashboard["modules"]
            .as_array()
            .unwrap()
            .iter()
            .find(|m| m["kind"] == kind)
            .unwrap()["id"]
            .clone()
    };
    let (timer, toggles, monitor) = (
        id_of("focus_timer"),
        id_of("system_toggles"),
        id_of("system_monitor"),
    );
    let set = ui.call(
        json!({"id":2,"method":"set_options","revision":revision,"module":timer,
        "options":{"focus_minutes":50,"short_break_minutes":10}}),
    );
    assert_eq!(set["ok"], true, "{set}");
    revision += 1;
    let kept = set["result"]["modules"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == timer)
        .unwrap()["settings"]["options"]
        .clone();
    assert_eq!(kept, json!({"focus_minutes":50,"short_break_minutes":10}));
    for (module, options) in [
        (&timer, json!({"focus_minutes":0})),
        (&timer, json!({"colour":"red"})),
        (&toggles, json!({"hidden":["wifi","wifi"]})),
        (
            &toggles,
            json!({"hidden":["wifi","bluetooth","brightness","audio","night_light","dnd",
                                    "power_profile","caffeine","power"]}),
        ),
        (&monitor, json!({"gauges":["cpu","gpu"]})),
    ] {
        let refused = ui.call(json!({"id":3,"method":"set_options","revision":revision,
            "module":module,"options":options}));
        assert_eq!(refused["ok"], false, "{options}: {refused}");
    }
    let fine = ui.call(
        json!({"id":4,"method":"set_options","revision":revision,"module":monitor,
        "options":{"gauges":["memory","cpu"],"network":false}}),
    );
    assert_eq!(fine["ok"], true, "{fine}");
    revision += 1;
    let cleared = ui.call(
        json!({"id":5,"method":"set_options","revision":revision,"module":timer,
        "options":{}}),
    );
    assert_eq!(cleared["ok"], true, "{cleared}");
    let timer_now = cleared["result"]["modules"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == timer)
        .unwrap()
        .clone();
    assert!(
        timer_now["settings"].get("options").is_none(),
        "{timer_now}"
    );
}

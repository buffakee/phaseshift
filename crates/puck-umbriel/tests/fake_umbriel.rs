//! The Umbriel adapter against a pretend Umbriel socket (`fake-umbriel`). These
//! check Puck's own logic; `headless_umbriel.py` checks it against real Umbriel.
use fake_umbriel::{FakeUmbriel, World};
use puck_core::desktop::{DesktopBackend, DesktopStatus};
use puck_umbriel::{Config, Park, UmbrielBackend, model::Names, park_focused};
use std::{
    path::Path,
    sync::{Arc, Mutex},
    thread::sleep,
    time::{Duration, Instant},
};

type Seen = Arc<Mutex<Vec<DesktopStatus>>>;

fn backend(socket: &Path) -> (UmbrielBackend, Seen) {
    let seen: Seen = Arc::default();
    let log = Arc::clone(&seen);
    let mut config = Config::new(socket.to_path_buf());
    config.retry = Duration::from_millis(50);
    config.confirm_timeout = Duration::from_millis(500);
    let backend = UmbrielBackend::start(
        config,
        Box::new(move |s| log.lock().unwrap().push(s.clone())),
    );
    (backend, seen)
}

fn wait_until(what: &str, mut check: impl FnMut() -> bool) {
    let deadline = Instant::now() + Duration::from_secs(5);
    while !check() {
        assert!(Instant::now() < deadline, "timed out waiting for: {what}");
        sleep(Duration::from_millis(10));
    }
}

fn parked_ids(b: &UmbrielBackend) -> Vec<String> {
    b.status().parked.into_iter().map(|p| p.id).collect()
}

/// A work window on A:1, an ordinary-scratchpad window, two parked windows, and
/// the (hidden) dashboard.
fn desktop() -> World {
    let mut world = World::two_monitors();
    world.add_window("work", "", "A:1", "A");
    world.add_window("mine", "ordinary", "", "A");
    world.add_window("p1", "puck-parked", "", "A");
    world.add_window("p2", "puck-parked", "", "A");
    world.add_window("dash", "puck", "", "A");
    world
}

#[test]
fn follows_parking_and_ignores_the_ordinary_scratchpad() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    let fake = FakeUmbriel::start(&socket, desktop());
    let (b, seen) = backend(&socket);
    wait_until("connected", || b.status().connected);
    assert_eq!(parked_ids(&b), ["p1", "p2"]);
    assert_eq!(b.capabilities().backend, "umbriel");

    // Parking another window (what the Umbriel keybinding does) is noticed.
    fake.change(|w| w.window_mut("work").unwrap()["scratchpad"] = "puck-parked".into());
    wait_until("third parked", || parked_ids(&b).len() == 3);
    assert_eq!(parked_ids(&b), ["p1", "p2", "work"]);
    // A parked application quitting removes it.
    fake.change(|w| w.remove_window("p1"));
    wait_until("p1 gone", || parked_ids(&b) == ["p2", "work"]);
    // Each change was announced once; nothing is announced for no change.
    let count = seen.lock().unwrap().len();
    fake.change(|_| {});
    sleep(Duration::from_millis(100));
    assert_eq!(seen.lock().unwrap().len(), count);
    assert!(
        seen.lock()
            .unwrap()
            .iter()
            .all(|s| s.parked.iter().all(|p| p.id != "mine"))
    );
}

#[test]
fn retrieves_to_the_summoning_workspace_by_stable_id() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    let mut world = desktop();
    // Summon from A:2, which is position 2 for now.
    world.workspaces[0]["active"] = false.into();
    world.workspaces[1]["active"] = true.into();
    world.outputs[0]["active_workspace"] = "A:2".into();
    let fake = FakeUmbriel::start(&socket, world);
    let (b, _) = backend(&socket);
    wait_until("connected", || b.status().connected);

    fake.change(|w| w.set_pad_visible("puck", "A", true));
    wait_until("dashboard up", || b.status().dashboard_visible);
    assert_eq!(b.status().origin.unwrap().id, "A:2");
    // Workspace A:1 disappears: A:2 becomes position 1. The stable id still finds it.
    fake.change(|w| w.remove_workspace("A:1"));
    wait_until("renumbered", || fake.world().workspaces[0]["index"] == 1);
    sleep(Duration::from_millis(50));

    let retrieved = b.retrieve("p2").unwrap();
    assert_eq!(
        (retrieved.workspace.id.as_str(), retrieved.to_origin),
        ("A:2", true)
    );
    let world = fake.world();
    let p2 = world.window("p2").unwrap();
    assert_eq!(
        (p2["scratchpad"].as_str(), p2["workspace"].as_str()),
        (Some(""), Some("A:2"))
    );
    // Focus first, then move by the *current* position number plus monitor.
    let actions: Vec<_> = world
        .actions
        .iter()
        .map(|a| a["action"].as_str().unwrap())
        .collect();
    assert_eq!(actions, ["window-focus", "window-move-to-workspace"]);
    assert_eq!(world.actions[1]["workspace"], 1);
    assert_eq!(world.actions[1]["output"], "A");
    // Revealing the parked pad replaced the dashboard, so it is hidden now.
    assert!(!b.status().dashboard_visible);
    assert_eq!(parked_ids(&b), ["p1"]);
}

#[test]
fn without_the_dashboard_retrieval_goes_to_the_focused_workspace() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    let _fake = FakeUmbriel::start(&socket, desktop());
    let (b, _) = backend(&socket);
    wait_until("connected", || b.status().connected);
    let retrieved = b.retrieve("p1").unwrap();
    assert_eq!(
        (retrieved.workspace.id.as_str(), retrieved.to_origin),
        ("A:1", false)
    );
}

#[test]
fn refuses_what_is_not_parked_and_reports_failed_steps() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    let fake = FakeUmbriel::start(&socket, desktop());
    let (b, _) = backend(&socket);
    wait_until("connected", || b.status().connected);

    // Not parked: nothing is sent to Umbriel at all.
    for id in ["work", "mine", "dash", "nonexistent"] {
        assert!(
            b.retrieve(id)
                .unwrap_err()
                .to_string()
                .contains("not parked")
        );
    }
    assert!(fake.world().actions.is_empty());

    // Umbriel refuses the focus step.
    fake.change(|w| {
        w.refuse.insert("window-focus".into(), "nope".into());
    });
    assert!(
        b.retrieve("p1")
            .unwrap_err()
            .to_string()
            .contains("could not reveal")
    );

    // Focus went elsewhere after revealing: the move is not attempted.
    fake.change(|w| {
        w.refuse.clear();
        w.steal_focus = Some("work".into());
    });
    let err = b.retrieve("p1").unwrap_err().to_string();
    assert!(err.contains("did not take keyboard focus"), "{err}");
    assert!(
        fake.world()
            .actions
            .iter()
            .all(|a| a["action"] != "window-move-to-workspace")
    );

    // The move is refused.
    fake.change(|w| {
        w.steal_focus = None;
        w.refuse
            .insert("window-move-to-workspace".into(), "no".into());
    });
    assert!(
        b.retrieve("p1")
            .unwrap_err()
            .to_string()
            .contains("still parked")
    );

    // The move is accepted but never happens: unconfirmed, still listed as parked.
    fake.change(|w| {
        w.refuse.clear();
        w.ignore_moves = true;
    });
    assert!(
        b.retrieve("p1")
            .unwrap_err()
            .to_string()
            .contains("did not report")
    );
    assert!(parked_ids(&b).contains(&"p1".to_string()));
}

#[test]
fn reconnects_after_umbriel_restarts_and_forgets_old_windows() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    let fake = FakeUmbriel::start(&socket, desktop());
    let (b, seen) = backend(&socket);
    wait_until("connected", || b.status().connected);
    fake.stop();
    wait_until("disconnected", || !b.status().connected);
    assert!(
        b.status().parked.is_empty(),
        "nothing is claimed while disconnected"
    );
    assert!(
        b.retrieve("p1")
            .unwrap_err()
            .to_string()
            .contains("not connected")
    );
    assert!(seen.lock().unwrap().last().is_some_and(|s| !s.connected));

    // A new session: window ids from the old one are gone.
    let mut world = World::two_monitors();
    world.add_window("fresh", "puck-parked", "", "A");
    let _fake = FakeUmbriel::start(&socket, world);
    wait_until("reconnected", || b.status().connected);
    assert_eq!(parked_ids(&b), ["fresh"]);
}

#[test]
fn starts_before_umbriel_and_stops_cleanly() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    let (b, _) = backend(&socket);
    sleep(Duration::from_millis(120));
    assert!(!b.status().connected);
    let fake = FakeUmbriel::start(&socket, desktop());
    wait_until("connected late", || b.status().connected);
    let started = Instant::now();
    drop(b);
    assert!(
        started.elapsed() < Duration::from_secs(1),
        "drop must not hang"
    );
    wait_until("subscription closed", || {
        fake.change(|_| {}); // a write to a closed connection drops it
        fake.subscribers() == 0
    });
}

/// Three parked windows on a dynamic desktop: focus on A:1, A:2 is A's empty last
/// workspace (the "new" one), B:1 is B's.
fn parked_desktop() -> World {
    let mut world = World::two_monitors();
    world.dynamic = true;
    world.add_window("work", "", "A:1", "A");
    world.add_window("mine", "ordinary", "", "A");
    for id in ["p1", "p2", "p3"] {
        world.add_window(id, "puck-parked", "", "A");
    }
    world
}

#[test]
fn recover_all_brings_every_parked_window_to_a_new_workspace() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    let fake = FakeUmbriel::start(&socket, parked_desktop());
    let (b, _) = backend(&socket);
    wait_until("connected", || b.status().connected);

    let recovery = b.recover_all().unwrap();
    let back: Vec<_> = recovery
        .recovered
        .iter()
        .map(|w| w.window.as_str())
        .collect();
    assert_eq!(back, ["p1", "p2", "p3"], "{recovery:?}");
    assert!(recovery.failed.is_empty());
    assert!(recovery.new_workspace && recovery.note.is_none());
    assert_eq!(recovery.workspace.as_ref().unwrap().id, "A:2");
    let world = fake.world();
    for id in ["p1", "p2", "p3"] {
        let w = world.window(id).unwrap();
        assert_eq!(
            (w["scratchpad"].as_str(), w["workspace"].as_str()),
            (Some(""), Some("A:2"))
        );
    }
    // Untouched: the work window, the ordinary scratchpad, and Umbriel added a spare.
    assert_eq!(world.window("work").unwrap()["workspace"], "A:1");
    assert_eq!(world.window("mine").unwrap()["scratchpad"], "ordinary");
    assert!(world.workspaces.iter().any(|w| w["id"] == "A:new3"));
    // The same confirmed steps as `retrieve`, once per window, all to A:2 by its
    // current position (2) on monitor A, even after Umbriel added a workspace.
    let moves: Vec<_> = world
        .actions
        .iter()
        .filter(|a| a["action"] == "window-move-to-workspace")
        .map(|a| {
            (
                a["workspace"].as_u64().unwrap(),
                a["output"].as_str().unwrap(),
            )
        })
        .collect();
    assert_eq!(moves, [(2, "A"), (2, "A"), (2, "A")]);
    assert!(parked_ids(&b).is_empty());

    // Nothing parked: success with nothing to report, and no compositor action.
    let before = fake.world().actions.len();
    let empty = b.recover_all().unwrap();
    assert!(empty.recovered.is_empty() && empty.failed.is_empty() && empty.workspace.is_none());
    assert_eq!(fake.world().actions.len(), before);
}

#[test]
fn recover_all_names_failures_and_leaves_them_parked() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    let fake = FakeUmbriel::start(&socket, parked_desktop());
    let (b, _) = backend(&socket);
    wait_until("connected", || b.status().connected);

    // Umbriel refuses to focus p2: it stays parked and is named; the others come back.
    fake.change(|w| w.refuse_focus_of = Some("p2".into()));
    let recovery = b.recover_all().unwrap();
    let back: Vec<_> = recovery
        .recovered
        .iter()
        .map(|w| w.window.as_str())
        .collect();
    assert_eq!(back, ["p1", "p3"]);
    assert_eq!(recovery.failed.len(), 1);
    let failed = &recovery.failed[0];
    assert_eq!(
        (failed.window.as_str(), failed.title.as_str()),
        ("p2", "p2")
    );
    assert!(
        failed
            .error
            .as_deref()
            .unwrap()
            .contains("could not reveal")
    );
    assert_eq!(parked_ids(&b), ["p2"], "the failure stays parked");
    assert_eq!(
        fake.world().window("p2").unwrap()["scratchpad"],
        "puck-parked"
    );

    // An accepted but unconfirmed move is a failure too, named, still parked.
    fake.change(|w| {
        w.refuse_focus_of = None;
        w.ignore_moves = true;
    });
    let recovery = b.recover_all().unwrap();
    assert!(recovery.recovered.is_empty());
    assert!(
        recovery.failed[0]
            .error
            .as_deref()
            .unwrap()
            .contains("did not report")
    );
    assert_eq!(parked_ids(&b), ["p2"]);

    // Once Umbriel cooperates, it comes back to the same new workspace as the others.
    fake.change(|w| w.ignore_moves = false);
    let recovery = b.recover_all().unwrap();
    assert_eq!(recovery.recovered.len(), 1);
    assert!(parked_ids(&b).is_empty());

    // Lost Umbriel: refused outright, nothing claimed.
    fake.stop();
    wait_until("disconnected", || !b.status().connected);
    assert!(
        b.recover_all()
            .unwrap_err()
            .to_string()
            .contains("not connected")
    );
}

#[test]
fn recover_all_on_a_fixed_workspace_list_uses_the_current_workspace_and_says_so() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    let mut world = parked_desktop();
    world.dynamic = false;
    world
        .config
        .insert("output.\"A\".workspaces".into(), serde_json::json!(2));
    let fake = FakeUmbriel::start(&socket, world);
    let (b, _) = backend(&socket);
    wait_until("connected", || b.status().connected);

    let recovery = b.recover_all().unwrap();
    assert_eq!(recovery.recovered.len(), 3);
    assert!(!recovery.new_workspace);
    assert_eq!(recovery.workspace.unwrap().id, "A:1");
    assert!(recovery.note.unwrap().contains("fixed list"));
    assert_eq!(fake.world().window("p3").unwrap()["workspace"], "A:1");
}

// The park shortcut: `park_focused` refuses while the dashboard has
// focus and otherwise parks the focused window, without needing the backend.

#[test]
fn park_parks_the_focused_ordinary_window() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    let mut world = desktop();
    world.focused = Some("work".into());
    let fake = FakeUmbriel::start(&socket, world);
    let outcome = park_focused(&socket, &Names::default()).unwrap();
    assert!(
        matches!(&outcome, Park::Parked(w) if w.id == "work"),
        "{outcome:?}"
    );
    let world = fake.world();
    assert_eq!(world.window("work").unwrap()["scratchpad"], "puck-parked");
    let last = world.actions.last().unwrap();
    assert_eq!(last["action"], "window-move-to-scratchpad");
    assert_eq!(last["scratchpad"], "puck-parked");
}

#[test]
fn park_refuses_while_the_dashboard_has_focus() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    let mut world = desktop();
    world.set_pad_visible("puck", "A", true);
    world.focused = Some("dash".into());
    let fake = FakeUmbriel::start(&socket, world);
    let outcome = park_focused(&socket, &Names::default()).unwrap();
    assert!(
        matches!(&outcome, Park::NotParked(r) if r.contains("Puck is showing")),
        "{outcome:?}"
    );
    let world = fake.world();
    assert!(
        world.actions.is_empty(),
        "no action may be sent: {:?}",
        world.actions
    );
    assert_eq!(world.window("work").unwrap()["scratchpad"], "");
    assert_eq!(world.window("dash").unwrap()["scratchpad"], "puck");
}

#[test]
fn park_does_nothing_without_focus_or_for_a_parked_window() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    let fake = FakeUmbriel::start(&socket, desktop()); // nothing focused
    let outcome = park_focused(&socket, &Names::default()).unwrap();
    assert!(
        matches!(&outcome, Park::NotParked(r) if r.contains("no window")),
        "{outcome:?}"
    );
    fake.change(|w| w.focused = Some("p1".into()));
    let outcome = park_focused(&socket, &Names::default()).unwrap();
    assert!(
        matches!(&outcome, Park::NotParked(r) if r.contains("already parked")),
        "{outcome:?}"
    );
    assert!(fake.world().actions.is_empty());
}

#[test]
fn park_reports_umbriel_unreachable_or_refusing() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    assert!(park_focused(&socket, &Names::default()).is_err());
    let mut world = desktop();
    world.focused = Some("work".into());
    world.refuse.insert(
        "window-move-to-scratchpad".into(),
        "refused by the test".into(),
    );
    let fake = FakeUmbriel::start(&socket, world);
    let error = park_focused(&socket, &Names::default())
        .unwrap_err()
        .to_string();
    assert!(error.contains("did not park"), "{error}");
    assert_eq!(fake.world().window("work").unwrap()["scratchpad"], "");
}

#[test]
fn the_mini_browser_is_found_by_process_and_takes_or_gives_the_keyboard() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("umbriel.sock");
    let mut world = desktop();
    // Chromium's app window, already with PhaseShift, listed before the dashboard.
    world.add_window("web", "puck", "", "A");
    let web = world.windows.pop().unwrap();
    world.windows.insert(0, web);
    let w = world.window_mut("web").unwrap();
    w["pid"] = serde_json::json!(777);
    w["app_id"] = serde_json::json!("chrome-example.org__-Default");
    world.set_pad_visible("puck", "A", true);
    world.focused = Some("web".into());
    let fake = FakeUmbriel::start(&socket, world);
    let (b, _) = backend(&socket);
    wait_until("connected", || b.status().connected);
    assert!(
        b.status().dashboard_visible,
        "the dashboard, not the browser, counts"
    );
    assert!(
        b.status().browser.is_none(),
        "not Puck's until it is docked"
    );

    // Asked to keep it out of sight: PhaseShift is brought forward over it.
    let done = b.dock_browser(None, 777).unwrap();
    assert_eq!(done.window.as_deref(), Some("web"));
    assert!(done.covered);
    let status = b.status();
    let browser = status
        .browser
        .expect("reported once Puck knows its process");
    assert_eq!((browser.id.as_str(), browser.docked), ("web", true));
    assert_eq!(fake.world().focused.as_deref(), Some("dash"));

    // The page gets the keyboard; then PhaseShift does (its URL bar is open).
    b.focus_browser(777, true).unwrap();
    assert_eq!(fake.world().focused.as_deref(), Some("web"));
    b.focus_browser(777, false).unwrap();
    assert_eq!(fake.world().focused.as_deref(), Some("dash"));
    let error = b.focus_browser(778, true).unwrap_err().to_string();
    assert!(error.contains("not showing"), "{error}");
}

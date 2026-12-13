//! The Mini browser's control logic against a stand-in Chromium (`fake_chromium.py`,
//! which speaks the DevTools pipe protocol but is not a browser). The real Chromium
//! is checked in the headless host check and
use puck_browser::{Browser, Config};
use serde_json::Value;
use std::{
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    thread,
    time::{Duration, Instant},
};

fn fake() -> String {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fake_chromium.py");
    path.to_string_lossy().into_owned()
}

fn wait_until(what: &str, mut ok: impl FnMut() -> bool) {
    let deadline = Instant::now() + Duration::from_secs(10);
    while !ok() {
        assert!(Instant::now() < deadline, "timed out waiting for {what}");
        thread::sleep(Duration::from_millis(20));
    }
}

fn args(dir: &Path) -> Vec<String> {
    let text = std::fs::read_to_string(dir.join("profile/fake-args.json")).unwrap();
    serde_json::from_str(&text).unwrap()
}

#[test]
fn starts_steers_and_remembers_the_page() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("browser");
    let heard: Arc<Mutex<Vec<Value>>> = Arc::default();
    let browser = {
        let heard = Arc::clone(&heard);
        Browser::new(Config::new(fake(), dir.clone()), move |status: &Value| {
            heard.lock().unwrap().push(status.clone())
        })
        .unwrap()
    };
    let status = browser.status();
    assert_eq!(status["enabled"], true);
    assert_eq!(status["running"], false, "nothing runs until asked");
    assert!(browser.pid().is_none());

    let pid = browser.ensure_running().unwrap();
    assert_eq!(browser.ensure_running().unwrap(), pid, "started once");
    let started = args(&dir);
    let profile = format!("--user-data-dir={}", dir.join("profile").display());
    // An empty start opens Puck's own empty page: Chromium makes an app window only
    // for a web or file address.
    let empty = format!(
        "--app=file://{}",
        dir.join("puck-empty-page.html").display()
    );
    assert!(dir.join("puck-empty-page.html").exists());
    for wanted in [
        profile.as_str(),
        empty.as_str(),
        "--ozone-platform=wayland",
        "--profile-directory=PuckMiniBrowser",
        "--remote-debugging-pipe",
        "--no-first-run",
    ] {
        assert!(
            started.iter().any(|a| a == wanted),
            "{wanted} missing from {started:?}"
        );
    }

    // The page helper's reports: pointer on the page, then Alt held there.
    wait_until("the Alt report", || browser.status()["bar_requests"] == 1);

    // Both page scripts go into Puck's own world: the helper and WhatsApp's narrow
    // layout, which only acts on web.whatsapp.com.
    let scripts: Vec<Value> = serde_json::from_str(
        &std::fs::read_to_string(dir.join("profile/fake-scripts.json")).unwrap(),
    )
    .unwrap();
    assert_eq!(scripts.len(), 2, "{scripts:?}");
    assert!(scripts.iter().all(|s| s["world"] == "puck"));
    assert!(scripts[0]["source"].as_str().unwrap().contains("puckTell"));
    let whatsapp = scripts[1]["source"].as_str().unwrap();
    assert!(whatsapp.contains(r#"location.hostname !== "web.whatsapp.com""#));
    let status = browser.status();
    assert_eq!(status["pointer_on_page"], true);
    assert_eq!(status["running"], true);
    assert_eq!(status["pid"], pid);
    assert_eq!(
        status["address"],
        Value::Null,
        "an empty page has no address"
    );

    // Typed text: a site name gets https://, and the page is remembered.
    let reply = browser.go("example.org").unwrap();
    assert_eq!(reply["address"], "https://example.org");
    wait_until("the new address", || {
        browser.status()["address"] == "https://example.org"
    });
    assert_eq!(browser.status()["title"], "Title of https://example.org");
    let saved = std::fs::read_to_string(dir.join("browser.json")).unwrap();
    assert!(saved.contains("https://example.org"));

    // A page that cannot load is reported, so the dashboard can show its bar.
    let reply = browser.go("https://fail.test/").unwrap();
    assert_eq!(reply["error"], "net::ERR_NAME_NOT_RESOLVED");
    wait_until("the failure", || browser.status()["failed"] == true);
    browser.go("weather").unwrap();
    wait_until("a search", || {
        browser.status()["address"] == "https://duckduckgo.com/?q=weather"
    });
    assert_eq!(browser.status()["failed"], false);
    assert!(browser.go("   ").is_err(), "nothing typed");

    // Back and forward through the history.
    assert_eq!(browser.back().unwrap()["moved"], true);
    wait_until("going back", || {
        browser.status()["address"] == "https://example.org"
    });
    assert_eq!(browser.forward().unwrap()["moved"], true);
    assert_eq!(
        browser.forward().unwrap()["moved"],
        false,
        "nothing further"
    );
    browser.reload().unwrap();
    assert!(!heard.lock().unwrap().is_empty(), "changes were announced");

    // Closing the service closes Chromium properly; the next start opens the last page.
    drop(browser);
    wait_until("the stand-in to quit", || {
        !Path::new(&format!("/proc/{pid}/cmdline")).exists()
            || std::fs::read(format!("/proc/{pid}/cmdline"))
                .map(|c| c.is_empty())
                .unwrap_or(true)
    });
    let browser = Browser::new(Config::new(fake(), dir.clone()), |_: &Value| {}).unwrap();
    assert_eq!(
        browser.status()["address"],
        "https://duckduckgo.com/?q=weather"
    );
    browser.ensure_running().unwrap();
    assert!(args(&dir).contains(&"--app=https://duckduckgo.com/?q=weather".to_string()));
}

#[test]
fn a_missing_program_is_reported_plainly() {
    let root = tempfile::tempdir().unwrap();
    let browser = Browser::new(
        Config::new("/nonexistent/chromium", root.path().join("browser")),
        |_: &Value| {},
    )
    .unwrap();
    let error = browser.ensure_running().unwrap_err().to_string();
    assert!(error.contains("is Chromium installed"), "{error}");
    assert!(
        browser.status()["problem"]
            .as_str()
            .unwrap()
            .contains("is Chromium installed")
    );
    assert!(browser.go("example.org").is_err(), "not open");

    let off = Browser::off("the Mini browser is off in this Puck service");
    assert!(
        off.ensure_running()
            .unwrap_err()
            .to_string()
            .contains("is off")
    );
    assert_eq!(off.status()["enabled"], false);
}

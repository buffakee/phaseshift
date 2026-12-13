//! `puckctl`: send one request to the running Puck service and print the result.
//!
//! Examples:
//!   puckctl snapshot
//!   puckctl list_notes
//!   puckctl read_note '{"note":"Untitled.md"}'
//!   puckctl recover-all
//!   puckctl park
//!
//! Intended for compositor shortcuts, scripts, recovery and development checks.
//! Exit status is 0 on success, 1 when the service reports an error or is absent.
//!
//! `recover-all` is the recovery shortcut: it brings every parked
//! window back. It asks the service first; if the service is not running, not
//! answering, or not following Umbriel, puckctl does the recovery itself, talking
//! to Umbriel directly through the same `puck-umbriel` code. Exit status 0 means
//! nothing is left parked; 1 means something failed (and is named).
//!
//! `park` is the park shortcut: it parks the focused window, but
//! refuses while Puck's dashboard has focus (so a window hidden behind Puck is
//! never parked by accident). It talks to Umbriel directly and does not need the
//! service. Exit status 0 means a window was parked; 1 means nothing was (and why).
use puck_core::desktop::{DesktopBackend, Recovery};
use puck_service::default_socket_path;
use puck_umbriel::{
    Config as UmbrielConfig, Park, UmbrielBackend, ipc::resolve_socket, model::Names, park_focused,
};
use serde_json::{Map, Value, json};
use std::{
    io::{BufRead, BufReader, Write},
    os::unix::net::UnixStream,
    path::PathBuf,
    time::Duration,
};

const USAGE: &str = "usage: puckctl [--socket PATH] METHOD ['{\"param\":...}']\n\
     \x20      puckctl [--socket PATH] recover-all [--json] [--direct]\n\
     \x20               [--umbriel-socket PATH] [--parked-scratchpad NAME]\n\
     \x20      puckctl park [--json] [--no-notify] [--umbriel-socket PATH]\n\
     \x20               [--parked-scratchpad NAME] [--dashboard-scratchpad NAME]\n\
     see docs/PROTOCOL.md";

/// How long the service gets to answer a quick question before puckctl decides it
/// is not answering.
const PING_TIMEOUT: Duration = Duration::from_secs(2);
/// How long the direct path waits for its first complete picture of Umbriel.
const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);

/// Remove `--name VALUE` from the arguments, if present.
fn take_option(args: &mut Vec<String>, name: &str) -> Result<Option<String>, String> {
    match args.iter().position(|a| a == name) {
        Some(i) if i + 1 < args.len() => Ok(args.drain(i..=i + 1).nth(1)),
        Some(_) => Err(format!("{name} needs a value")),
        None => Ok(None),
    }
}

/// Remove a `--flag` from the arguments; true if it was there.
fn take_flag(args: &mut Vec<String>, name: &str) -> bool {
    let before = args.len();
    args.retain(|a| a != name);
    args.len() != before
}

/// Send one request on a fresh connection and wait up to `timeout` for its reply.
/// `Err` means the service could not be reached or did not answer in time;
/// `Ok(Err(..))` means it answered with an error.
fn call(
    socket: &PathBuf,
    method: &str,
    params: Map<String, Value>,
    timeout: Option<Duration>,
) -> Result<Result<Value, String>, String> {
    let mut request = params;
    request.insert("id".into(), json!(1));
    request.insert("method".into(), json!(method));
    let mut stream = UnixStream::connect(socket)
        .map_err(|e| format!("cannot reach the Puck service at {}: {e}", socket.display()))?;
    stream
        .set_read_timeout(timeout)
        .map_err(|e| e.to_string())?;
    writeln!(stream, "{}", Value::Object(request)).map_err(|e| e.to_string())?;
    let mut reader = BufReader::new(stream);
    loop {
        let mut line = String::new();
        match reader.read_line(&mut line) {
            Ok(0) => return Err("the Puck service closed the connection".into()),
            Ok(_) => {}
            Err(e)
                if matches!(
                    e.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) =>
            {
                return Err("the Puck service did not answer in time".into());
            }
            Err(e) => return Err(e.to_string()),
        }
        let reply: Value = serde_json::from_str(&line).map_err(|e| e.to_string())?;
        // Skip change notifications meant for interactive clients.
        if reply.get("event").is_some() {
            continue;
        }
        return Ok(if reply["ok"] == true {
            Ok(reply["result"].clone())
        } else {
            Err(reply["error"]
                .as_str()
                .unwrap_or("unknown error")
                .to_string())
        });
    }
}

/// Ask the service to recover. `Err(reason)` means "do it directly instead".
fn recover_via_service(socket: &PathBuf) -> Result<Result<Value, String>, String> {
    let status = match call(socket, "list_parked", Map::new(), Some(PING_TIMEOUT))? {
        Ok(status) => status,
        Err(error) => {
            return Err(format!(
                "the Puck service could not list parked windows: {error}"
            ));
        }
    };
    if status["connected"] != true {
        return Err("the Puck service is running but not following Umbriel".into());
    }
    // Each window may take a few seconds to confirm; allow for all of them.
    let parked = status["parked"].as_array().map_or(0, Vec::len) as u64;
    let timeout = Duration::from_secs(10 + 15 * parked);
    call(socket, "recover_all", Map::new(), Some(timeout))
}

/// Recover without the service: follow Umbriel just long enough to do it.
fn recover_directly(
    service_socket: &std::path::Path,
    umbriel_socket: Option<String>,
    parked_scratchpad: Option<String>,
) -> Result<Recovery, String> {
    let socket = resolve_socket(umbriel_socket.map(PathBuf::from)).map_err(|e| e.to_string())?;
    let mut config = UmbrielConfig::new(socket.clone());
    config.log = false;
    // A parked window in use over PhaseShift is recovered too.
    config.borrow_marker = Some(puck_service::borrow_marker_path(service_socket));
    if let Some(name) = parked_scratchpad {
        config.names.parked = name;
    }
    let backend = UmbrielBackend::start(config, Box::new(|_| {}));
    if !backend.wait_connected(CONNECT_TIMEOUT) {
        return Err(format!("cannot reach Umbriel at {}", socket.display()));
    }
    backend.recover_all().map_err(|e| e.to_string())
}

/// Plain-language report of a recovery result (the protocol's `recover_all` shape).
fn describe(result: &Value) -> String {
    let named = describe_window;
    let recovered = result["recovered"].as_array().cloned().unwrap_or_default();
    let failed = result["failed"].as_array().cloned().unwrap_or_default();
    if recovered.is_empty() && failed.is_empty() {
        return "Nothing was parked; nothing to bring back.".into();
    }
    let workspace = &result["workspace"];
    let place = format!(
        "{} workspace {} on {}",
        if result["new_workspace"] == true {
            "a new"
        } else {
            "the current"
        },
        workspace["name"].as_str().unwrap_or("?"),
        workspace["output"].as_str().unwrap_or("?"),
    );
    let mut lines = vec![format!(
        "Brought back {} of {} parked windows to {place}.",
        recovered.len(),
        recovered.len() + failed.len()
    )];
    if let Some(note) = result["note"].as_str() {
        lines.push(format!("Note: {note}."));
    }
    lines.extend(recovered.iter().map(|w| format!("  back:   {}", named(w))));
    lines.extend(failed.iter().map(|w| {
        format!(
            "  STILL PARKED: {} ({})",
            named(w),
            w["error"].as_str().unwrap_or("unknown error")
        )
    }));
    lines.join("\n")
}

fn recover_all(socket: PathBuf, mut args: Vec<String>) -> Result<bool, String> {
    let json_output = take_flag(&mut args, "--json");
    let direct = take_flag(&mut args, "--direct");
    let umbriel_socket = take_option(&mut args, "--umbriel-socket")?;
    let parked_scratchpad = take_option(&mut args, "--parked-scratchpad")?;
    if !args.is_empty() {
        return Err(USAGE.into());
    }
    let service = if direct {
        Err("--direct was given".to_string())
    } else {
        recover_via_service(&socket)
    };
    let (via, fallback_reason, result) = match service {
        Ok(Ok(result)) => ("service", None, result),
        // The service answered with an error: report it, do not race it.
        Ok(Err(error)) => return Err(format!("the Puck service could not recover: {error}")),
        Err(reason) => {
            if !json_output {
                eprintln!("puckctl: {reason}; recovering directly through Umbriel");
            }
            let recovery = recover_directly(&socket, umbriel_socket, parked_scratchpad)?;
            ("direct", Some(reason), json!(recovery))
        }
    };
    let all_back = result["failed"].as_array().is_none_or(Vec::is_empty);
    if json_output {
        let mut report = result.clone();
        report["via"] = json!(via);
        report["fallback_reason"] = json!(fallback_reason);
        println!("{}", serde_json::to_string_pretty(&report).unwrap());
    } else {
        println!("{}", describe(&result));
    }
    Ok(all_back)
}

/// Whether the dashboard has no parked-windows area, as far as a running Puck
/// service says. A service that cannot be reached counts as "it has one": parking
/// must keep working without Puck, and Mod+Ctrl+E brings windows back either way.
fn no_parked_area(socket: &PathBuf) -> bool {
    match call(socket, "snapshot", Map::new(), Some(PING_TIMEOUT)) {
        Ok(Ok(snapshot)) => snapshot["dashboard"]["modules"]
            .as_array()
            .is_some_and(|all| !all.iter().any(|m| m["kind"] == "parked_windows")),
        _ => false,
    }
}

/// Tell the user on the desktop why a key did nothing (best effort: a desktop
/// notification when `notify-send` is there; the message is printed either way).
fn notify(message: &str) {
    let _ = std::process::Command::new("notify-send")
        .args([
            "--app-name=Puck",
            "--expire-time=6000",
            "Nothing parked",
            message,
        ])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status();
}

/// The park shortcut: park the focused window unless it is Puck's dashboard, or the
/// dashboard has no parked-windows area to show it in.
fn park(socket: PathBuf, mut args: Vec<String>) -> Result<bool, String> {
    let json_output = take_flag(&mut args, "--json");
    let quiet = take_flag(&mut args, "--no-notify");
    let umbriel_socket = take_option(&mut args, "--umbriel-socket")?;
    let mut names = Names::default();
    if let Some(name) = take_option(&mut args, "--parked-scratchpad")? {
        names.parked = name;
    }
    if let Some(name) = take_option(&mut args, "--dashboard-scratchpad")? {
        names.dashboard = name;
    }
    if !args.is_empty() {
        return Err(USAGE.into());
    }
    if no_parked_area(&socket) {
        let reason = "PhaseShift has no Parked windows area, so a parked window could not be seen; add it back in Puck Settings";
        if !quiet {
            notify(&format!("{reason}."));
        }
        if json_output {
            println!("{}", json!({"parked": false, "reason": reason}));
        } else {
            println!("Nothing parked: {reason}.");
        }
        return Ok(false);
    }
    let socket = resolve_socket(umbriel_socket.map(PathBuf::from)).map_err(|e| e.to_string())?;
    let outcome = park_focused(&socket, &names).map_err(|e| e.to_string())?;
    let (parked, report) = match &outcome {
        Park::Parked(w) => (
            true,
            json!({"parked": true, "window": w.id, "app_id": w.app_id, "title": w.title,
                   "reason": null}),
        ),
        Park::NotParked(reason) => (false, json!({"parked": false, "reason": reason})),
    };
    if json_output {
        println!("{}", serde_json::to_string_pretty(&report).unwrap());
    } else if parked {
        println!("Parked: {}", describe_window(&report));
    } else {
        println!(
            "Nothing parked: {}.",
            report["reason"].as_str().unwrap_or("?")
        );
    }
    Ok(parked)
}

/// "app — \"title\"", or whichever of the two is known, else the window id.
fn describe_window(w: &Value) -> String {
    let app = w["app_id"].as_str().unwrap_or("");
    let title = w["title"].as_str().unwrap_or("");
    match (app.is_empty(), title.is_empty()) {
        (false, false) => format!("{app} \u{2014} \"{title}\""),
        (false, true) => app.to_string(),
        (true, false) => format!("\"{title}\""),
        (true, true) => w["window"].as_str().unwrap_or("?").to_string(),
    }
}

fn run() -> Result<bool, String> {
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    let socket = match take_option(&mut args, "--socket")? {
        Some(path) => PathBuf::from(path),
        None => default_socket_path().map_err(|e| e.to_string())?,
    };
    if args.first().map(String::as_str) == Some("recover-all") {
        args.remove(0);
        return recover_all(socket, args);
    }
    if args.first().map(String::as_str) == Some("park") {
        args.remove(0);
        return park(socket, args);
    }
    let (method, params) = match args.as_slice() {
        [method] => (method.clone(), Map::new()),
        [method, json] => match serde_json::from_str(json) {
            Ok(Value::Object(params)) => (method.clone(), params),
            _ => return Err("parameters must be a JSON object".into()),
        },
        _ => return Err(USAGE.into()),
    };
    let result = call(&socket, &method, params, None)??;
    println!("{}", serde_json::to_string_pretty(&result).unwrap());
    Ok(true)
}

fn main() {
    match run() {
        Ok(true) => {}
        Ok(false) => std::process::exit(1),
        Err(error) => {
            eprintln!("puckctl: {error}");
            std::process::exit(1);
        }
    }
}

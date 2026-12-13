//! Talking to Umbriel's IPC socket: one JSON object per line each way.
//!
//! Reference: Umbriel's `docs/user/ipc.md` (pinned revision 4681043). Requests are
//! `{"cmd": ...}`; replies are `{"ok": ...}` or `{"err": "..."}`. A subscription
//! connection receives a full snapshot of each requested family at once and again
//! whenever it changes. Only the fields Puck uses are read; others are ignored, so
//! newer Umbriel versions that add fields keep working. A field sent as `null` reads
//! as empty: Umbriel 1.0 lists workspaces that are on no monitor at the moment with
//! `"index": null, "output": null` (its #1026), and one such entry must not make the
//! whole list unreadable.
use puck_core::{Error, Result};
use serde::{Deserialize, Deserializer};
use serde_json::Value;
use std::{
    io::{BufRead, BufReader, Read, Write},
    os::unix::net::UnixStream,
    path::{Path, PathBuf},
    time::Duration,
};

/// Longest line accepted from Umbriel. Window snapshots are large but far smaller.
const MAX_LINE: u64 = 16 * 1024 * 1024;
/// How long a single request may take before Puck gives up on it.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(3);

/// The families Puck follows.
pub const FAMILIES: [&str; 3] = ["windows", "workspaces", "outputs"];

/// A value, or its empty default when Umbriel sends `null` for it.
fn null_as_empty<'de, D, T>(deserializer: D) -> std::result::Result<T, D::Error>
where
    D: Deserializer<'de>,
    T: Deserialize<'de> + Default,
{
    Ok(Option::<T>::deserialize(deserializer)?.unwrap_or_default())
}

/// One entry of Umbriel's `windows` list.
#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct Window {
    #[serde(deserialize_with = "null_as_empty")]
    pub id: String,
    #[serde(deserialize_with = "null_as_empty")]
    pub app_id: String,
    #[serde(deserialize_with = "null_as_empty")]
    pub title: String,
    /// `-1` (or absent) when the application publishes none.
    #[serde(deserialize_with = "null_as_empty")]
    pub pid: i64,
    #[serde(deserialize_with = "null_as_empty")]
    pub w: i64,
    #[serde(deserialize_with = "null_as_empty")]
    pub h: i64,
    /// Position on screen (logical pixels).
    #[serde(deserialize_with = "null_as_empty")]
    pub x: i64,
    #[serde(deserialize_with = "null_as_empty")]
    pub y: i64,
    #[serde(deserialize_with = "null_as_empty")]
    pub floating: bool,
    #[serde(deserialize_with = "null_as_empty")]
    pub minimized: bool,
    /// Name of the scratchpad holding it, or `""`.
    #[serde(deserialize_with = "null_as_empty")]
    pub scratchpad: String,
    /// Stable workspace id, or `""` while in a scratchpad.
    #[serde(deserialize_with = "null_as_empty")]
    pub workspace: String,
    #[serde(deserialize_with = "null_as_empty")]
    pub output: String,
    #[serde(deserialize_with = "null_as_empty")]
    pub visible: bool,
    /// The window it was opened for (dialogs), or `""`.
    #[serde(deserialize_with = "null_as_empty")]
    pub parent: String,
    #[serde(deserialize_with = "null_as_empty")]
    pub urgent: bool,
    /// Maximised without gaps or border (Puck's rule opens PhaseShift so).
    #[serde(deserialize_with = "null_as_empty")]
    pub maximized_to_edges: bool,
}

/// One entry of Umbriel's `workspaces` list.
#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct Workspace {
    /// Stable id; survives renumbering and moving between monitors.
    #[serde(deserialize_with = "null_as_empty")]
    pub id: String,
    #[serde(deserialize_with = "null_as_empty")]
    pub name: String,
    /// One-based position on its output. Actions address workspaces by this.
    #[serde(deserialize_with = "null_as_empty")]
    pub index: u32,
    #[serde(deserialize_with = "null_as_empty")]
    pub output: String,
    /// Shown on its output.
    #[serde(deserialize_with = "null_as_empty")]
    pub active: bool,
    /// The workspace keyboard focus is on.
    #[serde(deserialize_with = "null_as_empty")]
    pub focused: bool,
    /// Mapped windows on it (scratchpad and pinned windows are not counted).
    #[serde(deserialize_with = "null_as_empty")]
    pub window_count: u32,
    /// Has an explicit name in the configuration (kept even when empty).
    #[serde(deserialize_with = "null_as_empty")]
    pub named: bool,
}

/// One entry of Umbriel's `outputs` list (monitors).
#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct Output {
    #[serde(deserialize_with = "null_as_empty")]
    pub name: String,
    #[serde(deserialize_with = "null_as_empty")]
    pub enabled: bool,
    #[serde(deserialize_with = "null_as_empty")]
    pub focused: bool,
    /// Stable id of the workspace shown on it.
    pub active_workspace: Option<String>,
}

/// One snapshot from the event stream.
#[derive(Debug, PartialEq)]
pub enum Event {
    Windows(Vec<Window>),
    Workspaces(Vec<Workspace>),
    Outputs(Vec<Output>),
    /// A family Puck did not ask for or does not use.
    Other,
}

/// Where Umbriel's socket is: an explicit path, else `UMBRIEL_SOCKET`, else
/// `$XDG_RUNTIME_DIR/umbriel-$WAYLAND_DISPLAY.sock` (Umbriel's documented rule).
pub fn resolve_socket(explicit: Option<PathBuf>) -> Result<PathBuf> {
    if let Some(path) = explicit {
        return Ok(path);
    }
    let var = |name| std::env::var_os(name).filter(|v| !v.is_empty());
    if let Some(path) = var("UMBRIEL_SOCKET") {
        return Ok(path.into());
    }
    match (var("XDG_RUNTIME_DIR"), var("WAYLAND_DISPLAY")) {
        (Some(dir), Some(display)) => {
            let mut name = std::ffi::OsString::from("umbriel-");
            name.push(display);
            name.push(".sock");
            Ok(PathBuf::from(dir).join(name))
        }
        _ => Err(Error::Invalid(
            "cannot find Umbriel's socket: pass --umbriel-socket PATH or set UMBRIEL_SOCKET".into(),
        )),
    }
}

fn read_line(reader: &mut impl BufRead) -> std::io::Result<Option<Vec<u8>>> {
    let mut line = Vec::new();
    let count = reader.take(MAX_LINE + 1).read_until(b'\n', &mut line)?;
    if count == 0 {
        return Ok(None);
    }
    if count as u64 > MAX_LINE {
        return Err(std::io::Error::other("Umbriel sent an over-long line"));
    }
    Ok(Some(line))
}

/// Turn `{"ok": X}` into `X` and `{"err": "..."}` into an error.
fn reply_value(line: &[u8]) -> Result<Value> {
    let mut reply: Value = serde_json::from_slice(line)?;
    if let Some(err) = reply.get("err") {
        let text = err.as_str().map_or_else(|| err.to_string(), str::to_owned);
        return Err(Error::Conflict(format!("Umbriel: {text}")));
    }
    match reply.get_mut("ok") {
        Some(ok) => Ok(ok.take()),
        None => Err(Error::Invalid(format!(
            "unexpected reply from Umbriel: {reply}"
        ))),
    }
}

/// Send one request on a fresh connection and return the `ok` payload.
pub fn request(socket: &Path, request: &Value) -> Result<Value> {
    let mut stream = UnixStream::connect(socket)?;
    stream.set_read_timeout(Some(REQUEST_TIMEOUT))?;
    stream.set_write_timeout(Some(REQUEST_TIMEOUT))?;
    writeln!(stream, "{request}")?;
    let mut reader = BufReader::new(stream);
    match read_line(&mut reader)? {
        Some(line) => reply_value(&line),
        None => Err(Error::Conflict(
            "Umbriel closed the connection without replying".into(),
        )),
    }
}

/// The active value of one configuration key (`{"cmd":"config-get"}`), or `None`
/// when Umbriel reports the key as unknown, which is what it does for a key the
/// configuration does not set (for example `output."DP-1".workspaces` on a monitor
/// using the default, dynamic workspaces). Read only; changes nothing.
pub fn config_get(socket: &Path, key: &str) -> Result<Option<Value>> {
    match request(
        socket,
        &serde_json::json!({"cmd": "config-get", "args": [key]}),
    ) {
        // Accept both a bare value and `{"value": ..., "override": ...}`.
        Ok(Value::Object(mut reply)) if reply.contains_key("value") => Ok(reply.remove("value")),
        Ok(value) => Ok(Some(value)),
        Err(Error::Conflict(text)) if text.contains("unknown config key") => Ok(None),
        Err(error) => Err(error),
    }
}

/// A long-lived event-stream connection.
pub struct Subscription {
    reader: BufReader<UnixStream>,
}

impl Subscription {
    /// Connect and subscribe to [`FAMILIES`]. The initial snapshots follow.
    pub fn open(socket: &Path) -> Result<Self> {
        let mut stream = UnixStream::connect(socket)?;
        stream.set_write_timeout(Some(REQUEST_TIMEOUT))?;
        let request = serde_json::json!({"cmd": "subscribe", "events": FAMILIES});
        writeln!(stream, "{request}")?;
        Ok(Self {
            reader: BufReader::new(stream),
        })
    }

    /// A second handle to the same connection, so another thread can shut it down.
    pub fn handle(&self) -> Result<UnixStream> {
        Ok(self.reader.get_ref().try_clone()?)
    }

    /// The next snapshot; `Ok(None)` when Umbriel closed the stream.
    pub fn next_event(&mut self) -> Result<Option<Event>> {
        let Some(line) = read_line(&mut self.reader)? else {
            return Ok(None);
        };
        parse_event(&line).map(Some)
    }
}

/// Parse one event-stream line.
pub fn parse_event(line: &[u8]) -> Result<Event> {
    let mut message: Value = serde_json::from_slice(line)?;
    if let Some(err) = message.get("err") {
        return Err(Error::Conflict(format!(
            "Umbriel refused the subscription: {err}"
        )));
    }
    let data = message
        .get_mut("data")
        .map(Value::take)
        .unwrap_or(Value::Null);
    Ok(match message.get("event").and_then(Value::as_str) {
        Some("windows") => Event::Windows(serde_json::from_value(data)?),
        Some("workspaces") => Event::Workspaces(serde_json::from_value(data)?),
        Some("outputs") => Event::Outputs(serde_json::from_value(data)?),
        _ => Event::Other,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_workspace_on_no_monitor_does_not_spoil_the_list() {
        // Umbriel 1.0 (v1.0.0, src/server/ipc_commands.cpp) lists a workspace whose
        // monitor is gone with null index and output.
        let line = br#"{"event":"workspaces","data":[{"active":true,"focused":true,"id":"ws-1","index":1,"name":"1","named":false,"output":"DP-1","persistent":false,"home_output":null,"window_count":2},{"active":false,"focused":false,"id":"ws-7","index":null,"name":"chat","named":true,"output":null,"persistent":true,"home_output":"HDMI-A-1","window_count":1}]}"#;
        let Event::Workspaces(list) = parse_event(line).unwrap() else {
            panic!("not a workspaces event")
        };
        assert_eq!(list.len(), 2);
        assert_eq!((list[0].index, list[0].output.as_str()), (1, "DP-1"));
        assert_eq!((list[1].index, list[1].output.as_str()), (0, ""));
        assert!(list[1].named && !list[1].active);
    }

    #[test]
    fn reads_real_umbriel_shapes_and_ignores_extra_fields() {
        // Trimmed from a real Umbriel reply.
        let line = br#"{"event":"windows","data":[{"active":false,"app_id":"org.example.PuckProbeParked","column":-1,"floating":true,"h":400,"id":"fc42","output":"HEADLESS-2","parent":"","pid":1054165,"scratchpad":"puck-parked","title":"Parked","urgent":false,"visible":false,"w":600,"workspace":"","xwayland":false}]}"#;
        let Event::Windows(windows) = parse_event(line).unwrap() else {
            panic!("not a windows event")
        };
        assert_eq!(windows[0].scratchpad, "puck-parked");
        assert_eq!((windows[0].w, windows[0].h), (600, 400));
        let line = br#"{"event":"workspaces","data":[{"active":true,"focused":true,"focused_window":"x","id":"HEADLESS-1:1","index":1,"layout":"scrolling","name":"1","named":false,"output":"HEADLESS-1"}]}"#;
        assert!(
            matches!(parse_event(line).unwrap(), Event::Workspaces(w) if w[0].id == "HEADLESS-1:1")
        );
        assert_eq!(
            parse_event(br#"{"event":"theme","data":{}}"#).unwrap(),
            Event::Other
        );
        assert!(parse_event(br#"{"err":"unknown subscription event: x"}"#).is_err());
    }

    #[test]
    fn replies() {
        assert_eq!(reply_value(br#"{"ok":null}"#).unwrap(), Value::Null);
        let err = reply_value(br#"{"err":"no focused window"}"#).unwrap_err();
        assert!(err.to_string().contains("no focused window"));
    }
}

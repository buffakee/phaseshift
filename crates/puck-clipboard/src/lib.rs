//! Watching and setting the clipboard, for Puck's clipboard history.
//!
//! Uses only the standard `ext-data-control-v1` Wayland protocol, the one clipboard
//! managers use, so it is not tied to Umbriel (Umbriel offers it; checked from the
//! protocol names built into `/usr/bin/umbriel`). Through it a program that has no
//! window and no keyboard focus still hears about every new copy, can read what was
//! copied in each offered format, and can put something back on the clipboard.
//!
//! What the protocol does **not** say is who copied. A copy is an offer of formats
//! and nothing more; any "copied from" detail has to come from elsewhere (see the
//! `puck-clipboard` tool, which notes the focused window at that moment).
//!
//! Blocking and single-threaded: the caller runs it on its own thread.
//!
//! Modules: [`history`] (what is kept, merging repeats, limits, pins), [`store`]
//! (encrypted saving), [`key`] (the key, from the desktop keyring) and [`keeper`]
//! (all of it at work).
pub mod history;
pub mod keeper;
pub mod key;
pub mod store;

use rustix::event::{PollFd, PollFlags, Timespec, poll};
use rustix::pipe::{PipeFlags, pipe_with};
use std::{
    collections::{HashMap, VecDeque},
    fmt,
    fs::File,
    io::{self, Read, Write},
    os::fd::{AsFd, OwnedFd},
    time::{Duration, Instant, SystemTime},
};
use wayland_client::{
    Connection, Dispatch, EventQueue, Proxy, QueueHandle,
    backend::ObjectId,
    globals::{GlobalListContents, registry_queue_init},
    protocol::{wl_registry, wl_seat},
};
use wayland_protocols::ext::data_control::v1::client::{
    ext_data_control_device_v1::{self, ExtDataControlDeviceV1},
    ext_data_control_manager_v1::ExtDataControlManagerV1,
    ext_data_control_offer_v1::{self, ExtDataControlOfferV1},
    ext_data_control_source_v1::{self, ExtDataControlSourceV1},
};

/// What went wrong, in plain words.
#[derive(Debug)]
pub struct Error(pub String);

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Error {}

macro_rules! from_error {
    ($($t:ty),*) => {$(impl From<$t> for Error {
        fn from(e: $t) -> Self { Error(e.to_string()) }
    })*};
}
from_error!(
    io::Error,
    rustix::io::Errno,
    wayland_client::ConnectError,
    wayland_client::DispatchError,
    wayland_client::backend::WaylandError,
    wayland_client::globals::GlobalError,
    wayland_client::globals::BindError
);

pub type Result<T> = std::result::Result<T, Error>;

/// Offered alongside anything Puck itself puts on the clipboard, so that when the
/// copy comes back to the watcher it is recognised as Puck's own and not recorded
/// again as a new item.
pub const PUCK_MARK: &str = "application/x-puck-clipboard";

/// Password managers (KeePassXC, 1Password, KDE apps) offer this format with copies
/// that must not be kept for long. Noctalia honours it too. Puck keeps such copies a
/// minute, in memory only, and offers this mark again when it re-copies one.
pub const SECRET_HINT: &str = "x-kde-passwordManagerHint";

/// The most read from one format of one copy. Larger offers are cut off and marked.
pub const MAX_BYTES: usize = 32 * 1024 * 1024;

/// One format's contents as read from the clipboard.
#[derive(Clone, Debug, PartialEq)]
pub struct Content {
    pub mime: String,
    pub bytes: Vec<u8>,
    /// The offer was larger than [`MAX_BYTES`] and only the start was read.
    pub truncated: bool,
}

/// One change of the clipboard.
#[derive(Clone, Debug, PartialEq)]
pub struct Clip {
    /// When the watcher heard about it (not when the user pressed copy, which the
    /// protocol does not report; normally the same moment to within milliseconds).
    pub at: SystemTime,
    /// Every format the copy was offered in, in the order offered.
    pub formats: Vec<String>,
    /// The formats that were read (see [`wanted`]); empty for the cases below.
    pub contents: Vec<Content>,
    /// The clipboard was emptied (for example the copying app closed).
    pub cleared: bool,
    /// Marked by a password manager as secret: only its plain text was read.
    pub secret: bool,
    /// Put there by Puck itself (it carries [`PUCK_MARK`]): nothing was read.
    pub from_puck: bool,
    /// Already on the clipboard when watching started, not a new copy.
    pub existing: bool,
}

/// The formats worth reading from an offer: one plain-text form, links/files, rich
/// text and one image form. Other formats are listed in [`Clip::formats`] but not read.
/// The names apps use for plain text, most specific first.
const TEXT_NAMES: [&str; 5] = [
    "text/plain;charset=utf-8",
    "text/plain",
    "UTF8_STRING",
    "STRING",
    "TEXT",
];

/// What to hand over when an app asks for `mime`: that exact form, or for any text
/// name, the text Puck kept under whichever name it had.
fn content_for<'a>(contents: &'a [Content], mime: &str) -> Option<&'a Content> {
    contents.iter().find(|c| c.mime == mime).or_else(|| {
        TEXT_NAMES
            .contains(&mime)
            .then(|| {
                contents
                    .iter()
                    .find(|c| TEXT_NAMES.contains(&c.mime.as_str()))
            })
            .flatten()
    })
}

pub fn wanted(formats: &[String]) -> Vec<String> {
    let has = |m: &str| formats.iter().any(|f| f == m);
    let mut out = Vec::new();
    if let Some(text) = TEXT_NAMES.into_iter().find(|m| has(m)) {
        out.push(text.to_string());
    }
    for m in ["text/uri-list", "text/html"] {
        if has(m) {
            out.push(m.to_string());
        }
    }
    let images = ["image/png", "image/jpeg", "image/webp", "image/gif"];
    if let Some(image) = images
        .iter()
        .find(|m| has(m))
        .map(|m| m.to_string())
        .or_else(|| formats.iter().find(|f| f.starts_with("image/")).cloned())
    {
        out.push(image);
    }
    out
}

#[derive(Default)]
struct State {
    /// Formats announced for each offer object.
    offers: HashMap<ObjectId, (ExtDataControlOfferV1, Vec<String>)>,
    /// Selection changes not yet handed out: the offer, or None when cleared.
    changes: VecDeque<Option<ExtDataControlOfferV1>>,
    /// What Puck is offering right now, if anything (kept until replaced/cancelled).
    serving: Option<(ExtDataControlSourceV1, Vec<Content>)>,
    finished: bool,
}

/// A connection to the compositor that hears every clipboard change.
pub struct Watcher {
    queue: EventQueue<State>,
    state: State,
    qh: QueueHandle<State>,
    manager: ExtDataControlManagerV1,
    device: ExtDataControlDeviceV1,
    started: bool,
}

impl Watcher {
    /// Connect to the compositor of this session (`WAYLAND_DISPLAY`), and fail with a
    /// clear message if it lacks the protocol.
    pub fn connect() -> Result<Self> {
        let conn = Connection::connect_to_env()?;
        let (globals, queue) = registry_queue_init::<State>(&conn)?;
        let qh = queue.handle();
        let need = |what: &str, e: wayland_client::globals::BindError| {
            Error(format!("the compositor does not offer {what} ({e})"))
        };
        let seat = globals
            .bind::<wl_seat::WlSeat, _, _>(&qh, 1..=1, ())
            .map_err(|e| need("a seat", e))?;
        let manager = globals
            .bind::<ExtDataControlManagerV1, _, _>(&qh, 1..=1, ())
            .map_err(|e| need("ext-data-control-v1", e))?;
        let device = manager.get_data_device(&seat, &qh, ());
        Ok(Self {
            queue,
            state: State::default(),
            qh,
            manager,
            device,
            started: false,
        })
    }

    /// Wait up to `timeout` for the next clipboard change and read it. Returns
    /// `Ok(None)` if nothing changed in that time. The first change after connecting
    /// is whatever was already on the clipboard, marked [`Clip::existing`].
    /// While waiting it also hands Puck's own copy (see [`Watcher::copy`]) to any app
    /// that pastes it, so call it regularly while Puck is offering something.
    pub fn next(&mut self, timeout: Duration) -> Result<Option<Clip>> {
        let deadline = Instant::now() + timeout;
        if !self.wait(deadline)? {
            return Ok(None);
        }
        let existing = !self.started;
        self.started = true;
        let change = self.state.changes.pop_front().expect("wait found a change");
        let mut clip = Clip {
            at: SystemTime::now(),
            formats: Vec::new(),
            contents: Vec::new(),
            cleared: change.is_none(),
            secret: false,
            from_puck: false,
            existing,
        };
        let Some(offer) = change else {
            return Ok(Some(clip));
        };
        clip.formats = self
            .state
            .offers
            .get(&offer.id())
            .map(|(_, f)| f.clone())
            .unwrap_or_default();
        clip.secret = clip.formats.iter().any(|f| f == SECRET_HINT);
        clip.from_puck = clip.formats.iter().any(|f| f == PUCK_MARK);
        // Never read Puck's own offer here: this thread is the one that must answer it.
        // A secret is read only as plain text, to be kept briefly in memory.
        if !clip.from_puck {
            let secret = clip.secret;
            for mime in wanted(&clip.formats)
                .into_iter()
                .filter(|m| !secret || TEXT_NAMES.contains(&m.as_str()))
            {
                match self.receive(
                    &offer,
                    &mime,
                    deadline.max(Instant::now() + Duration::from_secs(2)),
                ) {
                    Ok(content) => clip.contents.push(content),
                    Err(e) => return Err(Error(format!("reading {mime}: {e}"))),
                }
            }
        }
        Ok(Some(clip))
    }

    /// Put these contents on the clipboard as Puck's own copy (re-copying a history
    /// item). Puck keeps offering it, answering pastes from [`Watcher::next`], until
    /// something else is copied.
    pub fn copy(&mut self, contents: Vec<Content>) -> Result<()> {
        let source = self.manager.create_data_source(&self.qh, ());
        for c in &contents {
            source.offer(c.mime.clone());
        }
        // Text is kept in one form; offer it under every common name, so an app that
        // asks for another (`text/plain`, `UTF8_STRING`, ...) still gets it.
        if contents
            .iter()
            .any(|c| TEXT_NAMES.contains(&c.mime.as_str()))
        {
            for name in TEXT_NAMES {
                if !contents.iter().any(|c| c.mime == name) {
                    source.offer(name.to_string());
                }
            }
        }
        source.offer(PUCK_MARK.to_string());
        self.device.set_selection(Some(&source));
        if let Some((old, _)) = self.state.serving.replace((source, contents)) {
            old.destroy();
        }
        self.queue.flush()?;
        Ok(())
    }

    /// Whether Puck is still the one offering the clipboard.
    pub fn serving(&self) -> bool {
        self.state.serving.is_some()
    }

    fn wait(&mut self, deadline: Instant) -> Result<bool> {
        loop {
            self.queue.dispatch_pending(&mut self.state)?;
            if self.state.finished {
                return Err(Error("the compositor stopped the clipboard device".into()));
            }
            if !self.state.changes.is_empty() {
                return Ok(true);
            }
            self.queue.flush()?;
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return Ok(false);
            }
            let Some(guard) = self.queue.prepare_read() else {
                continue;
            };
            let timeout = timespec(left);
            let fd = guard.connection_fd();
            let mut fds = [PollFd::new(&fd, PollFlags::IN)];
            if poll(&mut fds, Some(&timeout))? > 0 {
                match guard.read() {
                    Ok(_) => {}
                    Err(wayland_client::backend::WaylandError::Io(e))
                        if e.kind() == io::ErrorKind::WouldBlock => {}
                    Err(e) => return Err(e.into()),
                }
            }
        }
    }

    /// Read one format of an offer through a pipe.
    fn receive(
        &mut self,
        offer: &ExtDataControlOfferV1,
        mime: &str,
        deadline: Instant,
    ) -> Result<Content> {
        let (read, write) = pipe_with(PipeFlags::CLOEXEC)?;
        offer.receive(mime.to_string(), write.as_fd());
        self.queue.flush()?;
        drop(write); // the copying app holds the only writing end now
        let (bytes, truncated) = read_all(read, deadline)?;
        Ok(Content {
            mime: mime.to_string(),
            bytes,
            truncated,
        })
    }
}

fn timespec(d: Duration) -> Timespec {
    Timespec {
        tv_sec: d.as_secs() as _,
        tv_nsec: d.subsec_nanos() as _,
    }
}

fn read_all(fd: OwnedFd, deadline: Instant) -> Result<(Vec<u8>, bool)> {
    let mut file = File::from(fd);
    let mut out = Vec::new();
    let mut buf = vec![0u8; 64 * 1024];
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err(Error(
                "the copying app did not finish sending in time".into(),
            ));
        }
        let mut fds = [PollFd::new(&file, PollFlags::IN)];
        if poll(&mut fds, Some(&timespec(left)))? == 0 {
            continue;
        }
        let n = file.read(&mut buf)?;
        if n == 0 {
            return Ok((out, false));
        }
        let room = MAX_BYTES - out.len();
        out.extend_from_slice(&buf[..n.min(room)]);
        if out.len() >= MAX_BYTES {
            return Ok((out, true));
        }
    }
}

impl Dispatch<wl_registry::WlRegistry, GlobalListContents> for State {
    fn event(
        _: &mut Self,
        _: &wl_registry::WlRegistry,
        _: wl_registry::Event,
        _: &GlobalListContents,
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<wl_seat::WlSeat, ()> for State {
    fn event(
        _: &mut Self,
        _: &wl_seat::WlSeat,
        _: wl_seat::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<ExtDataControlManagerV1, ()> for State {
    fn event(
        _: &mut Self,
        _: &ExtDataControlManagerV1,
        _: <ExtDataControlManagerV1 as Proxy>::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<ExtDataControlDeviceV1, ()> for State {
    fn event(
        state: &mut Self,
        _: &ExtDataControlDeviceV1,
        event: ext_data_control_device_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        match event {
            ext_data_control_device_v1::Event::DataOffer { id } => {
                state.offers.insert(id.id(), (id, Vec::new()));
            }
            ext_data_control_device_v1::Event::Selection { id } => {
                // Offers that were never the selection, or are superseded, are freed.
                let keep = id.as_ref().map(|o| o.id());
                let pending: Vec<ObjectId> =
                    state.changes.iter().flatten().map(|o| o.id()).collect();
                state.offers.retain(|oid, (offer, _)| {
                    let live = Some(oid) == keep.as_ref() || pending.contains(oid);
                    if !live {
                        offer.destroy();
                    }
                    live
                });
                state.changes.push_back(id);
            }
            ext_data_control_device_v1::Event::Finished => state.finished = true,
            _ => {} // primary selection (middle-click paste) is not recorded
        }
    }

    wayland_client::event_created_child!(State, ExtDataControlDeviceV1, [
        ext_data_control_device_v1::EVT_DATA_OFFER_OPCODE => (ExtDataControlOfferV1, ()),
    ]);
}

impl Dispatch<ExtDataControlOfferV1, ()> for State {
    fn event(
        state: &mut Self,
        offer: &ExtDataControlOfferV1,
        event: ext_data_control_offer_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        if let ext_data_control_offer_v1::Event::Offer { mime_type } = event
            && let Some((_, formats)) = state.offers.get_mut(&offer.id())
        {
            formats.push(mime_type);
        }
    }
}

impl Dispatch<ExtDataControlSourceV1, ()> for State {
    fn event(
        state: &mut Self,
        source: &ExtDataControlSourceV1,
        event: ext_data_control_source_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        let ours = state.serving.as_ref().is_some_and(|(s, _)| s == source);
        match event {
            ext_data_control_source_v1::Event::Send { mime_type, fd } => {
                let bytes = state
                    .serving
                    .as_ref()
                    .filter(|_| ours)
                    .and_then(|(_, c)| content_for(c, &mime_type))
                    .map(|c| c.bytes.clone())
                    .unwrap_or_default();
                // The pasting app made this pipe and may have made it non-blocking
                // (Chromium-based apps do), which would cut a large paste (a picture)
                // short after the first 64 KiB. Write in blocking mode, on a thread of
                // its own, so a slow or stuck app never holds up the history.
                let _ = rustix::fs::fcntl_setfl(&fd, rustix::fs::OFlags::empty());
                std::thread::spawn(move || {
                    // A paste that gives up early just closes its end; nothing to do then.
                    let _ = File::from(fd).write_all(&bytes);
                });
            }
            ext_data_control_source_v1::Event::Cancelled => {
                source.destroy();
                if ours {
                    state.serving = None;
                }
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn v(items: &[&str]) -> Vec<String> {
        items.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn reads_one_text_form_links_rich_text_and_one_image() {
        let offered = v(&[
            "TEXT",
            "text/plain",
            "text/plain;charset=utf-8",
            "text/html",
            "image/bmp",
            "image/png",
            "text/uri-list",
            "application/x-other",
        ]);
        assert_eq!(
            wanted(&offered),
            v(&[
                "text/plain;charset=utf-8",
                "text/uri-list",
                "text/html",
                "image/png"
            ])
        );
    }

    #[test]
    fn any_text_name_gets_the_kept_text() {
        let kept = vec![
            Content {
                mime: "text/plain;charset=utf-8".into(),
                bytes: b"hi".to_vec(),
                truncated: false,
            },
            Content {
                mime: "text/html".into(),
                bytes: b"<b>hi</b>".to_vec(),
                truncated: false,
            },
        ];
        for name in TEXT_NAMES {
            assert_eq!(content_for(&kept, name).unwrap().bytes, b"hi");
        }
        assert_eq!(content_for(&kept, "text/html").unwrap().bytes, b"<b>hi</b>");
        assert!(content_for(&kept, "image/png").is_none());
    }

    #[test]
    fn falls_back_to_any_image_and_older_text_names() {
        assert_eq!(
            wanted(&v(&["UTF8_STRING", "image/x-unusual"])),
            v(&["UTF8_STRING", "image/x-unusual"])
        );
        assert!(wanted(&v(&["application/octet-stream"])).is_empty());
    }
}

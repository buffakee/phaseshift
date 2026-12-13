//! The clipboard history itself: which copies are kept, in what order, and how
//! repeats are merged. Pure bookkeeping, no files or Wayland, so it is unit-tested.
//!
//! Rules:
//! - newest first; a copy whose main content matches an existing item moves that item
//!   to the top instead of adding a second one, and keeps the item's **original**
//!   source (re-copying something must not change where it first came from);
//! - Puck's own re-copies and empty clipboards are not items;
//! - copies a password manager marks secret are kept only briefly: a
//!   `Secret` item, shown as dots, that removes itself [`SECRET_LIFETIME_MS`] after it
//!   was last copied, cannot be pinned, and is never saved (see `keeper`);
//! - at most `limit` unpinned items (100 by default); pinned and secret items do
//!   not count, and pinned ones are never trimmed;
//! - pinned items sit at the top, the most recently pinned first;
//!   copying one again leaves it there; unpinning puts it back by when it was copied.
use crate::{Clip, Content};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

/// Where a copy probably came from. Only ever a guess: the clipboard does not say.
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct Source {
    /// The window Umbriel reported as focused when the copy arrived.
    pub window: String,
    pub app_id: String,
    pub title: String,
    /// How it is known; today always `inferred: ...`.
    pub how_known: String,
}

/// What kind of thing an item is, for choosing how to show it.
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    Text,
    /// Text that is a single web address.
    Link,
    /// References to files (`text/uri-list` with `file://` entries).
    Files,
    /// Formatted text (`text/html`).
    Rich,
    Image,
    /// Marked secret by a password manager (a password): shown only as dots, kept
    /// briefly and in memory only.
    Secret,
}

/// One kept item. Its contents are stored separately (see `store`), by `id`.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Entry {
    /// Random, so file names on disk reveal nothing about the contents.
    pub id: String,
    /// Identifies the main content, for merging repeats. Only stored encrypted.
    pub fingerprint: String,
    pub kind: Kind,
    /// Start of the text (or of the file list), for showing; empty for images.
    pub excerpt: String,
    /// Image size in pixels, when known (PNG).
    pub image_size: Option<(u32, u32)>,
    /// Every format the copy offered.
    pub formats: Vec<String>,
    /// Total bytes kept for this item.
    pub bytes: u64,
    /// Some content was larger than the limit and only its start was kept.
    pub truncated: bool,
    pub first_copied_ms: u64,
    pub last_copied_ms: u64,
    /// How many times this content was copied.
    pub times: u32,
    pub source: Option<Source>,
    pub pinned: bool,
    /// When it was pinned (for ordering the pinned block); 0 if never or unknown.
    #[serde(default)]
    pub pinned_ms: u64,
    /// When it removes itself (secret items only).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expires_ms: Option<u64>,
}

/// What [`History::record`] did with a copy.
#[derive(Debug, PartialEq)]
pub enum Recorded {
    /// A new item: its contents must be stored under this id.
    New(String),
    /// An existing item moved to the top.
    Repeated(String),
    /// Not kept, and why.
    Ignored(&'static str),
}

pub const EXCERPT_CHARS: usize = 500;
/// At most this many unpinned items (to become a setting).
pub const DEFAULT_LIMIT: usize = 100;
/// How long a secret item stays, from when it was last copied (kept
/// briefly).
pub const SECRET_LIFETIME_MS: u64 = 60_000;

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct History {
    /// Pinned first (most recently pinned first), then newest first.
    pub entries: Vec<Entry>,
}

fn is_text(mime: &str) -> bool {
    mime.starts_with("text/plain") || matches!(mime, "UTF8_STRING" | "STRING" | "TEXT")
}

/// The content that decides what an item *is*: the image, else the file/link list,
/// else the plain text, else the formatted text. Copies of the same thing offered in
/// different sets of formats (the copying app versus Noctalia keeping it after the
/// app closed) still match on it.
fn main_content(contents: &[Content]) -> Option<&Content> {
    contents
        .iter()
        .find(|c| c.mime.starts_with("image/"))
        .or_else(|| contents.iter().find(|c| c.mime == "text/uri-list"))
        .or_else(|| contents.iter().find(|c| is_text(&c.mime)))
        .or_else(|| contents.iter().find(|c| c.mime == "text/html"))
}

fn fingerprint(main: &Content) -> String {
    let family = if is_text(&main.mime) {
        "text"
    } else {
        main.mime.as_str()
    };
    let mut h = Sha256::new();
    h.update(family.as_bytes());
    h.update([0]);
    h.update(&main.bytes);
    h.finalize().iter().map(|b| format!("{b:02x}")).collect()
}

fn png_size(bytes: &[u8]) -> Option<(u32, u32)> {
    if bytes.len() < 24 || &bytes[..8] != b"\x89PNG\r\n\x1a\n" || &bytes[12..16] != b"IHDR" {
        return None;
    }
    let w = u32::from_be_bytes(bytes[16..20].try_into().ok()?);
    let h = u32::from_be_bytes(bytes[20..24].try_into().ok()?);
    Some((w, h))
}

fn excerpt(bytes: &[u8]) -> String {
    String::from_utf8_lossy(bytes)
        .chars()
        .take(EXCERPT_CHARS)
        .collect()
}

fn describe(main: &Content, contents: &[Content]) -> (Kind, String, Option<(u32, u32)>) {
    if main.mime.starts_with("image/") {
        return (Kind::Image, String::new(), png_size(&main.bytes));
    }
    let text = excerpt(&main.bytes);
    if main.mime == "text/uri-list" {
        let files = text.lines().any(|l| l.starts_with("file://"));
        return (if files { Kind::Files } else { Kind::Link }, text, None);
    }
    let trimmed = text.trim();
    let one_address = (trimmed.starts_with("https://") || trimmed.starts_with("http://"))
        && !trimmed.contains(char::is_whitespace);
    if one_address {
        return (Kind::Link, text, None);
    }
    if contents.iter().any(|c| c.mime == "text/html") {
        return (Kind::Rich, text, None);
    }
    (Kind::Text, text, None)
}

/// A random id for a new item.
pub fn new_id() -> String {
    let mut b = [0u8; 16];
    getrandom::fill(&mut b).expect("the system random source is available");
    b.iter().map(|x| format!("{x:02x}")).collect()
}

impl History {
    /// Take in one clipboard change. `now_ms` is the time to record; `source` the
    /// guessed origin (used only for a new item).
    pub fn record(&mut self, clip: &Clip, now_ms: u64, source: Option<Source>) -> Recorded {
        if clip.cleared {
            return Recorded::Ignored("the clipboard was emptied");
        }
        if clip.from_puck {
            return Recorded::Ignored("Puck's own copy");
        }
        let Some(main) = main_content(&clip.contents) else {
            return Recorded::Ignored("no format Puck keeps");
        };
        // A secret never matches an ordinary item (nor the other way round).
        let print = if clip.secret {
            format!("secret:{}", fingerprint(main))
        } else {
            fingerprint(main)
        };
        let expires_ms = clip.secret.then(|| now_ms + SECRET_LIFETIME_MS);
        if let Some(i) = self.entries.iter().position(|e| e.fingerprint == print) {
            let mut e = self.entries.remove(i);
            e.last_copied_ms = now_ms;
            e.times = e.times.saturating_add(1);
            if e.expires_ms.is_some() {
                e.expires_ms = expires_ms;
            }
            let id = e.id.clone();
            self.put_back(e);
            return Recorded::Repeated(id);
        }
        let (kind, excerpt, image_size) = if clip.secret {
            (Kind::Secret, String::new(), None)
        } else {
            describe(main, &clip.contents)
        };
        let id = new_id();
        self.put_back(Entry {
            id: id.clone(),
            fingerprint: print,
            kind,
            excerpt,
            image_size,
            formats: clip.formats.clone(),
            bytes: clip.contents.iter().map(|c| c.bytes.len() as u64).sum(),
            truncated: clip.contents.iter().any(|c| c.truncated),
            first_copied_ms: now_ms,
            last_copied_ms: now_ms,
            times: 1,
            source,
            pinned: false,
            pinned_ms: 0,
            expires_ms,
        });
        Recorded::New(id)
    }

    /// Move an item to the top (Puck copied it again for the user).
    pub fn touch(&mut self, id: &str, now_ms: u64) -> bool {
        let Some(i) = self.entries.iter().position(|e| e.id == id) else {
            return false;
        };
        let mut e = self.entries.remove(i);
        e.last_copied_ms = now_ms;
        e.times = e.times.saturating_add(1);
        self.put_back(e);
        true
    }

    /// Put an item where it belongs: a pinned one in the pinned block by when it was
    /// pinned (newest pin first), an unpinned one among the others by when it was last
    /// copied (newest first).
    fn put_back(&mut self, e: Entry) {
        let at = if e.pinned {
            self.entries
                .iter()
                .position(|o| !o.pinned || o.pinned_ms < e.pinned_ms)
                .unwrap_or(self.entries.len())
        } else {
            self.entries
                .iter()
                .position(|o| !o.pinned && o.last_copied_ms <= e.last_copied_ms)
                .unwrap_or(self.entries.len())
        };
        self.entries.insert(at, e);
    }

    /// Bring a history saved before pins went to the top into today's order.
    pub fn tidy(&mut self) {
        let mut all = std::mem::take(&mut self.entries);
        all.sort_by_key(|e| {
            (
                !e.pinned,
                std::cmp::Reverse(if e.pinned { e.pinned_ms } else { 0 }),
            )
        });
        let (pinned, rest): (Vec<Entry>, Vec<Entry>) = all.into_iter().partition(|e| e.pinned);
        self.entries = pinned;
        self.entries.extend(rest);
    }

    pub fn get(&self, id: &str) -> Option<&Entry> {
        self.entries.iter().find(|e| e.id == id)
    }

    /// Pin (to the top of the list) or unpin an item. `now_ms` is when.
    pub fn pin(&mut self, id: &str, pinned: bool, now_ms: u64) -> bool {
        let Some(i) = self.entries.iter().position(|e| e.id == id) else {
            return false;
        };
        if pinned && self.entries[i].kind == Kind::Secret {
            return false;
        }
        let mut e = self.entries.remove(i);
        if pinned && !e.pinned {
            e.pinned_ms = now_ms;
        }
        e.pinned = pinned;
        if !pinned {
            e.pinned_ms = 0;
        }
        self.put_back(e);
        true
    }

    pub fn delete(&mut self, id: &str) -> bool {
        let before = self.entries.len();
        self.entries.retain(|e| e.id != id);
        self.entries.len() != before
    }

    /// Remove every item (or every unpinned one). Returns the removed ids.
    pub fn clear(&mut self, keep_pinned: bool) -> Vec<String> {
        let (keep, gone): (Vec<Entry>, Vec<Entry>) = self
            .entries
            .drain(..)
            .partition(|e| keep_pinned && e.pinned);
        self.entries = keep;
        gone.into_iter().map(|e| e.id).collect()
    }

    /// Remove secret items whose time is up. Returns the removed ids.
    pub fn expire(&mut self, now_ms: u64) -> Vec<String> {
        let mut gone = Vec::new();
        self.entries.retain(|e| match e.expires_ms {
            Some(at) if at <= now_ms => {
                gone.push(e.id.clone());
                false
            }
            _ => true,
        });
        gone
    }

    /// The history without its secret items: what is saved.
    pub fn without_secrets(&self) -> History {
        History {
            entries: self
                .entries
                .iter()
                .filter(|e| e.kind != Kind::Secret)
                .cloned()
                .collect(),
        }
    }

    /// Drop the oldest unpinned items beyond `limit`. Returns the removed ids.
    pub fn trim(&mut self, limit: usize) -> Vec<String> {
        let mut unpinned = 0;
        let mut gone = Vec::new();
        self.entries.retain(|e| {
            // Pins never go; secrets leave by themselves within a minute, so
            // they never push an ordinary item out.
            if e.pinned || e.kind == Kind::Secret {
                return true;
            }
            unpinned += 1;
            if unpinned > limit {
                gone.push(e.id.clone());
                false
            } else {
                true
            }
        });
        gone
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::SystemTime;

    fn clip(contents: &[(&str, &[u8])]) -> Clip {
        Clip {
            at: SystemTime::now(),
            formats: contents.iter().map(|(m, _)| m.to_string()).collect(),
            contents: contents
                .iter()
                .map(|(m, b)| Content {
                    mime: m.to_string(),
                    bytes: b.to_vec(),
                    truncated: false,
                })
                .collect(),
            cleared: false,
            secret: false,
            from_puck: false,
            existing: false,
        }
    }

    fn from(app: &str) -> Option<Source> {
        Some(Source {
            app_id: app.into(),
            how_known: "inferred".into(),
            ..Default::default()
        })
    }

    #[test]
    fn newest_first_and_kinds() {
        let mut h = History::default();
        h.record(&clip(&[("text/plain", b"hello")]), 1, None);
        h.record(&clip(&[("text/plain", b"https://example.org/x")]), 2, None);
        h.record(
            &clip(&[
                ("text/uri-list", b"file:///tmp/a.txt\r\n"),
                ("text/plain", b"/tmp/a.txt"),
            ]),
            3,
            None,
        );
        h.record(
            &clip(&[("text/html", b"<b>x</b>"), ("text/plain", b"x")]),
            4,
            None,
        );
        let png = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\0\xa0\0\0\0\x50rest";
        h.record(&clip(&[("image/png", png)]), 5, None);
        let kinds: Vec<Kind> = h.entries.iter().map(|e| e.kind).collect();
        assert_eq!(
            kinds,
            [Kind::Image, Kind::Rich, Kind::Files, Kind::Link, Kind::Text]
        );
        assert_eq!(h.entries[0].image_size, Some((160, 80)));
        assert_eq!(h.entries[2].excerpt, "file:///tmp/a.txt\r\n");
    }

    #[test]
    fn repeat_moves_to_top_and_keeps_first_source() {
        let mut h = History::default();
        let first = h.record(
            &clip(&[
                ("text/plain;charset=utf-8", b"same"),
                ("text/html", b"<i>same</i>"),
            ]),
            1,
            from("editor"),
        );
        h.record(&clip(&[("text/plain", b"other")]), 2, from("browser"));
        // Same text, offered differently (as Noctalia does after the app closes).
        let again = h.record(&clip(&[("text/plain", b"same")]), 3, from("noctalia"));
        let Recorded::New(id) = first else { panic!() };
        assert_eq!(again, Recorded::Repeated(id.clone()));
        assert_eq!(h.entries.len(), 2);
        assert_eq!(h.entries[0].id, id);
        assert_eq!(h.entries[0].times, 2);
        assert_eq!(h.entries[0].last_copied_ms, 3);
        assert_eq!(h.entries[0].source.as_ref().unwrap().app_id, "editor");
    }

    #[test]
    fn own_empty_and_unknown_are_not_kept() {
        let mut h = History::default();
        let mut c = clip(&[("text/plain", b"x")]);
        c.from_puck = true;
        assert!(matches!(h.record(&c, 1, None), Recorded::Ignored(_)));
        let mut c = clip(&[]);
        c.cleared = true;
        assert!(matches!(h.record(&c, 1, None), Recorded::Ignored(_)));
        assert!(matches!(
            h.record(&clip(&[("application/x-odd", b"x")]), 1, None),
            Recorded::Ignored(_)
        ));
        assert!(h.entries.is_empty());
    }

    // A password manager's copy is kept briefly, as a secret item: no excerpt,
    // not pinnable, gone a minute after it was last copied, never in what is saved.
    #[test]
    fn secrets_are_kept_briefly_and_never_saved() {
        let mut h = History::default();
        h.record(&clip(&[("text/plain", b"pw")]), 1, None);
        let mut c = clip(&[("text/plain", b"pw")]);
        c.secret = true;
        let Recorded::New(id) = h.record(&c, 10, None) else {
            panic!("a secret is a new item, not the same text copied normally");
        };
        let e = h.get(&id).unwrap();
        assert_eq!(e.kind, Kind::Secret);
        assert_eq!(e.excerpt, "");
        assert_eq!(e.expires_ms, Some(10 + SECRET_LIFETIME_MS));
        assert!(!h.pin(&id, true, 20), "secrets cannot be pinned");
        assert_eq!(h.without_secrets().entries.len(), 1);
        // Copied again: the minute starts again.
        assert!(matches!(h.record(&c, 30_000, None), Recorded::Repeated(_)));
        assert!(h.expire(10 + SECRET_LIFETIME_MS).is_empty());
        assert_eq!(h.expire(30_000 + SECRET_LIFETIME_MS), vec![id]);
        assert_eq!(h.entries.len(), 1);
    }

    #[test]
    fn limit_counts_only_unpinned_and_never_drops_pins() {
        let mut h = History::default();
        for i in 0..5u8 {
            h.record(&clip(&[("text/plain", &[b'a' + i])]), i as u64, None);
        }
        let oldest = h.entries.last().unwrap().id.clone();
        assert!(h.pin(&oldest, true, 5));
        let gone = h.trim(2);
        assert_eq!(gone.len(), 2);
        assert_eq!(h.entries.len(), 3);
        assert!(h.get(&oldest).is_some());
        assert_eq!(h.clear(true).len(), 2);
        assert_eq!(h.entries.len(), 1);
        assert_eq!(h.clear(false), vec![oldest]);
    }

    #[test]
    fn touch_moves_item_up() {
        let mut h = History::default();
        let Recorded::New(a) = h.record(&clip(&[("text/plain", b"a")]), 1, None) else {
            panic!()
        };
        h.record(&clip(&[("text/plain", b"b")]), 2, None);
        assert!(h.touch(&a, 9));
        assert_eq!(h.entries[0].id, a);
        assert!(!h.touch("missing", 9));
    }

    fn texts(h: &History) -> Vec<String> {
        h.entries.iter().map(|e| e.excerpt.clone()).collect()
    }

    #[test]
    fn pinned_items_stay_at_the_top_newest_pin_first() {
        let mut h = History::default();
        for (i, t) in ["a", "b", "c", "d"].iter().enumerate() {
            h.record(&clip(&[("text/plain", t.as_bytes())]), i as u64 + 1, None);
        }
        assert_eq!(texts(&h), ["d", "c", "b", "a"]);
        let id = |h: &History, t: &str| {
            h.entries
                .iter()
                .find(|e| e.excerpt == t)
                .unwrap()
                .id
                .clone()
        };
        let (a, b) = (id(&h, "a"), id(&h, "b"));
        assert!(h.pin(&a, true, 10));
        assert_eq!(texts(&h), ["a", "d", "c", "b"]);
        assert!(h.pin(&b, true, 11));
        assert_eq!(texts(&h), ["b", "a", "d", "c"]);
        // New copies go below the pins; copying a pinned item again leaves it in place.
        h.record(&clip(&[("text/plain", b"e")]), 12, None);
        assert_eq!(texts(&h), ["b", "a", "e", "d", "c"]);
        h.record(&clip(&[("text/plain", b"a")]), 13, None);
        assert_eq!(texts(&h), ["b", "a", "e", "d", "c"]);
        assert!(h.touch(&a, 14));
        assert_eq!(texts(&h), ["b", "a", "e", "d", "c"]);
        // Unpinning puts it back by when it was last copied (14: the newest).
        assert!(h.pin(&a, false, 15));
        assert_eq!(texts(&h), ["b", "a", "e", "d", "c"]);
        assert!(h.pin(&b, false, 16));
        assert_eq!(texts(&h), ["a", "e", "d", "c", "b"]);
    }

    #[test]
    fn tidy_moves_old_saved_pins_to_the_top() {
        let mut h = History::default();
        for (i, t) in ["a", "b", "c"].iter().enumerate() {
            h.record(&clip(&[("text/plain", t.as_bytes())]), i as u64 + 1, None);
        }
        h.entries[2].pinned = true; // "a", pinned in an older version: no pin time
        h.tidy();
        assert_eq!(texts(&h), ["a", "c", "b"]);
    }
}

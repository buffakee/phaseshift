//! Notes are an independent collection of ordinary Markdown files.
//!
//! A note's identity is its file name inside Puck's notes folder (for example
//! `Untitled 2.md`). Dashboard tiles only *show* a note; removing a tile never
//! deletes or hides the file, and any note can be shown again later.
//! No subfolders, scans outside the folder, or access to external vaults.
//!
//! Notes are shown on note cards. Each note stays on the card where it
//! was written: the service remembers which note is on which card. All cards but
//! one can hold a pinned note ([`Store::pin_limit`]); pinned notes sit on the rightmost cards (by
//! their position on screen), the first pinned far right. Notes on no card are the
//! older notes, most recently used first: "used" means last edited (the file's
//! modification time) or brought back from the older notes. Card contents, pins and
//! "brought back" times are Puck's own presentation details, kept in
//! `notes-meta.json` next to the notes folder, never inside the Markdown files.
//! New notes are named by the local date and time they were created.
use crate::{
    Error, Result,
    storage::{Store, read_optional, replace_file},
};
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs::{self, OpenOptions},
    io::{ErrorKind, Read},
    path::PathBuf,
    time::{SystemTime, UNIX_EPOCH},
};

/// Puck's own details about notes (not part of the notes themselves).
#[derive(Debug, Default, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct NotesMeta {
    /// Pinned notes, in the order they were pinned.
    pub pinned: Vec<String>,
    /// When a note was last brought back from the older notes, Unix seconds.
    pub opened: BTreeMap<String, u64>,
    /// Whether the recent-note cards were ever added to the dashboard (so removing
    /// them later is respected instead of adding them again).
    pub cards_added: bool,
    /// Which note each note card shows: card place number → note file name. `None`
    /// until the cards were first filled (then they are filled once with the most
    /// recently used notes, for older layouts).
    pub cards: Option<BTreeMap<u64, String>>,
    /// Names the user gave notes themselves: note file name → title. A note
    /// with no entry is titled by its first line, as before.
    pub titles: BTreeMap<String, String>,
}

/// Longest title a note can be given, in characters.
pub const MAX_TITLE_CHARS: usize = 80;

/// Which note each note card shows: card place number → note file name.
pub type Cards = BTreeMap<u64, String>;

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// Largest note Puck will write in this starter implementation.
pub const MAX_NOTE_BYTES: usize = 1_048_576;

/// One note in the collection, newest first when listed.
#[derive(Debug, Serialize, PartialEq)]
pub struct NoteSummary {
    pub name: String,
    /// Last modification time in Unix seconds, when the filesystem reports one.
    pub modified: Option<u64>,
    /// When it was last brought back from the older notes, if ever.
    pub opened: Option<u64>,
    /// The later of `modified` and `opened`: what "recent" sorts by.
    pub recent: Option<u64>,
    pub pinned: bool,
    /// The start of the note's first line with text, for lists of notes.
    pub preview: String,
    /// The name the user gave it, or null when it follows its first line.
    pub title: Option<String>,
}

/// How many characters of a note [`NoteSummary::preview`] keeps.
pub const PREVIEW_CHARS: usize = 80;

/// The start of the first line with text, without Markdown heading or list marks.
pub fn preview_of(text: &str) -> String {
    let line = text
        .lines()
        .map(|l| {
            l.trim()
                .trim_start_matches(['#', '-', '*', '>', ' '])
                .trim()
        })
        .find(|l| !l.is_empty())
        .unwrap_or("");
    line.chars().take(PREVIEW_CHARS).collect()
}

/// The local date and time as a note name stem: `2026-12-05 14.32` (with seconds:
/// `2026-12-05 14.32.07`). Dots, not colons: colons are not allowed in file names
/// on some systems (and Obsidian refuses them).
fn local_stamp(seconds: bool) -> String {
    let now = now_secs() as libc::time_t;
    // SAFETY: localtime_r only writes into the `tm` we pass; both pointers are valid.
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    let ok = !unsafe { libc::localtime_r(&now, &mut tm) }.is_null();
    if !ok {
        return format!("note {now}");
    }
    let base = format!(
        "{:04}-{:02}-{:02} {:02}.{:02}",
        tm.tm_year + 1900,
        tm.tm_mon + 1,
        tm.tm_mday,
        tm.tm_hour,
        tm.tm_min
    );
    if seconds {
        format!("{base}.{:02}", tm.tm_sec)
    } else {
        base
    }
}

/// Accept only plain `.md` file names directly inside the notes folder.
/// Hidden names are refused, which also excludes Puck's own staged temp files.
pub fn validate_note_name(name: &str) -> Result<()> {
    let plain = name.len() > 3
        && name.len() <= 255
        && name.ends_with(".md")
        && !name.starts_with('.')
        && !name
            .chars()
            .any(|c| c == '/' || c == '\\' || c.is_control());
    if plain {
        Ok(())
    } else {
        Err(Error::Invalid(format!(
            "not a valid note file name: {name:?}"
        )))
    }
}

impl Store {
    pub fn notes_dir(&self) -> PathBuf {
        self.root().join("notes")
    }

    fn note_path(&self, name: &str) -> Result<PathBuf> {
        validate_note_name(name)?;
        Ok(self.notes_dir().join(name))
    }

    fn meta_path(&self) -> PathBuf {
        self.root().join("notes-meta.json")
    }

    /// Puck's details about notes; an unreadable file counts as empty (pins are a
    /// convenience, never worth refusing to start over).
    pub fn notes_meta(&self) -> NotesMeta {
        read_optional(&self.meta_path())
            .ok()
            .flatten()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default()
    }

    pub fn save_notes_meta(&self, meta: &NotesMeta) -> Result<()> {
        replace_file(&self.meta_path(), &serde_json::to_vec_pretty(meta)?)
    }

    /// How many notes can be pinned: one fewer than the stickies on the dashboard (every
    /// note card, in Notes tiles and single cards), so one card always takes the newest
    /// note. Was a fixed 4.
    pub fn pin_limit(&self) -> usize {
        self.card_order().len().saturating_sub(1)
    }

    /// Pin or unpin a note. Refuses a pin past [`Store::pin_limit`]. Returns the pinned
    /// notes in order.
    pub fn pin_note(&self, name: &str, pinned: bool) -> Result<Vec<String>> {
        if !self.note_exists(name)? {
            return Err(Error::Invalid(format!("no note named {name:?}")));
        }
        let mut meta = self.notes_meta();
        let present: Vec<String> = meta
            .pinned
            .iter()
            .filter(|n| self.note_exists(n).unwrap_or(false))
            .cloned()
            .collect();
        meta.pinned = present;
        let already = meta.pinned.iter().any(|n| n == name);
        if pinned && !already {
            let limit = self.pin_limit();
            if meta.pinned.len() >= limit {
                let stickies = limit + 1;
                return Err(Error::Conflict(if limit == 0 {
                    "with one sticky, no note can be pinned: it is kept for the newest note"
                        .to_string()
                } else {
                    format!(
                        "with {stickies} stickies you can pin up to {limit} notes; unpin one first"
                    )
                }));
            }
            meta.pinned.push(name.to_string());
        } else if !pinned {
            meta.pinned.retain(|n| n != name);
        }
        // Pinned notes move to the rightmost cards, also a pinned older note;
        // remember where everything is now.
        let cards = match &meta.cards {
            Some(c) => c.clone(),
            None => self.first_fill(&meta)?,
        };
        meta.cards = Some(self.settle(&meta, &cards)?);
        self.save_notes_meta(&meta)?;
        Ok(meta.pinned)
    }

    /// Give a note its own title, kept in Puck's details, not in the file; an
    /// empty title (after trimming) removes it, so the note is titled by its first
    /// line again. Returns the title kept.
    pub fn set_note_title(&self, name: &str, title: &str) -> Result<Option<String>> {
        if !self.note_exists(name)? {
            return Err(Error::Invalid(format!("no note named {name:?}")));
        }
        let title = title.split_whitespace().collect::<Vec<_>>().join(" ");
        if title.chars().count() > MAX_TITLE_CHARS {
            return Err(Error::Invalid(format!(
                "a title can be at most {MAX_TITLE_CHARS} characters"
            )));
        }
        let mut meta = self.notes_meta();
        let kept = (!title.is_empty()).then_some(title);
        match &kept {
            Some(t) => meta.titles.insert(name.to_string(), t.clone()),
            None => meta.titles.remove(name),
        };
        self.save_notes_meta(&meta)?;
        Ok(kept)
    }

    /// Bring a note back from the older notes onto the front card (the leftmost
    /// empty card, else the leftmost unpinned one, whose note becomes an older note).
    /// It counts as just used. Returns the cards.
    pub fn open_note(&self, name: &str) -> Result<Cards> {
        if !self.note_exists(name)? {
            return Err(Error::Invalid(format!("no note named {name:?}")));
        }
        let mut meta = self.notes_meta();
        meta.opened.insert(name.to_string(), now_secs());
        self.save_notes_meta(&meta)?;
        let on_card = self.card_notes()?.values().any(|n| n == name);
        if on_card {
            self.card_notes()
        } else {
            self.place_note(None, name)
        }
    }

    /// Every note in the folder, most recently used first (see the module notes).
    pub fn list_notes(&self) -> Result<Vec<NoteSummary>> {
        let meta = self.notes_meta();
        let mut notes = Vec::new();
        for entry in fs::read_dir(self.notes_dir())? {
            let entry = entry?;
            let Ok(name) = entry.file_name().into_string() else {
                continue;
            };
            if validate_note_name(&name).is_err() || !entry.file_type()?.is_file() {
                continue;
            }
            let modified = entry
                .metadata()?
                .modified()
                .ok()
                .and_then(|time| time.duration_since(UNIX_EPOCH).ok())
                .map(|age| age.as_secs());
            let opened = meta.opened.get(&name).copied();
            let recent = modified.max(opened);
            let pinned = meta.pinned.contains(&name);
            let title = meta.titles.get(&name).cloned();
            let preview = read_start(&entry.path())
                .map(|t| preview_of(&t))
                .unwrap_or_default();
            notes.push(NoteSummary {
                name,
                modified,
                opened,
                recent,
                pinned,
                preview,
                title,
            });
        }
        notes.sort_by(|a, b| b.recent.cmp(&a.recent).then(a.name.cmp(&b.name)));
        Ok(notes)
    }

    pub fn note_exists(&self, name: &str) -> Result<bool> {
        Ok(self.note_path(name)?.is_file())
    }

    /// First free name in the Obsidian style: `Untitled.md`, `Untitled 1.md`, …
    pub fn next_untitled_name(&self) -> Result<String> {
        for n in 0..10_000u32 {
            let name = if n == 0 {
                "Untitled.md".to_string()
            } else {
                format!("Untitled {n}.md")
            };
            if !self.notes_dir().join(&name).exists() {
                return Ok(name);
            }
        }
        Err(Error::Conflict("too many untitled notes".into()))
    }

    /// A free name from the local date and time: `2026-12-05 14.32.md`; if
    /// taken, with seconds; if that is taken too, with a number after it.
    pub fn next_dated_name(&self) -> Result<String> {
        let stem = local_stamp(false);
        let mut candidates = vec![format!("{stem}.md"), format!("{}.md", local_stamp(true))];
        let fine = local_stamp(true);
        candidates.extend((2..10_000u32).map(|n| format!("{fine} {n}.md")));
        candidates
            .into_iter()
            .find(|name| !self.notes_dir().join(name).exists())
            .ok_or_else(|| Error::Conflict("too many notes created this second".into()))
    }

    /// Create an empty note. Never overwrites: an existing file is a conflict.
    pub fn create_note(&self, name: &str) -> Result<()> {
        match OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(self.note_path(name)?)
        {
            Ok(file) => Ok(file.sync_all()?),
            Err(e) if e.kind() == ErrorKind::AlreadyExists => Err(Error::Conflict(format!(
                "a note named {name:?} already exists"
            ))),
            Err(e) => Err(e.into()),
        }
    }

    /// Create a note holding `text`. Never overwrites an existing file.
    pub fn create_note_with(&self, name: &str, text: &str) -> Result<()> {
        if text.len() > MAX_NOTE_BYTES {
            return Err(Error::Invalid("starter notes are limited to 1 MiB".into()));
        }
        self.create_note(name)?;
        if !text.is_empty() {
            replace_file(&self.note_path(name)?, text.as_bytes())?;
        }
        Ok(())
    }

    /// None means no file; Some("") means an existing empty note.
    pub fn read_note(&self, name: &str) -> Result<Option<String>> {
        read_optional(&self.note_path(name)?)?
            .map(|bytes| {
                String::from_utf8(bytes).map_err(|_| Error::Invalid("note is not UTF-8".into()))
            })
            .transpose()
    }

    /// Write only if the file still holds `expected` (what the editor last saw).
    pub fn save_note(&self, name: &str, expected: Option<&str>, text: &str) -> Result<()> {
        if text.len() > MAX_NOTE_BYTES {
            return Err(Error::Invalid("starter notes are limited to 1 MiB".into()));
        }
        if self.read_note(name)?.as_deref() != expected {
            return Err(Error::Conflict(
                "note changed externally; local text was not written".into(),
            ));
        }
        replace_file(&self.note_path(name)?, text.as_bytes())
    }
}

/// The first few KiB of a file as text (enough for a preview).
fn read_start(path: &std::path::Path) -> Option<String> {
    let mut buffer = vec![0; 4096];
    let n = fs::File::open(path).ok()?.read(&mut buffer).ok()?;
    buffer.truncate(n);
    Some(String::from_utf8_lossy(&buffer).into_owned())
}

/// The note cards.
impl Store {
    /// Card place numbers from left to right as they are on screen (by x position,
    /// then y, then place number). A Notes collection's stickies count from its
    /// position, in their own order.
    pub fn card_order(&self) -> Vec<u64> {
        let mut cards: Vec<_> = self
            .dashboard()
            .modules
            .iter()
            .flat_map(|m| {
                m.slots()
                    .into_iter()
                    .enumerate()
                    .map(move |(i, s)| (m.placement.x, m.placement.y, i, s))
            })
            .collect();
        cards.sort();
        cards.into_iter().map(|(_, _, _, s)| s).collect()
    }

    /// Notes that may go on a card: existing files not shown on a fixed note tile.
    fn card_candidates(&self) -> Result<BTreeSet<String>> {
        let fixed: BTreeSet<String> = self
            .dashboard()
            .modules
            .iter()
            .filter_map(|m| m.note_name())
            .collect();
        Ok(self
            .list_notes()?
            .into_iter()
            .map(|n| n.name)
            .filter(|n| !fixed.contains(n))
            .collect())
    }

    /// Put the pinned notes on the rightmost cards (first pinned far right) and keep
    /// every other note where it is. An unpinned note on a card a pinned note needs
    /// swaps into the card that pinned note came from; failing that it takes the
    /// leftmost free card, and failing that it goes to the older notes.
    fn settle(&self, meta: &NotesMeta, wanted: &Cards) -> Result<Cards> {
        let order = self.card_order();
        let candidates = self.card_candidates()?;
        let n = order.len();
        // All cards but one; with fewer stickies than pins, the first pinned keep
        // their cards and the rest wait among the older notes until there is room.
        let pins: Vec<&String> = meta
            .pinned
            .iter()
            .filter(|p| candidates.contains(*p))
            .take(n.saturating_sub(1))
            .collect();
        let pin_card: BTreeSet<u64> = (0..pins.len()).map(|i| order[n - 1 - i]).collect();
        // What each card held, without vanished notes, notes on fixed tiles, cards
        // that no longer exist, or a note on two cards.
        let mut old = Cards::new();
        let mut seen = BTreeSet::new();
        for slot in &order {
            if let Some(note) = wanted.get(slot)
                && candidates.contains(note)
                && seen.insert(note.clone())
            {
                old.insert(*slot, note.clone());
            }
        }
        let was_on: BTreeMap<&String, u64> = old.iter().map(|(s, n)| (n, *s)).collect();
        let mut next = Cards::new();
        for (i, pin) in pins.iter().enumerate() {
            next.insert(order[n - 1 - i], (*pin).clone());
        }
        let mut displaced = Vec::new();
        for slot in &order {
            let Some(note) = old.get(slot) else { continue };
            if pins.contains(&note) {
                continue;
            }
            if pin_card.contains(slot) {
                displaced.push((*slot, note.clone()));
            } else {
                next.insert(*slot, note.clone());
            }
        }
        let mut homeless = Vec::new();
        for (slot, note) in displaced {
            let swap = next
                .get(&slot)
                .and_then(|pin| was_on.get(pin))
                .copied()
                .filter(|q| !pin_card.contains(q) && !next.contains_key(q));
            match swap {
                Some(q) => {
                    next.insert(q, note);
                }
                None => homeless.push(note),
            }
        }
        for note in homeless {
            if let Some(free) = order
                .iter()
                .find(|s| !pin_card.contains(s) && !next.contains_key(s))
            {
                next.insert(*free, note);
            }
        }
        Ok(next)
    }

    /// The first fill for older layouts: the most recently used notes on
    /// the cards from the left (pinned ones are put on the right by `settle`).
    fn first_fill(&self, meta: &NotesMeta) -> Result<Cards> {
        let candidates = self.card_candidates()?;
        let recent = self
            .list_notes()?
            .into_iter()
            .map(|n| n.name)
            .filter(|n| candidates.contains(n) && !meta.pinned.contains(n));
        Ok(self.card_order().into_iter().zip(recent).collect())
    }

    /// Which note each card shows now.
    pub fn card_notes(&self) -> Result<Cards> {
        let meta = self.notes_meta();
        let wanted = match &meta.cards {
            Some(cards) => cards.clone(),
            None => self.first_fill(&meta)?,
        };
        self.settle(&meta, &wanted)
    }

    /// Remember the cards (settled), for example after the first fill at start.
    pub fn save_cards(&self, cards: Cards) -> Result<Cards> {
        let mut meta = self.notes_meta();
        let settled = self.settle(&meta, &cards)?;
        meta.cards = Some(settled.clone());
        self.save_notes_meta(&meta)?;
        Ok(settled)
    }

    /// Fill the cards once when upgrading an older layout; afterwards, nothing.
    pub fn ensure_cards_remembered(&self) -> Result<bool> {
        if self.notes_meta().cards.is_some() {
            return Ok(false);
        }
        let cards = self.card_notes()?;
        self.save_cards(cards)?;
        Ok(true)
    }

    /// The card a new or brought-back note goes on: the leftmost empty card, else the
    /// leftmost card holding a note that is not pinned (that note goes to the older
    /// notes). Refused when every card holds a pinned note.
    fn front_card(&self, cards: &Cards) -> Result<u64> {
        let pinned = self.notes_meta().pinned;
        let order = self.card_order();
        if order.is_empty() {
            return Err(Error::Invalid(
                "there are no note cards on the dashboard".into(),
            ));
        }
        order
            .iter()
            .find(|s| !cards.contains_key(s))
            .or_else(|| order.iter().find(|s| !pinned.contains(&cards[s])))
            .copied()
            .ok_or_else(|| {
                Error::Conflict("every card holds a pinned note; unpin one to make room".into())
            })
    }

    /// Make a card free for a new note ("+"): see [`Self::front_card`]. Returns
    /// the card's place number.
    pub fn free_card(&self) -> Result<u64> {
        let mut cards = self.card_notes()?;
        let slot = self.front_card(&cards)?;
        cards.remove(&slot);
        self.save_cards(cards)?;
        Ok(slot)
    }

    /// Put a note on a card (`None`: the front card, see [`Self::front_card`]),
    /// taking it off any other card. Returns the cards.
    pub fn place_note(&self, slot: Option<u64>, note: &str) -> Result<Cards> {
        if !self.card_candidates()?.contains(note) {
            return Err(Error::Invalid(format!(
                "no note named {note:?} that can go on a card"
            )));
        }
        let mut cards = self.card_notes()?;
        cards.retain(|_, n| n != note);
        let slot = match slot {
            Some(s) if self.card_order().contains(&s) => s,
            Some(s) => return Err(Error::Invalid(format!("there is no note card {s}"))),
            None => self.front_card(&cards)?,
        };
        cards.insert(slot, note.to_string());
        self.save_cards(cards)
    }

    /// Create a note from text typed into an empty card. Refused if that card
    /// already shows a note (for example another window put one there meanwhile).
    /// `slot` None: the front card. Returns the new note's name and its card.
    pub fn create_note_on_card(&self, slot: Option<u64>, text: &str) -> Result<(String, u64)> {
        let cards = self.card_notes()?;
        let slot = match slot {
            Some(s) if !self.card_order().contains(&s) => {
                return Err(Error::Invalid(format!("there is no note card {s}")));
            }
            Some(s) if cards.contains_key(&s) => {
                return Err(Error::Conflict(
                    "this card already shows a note; your text was not saved".into(),
                ));
            }
            Some(s) => s,
            None => self.front_card(&cards)?,
        };
        let name = self.next_dated_name()?;
        self.create_note_with(&name, text)?;
        self.place_note(Some(slot), &name)?;
        Ok((name, slot))
    }
}

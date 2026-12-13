//! One cooperating writer per state root; atomic replacements and stale-write guards.
use crate::{
    Error, Result,
    layout::{
        CALCULATOR_KIND, CALENDAR_KIND, CLIPBOARD_KIND, CLOCK_KIND, Dashboard, FILE_SHELF_KIND,
        FOCUS_TIMER_KIND, MINI_BROWSER_KIND, ModuleInstance, NOTES_KIND, NOTES_MAX,
        NOTIFICATIONS_KIND, NOW_PLAYING_KIND, PARKED_WINDOWS_KIND, Place, Placement,
        RECENT_NOTE_CARDS, RECENT_NOTE_KIND, SYSTEM_MONITOR_KIND, SYSTEM_TOGGLES_KIND,
        TERMINAL_KIND, TODO_KIND, is_widget,
    },
};
use std::{
    fs::{self, File, OpenOptions},
    io::Write,
    path::{Path, PathBuf},
};

/// One-time setup steps already done, so they are never forced again.
#[derive(Debug, Default, serde::Serialize, serde::Deserialize)]
#[serde(default)]
struct Setup {
    clipboard_added: bool,
    #[serde(default)]
    toggles_added: bool,
    #[serde(default)]
    terminal_added: bool,
    /// The bottom strip's widgets: focus timer, now playing, clock.
    #[serde(default)]
    strip_widgets_added: bool,
    /// The Mini browser.
    #[serde(default)]
    mini_browser_added: bool,
    /// The last zones of the user's layout: System monitor, Calculator,
    /// To-do, File drag transit, Desktop notifications and the Calendar.
    #[serde(default)]
    last_zones_added: bool,
    /// The parked-windows area was added once; it can be removed.
    #[serde(default)]
    parked_area_added: bool,
    /// The note cards were looked at once to become one Notes collection.
    #[serde(default)]
    notes_collection: bool,
}

/// Largest saved state of one widget (the focus timer keeps a few numbers).
pub const WIDGET_STATE_MAX: usize = 4 * 1024;

pub(crate) fn read_optional(path: &Path) -> Result<Option<Vec<u8>>> {
    match fs::read(path) {
        Ok(bytes) => Ok(Some(bytes)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e.into()),
    }
}

pub(crate) fn replace_file(path: &Path, bytes: &[u8]) -> Result<()> {
    let parent = path
        .parent()
        .ok_or_else(|| Error::Invalid("file has no parent".into()))?;
    let mut staged = tempfile::NamedTempFile::new_in(parent)?;
    staged.write_all(bytes)?;
    staged.as_file().sync_all()?;
    staged.persist(path).map_err(|e| Error::Io(e.error))?;
    File::open(parent)?.sync_all()?;
    Ok(())
}

pub struct Store {
    root: PathBuf,
    _lock: File,
    original: Option<Vec<u8>>,
    dashboard: Dashboard,
}

impl Store {
    pub fn open(root: impl AsRef<Path>) -> Result<Self> {
        fs::create_dir_all(root.as_ref())?;
        let root = fs::canonicalize(root)?;
        let lock = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(root.join("writer.lock"))?;
        lock.try_lock()
            .map_err(|_| Error::Conflict("another Puck writer owns this state directory".into()))?;
        let original = read_optional(&root.join("layout.json"))?;
        let dashboard: Dashboard = match &original {
            Some(bytes) => serde_json::from_slice(bytes)?,
            None => Dashboard::default(),
        };
        dashboard.validate()?;
        fs::create_dir_all(root.join("notes"))?;
        Ok(Self {
            root,
            _lock: lock,
            original,
            dashboard,
        })
    }

    pub fn root(&self) -> &Path {
        &self.root
    }
    pub fn dashboard(&self) -> &Dashboard {
        &self.dashboard
    }

    /// Every dashboard gets the parked-windows area once: added if this
    /// layout has none, below everything else so nothing overlaps. The user
    /// may remove it, so it is not forced back afterwards (`parked_area_added` in
    /// `setup.json`). Returns whether it was added (a committed change, revision + 1).
    pub fn ensure_parked_area(&mut self) -> Result<bool> {
        let path = self.root.join("setup.json");
        let mut setup: Setup = read_optional(&path)?
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default();
        if setup.parked_area_added {
            return Ok(false);
        }
        let current = self.dashboard.clone();
        let present = current
            .modules
            .iter()
            .any(|m| m.kind == PARKED_WINDOWS_KIND);
        if !present {
            self.add_parked_area()?;
        }
        setup.parked_area_added = true;
        replace_file(&path, &serde_json::to_vec_pretty(&setup)?)?;
        Ok(!present)
    }

    fn add_parked_area(&mut self) -> Result<()> {
        let current = self.dashboard.clone();
        let below = current
            .modules
            .iter()
            .map(|m| m.placement.y + m.placement.height + 16)
            .max()
            .unwrap_or(0);
        let placement = Placement {
            x: 0,
            y: below,
            width: 720,
            height: 420,
        };
        let mut next = current.clone();
        next.modules
            .push(ModuleInstance::builtin(PARKED_WINDOWS_KIND, placement)?);
        self.commit(current.revision, next)?;
        Ok(())
    }

    /// Every dashboard gets the recent-note cards once: a row of
    /// [`RECENT_NOTE_CARDS`] below everything else. Never added again after that, so
    /// removing cards is respected. Returns whether they were added.
    pub fn ensure_recent_note_cards(&mut self) -> Result<bool> {
        let mut meta = self.notes_meta();
        if meta.cards_added {
            return Ok(false);
        }
        let current = self.dashboard.clone();
        let added = if current
            .modules
            .iter()
            .any(|m| m.kind == RECENT_NOTE_KIND || m.kind == NOTES_KIND)
        {
            false
        } else {
            let below = current
                .modules
                .iter()
                .map(|m| m.placement.y + m.placement.height + 16)
                .max()
                .unwrap_or(0);
            let mut next = current.clone();
            // One Notes collection holding them.
            let slots: Vec<u64> = (0..RECENT_NOTE_CARDS).collect();
            next.modules.push(ModuleInstance::notes(
                &slots,
                Placement {
                    x: 0,
                    y: below,
                    width: RECENT_NOTE_CARDS as u32 * 256 - 16,
                    height: 280,
                },
            ));
            self.commit(current.revision, next)?;
            true
        };
        meta.cards_added = true;
        self.save_notes_meta(&meta)?;
        Ok(added)
    }

    /// Tiles added once so no one has to add them: the clipboard history, the
    /// system toggles, the docked terminal and the bottom strip's widgets
    /// (focus timer, now playing, clock), the Mini browser and the last zones
    /// (the Calendar replaces the strip's clock). They go side by side below everything else; a tile
    /// the user removes later is not forced back. Remembered in `setup.json`.
    /// Returns the kinds added (one layout change for all of them).
    pub fn ensure_setup_tiles(&mut self) -> Result<Vec<&'static str>> {
        let path = self.root.join("setup.json");
        let mut setup: Setup = read_optional(&path)?
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default();
        let wanted: [(&'static str, u32, u32, bool); 13] = [
            (CLIPBOARD_KIND, 520, 440, setup.clipboard_added),
            (SYSTEM_TOGGLES_KIND, 240, 600, setup.toggles_added),
            (TERMINAL_KIND, 480, 600, setup.terminal_added),
            (FOCUS_TIMER_KIND, 320, 120, setup.strip_widgets_added),
            (NOW_PLAYING_KIND, 320, 120, setup.strip_widgets_added),
            (CLOCK_KIND, 320, 120, setup.strip_widgets_added),
            (MINI_BROWSER_KIND, 240, 440, setup.mini_browser_added),
            (SYSTEM_MONITOR_KIND, 160, 400, setup.last_zones_added),
            (CALCULATOR_KIND, 240, 240, setup.last_zones_added),
            (TODO_KIND, 280, 260, setup.last_zones_added),
            (FILE_SHELF_KIND, 280, 160, setup.last_zones_added),
            (NOTIFICATIONS_KIND, 320, 120, setup.last_zones_added),
            (CALENDAR_KIND, 320, 120, setup.last_zones_added),
        ];
        if wanted.iter().all(|w| w.3) {
            return Ok(vec![]);
        }
        let current = self.dashboard.clone();
        let below = current
            .modules
            .iter()
            .map(|m| m.placement.y + m.placement.height + 16)
            .max()
            .unwrap_or(0);
        let mut next = current.clone();
        // The Calendar takes the place the clock held until it was built:
        // the strip's clock goes when the Calendar arrives (it shows the time too).
        // Clocks added at other times stay.
        if !setup.last_zones_added
            && !current.modules.iter().any(|m| m.kind == CALENDAR_KIND)
            && let Some(clock) = current.modules.iter().find(|m| m.kind == CLOCK_KIND)
        {
            next.modules.retain(|m| m.id != clock.id);
        }
        let mut added = vec![];
        let mut x = 0;
        for (kind, width, height, done) in wanted {
            if done || current.modules.iter().any(|m| m.kind == kind) {
                continue;
            }
            // A new dashboard gets the Calendar in the clock's place, not both.
            if kind == CLOCK_KIND && !setup.last_zones_added {
                continue;
            }
            let placement = Placement {
                x,
                y: below,
                width,
                height,
            };
            next.modules.push(ModuleInstance::builtin(kind, placement)?);
            added.push(kind);
            x += width + 16;
        }
        if next != current {
            self.commit(current.revision, next)?;
        }
        setup.clipboard_added = true;
        setup.toggles_added = true;
        setup.terminal_added = true;
        setup.strip_widgets_added = true;
        setup.mini_browser_added = true;
        setup.last_zones_added = true;
        replace_file(&path, &serde_json::to_vec_pretty(&setup)?)?;
        Ok(added)
    }

    /// What a widget saved about itself (the focus timer's phase and end time),
    /// or an empty object. Kept in `widgets.json`, apart from the layout, so a timer
    /// tick never changes the layout's revision.
    pub fn widget_state(&self, module: uuid::Uuid) -> Result<serde_json::Value> {
        self.widget_module(module)?;
        Ok(self
            .widget_states()
            .remove(&module.to_string())
            .unwrap_or_else(|| serde_json::json!({})))
    }

    /// Save a widget's state (a JSON object of at most [`WIDGET_STATE_MAX`] bytes).
    /// States of widgets no longer on the dashboard are dropped at the same time.
    pub fn save_widget_state(
        &mut self,
        module: uuid::Uuid,
        state: serde_json::Value,
    ) -> Result<()> {
        self.widget_module(module)?;
        if !state.is_object() || serde_json::to_vec(&state)?.len() > WIDGET_STATE_MAX {
            return Err(Error::Invalid(format!(
                "a widget's state must be a JSON object of at most {WIDGET_STATE_MAX} bytes"
            )));
        }
        let mut states = self.widget_states();
        states.retain(|id, _| {
            self.dashboard
                .modules
                .iter()
                .any(|m| m.id.to_string() == *id)
        });
        states.insert(module.to_string(), state);
        replace_file(
            &self.root.join("widgets.json"),
            &serde_json::to_vec_pretty(&states)?,
        )
    }

    fn widget_module(&self, module: uuid::Uuid) -> Result<()> {
        match self.dashboard.modules.iter().find(|m| m.id == module) {
            Some(m) if is_widget(&m.kind) => Ok(()),
            Some(_) => Err(Error::Invalid("that module is not a widget".into())),
            None => Err(Error::Invalid("unknown module".into())),
        }
    }

    /// A broken or missing `widgets.json` reads as no saved states.
    fn widget_states(&self) -> serde_json::Map<String, serde_json::Value> {
        read_optional(&self.root.join("widgets.json"))
            .ok()
            .flatten()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default()
    }

    /// The first place no note card uses yet.
    pub fn free_note_slot(&self) -> u64 {
        self.free_note_slots(1)[0]
    }

    /// The first `count` places no note card (recent-note card or sticky) uses yet.
    pub fn free_note_slots(&self, count: usize) -> Vec<u64> {
        let used: std::collections::HashSet<u64> = self
            .dashboard
            .modules
            .iter()
            .flat_map(|m| m.slots())
            .collect();
        (0..).filter(|s| !used.contains(s)).take(count).collect()
    }

    /// Change how many stickies a Notes tile holds: new ones are added at its
    /// right end; fewer drops the rightmost ones (their notes stay, among the older notes).
    pub fn set_notes_count(
        &mut self,
        revision: u64,
        module: uuid::Uuid,
        count: usize,
    ) -> Result<u64> {
        if !(1..=NOTES_MAX).contains(&count) {
            return Err(Error::Invalid(format!(
                "a Notes tile holds 1 to {NOTES_MAX} stickies"
            )));
        }
        let mut next = self.dashboard.clone();
        let index = next
            .modules
            .iter()
            .position(|m| m.id == module && m.kind == NOTES_KIND)
            .ok_or_else(|| Error::Invalid("that is not a Notes tile".into()))?;
        let mut slots = next.modules[index].slots();
        if count < slots.len() {
            slots.truncate(count);
        } else {
            slots.extend(self.free_note_slots(count - slots.len()));
        }
        next.modules[index]
            .settings
            .insert("slots".into(), serde_json::Value::from(slots));
        Ok(self.commit(revision, next)?.revision)
    }

    /// The longest row of recent-note cards side by side becomes one Notes
    /// collection holding as many stickies, once, as tall as its shortest card.
    /// Cards elsewhere stay single cards, still in the same order.
    pub fn ensure_notes_collection(&mut self) -> Result<bool> {
        let path = self.root.join("setup.json");
        let mut setup: Setup = read_optional(&path)?
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default();
        if setup.notes_collection {
            return Ok(false);
        }
        let current = self.dashboard.clone();
        let mut all: Vec<&ModuleInstance> = current
            .modules
            .iter()
            .filter(|m| m.kind == RECENT_NOTE_KIND)
            .collect();
        all.sort_by_key(|m| (m.placement.y, m.placement.x));
        // The longest row of cards touching side by side (same top, at most a gap apart).
        let mut best: &[&ModuleInstance] = &[];
        let mut from = 0;
        for i in 1..=all.len() {
            let joined = i < all.len() && {
                let (a, b) = (&all[i - 1].placement, &all[i].placement);
                a.y.abs_diff(b.y) <= 2 && b.x >= a.x + a.width && b.x - (a.x + a.width) <= 24
            };
            if !joined {
                if i - from > best.len() {
                    best = &all[from..i];
                }
                from = i;
            }
        }
        let cards = best;
        let mut merged = false;
        if cards.len() >= 2 {
            // As tall as the shortest card: inside every card's own space, so it covers
            // nothing else (taller cards leave free space below).
            let (first, last) = (&cards[0].placement, &cards[cards.len() - 1].placement);
            let shortest = cards.iter().min_by_key(|m| m.placement.height).unwrap();
            let placement = Placement {
                x: first.x,
                y: first.y,
                width: last.x + last.width - first.x,
                height: shortest.placement.height,
            };
            let ids: Vec<uuid::Uuid> = cards.iter().map(|m| m.id).collect();
            let clear = current
                .modules
                .iter()
                .filter(|m| !ids.contains(&m.id))
                .all(|m| !m.placement.overlaps(&placement));
            if clear {
                let slots: Vec<u64> = cards.iter().filter_map(|m| m.slot()).collect();
                let mut notes = ModuleInstance::notes(&slots, placement);
                if let (Some(a), Some(b), Some(low)) = (
                    cards[0].place(),
                    cards[cards.len() - 1].place(),
                    shortest.place(),
                ) {
                    notes.set_place(Some(Place {
                        left: a.left,
                        top: a.top,
                        right: b.right,
                        bottom: low.bottom,
                    }));
                }
                let mut next = current.clone();
                let at = next
                    .modules
                    .iter()
                    .position(|m| m.id == ids[0])
                    .unwrap_or(0);
                next.modules.retain(|m| !ids.contains(&m.id));
                next.modules.insert(at.min(next.modules.len()), notes);
                self.commit(current.revision, next)?;
                merged = true;
            }
        }
        setup.notes_collection = true;
        replace_file(&path, &serde_json::to_vec_pretty(&setup)?)?;
        Ok(merged)
    }

    /// Would `commit` accept this layout? Lets callers check before side effects.
    pub fn check(&self, expected_revision: u64, next: &Dashboard) -> Result<()> {
        if expected_revision != self.dashboard.revision {
            return Err(Error::Conflict(
                "stale layout revision; reload before editing".into(),
            ));
        }
        next.validate()?;
        if read_optional(&self.root.join("layout.json"))? != self.original {
            return Err(Error::Conflict("layout changed outside Puck".into()));
        }
        Ok(())
    }

    pub fn commit(&mut self, expected_revision: u64, mut next: Dashboard) -> Result<&Dashboard> {
        self.check(expected_revision, &next)?;
        let path = self.root.join("layout.json");
        next.revision = expected_revision
            .checked_add(1)
            .ok_or_else(|| Error::Invalid("revision overflow".into()))?;
        let bytes = serde_json::to_vec_pretty(&next)?;
        if let Some(previous) = &self.original {
            replace_file(&self.root.join("layout.previous.json"), previous)?;
        }
        replace_file(&path, &bytes)?;
        self.original = Some(bytes);
        self.dashboard = next;
        Ok(&self.dashboard)
    }
}

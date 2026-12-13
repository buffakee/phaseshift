//! Versioned, toolkit-independent dashboard description.
use crate::{Error, Result, notes::validate_note_name};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::collections::HashSet;
use uuid::Uuid;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Placement {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
}

impl Placement {
    /// Bounds for a module (at least 120×100, so the reference layout fits
    /// ordinary screens).
    pub fn validate(&self) -> Result<()> {
        self.validate_from(MODULE_MIN_WIDTH, MODULE_MIN_HEIGHT)
    }
    /// Bounds with a given smallest size (widgets may be much smaller).
    pub fn validate_from(&self, min_width: u32, min_height: u32) -> Result<()> {
        if self.width < min_width
            || self.height < min_height
            || self.width > 4096
            || self.height > 4096
            || self.x > 16384
            || self.y > 16384
        {
            return Err(Error::Invalid(
                "placement outside supported logical-pixel bounds".into(),
            ));
        }
        Ok(())
    }
    pub fn overlaps(&self, other: &Self) -> bool {
        self.x < other.x + other.width
            && other.x < self.x + self.width
            && self.y < other.y + other.height
            && other.y < self.y + self.height
    }
}

/// Name of the tile setting holding its [`Place`].
pub const PLACE_SETTING: &str = "place";

/// Where the user put a tile in the settings window, as parts of the screen
/// (0 to 1), so one arrangement fits every screen. PhaseShift turns it into pixels
/// (`ui/LayoutPlan.js`). `right` and `bottom` include the gap to the next tile, so
/// neighbours share exactly the same line. Kept in the tile's `settings`: an earlier
/// Puck (`install.py rollback`) reads past it and uses its own layout.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Place {
    pub left: f64,
    pub top: f64,
    pub right: f64,
    pub bottom: f64,
}

impl Place {
    pub fn validate(&self) -> Result<()> {
        // Also refuses NaN, which compares false with everything.
        let within = |from: f64, to: f64| 0.0 <= from && from < to && to <= 1.0;
        if within(self.left, self.right) && within(self.top, self.bottom) {
            Ok(())
        } else {
            Err(Error::Invalid(
                "a tile's place must be parts of the screen between 0 and 1".into(),
            ))
        }
    }
}

/// Module kind of a tile that shows one note from the notes collection.
pub const NOTE_KIND: &str = "note";
/// Module kind of the parked-windows area. At most one per dashboard: a second
/// copy of the same list would add nothing.
pub const PARKED_WINDOWS_KIND: &str = "parked_windows";
/// Module kind of a recent-note card: shows the note that falls to its place in
/// the automatic order (pinned notes first, then most recently used). `settings.slot`
/// is its place, 0 first; each place at most once.
pub const RECENT_NOTE_KIND: &str = "recent_note";
/// Name of the tile setting holding the user's choices for that one tile, set
/// in Puck Settings: see [`check_options`] for what each module accepts.
pub const OPTIONS_SETTING: &str = "options";
/// The System toggles' buttons, for its `hidden` option.
pub const TOGGLE_NAMES: &[&str] = &[
    "wifi",
    "bluetooth",
    "brightness",
    "audio",
    "night_light",
    "dnd",
    "power_profile",
    "caffeine",
    "power",
];
/// The System monitor's gauges, for its `gauges` option.
pub const GAUGE_NAMES: &[&str] = &["cpu", "temperature", "memory", "disk"];

/// Check one tile's options. Each module has its own; every one is optional
/// (absent: the module's default):
/// - `clock`: `format` "system" | "12h" | "24h"; `seconds`, `date`: true or false.
/// - `focus_timer`: `focus_minutes` 1–180, `short_break_minutes` 1–60,
///   `long_break_minutes` 1–120.
/// - `system_monitor`: `gauges`, a list from [`GAUGE_NAMES`] (in that order on screen);
///   `network`: true or false.
/// - `system_toggles`: `hidden`, a list from [`TOGGLE_NAMES`]; at least one stays shown.
pub fn check_options(kind: &str, options: &Map<String, Value>) -> Result<()> {
    let bad = |why: String| Err(Error::Invalid(format!("{kind} options: {why}")));
    let whole = |value: &Value, from: u64, to: u64| {
        value.as_u64().is_some_and(|n| (from..=to).contains(&n))
    };
    let names = |value: &Value, allowed: &[&str]| -> Option<Vec<String>> {
        let list = value.as_array()?;
        let mut seen = Vec::new();
        for v in list {
            let name = v.as_str()?;
            if !allowed.contains(&name) || seen.iter().any(|s| s == name) {
                return None;
            }
            seen.push(name.to_string());
        }
        Some(seen)
    };
    for (key, value) in options {
        let ok = match (kind, key.as_str()) {
            (CLOCK_KIND, "format") => matches!(value.as_str(), Some("system" | "12h" | "24h")),
            (CLOCK_KIND, "seconds" | "date") => value.is_boolean(),
            (FOCUS_TIMER_KIND, "focus_minutes") => whole(value, 1, 180),
            (FOCUS_TIMER_KIND, "short_break_minutes") => whole(value, 1, 60),
            (FOCUS_TIMER_KIND, "long_break_minutes") => whole(value, 1, 120),
            (SYSTEM_MONITOR_KIND, "gauges") => names(value, GAUGE_NAMES).is_some(),
            (SYSTEM_MONITOR_KIND, "network") => value.is_boolean(),
            (SYSTEM_TOGGLES_KIND, "hidden") => {
                names(value, TOGGLE_NAMES).is_some_and(|hidden| hidden.len() < TOGGLE_NAMES.len())
            }
            _ => return bad(format!("`{key}` is not one of its settings")),
        };
        if !ok {
            return bad(format!("`{key}` cannot be {value}"));
        }
    }
    Ok(())
}

/// Module kind of the Notes collection: one tile holding several stickies
/// side by side. `settings.slots` lists their card places, left to right; each is a card
/// in the same automatic order as a recent-note card's (pinned notes on the rightmost
/// cards, the rest where they were written), so the order stays within the tile.
pub const NOTES_KIND: &str = "notes";
/// Most stickies one Notes tile holds.
pub const NOTES_MAX: usize = 12;
/// How many recent-note cards a dashboard gets by default.
pub const RECENT_NOTE_CARDS: u64 = 5;
/// Module kind of the clipboard history tile. At most one per dashboard, for
/// removable, unlike the parked-windows area; may be placed several times.
pub const CLIPBOARD_KIND: &str = "clipboard";
/// Module kind of the system toggles tile: Wi-Fi, Bluetooth, brightness, audio,
/// night light and power, each a switch showing its state. At most one per dashboard.
pub const SYSTEM_TOGGLES_KIND: &str = "system_toggles";
/// Module kind of the docked terminal: the user's real Alacritty, placed over
/// this tile by the desktop adapter. At most one per dashboard.
pub const TERMINAL_KIND: &str = "terminal";
/// Module kind of the Mini browser: Chromium's app window, placed over this
/// tile by the desktop adapter, with Puck's own URL bar. At most one per dashboard.
pub const MINI_BROWSER_KIND: &str = "mini_browser";
/// Module kind of the System monitor: processor, memory, temperature, disk
/// and network use, read from the kernel by the dashboard. At most one per dashboard.
pub const SYSTEM_MONITOR_KIND: &str = "system_monitor";
/// Module kind of the Calculator. At most one per dashboard.
pub const CALCULATOR_KIND: &str = "calculator";
/// Module kind of the To-do list, kept in `todo.md`. At most one per dashboard.
pub const TODO_KIND: &str = "todo";
/// Module kind of File drag transit, the file shelf. At most one.
pub const FILE_SHELF_KIND: &str = "file_shelf";
/// Widget kind of the recent desktop notifications.
pub const NOTIFICATIONS_KIND: &str = "notifications";
/// Widget kind of the Calendar: date, time and upcoming events.
pub const CALENDAR_KIND: &str = "calendar";
/// Widget kind of a clock showing the time and date.
pub const CLOCK_KIND: &str = "clock";
/// Widget kind of the Pomodoro focus timer.
pub const FOCUS_TIMER_KIND: &str = "focus_timer";
/// Widget kind of the now-playing media widget.
pub const NOW_PLAYING_KIND: &str = "now_playing";
/// Widgets: lighter items placed freely on PhaseShift. They share the
/// layout with modules (same positions, no overlap) but have no frame, may be as
/// small as [`WIDGET_MIN_WIDTH`]×[`WIDGET_MIN_HEIGHT`], and may appear several times.
pub const WIDGET_KINDS: &[&str] = &[
    CLOCK_KIND,
    FOCUS_TIMER_KIND,
    NOW_PLAYING_KIND,
    NOTIFICATIONS_KIND,
    CALENDAR_KIND,
];
/// Built-in modules a dashboard holds at most once, with how a refusal names them. Any
/// other module may be placed several times; these may not: the terminal
/// and the Mini browser are one real window each, placed over their tile, and a second
/// parked-windows area would only repeat the same list.
pub const SINGLE_KINDS: &[(&str, &str)] = &[
    (PARKED_WINDOWS_KIND, "the parked-windows area"),
    (TERMINAL_KIND, "the terminal"),
    (MINI_BROWSER_KIND, "the Mini browser"),
];
/// Built-in modules without settings of their own that `add_module` places, as many
/// times as wanted; widgets are added the same way.
pub const PLAIN_KINDS: &[&str] = &[
    CLIPBOARD_KIND,
    SYSTEM_TOGGLES_KIND,
    SYSTEM_MONITOR_KIND,
    CALCULATOR_KIND,
    TODO_KIND,
    FILE_SHELF_KIND,
];
pub const WIDGET_MIN_WIDTH: u32 = 80;
/// Smallest module size (was 240×180).
pub const MODULE_MIN_WIDTH: u32 = 120;
pub const MODULE_MIN_HEIGHT: u32 = 100;
pub const WIDGET_MIN_HEIGHT: u32 = 32;

/// Whether a kind is a widget rather than a module.
pub fn is_widget(kind: &str) -> bool {
    WIDGET_KINDS.contains(&kind)
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ModuleInstance {
    pub id: Uuid,
    pub kind: String,
    pub placement: Placement,
    #[serde(default)]
    pub settings: Map<String, Value>,
}

impl ModuleInstance {
    /// A tile showing an existing note, referenced by file name.
    pub fn note_tile(note: &str, placement: Placement) -> Self {
        let mut settings = Map::new();
        settings.insert("note".into(), Value::String(note.into()));
        Self {
            id: Uuid::new_v4(),
            kind: NOTE_KIND.into(),
            placement,
            settings,
        }
    }

    /// A built-in tile that has no settings of its own: the parked-windows area, the
    /// clipboard history, the system toggles, or a widget (clock, focus timer, now playing). Note tiles are made with
    /// [`Self::note_tile`] instead.
    pub fn builtin(kind: &str, placement: Placement) -> Result<Self> {
        if !SINGLE_KINDS.iter().any(|(k, _)| *k == kind)
            && !PLAIN_KINDS.contains(&kind)
            && !is_widget(kind)
        {
            return Err(Error::Invalid(format!(
                "{kind:?} is not a built-in module that can be added this way"
            )));
        }
        Ok(Self {
            id: Uuid::new_v4(),
            kind: kind.into(),
            placement,
            settings: Map::new(),
        })
    }

    /// A recent-note card for the given place in the automatic order.
    pub fn recent_note(slot: u64, placement: Placement) -> Self {
        let mut settings = Map::new();
        settings.insert("slot".into(), Value::from(slot));
        Self {
            id: Uuid::new_v4(),
            kind: RECENT_NOTE_KIND.into(),
            placement,
            settings,
        }
    }

    /// Put the tile where the user wants it, or (`None`) back into Puck's own layout.
    pub fn set_place(&mut self, place: Option<Place>) {
        match place {
            Some(p) => {
                self.settings.insert(
                    PLACE_SETTING.into(),
                    serde_json::json!({"left": p.left, "top": p.top, "right": p.right, "bottom": p.bottom}),
                );
            }
            None => {
                self.settings.remove(PLACE_SETTING);
            }
        }
    }

    /// A Notes collection with these card places, left to right.
    pub fn notes(slots: &[u64], placement: Placement) -> Self {
        let mut settings = Map::new();
        settings.insert("slots".into(), Value::from(slots.to_vec()));
        Self {
            id: Uuid::new_v4(),
            kind: NOTES_KIND.into(),
            placement,
            settings,
        }
    }

    /// Where the user put this tile, if anywhere.
    pub fn place(&self) -> Option<Place> {
        self.settings
            .get(PLACE_SETTING)
            .and_then(|p| Place::deserialize(p).ok())
    }

    /// Every card place this tile has: one for a recent-note card, the stickies of a
    /// Notes collection in order, none for anything else.
    pub fn slots(&self) -> Vec<u64> {
        if self.kind == NOTES_KIND {
            return self
                .settings
                .get("slots")
                .and_then(Value::as_array)
                .map(|all| all.iter().filter_map(Value::as_u64).collect())
                .unwrap_or_default();
        }
        self.slot().into_iter().collect()
    }

    /// The place of a recent-note card.
    pub fn slot(&self) -> Option<u64> {
        (self.kind == RECENT_NOTE_KIND)
            .then(|| self.settings.get("slot").and_then(Value::as_u64))
            .flatten()
    }

    /// The note a note tile shows. Tiles saved before notes became a separate
    /// collection have no `note` setting; their file was named `<tile id>.md`.
    pub fn note_name(&self) -> Option<String> {
        if self.kind != NOTE_KIND {
            return None;
        }
        Some(match self.settings.get("note") {
            Some(Value::String(name)) => name.clone(),
            _ => format!("{}.md", self.id),
        })
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Dashboard {
    pub schema_version: u32,
    pub revision: u64,
    pub modules: Vec<ModuleInstance>,
}

impl Default for Dashboard {
    fn default() -> Self {
        Self {
            schema_version: 1,
            revision: 0,
            modules: vec![],
        }
    }
}

impl Dashboard {
    pub fn validate(&self) -> Result<()> {
        if self.schema_version != 1 || self.modules.len() > 128 {
            return Err(Error::Invalid(
                "unsupported schema or more than 128 modules".into(),
            ));
        }
        let mut ids = HashSet::new();
        let mut notes = HashSet::new();
        let mut singles = HashSet::new();
        let mut slots = HashSet::new();
        for (index, module) in self.modules.iter().enumerate() {
            if is_widget(&module.kind) {
                module
                    .placement
                    .validate_from(WIDGET_MIN_WIDTH, WIDGET_MIN_HEIGHT)?;
            } else {
                module.placement.validate()?;
            }
            if let Some(place) = module.settings.get(PLACE_SETTING) {
                Place::deserialize(place)
                    .map_err(|_| Error::Invalid("a tile's place is not understood".into()))?
                    .validate()?;
            }
            if !ids.insert(module.id) || module.kind.is_empty() || module.kind.len() > 128 {
                return Err(Error::Invalid("duplicate id or invalid module kind".into()));
            }
            if module.kind == NOTE_KIND {
                if module
                    .settings
                    .get("note")
                    .is_some_and(|value| !value.is_string())
                {
                    return Err(Error::Invalid(
                        "note tile setting must be a file name".into(),
                    ));
                }
                let name = module.note_name().unwrap_or_default();
                validate_note_name(&name)?;
                // One tile per note keeps two editors from fighting over one file.
                if !notes.insert(name) {
                    return Err(Error::Invalid(
                        "that note is already on the dashboard".into(),
                    ));
                }
            }
            if let Some((kind, name)) = SINGLE_KINDS.iter().find(|(k, _)| *k == module.kind)
                && !singles.insert(*kind)
            {
                return Err(Error::Invalid(format!(
                    "{name} is already on the dashboard"
                )));
            }
            if module.kind == RECENT_NOTE_KIND {
                let slot = module.slot().filter(|s| *s < 32).ok_or_else(|| {
                    Error::Invalid("a recent-note card needs a place from 0 to 31".into())
                })?;
                if !slots.insert(slot) {
                    return Err(Error::Invalid("two recent-note cards share a place".into()));
                }
            }
            if let Some(options) = module.settings.get(OPTIONS_SETTING) {
                let options = options
                    .as_object()
                    .ok_or_else(|| Error::Invalid("a tile's options must be an object".into()))?;
                check_options(&module.kind, options)?;
            }
            if module.kind == NOTES_KIND {
                let given = module
                    .settings
                    .get("slots")
                    .and_then(Value::as_array)
                    .map_or(0, Vec::len);
                let own = module.slots();
                if own.is_empty()
                    || own.len() > NOTES_MAX
                    || own.len() != given
                    || own.iter().any(|s| *s >= 32)
                {
                    return Err(Error::Invalid(format!(
                        "a Notes tile holds 1 to {NOTES_MAX} stickies, each with a place from 0 to 31"
                    )));
                }
                for slot in own {
                    if !slots.insert(slot) {
                        return Err(Error::Invalid("two note cards share a place".into()));
                    }
                }
            }
            if self.modules[..index]
                .iter()
                .any(|other| other.placement.overlaps(&module.placement))
            {
                return Err(Error::Invalid(
                    "that spot overlaps a module or widget".into(),
                ));
            }
        }
        Ok(())
    }
}

/// Built-ins available to create. Unknown saved kinds survive for future extensions.
#[derive(Serialize)]
pub struct ModuleDescriptor {
    pub kind: &'static str,
    /// "module" or "widget".
    pub category: &'static str,
    pub title: &'static str,
    pub source: &'static str,
    pub api_version: u32,
}

pub fn registry() -> Vec<ModuleDescriptor> {
    vec![
        ModuleDescriptor {
            category: "module",
            kind: NOTE_KIND,
            title: "Sticky note (starter)",
            source: "crates/puck-core/src/notes.rs",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "module",
            kind: PARKED_WINDOWS_KIND,
            title: "Parked windows",
            source: "ui/ParkedWindows.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "module",
            kind: RECENT_NOTE_KIND,
            title: "Recent note card",
            source: "ui/NoteCard.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "module",
            kind: CLIPBOARD_KIND,
            title: "Clipboard history",
            source: "ui/ClipboardHistory.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "module",
            kind: SYSTEM_TOGGLES_KIND,
            title: "System toggles",
            source: "ui/SystemToggles.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "module",
            kind: TERMINAL_KIND,
            title: "Terminal (Alacritty, docked)",
            source: "ui/TerminalArea.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "module",
            kind: MINI_BROWSER_KIND,
            title: "Mini browser (Chromium, docked)",
            source: "ui/MiniBrowser.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "module",
            kind: SYSTEM_MONITOR_KIND,
            title: "System monitor",
            source: "ui/SystemMonitor.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "module",
            kind: CALCULATOR_KIND,
            title: "Calculator",
            source: "ui/Calculator.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "module",
            kind: TODO_KIND,
            title: "To-do",
            source: "ui/TodoList.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "module",
            kind: FILE_SHELF_KIND,
            title: "File drag transit",
            source: "ui/FileShelf.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "widget",
            kind: NOTIFICATIONS_KIND,
            title: "Desktop notifications",
            source: "ui/Notifications.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "widget",
            kind: CALENDAR_KIND,
            title: "Calendar",
            source: "ui/CalendarWidget.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "widget",
            kind: CLOCK_KIND,
            title: "Clock",
            source: "ui/ClockWidget.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "widget",
            kind: FOCUS_TIMER_KIND,
            title: "Focus timer",
            source: "ui/FocusTimer.qml",
            api_version: 1,
        },
        ModuleDescriptor {
            category: "widget",
            kind: NOW_PLAYING_KIND,
            title: "Now playing",
            source: "ui/NowPlaying.qml",
            api_version: 1,
        },
    ]
}

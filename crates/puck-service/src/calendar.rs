//! The Calendar widget's upcoming events inside the service. Off unless the
//! service is started with `--calendar on`.
//!
//! The user adds private iCal addresses in the widget; they are kept in the settings
//! file (`~/.config/puck/calendars.json`, readable only by the owner; another file with
//! `--calendar-config`). One background thread fetches every calendar when Puck
//! starts, when one is added, when asked, and every [`FETCH_EVERY`]; between fetches
//! it works out the next two weeks again every minute from what it fetched, so events
//! pass on time. Nothing fetched is written to disk. Read-only: Puck never changes a
//! calendar.
use puck_calendar::{Config, Event, Source, address_hint, fetch, normalise, time::Zone, upcoming};
use puck_core::{Error, Result};
use serde_json::{Value, json};
use std::{
    path::PathBuf,
    sync::{Arc, Condvar, Mutex},
    thread,
    time::{Duration, Instant},
};

/// How often calendars are fetched again.
pub const FETCH_EVERY: Duration = Duration::from_secs(15 * 60);
/// How far ahead events are shown.
pub const AHEAD: i64 = 14 * 86400;
/// Most events listed.
pub const LISTED: usize = 40;
const TICK: Duration = Duration::from_secs(60);

struct State {
    enabled: bool,
    config_path: PathBuf,
    /// Problems by calendar (or with the settings file), shown in the widget.
    problems: Vec<String>,
    /// Fetched text per calendar, in the settings' order (None: not fetched).
    texts: Vec<Option<String>>,
    sources: Vec<Source>,
    events: Vec<Event>,
    fetching: bool,
    /// Seconds since 1970 of the last completed fetch.
    updated: Option<i64>,
    fetch_now: bool,
}

/// The service's handle on the calendars.
pub struct Calendar {
    state: Mutex<State>,
    wake: Condvar,
    announce: Box<dyn Fn(&Value) + Send + Sync>,
}

fn now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

impl Calendar {
    pub fn off() -> Arc<Self> {
        Arc::new(Self {
            state: Mutex::new(State {
                enabled: false,
                config_path: PathBuf::new(),
                problems: vec![],
                texts: vec![],
                sources: vec![],
                events: vec![],
                fetching: false,
                updated: None,
                fetch_now: false,
            }),
            wake: Condvar::new(),
            announce: Box::new(|_| {}),
        })
    }

    /// Start the calendar thread with the settings file at `config_path`.
    pub fn start(
        config_path: PathBuf,
        announce: impl Fn(&Value) + Send + Sync + 'static,
    ) -> Arc<Self> {
        let me = Arc::new(Self {
            state: Mutex::new(State {
                enabled: true,
                config_path,
                problems: vec![],
                texts: vec![],
                sources: vec![],
                events: vec![],
                fetching: false,
                updated: None,
                fetch_now: true,
            }),
            wake: Condvar::new(),
            announce: Box::new(announce),
        });
        let weak = Arc::downgrade(&me);
        thread::spawn(move || {
            let mut last_fetch: Option<Instant> = None;
            loop {
                let Some(me) = weak.upgrade() else { return };
                let due = {
                    let state = me.state.lock().unwrap();
                    state.fetch_now || last_fetch.is_none_or(|t| t.elapsed() >= FETCH_EVERY)
                };
                if due {
                    me.fetch_all();
                    last_fetch = Some(Instant::now());
                } else {
                    me.recompute();
                }
                // Sleep until the next minute or until woken by a request.
                let state = me.state.lock().unwrap();
                if !state.fetch_now {
                    let _ = me.wake.wait_timeout(state, TICK).unwrap();
                }
            }
        });
        me
    }

    fn fetch_all(&self) {
        let path = {
            let mut state = self.state.lock().unwrap();
            state.fetch_now = false;
            state.fetching = true;
            state.config_path.clone()
        };
        self.announce_now();
        let (sources, mut problems) = match Config::load(&path) {
            Ok(config) => (config.calendars, vec![]),
            Err(problem) => (vec![], vec![problem]),
        };
        let mut texts = vec![];
        for source in &sources {
            match fetch(&source.address) {
                Ok(text) => texts.push(Some(text)),
                Err(problem) => {
                    problems.push(format!("{}: {problem}", source.name));
                    texts.push(None);
                }
            }
        }
        {
            let mut state = self.state.lock().unwrap();
            state.sources = sources;
            state.texts = texts;
            state.problems = problems;
            state.fetching = false;
            state.updated = Some(now());
        }
        self.recompute();
        self.announce_now();
    }

    /// Work out the upcoming events again from what was fetched. Announces a change.
    fn recompute(&self) {
        let local = Zone::local();
        let changed = {
            let mut state = self.state.lock().unwrap();
            let from = now();
            let mut events: Vec<Event> = state
                .sources
                .iter()
                .zip(&state.texts)
                .filter_map(|(source, text)| text.as_ref().map(|t| (source, t)))
                .flat_map(|(source, text)| upcoming(text, &source.name, from, from + AHEAD, &local))
                .collect();
            events.sort_by(|a, b| (a.start, &a.title).cmp(&(b.start, &b.title)));
            events.truncate(LISTED);
            let changed = events != state.events;
            state.events = events;
            changed
        };
        if changed {
            self.announce_now();
        }
    }

    fn announce_now(&self) {
        let status = self.status();
        (self.announce)(&status);
    }

    /// Calendars (by name and site only: their addresses are secrets), the upcoming
    /// events, problems and when it last fetched.
    pub fn status(&self) -> Value {
        let state = self.state.lock().unwrap();
        if !state.enabled {
            return json!({"enabled": false, "calendars": [], "events": [], "fetching": false,
                          "updated": null,
                          "problem": "the calendar is off in this Puck service (start it with --calendar on)"});
        }
        let calendars: Vec<Value> = state
            .sources
            .iter()
            .map(|s| json!({"name": s.name, "site": address_hint(&s.address)}))
            .collect();
        json!({"enabled": true, "calendars": calendars, "events": state.events,
               "fetching": state.fetching, "updated": state.updated,
               "problem": state.problems.join("\n")})
    }

    fn change(&self, edit: impl FnOnce(&mut Config) -> Result<()>) -> Result<Value> {
        let path = {
            let state = self.state.lock().unwrap();
            if !state.enabled {
                return Err(Error::Invalid(
                    "the calendar is off in this Puck service (start it with --calendar on)".into(),
                ));
            }
            state.config_path.clone()
        };
        let mut config = Config::load(&path).map_err(Error::Invalid)?;
        edit(&mut config)?;
        config.save(&path).map_err(Error::Invalid)?;
        self.refresh()
    }

    /// Add a calendar by its private iCal address. It is fetched at once.
    pub fn add(&self, address: &str, name: Option<String>) -> Result<Value> {
        let address = address.trim().to_string();
        normalise(&address).map_err(Error::Invalid)?;
        self.change(|config| {
            if config.calendars.iter().any(|s| s.address == address) {
                return Err(Error::Invalid("that calendar is already added".into()));
            }
            if config.calendars.len() >= 20 {
                return Err(Error::Invalid("at most 20 calendars".into()));
            }
            let name = name
                .map(|n| n.trim().to_string())
                .filter(|n| !n.is_empty())
                .unwrap_or_else(|| format!("Calendar {}", config.calendars.len() + 1));
            config.calendars.push(Source { name, address });
            Ok(())
        })
    }

    /// Remove the calendar at this place in the list.
    pub fn remove(&self, index: usize) -> Result<Value> {
        self.change(|config| {
            if index >= config.calendars.len() {
                return Err(Error::Invalid("no such calendar".into()));
            }
            config.calendars.remove(index);
            Ok(())
        })
    }

    /// Fetch every calendar again now (in the background).
    pub fn refresh(&self) -> Result<Value> {
        {
            let mut state = self.state.lock().unwrap();
            if !state.enabled {
                return Err(Error::Invalid(
                    "the calendar is off in this Puck service (start it with --calendar on)".into(),
                ));
            }
            state.fetch_now = true;
            state.fetching = true;
        }
        self.wake.notify_all();
        Ok(self.status())
    }
}

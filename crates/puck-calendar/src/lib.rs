//! The Calendar widget's upcoming events: read from the private iCal
//! (`.ics`) addresses the user adds, which Google, Outlook, Proton, Fastmail,
//! Nextcloud and most other calendar services offer. Read-only.
//!
//! * `ics.rs`: reading iCalendar text.
//! * `rrule.rs`: repeating events.
//! * `time.rs`: dates and time zones (the system's zone files).
//! * here: events in a time window ([`upcoming`]), the settings file listing the
//!   addresses ([`Config`]), and fetching a calendar ([`fetch`], with `curl`).
//!
//! Supported: single and repeating events, all-day events, time zones by IANA name
//! or described in the file (VTIMEZONE), excluded dates (EXDATE), extra dates
//! (RDATE), moved or changed occurrences (RECURRENCE-ID), cancelled events. Not
//! supported: hourly and finer repeats and a few rare rule parts (`rrule.rs`); such
//! an event shows only its first occurrence.
pub mod ics;
pub mod rrule;
pub mod time;

use ics::{Component, Property, Stamp, parse_duration, parse_stamp, unescape};
use serde::{Deserialize, Serialize};
use std::{
    collections::{HashMap, HashSet},
    path::Path,
};
use time::{Civil, PosixRule, RuleDay, Zone};

/// One occurrence of an event.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Event {
    /// The name of the calendar it came from.
    pub calendar: String,
    pub title: String,
    pub location: String,
    /// Seconds since 1970, UTC.
    pub start: i64,
    pub end: i64,
    pub all_day: bool,
}

/// Zones named in one calendar file, looked up once.
struct Zones<'a> {
    root: &'a Component,
    local: &'a Zone,
    cache: HashMap<String, Zone>,
}

impl Zones<'_> {
    fn get(&mut self, tzid: &str) -> Zone {
        if let Some(zone) = self.cache.get(tzid) {
            return zone.clone();
        }
        let zone = Zone::named(tzid)
            .or_else(|| zone_from_vtimezone(self.root, tzid))
            .unwrap_or_else(|| self.local.clone());
        self.cache.insert(tzid.to_string(), zone.clone());
        zone
    }

    /// A date-time property as an instant, and whether it was a date only.
    fn instant(&mut self, property: &Property) -> Option<(i64, bool, Stamp, Zone)> {
        let stamp = parse_stamp(&property.value)?;
        let zone = if stamp.utc {
            Zone::utc()
        } else if stamp.date_only {
            self.local.clone()
        } else if let Some(tzid) = property.param("TZID") {
            self.get(tzid)
        } else {
            // Floating: the same wall-clock time wherever you are.
            self.local.clone()
        };
        Some((zone.to_utc(stamp.civil), stamp.date_only, stamp, zone))
    }
}

/// A zone from the file's own VTIMEZONE (for names the system does not know, like
/// Outlook's "W. Europe Standard Time"): the latest STANDARD and DAYLIGHT parts with
/// yearly rules become one summer-time rule.
fn zone_from_vtimezone(root: &Component, tzid: &str) -> Option<Zone> {
    let mut zones = vec![];
    root.find_all("VTIMEZONE", &mut zones);
    let vtz = zones
        .into_iter()
        .find(|z| z.get("TZID").is_some_and(|p| p.value == tzid))?;
    let latest = |name: &str| {
        vtz.children
            .iter()
            .filter(|c| c.name == name)
            .max_by_key(|c| {
                c.get("DTSTART")
                    .and_then(|p| parse_stamp(&p.value))
                    .map(|s| s.civil)
            })
    };
    let offset = |c: &Component, name: &str| -> Option<i64> {
        let v = c.get(name)?.value.trim().to_string();
        let (sign, digits) = match v.as_bytes().first()? {
            b'-' => (-1, &v[1..]),
            b'+' => (1, &v[1..]),
            _ => (1, &v[..]),
        };
        let h: i64 = digits.get(..2)?.parse().ok()?;
        let m: i64 = digits.get(2..4)?.parse().ok()?;
        let s: i64 = digits.get(4..6).and_then(|x| x.parse().ok()).unwrap_or(0);
        Some(sign * (h * 3600 + m * 60 + s))
    };
    let standard = latest("STANDARD")?;
    let std_offset = offset(standard, "TZOFFSETTO")?;
    let Some(daylight) = latest("DAYLIGHT") else {
        return Some(Zone::fixed(std_offset));
    };
    let change = |c: &Component| -> Option<(RuleDay, i64)> {
        let rule = rrule::parse(&c.get("RRULE")?.value)?;
        let month = *rule.by_month.first()?;
        let &(position, wd) = rule.by_day.first()?;
        let week = if position < 0 {
            5
        } else {
            position.clamp(1, 5) as u32
        };
        let start = parse_stamp(&c.get("DTSTART")?.value)?.civil;
        let time = (start.hour * 3600 + start.minute * 60 + start.second) as i64;
        // rrule weekdays: 0 Monday; POSIX: 0 Sunday.
        Some((RuleDay::MonthWeekDay(month, week, (wd + 1) % 7), time))
    };
    let dst_offset = offset(daylight, "TZOFFSETTO")?;
    match (change(daylight), change(standard)) {
        (Some((start, start_time)), Some((end, end_time))) => Some(Zone::from_rule(PosixRule {
            std_offset,
            dst: Some((dst_offset, start, start_time, end, end_time)),
        })),
        _ => Some(Zone::fixed(std_offset)),
    }
}

fn text_of(event: &Component, name: &str) -> String {
    event
        .get(name)
        .map(|p| unescape(&p.value).trim().to_string())
        .unwrap_or_default()
}

/// Instants listed in EXDATE or RDATE properties (comma lists, each with its zone).
fn listed(event: &Component, name: &str, zones: &mut Zones) -> Vec<(i64, bool)> {
    let mut out = vec![];
    for property in event.all(name) {
        for value in property.value.split(',') {
            let single = Property {
                value: value.to_string(),
                ..property.clone()
            };
            if let Some((at, date_only, _, _)) = zones.instant(&single) {
                out.push((at, date_only));
            }
        }
    }
    out
}

/// Occurrences of the events in one calendar file that overlap `[from, to)`, by
/// start. `local` is the desktop's zone (all-day and floating times).
pub fn upcoming(text: &str, calendar: &str, from: i64, to: i64, local: &Zone) -> Vec<Event> {
    let root = ics::parse(text);
    let mut zones = Zones {
        root: &root,
        local,
        cache: HashMap::new(),
    };
    let mut events = vec![];
    root.find_all("VEVENT", &mut events);
    // Occurrences changed or cancelled individually: (UID, original start).
    let mut overridden: HashSet<(String, i64)> = HashSet::new();
    for event in &events {
        if let Some(id) = event.get("RECURRENCE-ID")
            && let Some((at, ..)) = zones.instant(id)
        {
            overridden.insert((text_of(event, "UID"), at));
        }
    }
    let mut out = vec![];
    for event in events {
        if text_of(event, "STATUS").eq_ignore_ascii_case("CANCELLED") {
            continue;
        }
        let Some((start, all_day, stamp, zone)) =
            event.get("DTSTART").and_then(|p| zones.instant(p))
        else {
            continue;
        };
        let duration = match event.get("DTEND").and_then(|p| zones.instant(p)) {
            Some((end, ..)) if end > start => end - start,
            _ => event
                .get("DURATION")
                .and_then(|p| parse_duration(&p.value))
                .filter(|d| *d > 0)
                .unwrap_or(if all_day { 86400 } else { 0 }),
        };
        let uid = text_of(event, "UID");
        let title = match text_of(event, "SUMMARY") {
            t if t.is_empty() => "(No title)".to_string(),
            t => t,
        };
        let location = text_of(event, "LOCATION");
        let mut starts: Vec<i64> = vec![];
        let rule = if event.get("RECURRENCE-ID").is_some() {
            None
        } else {
            event.get("RRULE").and_then(|p| rrule::parse(&p.value))
        };
        if let Some(rule) = rule {
            // Wall-clock window in the event's own zone, with a day's margin each side.
            let wall = |t: i64| Civil::from_seconds(t + zone.offset_at(t));
            let from_wall = wall(from - duration - 86400);
            let until_wall = wall(to + 86400);
            let until = rule.until.as_deref().and_then(parse_stamp);
            let ends = |c: Civil| match until {
                Some(u) if u.utc => zone.to_utc(c) > zone_utc(u),
                Some(u) if u.date_only => c.days() > u.civil.days(),
                Some(u) => c > u.civil,
                None => false,
            };
            for occurrence in rrule::expand(&rule, stamp.civil, from_wall, until_wall, 2000, &ends)
            {
                starts.push(if all_day {
                    local.to_utc(occurrence)
                } else {
                    zone.to_utc(occurrence)
                });
            }
        } else {
            starts.push(start);
        }
        for (extra, _) in listed(event, "RDATE", &mut zones) {
            if !starts.contains(&extra) {
                starts.push(extra);
            }
        }
        let excluded: Vec<(i64, bool)> = listed(event, "EXDATE", &mut zones);
        let is_override = event.get("RECURRENCE-ID").is_some();
        for at in starts {
            let excluded_here = excluded.iter().any(|&(x, date_only)| {
                x == at
                    || (date_only
                        && Civil::from_seconds(x + local.offset_at(x)).days()
                            == Civil::from_seconds(at + local.offset_at(at)).days())
            });
            if excluded_here || (!is_override && overridden.contains(&(uid.clone(), at))) {
                continue;
            }
            let end = at + duration;
            // Overlaps the window (an event of no length counts at its start).
            if (end > from || (duration == 0 && at >= from)) && at < to {
                out.push(Event {
                    calendar: calendar.to_string(),
                    title: title.clone(),
                    location: location.clone(),
                    start: at,
                    end,
                    all_day,
                });
            }
        }
    }
    out.sort_by(|a, b| (a.start, &a.title).cmp(&(b.start, &b.title)));
    out
}

fn zone_utc(stamp: Stamp) -> i64 {
    stamp.civil.as_seconds()
}

/// One calendar the user added.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Source {
    pub name: String,
    /// `https://…`, `webcal://…`, `file://…` or an absolute path. Private: whoever
    /// has a calendar's secret address can read it.
    pub address: String,
}

/// The settings file, `~/.config/puck/calendars.json`, written by Puck when a
/// calendar is added in the widget (it can also be edited by hand):
/// `{"calendars": [{"name": "Personal", "address": "https://…/basic.ics"}]}`.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Config {
    #[serde(default)]
    pub calendars: Vec<Source>,
}

impl Config {
    /// A missing file is an empty list; a broken one is an error (and is left alone).
    pub fn load(path: &Path) -> Result<Self, String> {
        match std::fs::read(path) {
            Ok(bytes) => serde_json::from_slice(&bytes)
                .map_err(|e| format!("{} could not be read: {e}", path.display())),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Self::default()),
            Err(e) => Err(format!("{}: {e}", path.display())),
        }
    }

    /// Saved readable only by the owner (the addresses are secrets).
    pub fn save(&self, path: &Path) -> Result<(), String> {
        use std::{io::Write, os::unix::fs::OpenOptionsExt};
        let parent = path.parent().ok_or("no folder for the calendar settings")?;
        std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        let staged = parent.join(".calendars.json.new");
        let mut file = std::fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&staged)
            .map_err(|e| e.to_string())?;
        let bytes = serde_json::to_vec_pretty(self).map_err(|e| e.to_string())?;
        file.write_all(&bytes).map_err(|e| e.to_string())?;
        file.sync_all().map_err(|e| e.to_string())?;
        std::fs::rename(&staged, path).map_err(|e| e.to_string())
    }
}

/// Whether an address is one Puck can read; also gives the form it is fetched from.
pub fn normalise(address: &str) -> Result<String, String> {
    let a = address.trim();
    if let Some(rest) = a.strip_prefix("webcal://") {
        return Ok(format!("https://{rest}"));
    }
    if a.starts_with("https://") || a.starts_with("http://") || a.starts_with("file:///") {
        return Ok(a.to_string());
    }
    if a.starts_with('/') {
        return Ok(a.to_string());
    }
    Err("a calendar address starts with https://, webcal:// or / (a file)".into())
}

/// What the widget shows for an address without giving the secret away: the site's
/// name, or the file's name.
pub fn address_hint(address: &str) -> String {
    let a = address.trim();
    for scheme in ["https://", "http://", "webcal://"] {
        if let Some(rest) = a.strip_prefix(scheme) {
            return rest.split(['/', '?', '#']).next().unwrap_or("").to_string();
        }
    }
    Path::new(a.strip_prefix("file://").unwrap_or(a))
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default()
}

/// Largest calendar accepted, in bytes.
pub const MAX_CALENDAR: u64 = 20 * 1024 * 1024;

/// The calendar's text: files are read, web addresses fetched with `curl` (30
/// seconds at most, HTTPS or HTTP only, redirects followed).
pub fn fetch(address: &str) -> Result<String, String> {
    let address = normalise(address)?;
    let bytes = if address.starts_with("http") {
        let output = std::process::Command::new("curl")
            .args([
                "--silent",
                "--show-error",
                "--fail",
                "--location",
                "--max-time",
                "30",
                "--max-filesize",
                &MAX_CALENDAR.to_string(),
                "--proto",
                "=https,http",
                "--proto-redir",
                "=https,http",
                "--url",
                &address,
            ])
            .stdin(std::process::Stdio::null())
            .output()
            .map_err(|e| format!("could not run curl: {e}"))?;
        if !output.status.success() {
            let error = String::from_utf8_lossy(&output.stderr).trim().to_string();
            // curl's message names the address; keep the secret part out of it.
            return Err(format!(
                "could not fetch the calendar from {}: {}",
                address_hint(&address),
                error.replace(&address, &address_hint(&address))
            ));
        }
        output.stdout
    } else {
        let path = address.strip_prefix("file://").unwrap_or(&address);
        let meta = std::fs::metadata(path).map_err(|e| format!("{path}: {e}"))?;
        if meta.len() > MAX_CALENDAR {
            return Err(format!("{path} is too large for a calendar"));
        }
        std::fs::read(path).map_err(|e| format!("{path}: {e}"))?
    };
    let text = String::from_utf8_lossy(&bytes).into_owned();
    if !text.contains("BEGIN:VCALENDAR") {
        return Err(format!(
            "{} did not give a calendar (is it the iCal / .ics address?)",
            address_hint(&address)
        ));
    }
    Ok(text)
}

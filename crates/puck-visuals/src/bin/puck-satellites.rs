// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
// If a copy of the MPL was not distributed with this file, You can obtain one at
// https://mozilla.org/MPL/2.0/.
//
//! `puck-satellites [--near LAT,LON] [--only NAMES] [--demo] [--ascii] [--fps N]`:
//! satellites moving over a world map, full screen. This is Cybercenter's Orbital
//! channel as a program of its own (Puck). The view is Cybercenter's; this file
//! only runs it.
//!
//! Data: CelesTrak's public orbit data (free, no account), downloaded every 6 hours;
//! positions are worked out on this computer every second (SGP4), as Cybercenter does.
//! `--demo` shows made-up orbits and fetches nothing.

use crossterm::event::{KeyCode, KeyEvent};
use puck_visuals::{
    app::{self, Frame, Options, Visual},
    boards,
    map_proj::AirProjection,
    model::{Snapshot, now},
    orbit,
    providers::{Feed, FeedKind, Update, interpolate, satellites},
    scenes::Kind,
    tracking::Tracking,
};
use ratatui::{buffer::Buffer, layout::Rect};
use std::collections::BTreeMap;

const USAGE: &str = "usage: puck-satellites [--near LAT,LON] [--only NAMES] [--demo] [--ascii] [--fps 1..60]\n\n\
    Satellites moving over a world map (CelesTrak orbit data, downloaded every 6 hours).\n\
    --near LAT,LON   your place, for the overhead-pass radar (v), e.g. --near 51.5,-0.12\n\
    --only NAMES     only these satellites: names or catalogue numbers, comma separated,\n\
                     e.g. --only ISS,HUBBLE\n\
    Keys: ←/→ next satellite · +/- zoom · m map style · v radar/list · t tour · Space pause · q quit";

struct Satellites {
    feed: Option<Feed>,
    selection: Vec<String>,
    snapshots: BTreeMap<String, Snapshot>,
    /// The orbits from the last download, and positions for this second and the next.
    orbits: Vec<sgp4::Elements>,
    worked_out_for: u64,
    current: Vec<puck_visuals::model::Point>,
    following: Vec<puck_visuals::model::Point>,
    tracking: Tracking,
    projection: AirProjection,
    observer: Option<(f64, f64)>,
    next: Option<u64>,
    problem: Option<String>,
}

impl Satellites {
    /// Moves the satellites: positions for this second and the next, blended smoothly.
    fn move_satellites(&mut self) {
        let Some(snap) = self.snapshots.get_mut("satellites") else {
            return;
        };
        if self.orbits.is_empty() {
            return;
        }
        let moment = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs_f64();
        let second = moment as u64;
        if self.worked_out_for != second {
            self.worked_out_for = second;
            let at = |t| satellites::element_positions(&self.orbits, t, &self.selection);
            self.current = at(second).unwrap_or_default();
            self.following = at(second + 1).unwrap_or_default();
        }
        snap.points = interpolate(&self.current, &self.following, moment.fract());
    }
}

impl Visual for Satellites {
    fn name(&self) -> &str {
        "SATELLITE TRACKER"
    }

    fn status(&self, frame: &Frame) -> String {
        if frame.demo {
            return "DEMO · made-up orbits".into();
        }
        let Some(s) = self
            .snapshots
            .get("satellites")
            .filter(|s| !s.points.is_empty())
        else {
            return match &self.problem {
                Some(_) => "no orbit data yet".into(),
                None => "asking for orbits…".into(),
            };
        };
        let mut text = format!("{} · {} satellites", s.source, s.points.len());
        if let Some(next) = self.next {
            let hours = next.saturating_sub(now()) as f64 / 3600.0;
            text += &format!(" · new orbits in {hours:.0} h");
        }
        if self.problem.is_some() {
            text += " · last download failed";
        }
        text
    }

    // The map shows its own keys (←/→, +/-, M, V, T) on its last line.
    fn hints(&self, wide: bool) -> &'static str {
        if wide {
            "Space pause · q quit"
        } else {
            "q quit"
        }
    }

    fn update(&mut self, frame: &Frame) {
        if frame.demo {
            let mut snap = Snapshot {
                id: "satellites".into(),
                source: "LOCAL DISPLAY DATA // generated in terminal".into(),
                ..Snapshot::default()
            };
            snap.points = (0..23)
                .map(|i| orbit::demo(i, frame.seed, frame.tick))
                .collect();
            snap.lines
                .push(format!("{} VISUAL ORBITS", snap.points.len()));
            self.snapshots.insert("satellites".into(), snap);
            return;
        }
        let selection = self.selection.clone();
        let feed = self
            .feed
            .get_or_insert_with(|| Feed::start(FeedKind::Satellites { selection }));
        match feed.latest() {
            Some(Update::Orbits(snap, orbits, next)) => {
                self.snapshots.insert("satellites".into(), snap);
                self.orbits = orbits;
                self.worked_out_for = 0;
                self.next = Some(next);
                self.problem = None;
            }
            Some(Update::Data(snap, next)) => {
                // Positions without orbits: shown, but they will not move.
                self.snapshots.insert("satellites".into(), snap);
                self.next = Some(next);
                self.problem = None;
            }
            Some(Update::Failed(message, next)) => {
                self.next = Some(next);
                let s = self
                    .snapshots
                    .entry("satellites".into())
                    .or_insert_with(|| Snapshot {
                        id: "satellites".into(),
                        ..Snapshot::default()
                    });
                // Known orbits keep working; say what went wrong above them.
                s.error = Some(if self.orbits.is_empty() {
                    format!("NO DATA: {message}")
                } else {
                    format!("DOWNLOAD FAILED: {message}")
                });
                self.problem = Some(message);
            }
            None => {}
        }
        self.move_satellites();
    }

    fn key(&mut self, key: KeyEvent, frame: &Frame) {
        match key.code {
            KeyCode::Char('m' | 'M') => {
                self.projection = self.projection.step(key.code == KeyCode::Char('m'))
            }
            KeyCode::Left
            | KeyCode::Right
            | KeyCode::Char('t' | 'T' | 'v' | 'V' | '+' | '=' | '-') => {
                if let Some(s) = self.snapshots.get("satellites") {
                    self.tracking
                        .action(Kind::Satellites, s, frame.tick, key.code);
                    // The radar shows passes over your place: skip it without --near.
                    if self.tracking.radar && self.observer.is_none() && !frame.demo {
                        self.tracking
                            .action(Kind::Satellites, s, frame.tick, key.code);
                    }
                }
            }
            _ => {}
        }
    }

    fn draw(&mut self, buf: &mut Buffer, area: Rect, frame: &Frame) {
        let mut state = app::scene(frame, &self.snapshots);
        state.air_projection = self.projection;
        state.tracking = Some(&self.tracking);
        state.observer = match self.observer {
            Some((lat, lon)) => ("HERE", lat, lon),
            // Demo mode's radar needs a place: an illustrative one.
            None if frame.demo => ("DEMO", 51.5, 0.0),
            None => ("", 0.0, 0.0),
        };
        boards::satellite_board(buf, area, &state);
    }
}

fn main() -> std::process::ExitCode {
    let mut observer = None;
    let mut bad_near = false;
    let mut selection = Vec::new();
    let options = Options::parse(std::env::args().skip(1), |arg, rest| match arg {
        "--near" => {
            observer = rest.next().and_then(|v| app::parse_near(&v));
            bad_near = observer.is_none();
            true
        }
        "--only" => {
            selection = rest
                .next()
                .unwrap_or_default()
                .split(',')
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
                .collect();
            true
        }
        "--help" | "-h" => {
            println!("{USAGE}");
            std::process::exit(0);
        }
        _ => false,
    });
    let options = match options {
        Ok(_) if bad_near => Err("--near takes LAT,LON, e.g. 51.5,-0.12".into()),
        other => other,
    };
    let options = match options {
        Ok(o) => o,
        Err(e) => {
            eprintln!("puck-satellites: {e}\n\n{USAGE}");
            return std::process::ExitCode::FAILURE;
        }
    };
    let mut satellites = Satellites {
        feed: None,
        selection,
        snapshots: BTreeMap::new(),
        orbits: Vec::new(),
        worked_out_for: 0,
        current: Vec::new(),
        following: Vec::new(),
        tracking: Tracking::default(),
        projection: AirProjection::default(),
        observer,
        next: None,
        problem: None,
    };
    match app::run(&mut satellites, &options) {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("puck-satellites: {e}");
            std::process::ExitCode::FAILURE
        }
    }
}

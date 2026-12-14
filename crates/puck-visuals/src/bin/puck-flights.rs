// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
// If a copy of the MPL was not distributed with this file, You can obtain one at
// https://mozilla.org/MPL/2.0/.
//
//! `puck-flights [--near LAT,LON] [--demo] [--ascii] [--fps N]`: live aircraft on a
//! world map, full screen. This is Cybercenter's Air Traffic channel as a program of its
//! own (Puck). The view is Cybercenter's; this file only runs it.
//!
//! Data: OpenSky's public feed, else adsb.lol around `--near` (both free, no account),
//! asked about every 15 minutes, as Cybercenter does without an account. `--demo` shows
//! made-up aircraft and fetches nothing.

use crossterm::event::{KeyCode, KeyEvent};
use puck_visuals::{
    app::{self, Frame, Options, Visual},
    boards, demo,
    map_proj::AirProjection,
    model::{Snapshot, now},
    providers::{Feed, FeedKind, Update},
    scenes::Kind,
    tracking::Tracking,
};
use ratatui::{buffer::Buffer, layout::Rect};
use std::collections::BTreeMap;

const USAGE: &str = "usage: puck-flights [--near LAT,LON] [--demo] [--ascii] [--fps 1..60]\n\n\
    Live aircraft on a world map (OpenSky, else adsb.lol; about every 15 minutes).\n\
    --near puts aircraft around that place first, e.g. --near 40.71,-74.01 for New York.\n\
    Keys: ←/→ next aircraft · +/- zoom · m map style · v list · t tour · Space pause · q quit";

struct Flights {
    feed: Option<Feed>,
    snapshots: BTreeMap<String, Snapshot>,
    tracking: Tracking,
    projection: AirProjection,
    observer: Option<(f64, f64)>,
    /// When the next request is due, and the last problem, for the name line.
    next: Option<u64>,
    problem: Option<String>,
}

impl Visual for Flights {
    fn name(&self) -> &str {
        "FLIGHT TRACKER"
    }

    fn status(&self, frame: &Frame) -> String {
        if frame.demo {
            return "DEMO · made-up aircraft".into();
        }
        let Some(s) = self.snapshots.get("flights") else {
            return "asking for aircraft…".into();
        };
        let mut text = format!("{} · {} aircraft", s.source, s.points.len());
        if let Some(next) = self.next {
            text += &format!(" · next in {} min", next.saturating_sub(now()).div_ceil(60));
        }
        if self.problem.is_some() {
            text += " · last update failed";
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
                id: "flights".into(),
                source: "LOCAL DISPLAY DATA // generated in terminal".into(),
                ..Snapshot::default()
            };
            snap.points = demo::aircraft(frame.seed, frame.tick, 36);
            snap.lines
                .push(format!("TRACKING {} AIRCRAFT", snap.points.len()));
            self.snapshots.insert("flights".into(), snap);
            return;
        }
        let feed = self.feed.get_or_insert_with(|| {
            Feed::start(FeedKind::Flights {
                observer: self.observer,
            })
        });
        match feed.latest() {
            Some(Update::Data(snap, next)) => {
                self.snapshots.insert("flights".into(), snap);
                self.next = Some(next);
                self.problem = None;
            }
            Some(Update::Failed(message, next)) => {
                self.next = Some(next);
                // Keep showing the last aircraft; say what went wrong above them.
                if let Some(s) = self.snapshots.get_mut("flights") {
                    s.error = Some(format!("UPDATE FAILED: {message}"));
                } else {
                    let mut s = Snapshot {
                        id: "flights".into(),
                        ..Snapshot::default()
                    };
                    s.error = Some(format!("NO DATA: {message}"));
                    self.snapshots.insert("flights".into(), s);
                }
                self.problem = Some(message);
            }
            Some(Update::Orbits(..)) | None => {}
        }
    }

    fn key(&mut self, key: KeyEvent, frame: &Frame) {
        match key.code {
            KeyCode::Char('m' | 'M') => {
                self.projection = self.projection.step(key.code == KeyCode::Char('m'))
            }
            KeyCode::Left
            | KeyCode::Right
            | KeyCode::Char('t' | 'T' | 'v' | 'V' | '+' | '=' | '-') => {
                if let Some(s) = self.snapshots.get("flights") {
                    self.tracking.action(Kind::Flights, s, frame.tick, key.code);
                }
            }
            _ => {}
        }
    }

    fn draw(&mut self, buf: &mut Buffer, area: Rect, frame: &Frame) {
        let mut state = app::scene(frame, &self.snapshots);
        state.air_projection = self.projection;
        state.tracking = Some(&self.tracking);
        if let Some((lat, lon)) = self.observer {
            state.observer = ("HERE", lat, lon);
        }
        boards::flight_board(buf, area, &state);
    }
}

fn main() -> std::process::ExitCode {
    let mut observer = None;
    let mut bad_near = false;
    let options = Options::parse(std::env::args().skip(1), |arg, rest| match arg {
        "--near" => {
            observer = rest.next().and_then(|v| app::parse_near(&v));
            bad_near = observer.is_none();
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
            eprintln!("puck-flights: {e}\n\n{USAGE}");
            return std::process::ExitCode::FAILURE;
        }
    };
    let mut flights = Flights {
        feed: None,
        snapshots: BTreeMap::new(),
        tracking: Tracking::default(),
        projection: AirProjection::default(),
        observer,
        next: None,
        problem: None,
    };
    match app::run(&mut flights, &options) {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("puck-flights: {e}");
            std::process::ExitCode::FAILURE
        }
    }
}

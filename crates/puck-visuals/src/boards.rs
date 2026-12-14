// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
// If a copy of the MPL was not distributed with this file, You can obtain one at
// https://mozilla.org/MPL/2.0/.
//
// Copied from Cybercenter's src/scenes.rs (commit 6ac7154; see ../README.md and
// ../NOTICE): the functions that draw the flight and satellite channels, unchanged.
// Puck picked them out of that much larger file; the standalone apps call
// `flight_board` and `satellite_board`.

use crate::model::Snapshot;
use crate::scenes::{Kind, SceneState};
use ratatui::{
    buffer::Buffer,
    layout::Rect,
    style::{Color, Style},
};

pub fn flight_board(buf: &mut Buffer, rect: Rect, state: &SceneState) {
    let Some((snapshot, top)) = observed_feed(buf, rect, state, "flights") else {
        return;
    };

    let track = state.tracking.cloned().unwrap_or_default();
    if track.radar {
        let area = below(rect, top);
        let idx = track.index(snapshot, state.tick);
        let obs = crate::pass_radar::Observer {
            name: state.observer.0,
            lat: state.observer.1,
            lon: state.observer.2,
        };
        crate::pass_radar::render(buf, area, &snapshot.points, idx, obs, state.ascii);
        return;
    }
    if !track.table
        && (rect.height >= 11
            || snapshot
                .points
                .first()
                .is_some_and(|p| p.aircraft.is_some()))
    {
        let area = Rect::new(
            rect.x,
            rect.y + top as u16,
            rect.width,
            rect.height.saturating_sub(top as u16),
        );
        if !area.is_empty() {
            crate::maps::render(buf, area, Kind::Flights, state, snapshot);
        }
        return;
    }
    let compact = rect.width < 50;
    let title = if compact {
        format!("{} AIRCRAFT", snapshot.points.len())
    } else {
        format!("AIRCRAFT / {} IN RESPONSE", snapshot.points.len())
    };
    put(buf, rect, 1, top, &title, ink(state, Color::Yellow));
    let header = if compact {
        "CALLSIGN       M/S"
    } else {
        "CALLSIGN              LAT      LON     SPEED M/S"
    };
    put(buf, rect, 1, top + 1, header, ink(state, Color::White));
    let rows = (rect.height as usize).saturating_sub(top + 2);
    if snapshot.points.is_empty() {
        put(
            buf,
            rect,
            1,
            top + 2,
            "NO AIRCRAFT IN RESPONSE",
            ink(state, Color::DarkGray),
        );
        return;
    }
    let offset = track.index(snapshot, state.tick);
    for row in 0..rows.min(snapshot.points.len()) {
        let point = &snapshot.points[(offset + row) % snapshot.points.len()];
        let line = flight_row(point, rect.width);
        put(
            buf,
            rect,
            1,
            top + 2 + row,
            &line,
            ink(state, Color::Yellow),
        );
    }
    list_hint(buf, rect, state, track.table);
}

pub fn satellite_board(buf: &mut Buffer, rect: Rect, state: &SceneState) {
    let Some((snapshot, top)) = observed_feed(buf, rect, state, "satellites") else {
        return;
    };

    let track = state.tracking.cloned().unwrap_or_default();
    if track.radar {
        let area = below(rect, top);
        let idx = track.index(snapshot, state.tick);
        let obs = crate::pass_radar::Observer {
            name: state.observer.0,
            lat: state.observer.1,
            lon: state.observer.2,
        };
        crate::pass_radar::render(buf, area, &snapshot.points, idx, obs, state.ascii);
        return;
    }
    if !track.table
        && (rect.height >= 11 || snapshot.points.first().is_some_and(|p| p.orbit.is_some()))
    {
        let area = Rect::new(
            rect.x,
            rect.y + top as u16,
            rect.width,
            rect.height.saturating_sub(top as u16),
        );
        if !area.is_empty() {
            crate::maps::render(buf, area, Kind::Satellites, state, snapshot);
        }
        return;
    }
    let count = snapshot.points.len();
    let compact = rect.width < 50;
    let title = if compact {
        format!("{count} OBJECTS")
    } else {
        format!("ORBITAL OBJECTS / {count} TRACKED")
    };
    put(buf, rect, 1, top, &title, ink(state, Color::Cyan));
    let header = if compact {
        "OBJECT        ALT KM"
    } else {
        "OBJECT                 LAT      LON     ALT KM"
    };
    put(buf, rect, 1, top + 1, header, ink(state, Color::White));
    let rows = (rect.height as usize).saturating_sub(top + 3);
    let offset = track.index(snapshot, state.tick);
    for row in 0..rows.min(count) {
        let point = &snapshot.points[(offset + row) % count];
        let line = satellite_row(point, rect.width);
        put(buf, rect, 1, top + 2 + row, &line, ink(state, Color::Cyan));
    }
    if count == 0 {
        put(
            buf,
            rect,
            1,
            top + 2,
            "NO OBJECTS MATCH SELECTION",
            ink(state, Color::DarkGray),
        );
    }
    satellite_track(buf, rect, state, snapshot, top);
    list_hint(buf, rect, state, track.table);
}

fn satellite_row(point: &crate::model::Point, width: u16) -> String {
    if width < 50 {
        let name_width = (width as usize).saturating_sub(11).min(12);
        let label = clipped_label(&point.label, name_width);
        format!("{label:<name_width$} {:>8.1}", point.value)
    } else {
        let label = clipped_label(&point.label, 20);
        format!(
            "{label:<20} {:>7.2}  {:>7.2}  {:>8.1}",
            point.lat, point.lon, point.value
        )
    }
}

fn satellite_track(
    buf: &mut Buffer,
    rect: Rect,
    state: &SceneState,
    snapshot: &Snapshot,
    top: usize,
) {
    if rect.width < 20 || rect.height as usize <= top + 4 {
        return;
    }
    let y = rect.height as usize - 1;
    let width = rect.width.saturating_sub(3) as usize;
    put(
        buf,
        rect,
        1,
        y,
        &"-".repeat(width),
        ink(state, Color::DarkGray),
    );
    for point in snapshot.points.iter().take(100) {
        let x = ((point.lon + 180.0).rem_euclid(360.0) / 360.0 * width as f64) as usize;
        put(
            buf,
            rect,
            1 + x.min(width.saturating_sub(1)),
            y,
            "*",
            ink(state, Color::Yellow),
        );
    }
}

fn flight_row(point: &crate::model::Point, width: u16) -> String {
    if width < 50 {
        let name_width = (width as usize).saturating_sub(11).min(12);
        let label = clipped_label(&point.label, name_width);
        format!("{label:<name_width$} {:>8}", crate::maps::speed(point))
    } else {
        let label = clipped_label(&point.label, 20);
        format!(
            "{label:<20} {:>7.2}  {:>7.2}  {:>9}",
            point.lat,
            point.lon,
            crate::maps::speed(point)
        )
    }
}

fn list_hint(buf: &mut Buffer, r: Rect, state: &SceneState, enabled: bool) {
    if enabled && r.width >= 28 && r.height >= 5 {
        let line = crate::theme::row(r, r.height - 1);
        for x in line.left()..line.right() {
            buf[(x, line.y)].set_char(' ');
        }
        put(
            buf,
            line,
            0,
            0,
            "←/→ Select   V Map   T Tour",
            ink(state, Color::DarkGray),
        );
    }
}

fn observed_feed<'a>(
    buf: &mut Buffer,
    rect: Rect,
    state: &'a SceneState,
    key: &str,
) -> Option<(&'a Snapshot, usize)> {
    let Some(snapshot) = state.snapshots.get(key) else {
        empty_feed(buf, rect, state, "AWAITING SOURCE");
        return None;
    };
    if let Some(error) = &snapshot.error {
        put(buf, rect, 1, 0, error, ink(state, Color::Yellow));
    }
    if !snapshot.has_observations() {
        empty_feed(buf, rect, state, "SOURCE UNAVAILABLE");
        return None;
    }
    Some((snapshot, usize::from(snapshot.error.is_some())))
}

fn below(rect: Rect, rows: usize) -> Rect {
    let n = (rows as u16).min(rect.height);
    Rect::new(rect.x, rect.y + n, rect.width, rect.height - n)
}

fn put(buf: &mut Buffer, rect: Rect, x: usize, y: usize, text: &str, color: Color) {
    if x >= rect.width as usize || y >= rect.height as usize {
        return;
    }
    buf.set_stringn(
        rect.x + x as u16,
        rect.y + y as u16,
        text,
        rect.width as usize - x,
        Style::default().fg(color),
    );
}

fn ink(state: &SceneState, color: Color) -> Color {
    if state.reduced_color {
        Color::White
    } else {
        crate::theme::ink(color)
    }
}

fn clipped_label(label: &str, width: usize) -> String {
    label.chars().take(width).collect()
}

fn empty_feed(buf: &mut Buffer, rect: Rect, state: &SceneState, label: &str) {
    let cy = rect.height as usize / 2;
    put(
        buf,
        rect,
        1,
        cy.saturating_sub(1),
        label,
        ink(state, Color::DarkGray),
    );
    let width = rect.width.saturating_sub(3) as usize;
    let scan = (state.tick / 3) as usize % width.max(1);
    for x in 0..width {
        let mark = if state.ascii {
            if x == scan {
                "*"
            } else if x % 3 == 0 {
                "."
            } else {
                "-"
            }
        } else if x == scan {
            "◆"
        } else if x % 3 == 0 {
            "·"
        } else {
            "─"
        };
        put(
            buf,
            rect,
            x + 1,
            cy + 1,
            mark,
            ink(
                state,
                if x == scan {
                    Color::Cyan
                } else {
                    Color::DarkGray
                },
            ),
        );
    }
}

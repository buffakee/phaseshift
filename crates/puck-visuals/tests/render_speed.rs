//! The flight view must draw a full feed (thousands of aircraft) quickly at any size.
use puck_visuals::{boards, demo, model::Snapshot, scenes::SceneState, tracking::Tracking};
use ratatui::{buffer::Buffer, layout::Rect, style::Color};
use std::collections::BTreeMap;
use std::time::Instant;

#[test]
fn flight_board_draws_four_thousand_aircraft_fast_at_tile_and_big_size() {
    let mut snapshots = BTreeMap::new();
    let mut s = Snapshot {
        id: "flights".into(),
        source: "test".into(),
        ..Snapshot::default()
    };
    s.points = demo::aircraft(7, 0, 4000);
    snapshots.insert("flights".into(), s);
    let tracking = Tracking::default();
    for (w, h) in [(46, 30), (98, 52), (20, 6)] {
        let state = SceneState {
            tick: 0,
            clock: 0,
            seed: 7,
            rotation: 0,
            mesh: Default::default(),
            camera: Default::default(),
            plasma_mode: Default::default(),
            plasma_salt: 0,
            starfield_mode: Default::default(),
            starfield_salt: 0,
            matrix_mode: Default::default(),
            matrix_salt: 0,
            air_projection: Default::default(),
            accent: Color::Cyan,
            ascii: false,
            reduced_color: false,
            reactive: false,
            tracking: Some(&tracking),
            signals: None,
            observer: ("HERE", 51.5, -0.12),
            demo: false,
            snapshots: &snapshots,
        };
        let area = Rect::new(0, 0, w, h);
        let mut buf = Buffer::empty(area);
        let t = Instant::now();
        boards::flight_board(&mut buf, area, &state);
        let took = t.elapsed();
        eprintln!("{w}x{h}: {took:?}");
        assert!(took.as_millis() < 500, "{w}x{h} took {took:?}");
    }
}

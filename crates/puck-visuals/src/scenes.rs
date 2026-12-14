// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
// If a copy of the MPL was not distributed with this file, You can obtain one at
// https://mozilla.org/MPL/2.0/.
//
// Based on Cybercenter's src/scenes.rs (commit 6ac7154; see ../README.md and ../NOTICE).
// Changed for Puck: only the channel names and a much smaller SceneState are kept.
// Each standalone app fills a SceneState with what its view reads each frame.

use std::collections::BTreeMap;

use crate::model::Snapshot;

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    Globe,
    Satellites,
    Flights,
    Threats,
    Stocks,
    Weather,
    Solar,
    Moon,
    System,
    Matrix,
    Code,
    Hex,
    Logs,
    Passwords,
    Randomart,
    Banners,
    Trees,
    Manuals,
    Files,
    Transfers,
    Ascii,
    Starfield,
    Wireframe,
    Plasma,
    Scope,
    PulseLog,
    Probe,
}

pub const PANELS: &[Kind] = &[
    Kind::Globe,
    Kind::Satellites,
    Kind::Flights,
    Kind::Threats,
    Kind::Stocks,
    Kind::Weather,
    Kind::Solar,
    Kind::Moon,
    Kind::System,
    Kind::Matrix,
    Kind::Code,
    Kind::Hex,
    Kind::Logs,
    Kind::Passwords,
    Kind::Randomart,
    Kind::Banners,
    Kind::Trees,
    Kind::Manuals,
    Kind::Files,
    Kind::Transfers,
    Kind::Ascii,
    Kind::Starfield,
    Kind::Wireframe,
    Kind::Plasma,
    Kind::Scope,
    Kind::PulseLog,
    Kind::Probe,
];

impl Kind {
    pub fn config_key(self) -> &'static str {
        const KEYS: &[&str] = &[
            "globe",
            "satellites",
            "flights",
            "threats",
            "stocks",
            "weather",
            "solar",
            "moon",
            "system",
            "matrix",
            "code",
            "hex",
            "logs",
            "passwords",
            "randomart",
            "banners",
            "trees",
            "manuals",
            "files",
            "transfers",
            "ascii",
            "starfield",
            "wireframe",
            "plasma",
            "scope",
            "pulse_log",
            "probe",
        ];
        KEYS[self as usize]
    }
    pub fn title(self) -> &'static str {
        const TITLES: &[&str] = &[
            "GLOBAL TRACKING",
            "ORBITAL OBJECTS",
            "AIR TRAFFIC",
            "NETWORK THREATS",
            "MARKET TAPE",
            "WEATHER",
            "SOLAR ACTIVITY",
            "LUNAR PHASE",
            "SYSTEM TELEMETRY",
            "MATRIX",
            "CODE RAIN",
            "HEX DUMP",
            "EVENT STREAM",
            "CIPHER STREAM",
            "RANDOMART",
            "BANNERS",
            "PROCESS TREE",
            "MANUAL",
            "FILE INDEX",
            "TRANSFERS",
            "ASCII ART",
            "STARFIELD",
            "WIREFRAME",
            "PLASMA",
            "AUDIO ANALYZER",
            "WORLD PULSE",
            "CUSTOM PROBE",
        ];
        TITLES[self as usize]
    }

    pub fn description(self) -> &'static str {
        const DESCRIPTIONS: &[&str] = &[
            "Orbital, air and network overlays",
            "Earth and orbital paths",
            "World airspace and flight details",
            "Source reports and C2 families",
            "Quotes and price history",
            "Conditions and seven-day outlook",
            "Solar disc and space weather",
            "Phase and illumination",
            "CPU, memory, processes and I/O",
            "Falling glyphs",
            "Source listing",
            "Hexadecimal byte stream",
            "Generated event log",
            "Character stream",
            "Fingerprint pattern",
            "Block lettering",
            "Process hierarchy",
            "Keyboard reference",
            "File listing",
            "Transfer meters",
            "Animated spacecraft",
            "Depth projection",
            "Parametric mesh",
            "Interference field",
            "Audio deck: wave, FFT, XY, waterfall, radial, VU, 3D",
            "Cross-feed alerts and signal bus",
            "Declarative HTTP/JSON metric",
        ];
        DESCRIPTIONS[self as usize]
    }

    pub fn source_key(self) -> Option<&'static str> {
        match self {
            Self::Satellites => Some("satellites"),
            Self::Flights => Some("flights"),
            Self::Threats => Some("threats"),
            Self::Stocks => Some("stocks"),
            Self::Weather => Some("weather"),
            Self::Solar => Some("solar"),
            Self::Moon => Some("moon"),
            Self::System => Some("system"),
            Self::Probe => Some("probe"),
            _ => None,
        }
    }
}

/// What a view reads to draw one frame. Cybercenter's had many more fields, one set
/// per channel; these are the ones the flight, satellite and ambient views use.
pub struct SceneState<'a> {
    pub tick: u64,
    pub clock: u64,
    pub seed: u64,
    pub rotation: u64,
    pub mesh: crate::mesh::Mesh,
    pub camera: crate::input::OrbitCamera,
    pub plasma_mode: crate::plasma::PlasmaMode,
    pub plasma_salt: u64,
    pub starfield_mode: crate::starfield::StarfieldMode,
    pub starfield_salt: u64,
    pub matrix_mode: crate::matrix::MatrixMode,
    pub matrix_salt: u64,
    pub air_projection: crate::map_proj::AirProjection,
    pub accent: ratatui::style::Color,
    pub ascii: bool,
    pub reduced_color: bool,
    pub reactive: bool,
    pub tracking: Option<&'a crate::tracking::Tracking>,
    /// Always `None` in Puck: Cybercenter's cross-channel signal bus is not copied.
    pub signals: Option<&'a crate::signals::SignalBus>,
    pub observer: (&'a str, f64, f64),
    pub demo: bool,
    pub snapshots: &'a BTreeMap<String, Snapshot>,
}

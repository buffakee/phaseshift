// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
// If a copy of the MPL was not distributed with this file, You can obtain one at
// https://mozilla.org/MPL/2.0/.
//
//! `puck-ambient [plasma|starfield|matrix|wireframe] [--ascii] [--fps N]`: moving
//! pictures, full screen, with no data and no network. These are Cybercenter's Plasma,
//! Starfield, Matrix and Wireframe channels as one program of its own (Puck). The
//! pictures are Cybercenter's; this file only runs them.

use crossterm::event::{KeyCode, KeyEvent};
use puck_visuals::{
    app::{self, Frame, Options, Visual},
    input::OrbitCamera,
    matrix::{self, MatrixMode},
    mesh::{self, Mesh},
    plasma::{self, PlasmaMode},
    starfield::{self, StarfieldMode},
};
use ratatui::{buffer::Buffer, layout::Rect};
use std::collections::BTreeMap;

const USAGE: &str = "usage: puck-ambient [plasma|starfield|matrix|wireframe] [--ascii] [--fps 1..60]\n\n\
    Moving pictures; no data, no network. Starts with plasma unless another is named.\n\
    Keys: Tab next picture · ←/→ style (or 3D model) · t reshuffle · \n\
    wireframe only: ↑/↓ turn · +/- zoom · Space pause · q quit";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Picture {
    Plasma,
    Starfield,
    Matrix,
    Wireframe,
}

impl Picture {
    const ALL: [Self; 4] = [Self::Plasma, Self::Starfield, Self::Matrix, Self::Wireframe];

    fn from_name(name: &str) -> Option<Self> {
        Self::ALL
            .into_iter()
            .find(|p| p.name().eq_ignore_ascii_case(name))
    }

    fn name(self) -> &'static str {
        match self {
            Self::Plasma => "plasma",
            Self::Starfield => "starfield",
            Self::Matrix => "matrix",
            Self::Wireframe => "wireframe",
        }
    }

    fn step(self, forward: bool) -> Self {
        let i = Self::ALL.iter().position(|p| *p == self).unwrap_or(0);
        let n = Self::ALL.len();
        Self::ALL[if forward {
            (i + 1) % n
        } else {
            (i + n - 1) % n
        }]
    }
}

struct Ambient {
    picture: Picture,
    plasma: PlasmaMode,
    starfield: StarfieldMode,
    matrix: MatrixMode,
    mesh: Mesh,
    camera: OrbitCamera,
    /// Bumped by t: the same style, freshly shuffled.
    salt: u64,
    none: BTreeMap<String, puck_visuals::model::Snapshot>,
}

impl Visual for Ambient {
    fn name(&self) -> &str {
        "AMBIENT"
    }

    fn status(&self, _frame: &Frame) -> String {
        let style = match self.picture {
            Picture::Plasma => self.plasma.label(),
            Picture::Starfield => self.starfield.label(),
            Picture::Matrix => self.matrix.label(),
            Picture::Wireframe => self.mesh.name(),
        };
        format!("{} · {style}", self.picture.name())
    }

    fn hints(&self, wide: bool) -> &'static str {
        match (wide, self.picture) {
            (true, Picture::Wireframe) => {
                "Tab next · ←/→ model · ↑/↓ turn · +/- zoom · t reset · Space pause · q quit"
            }
            (true, _) => "Tab next picture · ←/→ style · t reshuffle · Space pause · q quit",
            (false, _) => "Tab · ←/→ · t · q",
        }
    }

    fn update(&mut self, _frame: &Frame) {
        self.camera.step_damping();
    }

    fn key(&mut self, key: KeyEvent, _frame: &Frame) {
        let forward = key.code == KeyCode::Right;
        match (key.code, self.picture) {
            (KeyCode::Tab, _) => self.picture = self.picture.step(true),
            (KeyCode::BackTab, _) => self.picture = self.picture.step(false),
            (KeyCode::Char('t' | 'T'), Picture::Wireframe) => self.camera.reset(),
            (KeyCode::Char('t' | 'T'), _) => self.salt = self.salt.wrapping_add(1),
            (KeyCode::Left | KeyCode::Right, Picture::Plasma) => {
                self.plasma = self.plasma.step(forward)
            }
            (KeyCode::Left | KeyCode::Right, Picture::Starfield) => {
                self.starfield = self.starfield.step(forward)
            }
            (KeyCode::Left | KeyCode::Right, Picture::Matrix) => {
                self.matrix = self.matrix.step(forward)
            }
            (KeyCode::Left | KeyCode::Right, Picture::Wireframe) => {
                let n = Mesh::ALL.len();
                let i = self.mesh as usize;
                self.mesh = Mesh::ALL[if forward {
                    (i + 1) % n
                } else {
                    (i + n - 1) % n
                }];
            }
            (KeyCode::Up, Picture::Wireframe) => self.camera.drag(0, -4),
            (KeyCode::Down, Picture::Wireframe) => self.camera.drag(0, 4),
            (KeyCode::Char('+' | '='), Picture::Wireframe) => self.camera.zoom_step(1),
            (KeyCode::Char('-'), Picture::Wireframe) => self.camera.zoom_step(-1),
            _ => {}
        }
    }

    fn draw(&mut self, buf: &mut Buffer, area: Rect, frame: &Frame) {
        let mut state = app::scene(frame, &self.none);
        state.plasma_mode = self.plasma;
        state.plasma_salt = self.salt;
        state.starfield_mode = self.starfield;
        state.starfield_salt = self.salt;
        state.matrix_mode = self.matrix;
        state.matrix_salt = self.salt;
        state.mesh = self.mesh;
        state.camera = self.camera;
        match self.picture {
            Picture::Plasma => plasma::render(buf, area, &state),
            Picture::Starfield => starfield::render(buf, area, &state, self.starfield, self.salt),
            Picture::Matrix => matrix::render(buf, area, &state, self.matrix, self.salt),
            Picture::Wireframe => mesh::render(buf, area, &state),
        }
    }
}

fn main() -> std::process::ExitCode {
    let mut picture = Picture::Plasma;
    let mut unknown = None;
    let options = Options::parse(std::env::args().skip(1), |arg, _| match arg {
        "--help" | "-h" => {
            println!("{USAGE}");
            std::process::exit(0);
        }
        _ if !arg.starts_with('-') => {
            match Picture::from_name(arg) {
                Some(p) => picture = p,
                None => unknown = Some(arg.to_string()),
            }
            true
        }
        _ => false,
    });
    let options = match (options, unknown) {
        (Ok(o), None) => o,
        (Ok(_), Some(name)) => {
            eprintln!("puck-ambient: no picture called {name}\n\n{USAGE}");
            return std::process::ExitCode::FAILURE;
        }
        (Err(e), _) => {
            eprintln!("puck-ambient: {e}\n\n{USAGE}");
            return std::process::ExitCode::FAILURE;
        }
    };
    let mut ambient = Ambient {
        picture,
        plasma: PlasmaMode::default(),
        starfield: StarfieldMode::default(),
        matrix: MatrixMode::default(),
        mesh: Mesh::default(),
        camera: OrbitCamera::default(),
        salt: 0,
        none: BTreeMap::new(),
    };
    match app::run(&mut ambient, &options) {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("puck-ambient: {e}");
            std::process::ExitCode::FAILURE
        }
    }
}

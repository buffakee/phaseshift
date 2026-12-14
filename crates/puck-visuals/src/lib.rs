// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
// If a copy of the MPL was not distributed with this file, You can obtain one at
// https://mozilla.org/MPL/2.0/.
//
//! Puck's standalone terminal visualisers, built from Cybercenter's
//! views (https://github.com/masterhej/cybercenter, commit 6ac7154). See README.md for
//! which file came from where and what was changed.
//!
//! - Copied views and their drawing engine: `maps`, `map_proj`, `holo`, `theme`, ...
//! - Puck's own: `scenes` (a much smaller SceneState), `signals` (an empty stand-in),
//!   `providers` (one background loop per feed) and `app` (the terminal loop the
//!   programs in `src/bin/` share).

// Copied code keeps Cybercenter's own style; Puck's checks for it are relaxed here.
#![allow(dead_code, clippy::all)]

pub mod app;
pub mod astro;
pub mod boards;
pub mod demo;
pub mod holo;
pub mod input;
pub mod layout;
pub mod map_proj;
pub mod maps;
pub mod matrix;
pub mod mesh;
pub mod model;
pub mod orbit;
pub mod palette;
pub mod pass_radar;
pub mod plasma;
pub mod plot;
pub mod providers;
pub mod sat_card;
pub mod sat_mesh;
pub mod scenes;
pub mod signals;
pub mod starfield;
pub mod theme;
pub mod tracking;

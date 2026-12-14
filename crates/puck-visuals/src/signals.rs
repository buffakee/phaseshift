// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
// If a copy of the MPL was not distributed with this file, You can obtain one at
// https://mozilla.org/MPL/2.0/.
//
// Puck: Cybercenter's signal bus let channels react to each other (sound, space
// weather). Puck's standalone apps do not share one, so this keeps only the fields
// the copied views read; `SceneState::signals` is always `None`.

#[derive(Clone, Debug, Default)]
pub struct SignalBus {
    pub drive: f32,
    pub audio: Audio,
    pub space: Space,
}

#[derive(Clone, Debug, Default)]
pub struct Audio {
    pub bass: f32,
    pub mid: f32,
    pub treble: f32,
    pub beat_env: f32,
}

#[derive(Clone, Debug, Default)]
pub struct Space {
    pub kp: f32,
}

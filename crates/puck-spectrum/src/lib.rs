//! The waveform under Now playing: the desktop's sound output
//! as the same row of bars as the visualiser in Noctalia's bar.
//!
//! Noctalia draws its visualiser inside its own program and offers it to no one else,
//! so Puck cannot show Noctalia's widget itself. Instead this is a line-by-line port of
//! how Noctalia 5.4.1 computes it (its `src/pipewire/pipewire_spectrum.cpp` and
//! `src/ui/visuals/audio_visualizer.cpp`, MIT-licensed, read on 8 December 2026), so
//! the same sound gives the same bars; Now playing (ui/NowPlaying.qml) draws them the
//! way Noctalia's bar does. PipeWire's `pw-record` tool reads what the speakers play
//! (the default output's monitor, as Noctalia does). Nothing is recorded or kept.
//!
//! How Noctalia makes the bars, and so how [`Spectrum`] does:
//! - the sound, mixed to one channel, goes into a ring of the latest 4096 samples;
//! - 60 times a second: a Hann window, a fast Fourier transform, and the size of the
//!   result read at 32 frequencies spread on a logarithmic scale from 20 Hz to 20 kHz;
//! - a small noise gate, a logarithmic squeeze (so quiet treble shows beside loud bass)
//!   and an automatic sensitivity: down a little whenever a band would pass 0.9, up a
//!   little while there is sound (quickly at first);
//! - those 32 are folded into the bar's bands (16 by default: each the louder of two);
//!   bars that drop fall back with gravity rather than at once, are blended with the
//!   previous frame (noise reduction 0.77), and each band lifts its neighbours a
//!   little ("monstercat" smoothing), so the row moves as one shape;
//! - after a second of silence everything goes to zero;
//! - finally, what is drawn eases towards those values over about 60 ms ([`Display`]).

/// Noctalia's analysis window: 4096 samples.
pub const FFT_SIZE: usize = 4096;
/// Frames a second, as Noctalia.
pub const FRAME_RATE: u32 = 60;
/// The sample rate asked of PipeWire; Noctalia uses the output's own, usually this.
pub const RATE: u32 = 48_000;
/// Noctalia's default number of bands in its bar widget (`bands = 16`).
pub const DEFAULT_BANDS: usize = 16;

const DEFAULT_ANALYSIS_BANDS: usize = 32;
const MAX_BANDS: usize = FFT_SIZE / 2;
const LOWER_CUTOFF: f32 = 20.0;
const UPPER_CUTOFF: f32 = 20_000.0;
const NOISE_REDUCTION: f32 = 0.77;
const MAX_BAND_LEVEL: f32 = 0.9;
const MIN_SENSITIVITY: f32 = 0.001;
const MAX_SENSITIVITY: f32 = 30.0;
const MAGNITUDE_COMPRESSION: f32 = 0.15;
const MONSTERCAT_FACTOR: f32 = 1.5;
const MIN_SPREAD: f32 = 0.01;

/// In-place radix-2 FFT of `re`/`im` (length a power of two), unscaled, the same as
/// Noctalia's.
pub fn fft(re: &mut [f32], im: &mut [f32]) {
    let n = re.len();
    debug_assert!(n.is_power_of_two() && im.len() == n);
    let mut j = 0;
    for i in 1..n {
        let mut bit = n >> 1;
        while j & bit != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j ^= bit;
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
    }
    let mut len = 2;
    while len <= n {
        let angle = -2.0 * std::f32::consts::PI / len as f32;
        let (wr, wi) = (angle.cos(), angle.sin());
        for start in (0..n).step_by(len) {
            let (mut cr, mut ci) = (1.0f32, 0.0f32);
            for k in 0..len / 2 {
                let (a, b) = (start + k, start + k + len / 2);
                let tr = re[b] * cr - im[b] * ci;
                let ti = re[b] * ci + im[b] * cr;
                re[b] = re[a] - tr;
                im[b] = im[a] - ti;
                re[a] += tr;
                im[a] += ti;
                let next = cr * wr - ci * wi;
                ci = cr * wi + ci * wr;
                cr = next;
            }
        }
        len <<= 1;
    }
}

/// Noctalia's spectrum, with one bar listening (its `PipeWireSpectrum`).
pub struct Spectrum {
    sample_rate: f32,
    ring: Vec<f32>,
    ring_pos: usize,
    ring_full: bool,
    samples_received: bool,
    window: Vec<f32>,
    /// FFT position (fractional bin) read for each analysis band.
    analysis_bins: Vec<f32>,
    analysis: Vec<f32>,
    sensitivity: f32,
    sens_init: bool,
    idle: bool,
    idle_frames: u32,
    // The bar's own bands.
    band_low: Vec<usize>,
    band_high: Vec<usize>,
    work: Vec<f32>,
    prev: Vec<f32>,
    peak: Vec<f32>,
    fall: Vec<f32>,
    mem: Vec<f32>,
    values: Vec<f32>,
}

impl Spectrum {
    /// A spectrum for a bar of `bands` bands (Noctalia's `bands` setting).
    pub fn new(bands: usize, sample_rate: u32) -> Self {
        let bands = bands.clamp(1, MAX_BANDS);
        let analysis_count = DEFAULT_ANALYSIS_BANDS.max(bands);
        let sample_rate = sample_rate.max(1) as f32;
        let high = UPPER_CUTOFF.min(sample_rate / 2.0);
        let ratio = high / LOWER_CUTOFF;
        let denominator = (analysis_count.max(2) - 1) as f32;
        let analysis_bins = (0..analysis_count)
            .map(|i| {
                let freq = LOWER_CUTOFF * ratio.powf(i as f32 / denominator);
                (freq * FFT_SIZE as f32 / sample_rate).clamp(1.0, (FFT_SIZE / 2) as f32)
            })
            .collect();
        let (mut band_low, mut band_high) = (Vec::new(), Vec::new());
        for i in 0..bands {
            let low = i * analysis_count / bands;
            let high = ((i + 1) * analysis_count).div_ceil(bands) - 1;
            let low = low.min(analysis_count - 1);
            band_low.push(low);
            band_high.push(high.clamp(low, analysis_count - 1));
        }
        let window = (0..FFT_SIZE)
            .map(|i| {
                0.5 * (1.0 - (2.0 * std::f32::consts::PI * i as f32 / (FFT_SIZE - 1) as f32).cos())
            })
            .collect();
        Self {
            sample_rate,
            ring: vec![0.0; FFT_SIZE],
            ring_pos: 0,
            ring_full: false,
            samples_received: false,
            window,
            analysis_bins,
            analysis: vec![0.0; analysis_count],
            sensitivity: 1.0,
            sens_init: true,
            idle: true,
            idle_frames: 0,
            band_low,
            band_high,
            work: vec![0.0; bands],
            prev: vec![0.0; bands],
            peak: vec![0.0; bands],
            fall: vec![0.0; bands],
            mem: vec![0.0; bands],
            values: vec![0.0; bands],
        }
    }

    /// Sound since the last call, one channel (Noctalia averages the channels).
    pub fn feed(&mut self, mono: &[f32]) {
        if mono.is_empty() {
            return;
        }
        for &s in mono {
            self.ring[self.ring_pos] = s;
            self.ring_pos = (self.ring_pos + 1) % FFT_SIZE;
            if self.ring_pos == 0 {
                self.ring_full = true;
            }
        }
        self.samples_received = true;
    }

    /// The bar's bands, lowest pitch first, each 0..0.9.
    pub fn values(&self) -> &[f32] {
        &self.values
    }

    /// No sound for a second (and nothing new since).
    pub fn idle(&self) -> bool {
        self.idle
    }

    pub fn sample_rate(&self) -> f32 {
        self.sample_rate
    }

    fn clear(&mut self) {
        for v in [
            &mut self.work,
            &mut self.prev,
            &mut self.peak,
            &mut self.fall,
            &mut self.mem,
            &mut self.values,
        ] {
            v.iter_mut().for_each(|x| *x = 0.0);
        }
    }

    /// One frame (Noctalia's `tick` + `processFrame`); call 60 times a second.
    pub fn frame(&mut self) {
        if self.idle && !self.samples_received {
            return;
        }
        if !self.ring_full {
            self.samples_received = false;
            return;
        }
        if !self.samples_received {
            self.ring.iter_mut().for_each(|s| *s *= 0.85);
        }
        self.samples_received = false;

        let mut re: Vec<f32> = (0..FFT_SIZE)
            .map(|i| self.ring[(self.ring_pos + i) % FFT_SIZE] * self.window[i])
            .collect();
        let mut im = vec![0.0; FFT_SIZE];
        fft(&mut re, &mut im);
        let magnitude = |k: usize| re[k].hypot(im[k]);
        for (band, &bin) in self.analysis.iter_mut().zip(&self.analysis_bins) {
            let low = (bin.floor() as usize).clamp(1, FFT_SIZE / 2);
            let high = (low + 1).min(FFT_SIZE / 2);
            let t = (bin - low as f32).clamp(0.0, 1.0);
            let (a, b) = (magnitude(low), magnitude(high));
            *band = a + (b - a) * t;
        }

        let gate = NOISE_REDUCTION * FFT_SIZE as f32 * 0.00005;
        for band in &mut self.analysis {
            *band = (*band - gate).max(0.0);
            *band = (*band * MAGNITUDE_COMPRESSION).ln_1p() / MAGNITUDE_COMPRESSION;
            *band *= self.sensitivity;
        }
        let gravity = 1.0f64.max(1.54 / f64::from(NOISE_REDUCTION).max(0.01));

        let mut overshoot = false;
        let mut silence = true;
        for band in &mut self.analysis {
            if *band > MAX_BAND_LEVEL {
                overshoot = true;
                *band = MAX_BAND_LEVEL;
            }
            if *band > 0.01 {
                silence = false;
            }
        }
        if overshoot {
            self.sensitivity *= 0.98;
            self.sens_init = false;
        } else if !silence {
            self.sensitivity *= 1.001;
            if self.sens_init {
                self.sensitivity *= 1.1;
            }
        }
        self.sensitivity = self.sensitivity.clamp(MIN_SENSITIVITY, MAX_SENSITIVITY);
        for band in &mut self.analysis {
            *band = band.clamp(0.0, MAX_BAND_LEVEL);
        }

        if silence {
            self.idle_frames += 1;
            if self.idle_frames >= FRAME_RATE {
                if !self.idle {
                    self.idle = true;
                    self.clear();
                }
                return;
            }
        } else {
            self.idle_frames = 0;
            self.idle = false;
        }
        self.listener_view(gravity);
    }

    /// Noctalia's `processListenerView`: the analysis folded into the bar's bands.
    fn listener_view(&mut self, gravity: f64) {
        let n = self.work.len();
        for i in 0..n {
            self.work[i] = self.analysis[self.band_low[i]..=self.band_high[i]]
                .iter()
                .fold(0.0f32, |m, &b| m.max(b));
        }
        for i in 0..n {
            if self.work[i] < self.prev[i] && NOISE_REDUCTION > 0.1 {
                let fall = f64::from(self.fall[i]);
                self.work[i] =
                    ((f64::from(self.peak[i]) * (1.0 - fall * fall * gravity)) as f32).max(0.0);
                self.fall[i] += 0.04;
            } else {
                self.peak[i] = self.work[i];
                self.fall[i] = 0.0;
            }
            self.prev[i] = self.work[i];
            self.work[i] = (self.mem[i] * NOISE_REDUCTION + self.work[i] * (1.0 - NOISE_REDUCTION))
                .clamp(0.0, MAX_BAND_LEVEL);
            self.mem[i] = self.work[i];
        }
        for z in 0..n {
            let mut spread = self.work[z] / MONSTERCAT_FACTOR;
            let mut m = z;
            while m > 0 && spread > MIN_SPREAD {
                m -= 1;
                self.work[m] = self.work[m].max(spread);
                spread /= MONSTERCAT_FACTOR;
            }
            spread = self.work[z] / MONSTERCAT_FACTOR;
            let mut m = z + 1;
            while m < n && spread > MIN_SPREAD {
                self.work[m] = self.work[m].max(spread);
                spread /= MONSTERCAT_FACTOR;
                m += 1;
            }
        }
        for (v, w) in self.values.iter_mut().zip(&self.work) {
            *v = w.clamp(0.0, MAX_BAND_LEVEL);
        }
    }
}

/// What is drawn: eases towards the spectrum's values with a 60 ms time constant
/// (Noctalia's `AudioVisualizer::tick`).
pub struct Display {
    pub values: Vec<f32>,
}

impl Display {
    const TAU_MS: f32 = 60.0;

    pub fn new(count: usize) -> Self {
        Self {
            values: vec![0.0; count],
        }
    }

    /// Move towards `target` for `delta_ms`; true while still moving.
    pub fn tick(&mut self, target: &[f32], delta_ms: f32) -> bool {
        self.values.resize(target.len(), 0.0);
        let alpha = 1.0 - (-delta_ms.max(0.0) / Self::TAU_MS).exp();
        let mut moving = false;
        for (d, &t) in self.values.iter_mut().zip(target) {
            let delta = t - *d;
            if delta.abs() < 1.0 / 512.0 {
                *d = t;
                continue;
            }
            *d += delta * alpha;
            moving = true;
        }
        moving
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tone(hz: f32, amplitude: f32, start: usize, count: usize) -> Vec<f32> {
        (start..start + count)
            .map(|i| amplitude * (2.0 * std::f32::consts::PI * hz * i as f32 / RATE as f32).sin())
            .collect()
    }

    /// Feed a tone for `seconds`, one frame's worth of sound per frame.
    fn play(s: &mut Spectrum, hz: f32, amplitude: f32, seconds: f32) {
        let per_frame = (RATE / FRAME_RATE) as usize;
        let frames = (seconds * FRAME_RATE as f32) as usize;
        for f in 0..frames {
            s.feed(&tone(hz, amplitude, f * per_frame, per_frame));
            s.frame();
        }
    }

    fn argmax(v: &[f32]) -> usize {
        (0..v.len()).max_by(|&a, &b| v[a].total_cmp(&v[b])).unwrap()
    }

    #[test]
    fn fft_finds_a_pure_tone() {
        let mut re = tone(RATE as f32 * 64.0 / FFT_SIZE as f32, 1.0, 0, FFT_SIZE);
        let mut im = vec![0.0; FFT_SIZE];
        fft(&mut re, &mut im);
        let mag: Vec<f32> = (0..FFT_SIZE / 2).map(|k| re[k].hypot(im[k])).collect();
        assert_eq!(argmax(&mag), 64);
    }

    #[test]
    fn bands_map_onto_the_analysis_as_noctalia_does() {
        let s = Spectrum::new(16, RATE);
        assert_eq!(s.analysis.len(), 32);
        assert_eq!(s.band_low[0], 0);
        assert_eq!(s.band_high[0], 1);
        assert_eq!(s.band_low[15], 30);
        assert_eq!(s.band_high[15], 31);
        // More bands than 32: the analysis grows to match, one each.
        let wide = Spectrum::new(40, RATE);
        assert_eq!(wide.analysis.len(), 40);
        assert_eq!(wide.band_low[39], 39);
    }

    #[test]
    fn a_low_tone_lifts_the_low_bands_and_a_high_one_the_high() {
        let mut low = Spectrum::new(16, RATE);
        let mut high = Spectrum::new(16, RATE);
        play(&mut low, 60.0, 0.5, 1.0);
        // Noctalia reads two FFT bins at each of its 32 frequencies, so a pure tone
        // between them hardly shows (music is never one pure tone): use one of them.
        play(
            &mut high,
            LOWER_CUTOFF * 1000.0f32.powf(26.0 / 31.0),
            0.5,
            1.0,
        );
        assert!(!low.idle() && !high.idle());
        assert!(argmax(low.values()) < 4, "{:?}", low.values());
        assert!(argmax(high.values()) > 10, "{:?}", high.values());
        assert!(low.values().iter().all(|v| (0.0..=0.9).contains(v)));
        // The neighbours are lifted a little (monstercat), so the shape is smooth.
        let v = low.values();
        let top = argmax(v);
        assert!(v[top + 1] > 0.0 && v[top + 1] < v[top]);
    }

    #[test]
    fn a_second_of_silence_goes_idle_and_flat() {
        let mut s = Spectrum::new(16, RATE);
        play(&mut s, 440.0, 0.5, 0.5);
        assert!(!s.idle());
        play(&mut s, 440.0, 0.0, 3.0);
        assert!(s.idle());
        assert!(s.values().iter().all(|&v| v == 0.0), "{:?}", s.values());
    }

    #[test]
    fn display_eases_towards_the_values() {
        let mut d = Display::new(2);
        assert!(d.tick(&[0.9, 0.0], 1000.0 / 60.0));
        let first = d.values[0];
        assert!(first > 0.1 && first < 0.9, "{first}");
        for _ in 0..60 {
            d.tick(&[0.9, 0.0], 1000.0 / 60.0);
        }
        assert_eq!(d.values, vec![0.9, 0.0]);
        assert!(!d.tick(&[0.9, 0.0], 16.0));
    }
}

// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
// If a copy of the MPL was not distributed with this file, You can obtain one at
// https://mozilla.org/MPL/2.0/.
//
// Puck's own, except `TerminalOutput`, `enter`/`restore` and the frame pacing,
// which follow Cybercenter's src/app.rs (commit 6ac7154) closely: frames are written in
// one piece (synchronised updates), sharp graphics are flushed after the text, and the
// terminal is always put back, even after a crash.
//! The terminal loop the standalone visualisers share: one view on the whole screen,
//! a name line at the top, the keys at the bottom, about 30 frames a second.

use crate::holo::kitty;
use crate::theme::{self, BAR, MINT, MUTED, TEXT};
use crossterm::{
    cursor,
    event::{self, Event, KeyCode, KeyEvent, KeyEventKind, KeyModifiers},
    execute,
    terminal::{self, EnterAlternateScreen, LeaveAlternateScreen},
};
use ratatui::{Terminal, backend::CrosstermBackend, buffer::Buffer, layout::Rect};
use std::io::{self, IsTerminal, Write};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use std::time::{Duration, Instant};

/// What every visualiser is told each frame.
#[derive(Clone, Copy, Debug)]
pub struct Frame {
    /// Animation ticks: 30 a second since the start (Cybercenter's unit).
    pub tick: u64,
    /// The time shown: now, or a fixed made-up time in demo mode (Unix seconds).
    pub clock: u64,
    pub seed: u64,
    pub demo: bool,
    /// Plain ASCII only (`--ascii`).
    pub ascii: bool,
}

/// One standalone visualiser.
pub trait Visual {
    /// Shown at the top left, for example "FLIGHT TRACKER".
    fn name(&self) -> &str;
    /// Shown at the top right before the time: the data's source and state.
    fn status(&self, frame: &Frame) -> String;
    /// The keys line at the bottom; `wide` when there is room for the long one.
    fn hints(&self, wide: bool) -> &'static str;
    /// Called before each frame: take new data from feeds and so on.
    fn update(&mut self, _frame: &Frame) {}
    /// A key other than the ones every visualiser shares (q, Esc, Space).
    fn key(&mut self, _key: KeyEvent, _frame: &Frame) {}
    /// Draws the view into `area`.
    fn draw(&mut self, buf: &mut Buffer, area: Rect, frame: &Frame);
}

/// Options every visualiser takes on its command line.
#[derive(Clone, Debug, Default)]
pub struct Options {
    pub demo: bool,
    pub ascii: bool,
    pub fps: u64,
    pub seed: u64,
}

impl Options {
    /// Reads `--demo`, `--ascii`, `--fps N` and `--seed N`; hands any other words to
    /// `other` (for a visualiser's own options), which returns false when it does not
    /// know them.
    pub fn parse(
        args: impl IntoIterator<Item = String>,
        mut other: impl FnMut(&str, &mut dyn Iterator<Item = String>) -> bool,
    ) -> Result<Self, String> {
        let mut options = Self {
            fps: 30,
            seed: 7,
            ..Self::default()
        };
        let mut args = args.into_iter();
        while let Some(arg) = args.next() {
            match arg.as_str() {
                "--demo" => options.demo = true,
                "--ascii" => options.ascii = true,
                "--fps" => options.fps = number(args.next(), 1, 60).ok_or("--fps takes 1 to 60")?,
                "--seed" => {
                    options.seed =
                        number(args.next(), 0, u64::MAX).ok_or("--seed takes a number")?
                }
                _ if other(&arg, &mut args) => {}
                _ => return Err(format!("unknown option {arg}")),
            }
        }
        Ok(options)
    }
}

fn number(value: Option<String>, min: u64, max: u64) -> Option<u64> {
    value?.parse().ok().filter(|n| (min..=max).contains(n))
}

/// Runs `visual` full screen until q, Esc or Ctrl+C.
pub fn run(visual: &mut dyn Visual, options: &Options) -> io::Result<()> {
    if !io::stdout().is_terminal() || !io::stdin().is_terminal() {
        return Err(io::Error::other("needs to run in a terminal"));
    }
    let done = Arc::new(AtomicBool::new(false));
    for signal in [
        signal_hook::consts::SIGTERM,
        signal_hook::consts::SIGINT,
        signal_hook::consts::SIGHUP,
    ] {
        signal_hook::flag::register(signal, Arc::clone(&done))?;
    }
    let old_hook = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        restore();
        old_hook(info);
    }));
    enter()?;
    let result = frames(visual, options, &done);
    restore();
    result
}

fn frames(visual: &mut dyn Visual, options: &Options, done: &AtomicBool) -> io::Result<()> {
    let mut terminal = Terminal::new(CrosstermBackend::new(TerminalOutput::new()))?;
    let size = terminal.size()?;
    kitty::set_runtime_caps(kitty::GpuCaps::detect(size.width, size.height));
    let started = Instant::now();
    let mut paused_at: Option<Instant> = None;
    let mut paused_for = Duration::ZERO;
    let interval = Duration::from_secs_f64(1.0 / options.fps.max(1) as f64);
    while !done.load(Ordering::Relaxed) {
        let begun = Instant::now();
        let running = paused_at.unwrap_or(begun) - started - paused_for;
        let tick = (running.as_secs_f64() * 30.0) as u64;
        let frame = Frame {
            tick,
            clock: if options.demo {
                1_791_072_000 + tick / 30
            } else {
                crate::model::now()
            },
            seed: options.seed,
            demo: options.demo,
            ascii: options.ascii,
        };
        visual.update(&frame);
        terminal.draw(|f| {
            let area = f.area();
            draw_screen(f.buffer_mut(), area, visual, &frame);
        })?;
        // Keys, until the next frame is due.
        let deadline = begun + interval;
        loop {
            let left = deadline.saturating_duration_since(Instant::now());
            if !event::poll(left.max(Duration::from_millis(1)))? {
                break;
            }
            match event::read()? {
                Event::Key(key) if key.kind != KeyEventKind::Release => {
                    let ctrl_c = key.modifiers.contains(KeyModifiers::CONTROL)
                        && key.code == KeyCode::Char('c');
                    match key.code {
                        _ if ctrl_c => return Ok(()),
                        KeyCode::Char('q' | 'Q') | KeyCode::Esc => return Ok(()),
                        KeyCode::Char(' ') => match paused_at.take() {
                            Some(at) => paused_for += at.elapsed(),
                            None => paused_at = Some(Instant::now()),
                        },
                        _ => visual.key(key, &frame),
                    }
                }
                Event::Resize(w, h) => kitty::update_runtime_size(w, h),
                _ => {}
            }
            if Instant::now() >= deadline {
                break;
            }
        }
    }
    Ok(())
}

/// The name line, the view, and the keys line.
pub fn draw_screen(buf: &mut Buffer, area: Rect, visual: &mut dyn Visual, frame: &Frame) {
    if area.height < 3 || area.width < 10 {
        visual.draw(buf, area, frame);
        return;
    }
    let top = theme::row(area, 0);
    theme::fill(buf, top, BAR);
    theme::write(buf, top, &format!(" {}", visual.name()), theme::bold(MINT));
    let clock = clock_text(frame.clock);
    let status = visual.status(frame);
    // In a narrow window the status (what the data is doing) matters more than the time.
    let room = (area.width as usize).saturating_sub(visual.name().chars().count() + 4);
    let right = if room > status.chars().count() + clock.len() + 4 {
        format!("{status}   {clock} ")
    } else if status.is_empty() {
        format!("{clock} ")
    } else {
        let mut short: String = status.chars().take(room.saturating_sub(2)).collect();
        if short.chars().count() < status.chars().count() {
            short.pop();
            short.push('…');
        }
        format!("{short} ")
    };
    theme::right(buf, top, &right, theme::fg(MUTED));
    let view = Rect::new(area.x, area.y + 1, area.width, area.height - 2);
    visual.draw(buf, view, frame);
    let bottom = theme::row(area, area.height - 1);
    theme::fill(buf, bottom, BAR);
    let hints = visual.hints(area.width >= 70);
    theme::ellipsize(buf, bottom, &format!(" {hints}"), theme::fg(TEXT));
}

/// Cybercenter's view settings for one frame, with everything at its default; a
/// visualiser then sets the fields it uses (projection, modes, tracking, observer).
pub fn scene<'a>(
    frame: &Frame,
    snapshots: &'a std::collections::BTreeMap<String, crate::model::Snapshot>,
) -> crate::scenes::SceneState<'a> {
    crate::scenes::SceneState {
        tick: frame.tick,
        clock: frame.clock,
        seed: frame.seed,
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
        accent: ratatui::style::Color::Cyan,
        ascii: frame.ascii,
        reduced_color: false,
        reactive: false,
        tracking: None,
        signals: None,
        observer: ("", 0.0, 0.0),
        demo: frame.demo,
        snapshots,
    }
}

/// "51.5,-0.12" → (51.5, -0.12), within the Earth's ranges (for `--near`).
pub fn parse_near(text: &str) -> Option<(f64, f64)> {
    let (lat, lon) = text.split_once(',')?;
    let (lat, lon): (f64, f64) = (lat.trim().parse().ok()?, lon.trim().parse().ok()?);
    ((-90.0..=90.0).contains(&lat) && (-180.0..=180.0).contains(&lon)).then_some((lat, lon))
}

fn clock_text(t: u64) -> String {
    let s = t % 86_400;
    format!("{:02}:{:02}:{:02} UTC", s / 3600, s / 60 % 60, s % 60)
}

fn enter() -> io::Result<()> {
    terminal::enable_raw_mode()?;
    execute!(io::stdout(), EnterAlternateScreen, cursor::Hide)
}

fn restore() {
    let mut out = io::stdout();
    kitty::cleanup_on_exit(&mut out);
    let _ = out.write_all(b"\x1b[?2026l");
    let _ = execute!(out, cursor::Show, LeaveAlternateScreen);
    let _ = terminal::disable_raw_mode();
}

/// Cybercenter's frame writer: a whole frame in one buffer, inside a synchronised
/// update, with any sharp (Kitty) graphics flushed after the text.
struct TerminalOutput {
    buf: io::BufWriter<io::Stdout>,
    sync: bool,
    in_frame: bool,
}

impl TerminalOutput {
    fn new() -> Self {
        Self {
            buf: io::BufWriter::with_capacity(65_536, io::stdout()),
            sync: std::env::var("TERM").is_ok_and(|t| t != "dumb"),
            in_frame: false,
        }
    }
}

impl Write for TerminalOutput {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        if bytes.is_empty() {
            return Ok(0);
        }
        if self.sync && !self.in_frame {
            self.in_frame = true;
            self.buf.write_all(b"\x1b[?2026h")?;
        }
        self.buf.write(bytes)
    }

    fn flush(&mut self) -> io::Result<()> {
        if self.sync && !self.in_frame && kitty::has_pending_work() {
            self.in_frame = true;
            self.buf.write_all(b"\x1b[?2026h")?;
        }
        let _ = kitty::flush_pending(&mut self.buf);
        if self.sync && self.in_frame {
            self.in_frame = false;
            self.buf.write_all(b"\x1b[?2026l")?;
        }
        self.buf.flush()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shared_options_and_unknown_ones() {
        let words = |s: &str| s.split_whitespace().map(String::from).collect::<Vec<_>>();
        let o = Options::parse(words("--demo --fps 12 --ascii"), |_, _| false).unwrap();
        assert!(o.demo && o.ascii);
        assert_eq!(o.fps, 12);
        assert!(Options::parse(words("--fps 0"), |_, _| false).is_err());
        assert!(Options::parse(words("--wat"), |_, _| false).is_err());
        let mut near = None;
        let o = Options::parse(words("--near 51.5,-0.1"), |a, rest| {
            (a == "--near").then(|| near = rest.next()).is_some()
        })
        .unwrap();
        assert_eq!(near.as_deref(), Some("51.5,-0.1"));
        assert_eq!(o.fps, 30);
    }

    #[test]
    fn clock_reads_as_utc_time() {
        assert_eq!(clock_text(1_791_072_000 + 3_725), "01:02:05 UTC");
    }
}

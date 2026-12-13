//! `puck-spectrum [BANDS]`: print the desktop's sound output as Noctalia's bar
//! visualiser would show it: one line 60 times a second while it changes ("0.120
//! 0.400 …", BANDS numbers between 0 and 0.9, lowest pitch first; 16 by default, as
//! Noctalia), until the output cannot be written or the sound stops coming. Started by
//! the Now playing widget only while PhaseShift shows and something is playing
//!; see the library notes for how the numbers are made.
//!
//! It runs PipeWire's `pw-record` (from pipewire-utils) on the default output's monitor:
//! raw 32-bit float, two channels averaged to one, 48 kHz, to its standard output.
//! Nothing is saved.

use puck_spectrum::{DEFAULT_BANDS, Display, FRAME_RATE, RATE, Spectrum};
use std::io::{Read, Write};
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};

const CHANNELS: usize = 2;

fn main() {
    let bands: usize = std::env::args()
        .nth(1)
        .and_then(|a| a.parse().ok())
        .unwrap_or(DEFAULT_BANDS);
    let program = std::env::var("PUCK_PW_RECORD").unwrap_or_else(|_| "pw-record".into());
    let mut child = match Command::new(&program)
        .args(["--raw", "--format", "f32", "--latency", "10ms"])
        .args(["--channels", &CHANNELS.to_string(), "--rate", &RATE.to_string()])
        .args([
            "-P",
            "{ stream.capture.sink=true node.name=puck-spectrum node.description=\"Puck waveform\" }",
        ])
        .arg("-")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
    {
        Ok(c) => c,
        Err(e) => {
            eprintln!("puck-spectrum: cannot run {program}: {e}");
            std::process::exit(1);
        }
    };

    // The sound arrives on its own thread, already mixed to one channel.
    let mut sound = child.stdout.take().expect("piped");
    let (send, receive) = mpsc::channel::<Vec<f32>>();
    std::thread::spawn(move || {
        let mut buf = [0u8; 8192];
        let mut carry: Vec<u8> = Vec::new();
        let frame_bytes = 4 * CHANNELS;
        loop {
            let n = match sound.read(&mut buf) {
                Ok(0) | Err(_) => break,
                Ok(n) => n,
            };
            carry.extend_from_slice(&buf[..n]);
            let whole = carry.len() / frame_bytes * frame_bytes;
            let mono: Vec<f32> = carry[..whole]
                .as_chunks::<4>()
                .0
                .as_chunks::<CHANNELS>()
                .0
                .iter()
                .map(|frame| {
                    frame.iter().map(|b| f32::from_le_bytes(*b)).sum::<f32>() / CHANNELS as f32
                })
                .collect();
            carry.drain(..whole);
            if send.send(mono).is_err() {
                break;
            }
        }
    });

    let mut spectrum = Spectrum::new(bands, RATE);
    let mut display = Display::new(bands);
    let interval = Duration::from_secs(1) / FRAME_RATE;
    let mut next = Instant::now();
    let mut last = Instant::now();
    let mut printed_rest = false;
    let out = std::io::stdout();
    'run: loop {
        // Everything heard since the last frame.
        loop {
            match receive.try_recv() {
                Ok(mono) => spectrum.feed(&mono),
                Err(mpsc::TryRecvError::Empty) => break,
                Err(mpsc::TryRecvError::Disconnected) => break 'run,
            }
        }
        spectrum.frame();
        let now = Instant::now();
        let moving = display.tick(
            spectrum.values(),
            now.duration_since(last).as_secs_f32() * 1000.0,
        );
        last = now;
        // At rest (flat and idle), one last line, then quiet until the sound returns.
        let resting = !moving && display.values.iter().all(|&v| v == 0.0);
        if !resting || !printed_rest {
            printed_rest = resting;
            let line: Vec<String> = display.values.iter().map(|v| format!("{v:.3}")).collect();
            let mut o = out.lock();
            if writeln!(o, "{}", line.join(" "))
                .and_then(|_| o.flush())
                .is_err()
            {
                break;
            }
        }
        next += interval;
        let now = Instant::now();
        if next > now {
            std::thread::sleep(next - now);
        } else {
            next = now;
        }
    }
    let _ = child.kill();
    let _ = child.wait();
}

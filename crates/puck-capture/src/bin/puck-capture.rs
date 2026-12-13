//! `puck-capture`: list windows or capture one, for checks and development.
//!
//!   puck-capture list
//!   puck-capture shot IDENTIFIER OUT.png [--max WIDTHxHEIGHT]
//!
//! Talks to the compositor of the session it runs in (`WAYLAND_DISPLAY`). Read only:
//! it never moves, focuses or changes a window. Exit status 1 on any failure.
use puck_capture::Capturer;
use std::{
    path::PathBuf,
    time::{Duration, Instant},
};

fn run() -> Result<(), String> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut capturer = Capturer::connect().map_err(|e| e.to_string())?;
    match args
        .iter()
        .map(String::as_str)
        .collect::<Vec<_>>()
        .as_slice()
    {
        ["list"] => {
            for t in capturer.toplevels().map_err(|e| e.to_string())? {
                println!("{}\t{}\t{}", t.identifier, t.app_id, t.title);
            }
        }
        ["shot", id, out, rest @ ..] => {
            let (max_w, max_h) = match rest {
                [] => (u32::MAX, u32::MAX),
                ["--max", size] => {
                    let (w, h) = size.split_once('x').ok_or("--max needs WIDTHxHEIGHT")?;
                    (
                        w.parse().map_err(|_| "bad width")?,
                        h.parse().map_err(|_| "bad height")?,
                    )
                }
                _ => return Err("usage: puck-capture shot IDENTIFIER OUT.png [--max WxH]".into()),
            };
            let start = Instant::now();
            let frame = capturer
                .capture(id, Duration::from_secs(3))
                .map_err(|e| e.to_string())?;
            let captured = start.elapsed();
            let small = frame.fit(max_w, max_h);
            small
                .write_png(&PathBuf::from(out))
                .map_err(|e| e.to_string())?;
            println!(
                "captured {}x{} in {} ms; wrote {}x{} to {out} ({} ms total)",
                frame.width,
                frame.height,
                captured.as_millis(),
                small.width,
                small.height,
                start.elapsed().as_millis()
            );
        }
        _ => {
            return Err(
                "usage: puck-capture list | puck-capture shot IDENTIFIER OUT.png [--max WxH]"
                    .into(),
            );
        }
    }
    Ok(())
}

fn main() {
    if let Err(e) = run() {
        eprintln!("puck-capture: {e}");
        std::process::exit(1);
    }
}

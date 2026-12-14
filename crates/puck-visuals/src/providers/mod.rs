// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0.
// If a copy of the MPL was not distributed with this file, You can obtain one at
// https://mozilla.org/MPL/2.0/.
//
// Based on Cybercenter's src/providers/mod.rs (commit 6ac7154; see ../../README.md and
// ../../NOTICE). Kept unchanged: `Acquired`, `FeedError`, the HTTP helpers and
// `interpolate`. Puck's own: `Feed`, `FeedKind` and the background loop that
// replaces Cybercenter's multi-channel `FeedManager`, its disk cache and credentials.
//! Live data for the standalone apps: one background thread per feed, paced as
//! Cybercenter paces it, handing each new snapshot to the app.

pub(crate) mod flights;
pub mod satellites;

use crate::model::{Snapshot, now};
use std::sync::mpsc::{self, Receiver};
use std::thread;
use std::time::Duration;

struct Acquired {
    snapshot: Snapshot,
    satellite_json: Option<String>,
    min_delay: Option<u64>,
}

#[derive(Debug)]
pub struct FeedError {
    pub message: String,
    retry_after: Option<u64>,
}

impl FeedError {
    fn new(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
            retry_after: None,
        }
    }
}

fn get(
    agent: &ureq::Agent,
    url: &str,
    limit: usize,
) -> Result<(String, Option<u64>, Option<u64>), FeedError> {
    let response = agent
        .get(url)
        .config()
        .http_status_as_error(false)
        .build()
        .call()
        .map_err(|error| http_error(error, None))?;
    finish_response(response, limit)
}

fn post(
    agent: &ureq::Agent,
    url: &str,
    content_type: &str,
    body: impl ureq::AsSendBody,
    limit: usize,
) -> Result<(String, Option<u64>, Option<u64>), FeedError> {
    let response = agent
        .post(url)
        .header("Content-Type", content_type)
        .config()
        .http_status_as_error(false)
        .build()
        .send(body)
        .map_err(|error| http_error(error, None))?;
    finish_response(response, limit)
}

fn finish_response(
    mut response: ureq::http::Response<ureq::Body>,
    limit: usize,
) -> Result<(String, Option<u64>, Option<u64>), FeedError> {
    if response.status().is_client_error() || response.status().is_server_error() {
        return Err(response_error(&response));
    }
    let remaining = header_number(&response, "x-rate-limit-remaining");
    let retry = retry_after(&response);
    let body = response
        .body_mut()
        .with_config()
        .limit(limit as u64)
        .read_to_string()
        .map_err(|e| FeedError::new(e.to_string()))?;
    Ok((body, remaining, retry))
}

fn response_error(response: &ureq::http::Response<ureq::Body>) -> FeedError {
    http_error(
        ureq::Error::StatusCode(response.status().as_u16()),
        retry_after(response),
    )
}

fn retry_after(response: &ureq::http::Response<ureq::Body>) -> Option<u64> {
    header_number(response, "retry-after")
        .or_else(|| header_number(response, "x-rate-limit-retry-after-seconds"))
        .or_else(|| retry_after_date(response))
}

fn retry_after_date(response: &ureq::http::Response<ureq::Body>) -> Option<u64> {
    let value = response.headers().get("retry-after")?.to_str().ok()?;
    let date = sgp4::chrono::DateTime::parse_from_str(value, "%a, %d %b %Y %H:%M:%S GMT").ok()?;
    let delay = date.timestamp() - now() as i64;
    (delay > 0).then_some(delay as u64)
}

fn header_number(response: &ureq::http::Response<ureq::Body>, name: &str) -> Option<u64> {
    response.headers().get(name)?.to_str().ok()?.parse().ok()
}

fn http_error(error: ureq::Error, retry_after: Option<u64>) -> FeedError {
    match error {
        ureq::Error::StatusCode(429) => FeedError {
            message: "rate limit reached".into(),
            retry_after: Some(retry_after.unwrap_or(3600)),
        },
        ureq::Error::StatusCode(401) => FeedError::new("authentication expired or rejected"),
        ureq::Error::StatusCode(code) => FeedError::new(format!("HTTP status {code}")),
        ureq::Error::Timeout(kind) => FeedError::new(format!("request timed out: {kind:?}")),
        ureq::Error::HostNotFound => FeedError::new("provider hostname not found"),
        ureq::Error::Tls(_) => FeedError::new("TLS connection failed"),
        _ => FeedError::new("network request failed"),
    }
}

fn snapshot(id: &str, source: &str, observed: u64) -> Snapshot {
    Snapshot {
        id: id.into(),
        source: source.into(),
        observed,
        fetched: now(),
        ..Snapshot::default()
    }
}

fn acquired(snapshot: Snapshot) -> Acquired {
    Acquired {
        snapshot,
        satellite_json: None,
        min_delay: None,
    }
}

#[allow(dead_code)]
pub fn interpolate(
    current: &[crate::model::Point],
    next: &[crate::model::Point],
    fraction: f64,
) -> Vec<crate::model::Point> {
    current
        .iter()
        .enumerate()
        .map(|(index, point)| {
            let Some(later) = next.get(index).filter(|item| item.label == point.label) else {
                return point.clone();
            };
            let delta_lon = (later.lon - point.lon + 180.0).rem_euclid(360.0) - 180.0;
            let mut point = point.clone();
            point.lat += (later.lat - point.lat) * fraction;
            point.lon = (point.lon + delta_lon * fraction + 180.0).rem_euclid(360.0) - 180.0;
            point.value += (later.value - point.value) * fraction;
            point
        })
        .collect()
}

/// Which live feed to follow.
#[derive(Clone, Debug)]
pub enum FeedKind {
    /// Aircraft: OpenSky, else adsb.lol near `observer` (latitude, longitude).
    Flights { observer: Option<(f64, f64)> },
    /// Satellites: CelesTrak's "visual" group (the ~150 brightest) plus any names or
    /// catalogue numbers in `selection`; only those when `selection` is not empty.
    Satellites { selection: Vec<String> },
}

impl FeedKind {
    fn id(&self) -> &'static str {
        match self {
            Self::Flights { .. } => "flights",
            Self::Satellites { .. } => "satellites",
        }
    }

    /// Cybercenter's pacing without credentials: OpenSky's anonymous allowance
    /// is about one request every 15 minutes.
    fn interval(&self) -> u64 {
        match self {
            Self::Flights { .. } => 900,
            // Orbit data changes slowly; positions are worked out locally every second.
            Self::Satellites { .. } => 21_600,
        }
    }

    fn fetch(&self, agent: &ureq::Agent) -> Result<Acquired, FeedError> {
        match self {
            Self::Flights { observer } => flights::fetch(agent, None, *observer),
            Self::Satellites { selection } => satellites::fetch(agent, selection),
        }
    }
}

/// What the background thread reports.
pub enum Update {
    /// New data, and when the next request is due (Unix seconds).
    Data(Snapshot, u64),
    /// New orbit data (satellites): positions now, the orbits to work out later
    /// positions from (see [`satellites::element_positions`]), and the next request.
    Orbits(Snapshot, Vec<sgp4::Elements>, u64),
    /// A failed request, in plain words, and when it is tried again.
    Failed(String, u64),
}

/// A feed followed on its own thread; read new data with [`Feed::latest`].
pub struct Feed {
    rx: Receiver<Update>,
}

impl Feed {
    pub fn start(kind: FeedKind) -> Self {
        let (tx, rx) = mpsc::sync_channel(2);
        thread::spawn(move || {
            let agent: ureq::Agent = ureq::Agent::config_builder()
                // The satellite list is about 1 MB and CelesTrak can be slow.
                .timeout_global(Some(Duration::from_secs(match kind {
                    FeedKind::Satellites { .. } => 45,
                    FeedKind::Flights { .. } => 20,
                })))
                .user_agent("puck-visuals/0.1 (personal terminal app)")
                .build()
                .into();
            let mut failures = 0u32;
            loop {
                let started = now();
                // A problem in the copied parsing code must not silently end the feed.
                let fetched =
                    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| kind.fetch(&agent)))
                        .unwrap_or_else(|_| Err(FeedError::new("could not read the answer")));
                let update = match fetched {
                    Ok(data) => {
                        failures = 0;
                        let delay = data.min_delay.unwrap_or(0).max(kind.interval());
                        let next = now() + delay;
                        match data.satellite_json.as_deref().map(satellites::elements) {
                            Some(Ok(orbits)) => Update::Orbits(data.snapshot, orbits, next),
                            _ => Update::Data(data.snapshot, next),
                        }
                    }
                    Err(err) => {
                        failures = failures.saturating_add(1);
                        let backoff = (30u64 << failures.min(7)).min(3600);
                        let delay = backoff.max(err.retry_after.unwrap_or(0));
                        Update::Failed(err.message, now() + delay)
                    }
                };
                let next = match &update {
                    Update::Data(_, at) | Update::Orbits(_, _, at) | Update::Failed(_, at) => *at,
                };
                log(&format!(
                    "{} after {} s: {}; next in {} s",
                    kind.id(),
                    now().saturating_sub(started),
                    match &update {
                        Update::Data(s, _) | Update::Orbits(s, _, _) =>
                            format!("{} points from {}", s.points.len(), s.source),
                        Update::Failed(m, _) => format!("failed: {m}"),
                    },
                    next.saturating_sub(now())
                ));
                if tx.send(update).is_err() {
                    return; // the app has closed
                }
                thread::sleep(Duration::from_secs(next.saturating_sub(now()).max(1)));
            }
        });
        Self { rx }
    }

    /// The newest update since the last call, if any. Several updates at once (after
    /// a pause) keep only the newest.
    pub fn latest(&self) -> Option<Update> {
        self.rx.try_iter().last()
    }

    /// The feed's id, as Cybercenter's views name it ("flights").
    pub fn id(kind: &FeedKind) -> &'static str {
        kind.id()
    }
}

/// With `PUCK_VISUALS_LOG=FILE`, each request's outcome is added to FILE (the screen
/// belongs to the view, so this is where to look when data does not arrive).
fn log(line: &str) {
    use std::io::Write;
    let Some(path) = std::env::var_os("PUCK_VISUALS_LOG") else {
        return;
    };
    if let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
    {
        let _ = writeln!(file, "{} pid {} {line}", now(), std::process::id());
    }
}

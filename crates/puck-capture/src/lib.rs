//! Images of individual windows, including hidden ones, for Puck's real previews.
//!
//! Uses only standard Wayland protocols, so it is not tied to Umbriel:
//! - `ext-foreign-toplevel-list-v1`: the list of windows, each with a stable
//!   `identifier` (on Umbriel this is the same id its IPC reports for the window);
//! - `ext-foreign-toplevel-image-capture-source-v1`: "this window" as a capture source;
//! - `ext-image-copy-capture-v1`: copy one frame of it into shared memory.
//!
//! The compositor draws the window into our buffer even when it is not on screen (a
//! parked window in a hidden scratchpad), which is what makes previews possible.
//! with a C++ client and again for this crate.
//!
//! Blocking and single-threaded: the caller (Puck's service) runs it on its own thread.
//! Each capture makes a short-lived session; fine for a few windows about once a second.
use memmap2::MmapMut;
use rustix::event::{PollFd, PollFlags, Timespec, poll};
use rustix::fs::{MemfdFlags, memfd_create};
use std::{
    fmt,
    fs::File,
    io::{self, BufWriter},
    os::fd::AsFd,
    path::Path,
    time::{Duration, Instant},
};
use wayland_client::{
    Connection, Dispatch, EventQueue, QueueHandle, WEnum,
    globals::{GlobalListContents, registry_queue_init},
    protocol::{wl_buffer, wl_registry, wl_shm, wl_shm_pool},
};
use wayland_protocols::ext::{
    foreign_toplevel_list::v1::client::{
        ext_foreign_toplevel_handle_v1::{self, ExtForeignToplevelHandleV1},
        ext_foreign_toplevel_list_v1::{self, ExtForeignToplevelListV1},
    },
    image_capture_source::v1::client::{
        ext_foreign_toplevel_image_capture_source_manager_v1::ExtForeignToplevelImageCaptureSourceManagerV1,
        ext_image_capture_source_v1::ExtImageCaptureSourceV1,
    },
    image_copy_capture::v1::client::{
        ext_image_copy_capture_frame_v1::{self, ExtImageCopyCaptureFrameV1},
        ext_image_copy_capture_manager_v1::{ExtImageCopyCaptureManagerV1, Options},
        ext_image_copy_capture_session_v1::{self, ExtImageCopyCaptureSessionV1},
    },
};

/// What went wrong, in plain words.
#[derive(Debug)]
pub struct Error(pub String);

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Error {}

macro_rules! from_error {
    ($($t:ty),*) => {$(impl From<$t> for Error {
        fn from(e: $t) -> Self { Error(e.to_string()) }
    })*};
}
from_error!(
    io::Error,
    rustix::io::Errno,
    wayland_client::ConnectError,
    wayland_client::DispatchError,
    wayland_client::backend::WaylandError,
    wayland_client::globals::GlobalError,
    wayland_client::globals::BindError,
    png::EncodingError
);

pub type Result<T> = std::result::Result<T, Error>;

/// A window as the compositor lists it.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Toplevel {
    /// Stable for the window's lifetime; on Umbriel equal to its IPC window id.
    pub identifier: String,
    pub app_id: String,
    pub title: String,
}

/// One captured image, 8-bit RGBA, rows top to bottom, no padding.
#[derive(Clone, Debug, PartialEq)]
pub struct Frame {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

struct Entry {
    handle: ExtForeignToplevelHandleV1,
    info: Toplevel,
    done: bool,
    closed: bool,
}

#[derive(Default)]
struct Session {
    size: Option<(u32, u32)>,
    formats: Vec<wl_shm::Format>,
    constraints_done: bool,
    stopped: bool,
}

#[derive(Default)]
struct FrameState {
    ready: bool,
    failed: Option<String>,
}

#[derive(Default)]
struct State {
    toplevels: Vec<Entry>,
    session: Session,
    frame: FrameState,
}

/// A connection to the compositor that can list and capture windows.
pub struct Capturer {
    queue: EventQueue<State>,
    state: State,
    qh: QueueHandle<State>,
    shm: wl_shm::WlShm,
    sources: ExtForeignToplevelImageCaptureSourceManagerV1,
    copy: ExtImageCopyCaptureManagerV1,
    _list: ExtForeignToplevelListV1,
}

impl Capturer {
    /// Connect to the compositor of this session (`WAYLAND_DISPLAY`), and fail with a
    /// clear message if it lacks any of the three protocols.
    pub fn connect() -> Result<Self> {
        let conn = Connection::connect_to_env()?;
        let (globals, mut queue) = registry_queue_init::<State>(&conn)?;
        let qh = queue.handle();
        let need = |what: &str, e: wayland_client::globals::BindError| {
            Error(format!("the compositor does not offer {what} ({e})"))
        };
        let shm = globals
            .bind::<wl_shm::WlShm, _, _>(&qh, 1..=1, ())
            .map_err(|e| need("wl_shm", e))?;
        let list = globals
            .bind::<ExtForeignToplevelListV1, _, _>(&qh, 1..=1, ())
            .map_err(|e| need("ext-foreign-toplevel-list-v1", e))?;
        let sources = globals
            .bind::<ExtForeignToplevelImageCaptureSourceManagerV1, _, _>(&qh, 1..=1, ())
            .map_err(|e| need("ext-foreign-toplevel-image-capture-source-v1", e))?;
        let copy = globals
            .bind::<ExtImageCopyCaptureManagerV1, _, _>(&qh, 1..=1, ())
            .map_err(|e| need("ext-image-copy-capture-v1", e))?;
        let mut state = State::default();
        // Two round trips: the list announces windows, then their details arrive.
        queue.roundtrip(&mut state)?;
        queue.roundtrip(&mut state)?;
        Ok(Self {
            queue,
            state,
            qh,
            shm,
            sources,
            copy,
            _list: list,
        })
    }

    /// The windows the compositor lists right now.
    pub fn toplevels(&mut self) -> Result<Vec<Toplevel>> {
        self.queue.roundtrip(&mut self.state)?;
        self.state.toplevels.retain(|e| !e.closed);
        Ok(self
            .state
            .toplevels
            .iter()
            .filter(|e| e.done)
            .map(|e| e.info.clone())
            .collect())
    }

    /// Capture one frame of the window with this identifier. Waits up to `timeout`;
    /// a compositor may deliver the frame only once the window next draws.
    pub fn capture(&mut self, identifier: &str, timeout: Duration) -> Result<Frame> {
        let deadline = Instant::now() + timeout;
        self.queue.roundtrip(&mut self.state)?;
        let handle = self
            .state
            .toplevels
            .iter()
            .find(|e| !e.closed && e.info.identifier == identifier)
            .map(|e| e.handle.clone())
            .ok_or_else(|| Error(format!("no window with identifier {identifier}")))?;

        let source = self.sources.create_source(&handle, &self.qh, ());
        self.state.session = Session::default();
        let session = self
            .copy
            .create_session(&source, Options::empty(), &self.qh, ());
        let result = self.capture_with(&session, deadline);
        session.destroy();
        source.destroy();
        let _ = self.queue.flush();
        result
    }

    fn capture_with(
        &mut self,
        session: &ExtImageCopyCaptureSessionV1,
        deadline: Instant,
    ) -> Result<Frame> {
        if !self.dispatch_until(deadline, |s| {
            s.session.constraints_done || s.session.stopped
        })? {
            return Err(Error(
                "the compositor did not describe the window's buffer in time".into(),
            ));
        }
        if self.state.session.stopped {
            return Err(Error(
                "the compositor stopped the capture (window gone?)".into(),
            ));
        }
        let (width, height) = self
            .state
            .session
            .size
            .ok_or_else(|| Error("the compositor gave no buffer size".into()))?;
        let format = [
            wl_shm::Format::Xrgb8888,
            wl_shm::Format::Argb8888,
            wl_shm::Format::Xbgr8888,
            wl_shm::Format::Abgr8888,
        ]
        .into_iter()
        .find(|f| self.state.session.formats.contains(f))
        .ok_or_else(|| {
            Error(format!(
                "no 32-bit shared-memory format offered (got {:?})",
                self.state.session.formats
            ))
        })?;

        let stride = width * 4;
        let size = (stride * height) as usize;
        let fd = memfd_create("puck-capture", MemfdFlags::CLOEXEC)?;
        let file = File::from(fd);
        file.set_len(size as u64)?;
        // SAFETY: the memory is private to this process and the compositor; it is only
        // read after the compositor signals `ready`, and unmapped before reuse.
        let map = unsafe { MmapMut::map_mut(&file)? };
        let pool = self
            .shm
            .create_pool(file.as_fd(), size as i32, &self.qh, ());
        let buffer = pool.create_buffer(
            0,
            width as i32,
            height as i32,
            stride as i32,
            format,
            &self.qh,
            (),
        );

        self.state.frame = FrameState::default();
        let frame = session.create_frame(&self.qh, ());
        frame.attach_buffer(&buffer);
        frame.damage_buffer(0, 0, width as i32, height as i32);
        frame.capture();
        let arrived = self.dispatch_until(deadline, |s| s.frame.ready || s.frame.failed.is_some());
        frame.destroy();
        buffer.destroy();
        pool.destroy();
        if !arrived? {
            return Err(Error("no frame arrived in time".into()));
        }
        if let Some(reason) = self.state.frame.failed.take() {
            return Err(Error(format!("the capture failed: {reason}")));
        }
        let mut rgba = Vec::with_capacity(size);
        for px in map.as_chunks::<4>().0 {
            let (r, g, b, a) = match format {
                wl_shm::Format::Xbgr8888 => (px[0], px[1], px[2], 255),
                wl_shm::Format::Abgr8888 => (px[0], px[1], px[2], px[3]),
                wl_shm::Format::Argb8888 => (px[2], px[1], px[0], px[3]),
                _ => (px[2], px[1], px[0], 255),
            };
            rgba.extend_from_slice(&[r, g, b, a]);
        }
        Ok(Frame {
            width,
            height,
            rgba,
        })
    }

    /// Dispatch events until `done` holds (true) or `deadline` passes (false).
    fn dispatch_until(&mut self, deadline: Instant, done: impl Fn(&State) -> bool) -> Result<bool> {
        loop {
            self.queue.dispatch_pending(&mut self.state)?;
            if done(&self.state) {
                return Ok(true);
            }
            self.queue.flush()?;
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return Ok(false);
            }
            let Some(guard) = self.queue.prepare_read() else {
                continue;
            };
            let timeout = Timespec {
                tv_sec: left.as_secs() as _,
                tv_nsec: left.subsec_nanos() as _,
            };
            let fd = guard.connection_fd();
            let mut fds = [PollFd::new(&fd, PollFlags::IN)];
            if poll(&mut fds, Some(&timeout))? > 0 {
                match guard.read() {
                    Ok(_) => {}
                    Err(wayland_client::backend::WaylandError::Io(e))
                        if e.kind() == io::ErrorKind::WouldBlock => {}
                    Err(e) => return Err(e.into()),
                }
            }
        }
    }
}

impl Frame {
    /// A smaller copy that fits in `max_w` × `max_h`, keeping the aspect ratio
    /// (averaging each block of pixels). Never enlarges.
    pub fn fit(&self, max_w: u32, max_h: u32) -> Frame {
        let scale = f64::min(
            max_w as f64 / self.width as f64,
            max_h as f64 / self.height as f64,
        );
        if scale >= 1.0 || self.width == 0 || self.height == 0 {
            return self.clone();
        }
        let w = ((self.width as f64 * scale).round() as u32).max(1);
        let h = ((self.height as f64 * scale).round() as u32).max(1);
        let mut rgba = Vec::with_capacity((w * h * 4) as usize);
        for y in 0..h {
            let y0 = y * self.height / h;
            let y1 = ((y + 1) * self.height / h).max(y0 + 1);
            for x in 0..w {
                let x0 = x * self.width / w;
                let x1 = ((x + 1) * self.width / w).max(x0 + 1);
                let mut sum = [0u32; 4];
                for sy in y0..y1 {
                    let row = (sy * self.width) as usize * 4;
                    for sx in x0..x1 {
                        let i = row + sx as usize * 4;
                        for c in 0..4 {
                            sum[c] += self.rgba[i + c] as u32;
                        }
                    }
                }
                let n = (y1 - y0) * (x1 - x0);
                rgba.extend(sum.iter().map(|s| (s / n) as u8));
            }
        }
        Frame {
            width: w,
            height: h,
            rgba,
        }
    }

    /// Write as PNG, atomically: a reader sees the old file or the complete new one.
    pub fn write_png(&self, path: &Path) -> Result<()> {
        let tmp = path.with_extension("png.part");
        {
            let file = BufWriter::new(File::create(&tmp)?);
            let mut encoder = png::Encoder::new(file, self.width, self.height);
            encoder.set_color(png::ColorType::Rgba);
            encoder.set_depth(png::BitDepth::Eight);
            encoder.set_compression(png::Compression::Fast);
            encoder.write_header()?.write_image_data(&self.rgba)?;
        }
        std::fs::rename(&tmp, path)?;
        Ok(())
    }
}

// ---- Event handling. Only the events Puck needs are kept; the rest are ignored.

impl Dispatch<wl_registry::WlRegistry, GlobalListContents> for State {
    fn event(
        _: &mut Self,
        _: &wl_registry::WlRegistry,
        _: wl_registry::Event,
        _: &GlobalListContents,
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<ExtForeignToplevelListV1, ()> for State {
    fn event(
        state: &mut Self,
        _: &ExtForeignToplevelListV1,
        event: ext_foreign_toplevel_list_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        if let ext_foreign_toplevel_list_v1::Event::Toplevel { toplevel } = event {
            state.toplevels.push(Entry {
                handle: toplevel,
                info: Toplevel::default(),
                done: false,
                closed: false,
            });
        }
    }

    wayland_client::event_created_child!(State, ExtForeignToplevelListV1, [
        ext_foreign_toplevel_list_v1::EVT_TOPLEVEL_OPCODE => (ExtForeignToplevelHandleV1, ()),
    ]);
}

impl Dispatch<ExtForeignToplevelHandleV1, ()> for State {
    fn event(
        state: &mut Self,
        handle: &ExtForeignToplevelHandleV1,
        event: ext_foreign_toplevel_handle_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        use ext_foreign_toplevel_handle_v1::Event;
        let Some(entry) = state.toplevels.iter_mut().find(|e| &e.handle == handle) else {
            return;
        };
        match event {
            Event::Identifier { identifier } => entry.info.identifier = identifier,
            Event::AppId { app_id } => entry.info.app_id = app_id,
            Event::Title { title } => entry.info.title = title,
            Event::Done => entry.done = true,
            Event::Closed => entry.closed = true,
            _ => {}
        }
    }
}

impl Dispatch<ExtImageCopyCaptureSessionV1, ()> for State {
    fn event(
        state: &mut Self,
        _: &ExtImageCopyCaptureSessionV1,
        event: ext_image_copy_capture_session_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        use ext_image_copy_capture_session_v1::Event;
        match event {
            Event::BufferSize { width, height } => state.session.size = Some((width, height)),
            Event::ShmFormat {
                format: WEnum::Value(format),
            } => state.session.formats.push(format),
            Event::Done => state.session.constraints_done = true,
            Event::Stopped => state.session.stopped = true,
            _ => {}
        }
    }
}

impl Dispatch<ExtImageCopyCaptureFrameV1, ()> for State {
    fn event(
        state: &mut Self,
        _: &ExtImageCopyCaptureFrameV1,
        event: ext_image_copy_capture_frame_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        use ext_image_copy_capture_frame_v1::Event;
        match event {
            Event::Ready => state.frame.ready = true,
            Event::Failed { reason } => state.frame.failed = Some(format!("{reason:?}")),
            _ => {}
        }
    }
}

macro_rules! no_events {
    ($($t:ty),*) => {$(impl Dispatch<$t, ()> for State {
        fn event(_: &mut Self, _: &$t, _: <$t as wayland_client::Proxy>::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {}
    })*};
}
no_events!(
    wl_shm::WlShm,
    wl_shm_pool::WlShmPool,
    wl_buffer::WlBuffer,
    ExtForeignToplevelImageCaptureSourceManagerV1,
    ExtImageCaptureSourceV1,
    ExtImageCopyCaptureManagerV1
);

#[cfg(test)]
mod tests {
    use super::Frame;

    #[test]
    fn fit_keeps_aspect_ratio_and_averages() {
        // 4×2, left half black, right half white.
        let mut rgba = Vec::new();
        for _ in 0..2 {
            for x in 0..4 {
                let v = if x < 2 { 0 } else { 255 };
                rgba.extend_from_slice(&[v, v, v, 255]);
            }
        }
        let f = Frame {
            width: 4,
            height: 2,
            rgba,
        };
        let small = f.fit(2, 2);
        assert_eq!((small.width, small.height), (2, 1));
        assert_eq!(small.rgba, vec![0, 0, 0, 255, 255, 255, 255, 255]);
        assert_eq!(f.fit(100, 100), f, "never enlarges");
    }

    #[test]
    fn png_round_trips_its_size() {
        let dir = std::env::temp_dir().join(format!("puck-capture-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("x.png");
        let f = Frame {
            width: 3,
            height: 2,
            rgba: vec![9; 24],
        };
        f.write_png(&path).unwrap();
        let bytes = std::fs::read(&path).unwrap();
        assert_eq!(&bytes[1..4], b"PNG");
        assert_eq!(u32::from_be_bytes(bytes[16..20].try_into().unwrap()), 3);
        assert_eq!(u32::from_be_bytes(bytes[20..24].try_into().unwrap()), 2);
        assert!(!path.with_extension("png.part").exists());
        std::fs::remove_dir_all(dir).unwrap();
    }
}

//! File drag transit, the file shelf: a temporary place for files on
//! their way somewhere else.
//!
//! The shelf keeps **references** to files where they already are (shelving
//! creates no copy and moves nothing). Puck never deletes, moves or copies a shelved
//! file itself: when one is dragged out, the destination decides what to do with it
//! (copy, move, attach). Once a destination accepts the drop, the file leaves the
//! shelf. The list is kept in `shelf.json` across restarts; a file that
//! has gone from where it was is shown as missing rather than dropped silently.
use crate::{
    Error, Result,
    storage::{Store, read_optional, replace_file},
};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use uuid::Uuid;

/// Most files on the shelf at once.
pub const SHELF_MAX: usize = 100;

#[derive(Clone, Debug, Serialize, Deserialize)]
struct Shelved {
    id: Uuid,
    path: PathBuf,
    /// When it was shelved, in seconds since 1970.
    added: u64,
}

/// One shelved file as the dashboard shows it.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct ShelfItem {
    pub id: Uuid,
    pub path: String,
    pub name: String,
    /// `file://` address for dragging out (`text/uri-list`), percent-encoded.
    pub uri: String,
    /// Whether the file is still where it was shelved.
    pub exists: bool,
    pub is_dir: bool,
    /// Size in bytes (0 for folders and missing files).
    pub size: u64,
    /// image, video, audio, pdf, archive, text, code, document, folder or file.
    pub kind: &'static str,
    pub added: u64,
}

/// A `file://` address for a path: every byte outside the unreserved set and `/` is
/// percent-encoded, so spaces and non-ASCII names survive a drag.
pub fn file_uri(path: &Path) -> String {
    use std::os::unix::ffi::OsStrExt;
    let mut out = String::from("file://");
    for &byte in path.as_os_str().as_bytes() {
        if byte.is_ascii_alphanumeric() || b"-._~/".contains(&byte) {
            out.push(byte as char);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

/// A local path from a `file://` address (as file managers put in `text/uri-list`),
/// or a plain absolute path. Other addresses are refused.
pub fn path_from(text: &str) -> Result<PathBuf> {
    use std::os::unix::ffi::OsStringExt;
    let text = text.trim();
    let raw = if let Some(rest) = text.strip_prefix("file://") {
        // file:///home/... or file://localhost/home/...
        let rest = rest.strip_prefix("localhost").unwrap_or(rest);
        let bytes = rest.as_bytes();
        let mut out = Vec::with_capacity(bytes.len());
        let mut i = 0;
        while i < bytes.len() {
            if bytes[i] == b'%' && i + 2 < bytes.len() {
                let hex = std::str::from_utf8(&bytes[i + 1..i + 3]).unwrap_or("");
                if let Ok(value) = u8::from_str_radix(hex, 16) {
                    out.push(value);
                    i += 3;
                    continue;
                }
            }
            out.push(bytes[i]);
            i += 1;
        }
        PathBuf::from(std::ffi::OsString::from_vec(out))
    } else {
        PathBuf::from(text)
    };
    if !raw.is_absolute() || raw.components().any(|c| c.as_os_str() == "..") {
        return Err(Error::Invalid(format!(
            "only local files can be shelved, not {text:?}"
        )));
    }
    Ok(raw)
}

/// A rough kind from the file name, for the icon (no file is opened to guess).
pub fn kind_of(path: &Path, is_dir: bool) -> &'static str {
    if is_dir {
        return "folder";
    }
    let extension = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    match extension.as_str() {
        "png" | "jpg" | "jpeg" | "gif" | "webp" | "bmp" | "svg" | "avif" | "heic" | "tif"
        | "tiff" | "ico" => "image",
        "mp4" | "mkv" | "webm" | "mov" | "avi" | "m4v" => "video",
        "mp3" | "flac" | "ogg" | "opus" | "wav" | "m4a" | "aac" => "audio",
        "pdf" => "pdf",
        "zip" | "tar" | "gz" | "xz" | "zst" | "bz2" | "7z" | "rar" | "tgz" => "archive",
        "txt" | "md" | "markdown" | "log" | "csv" => "text",
        "rs" | "py" | "js" | "ts" | "qml" | "c" | "h" | "cpp" | "sh" | "json" | "toml" | "yaml"
        | "yml" | "html" | "css" | "xml" => "code",
        "odt" | "ods" | "odp" | "doc" | "docx" | "xls" | "xlsx" | "ppt" | "pptx" | "rtf"
        | "epub" => "document",
        _ => "file",
    }
}

fn now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

impl Store {
    fn shelf_path(&self) -> PathBuf {
        self.root().join("shelf.json")
    }

    /// A broken or missing `shelf.json` reads as an empty shelf.
    fn shelved(&self) -> Vec<Shelved> {
        read_optional(&self.shelf_path())
            .ok()
            .flatten()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default()
    }

    fn save_shelved(&self, list: &[Shelved]) -> Result<()> {
        replace_file(&self.shelf_path(), &serde_json::to_vec_pretty(list)?)
    }

    /// What is on the shelf, first shelved first.
    pub fn shelf_items(&self) -> Vec<ShelfItem> {
        self.shelved()
            .into_iter()
            .map(|s| {
                let meta = std::fs::metadata(&s.path).ok();
                let is_dir = meta.as_ref().is_some_and(|m| m.is_dir());
                ShelfItem {
                    id: s.id,
                    name: s
                        .path
                        .file_name()
                        .map(|n| n.to_string_lossy().into_owned())
                        .unwrap_or_else(|| s.path.to_string_lossy().into_owned()),
                    path: s.path.to_string_lossy().into_owned(),
                    uri: file_uri(&s.path),
                    exists: meta.is_some(),
                    is_dir,
                    size: meta.filter(|m| m.is_file()).map(|m| m.len()).unwrap_or(0),
                    kind: kind_of(&s.path, is_dir),
                    added: s.added,
                }
            })
            .collect()
    }

    /// Shelve files (paths or `file://` addresses). Files already on the shelf are not
    /// added twice; files that do not exist are refused. Returns how many were added.
    pub fn shelf_add(&self, entries: &[String]) -> Result<usize> {
        let mut list = self.shelved();
        let mut added = 0;
        for entry in entries.iter().filter(|e| !e.trim().is_empty()) {
            let path = path_from(entry)?;
            if !path.exists() {
                return Err(Error::Invalid(format!("{} does not exist", path.display())));
            }
            if list.iter().any(|s| s.path == path) {
                continue;
            }
            if list.len() >= SHELF_MAX {
                return Err(Error::Invalid(format!(
                    "the shelf holds at most {SHELF_MAX} files"
                )));
            }
            list.push(Shelved {
                id: Uuid::new_v4(),
                path,
                added: now(),
            });
            added += 1;
        }
        if added > 0 {
            self.save_shelved(&list)?;
        }
        Ok(added)
    }

    /// Take a file off the shelf. The file itself is never touched.
    pub fn shelf_remove(&self, id: Uuid) -> Result<()> {
        let mut list = self.shelved();
        let before = list.len();
        list.retain(|s| s.id != id);
        if list.len() == before {
            return Err(Error::Invalid("that file is not on the shelf".into()));
        }
        self.save_shelved(&list)
    }

    /// Empty the shelf (files untouched).
    pub fn shelf_clear(&self) -> Result<()> {
        self.save_shelved(&[])
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_and_paths_round_trip() {
        let path = Path::new("/home/a b/ré sumé #1%.pdf");
        let uri = file_uri(path);
        assert_eq!(uri, "file:///home/a%20b/r%C3%A9%20sum%C3%A9%20%231%25.pdf");
        assert_eq!(path_from(&uri).unwrap(), path);
        assert_eq!(
            path_from("file://localhost/tmp/x").unwrap(),
            Path::new("/tmp/x")
        );
        assert_eq!(path_from("/tmp/y").unwrap(), Path::new("/tmp/y"));
        assert!(path_from("https://example.com/x").is_err());
        assert!(path_from("relative/path").is_err());
        assert!(path_from("/tmp/../etc/passwd").is_err());
        // A stray % is kept as it is.
        assert_eq!(
            path_from("file:///tmp/100%").unwrap(),
            Path::new("/tmp/100%")
        );
    }

    #[test]
    fn kinds_come_from_the_name() {
        assert_eq!(kind_of(Path::new("/x/a.PNG"), false), "image");
        assert_eq!(kind_of(Path::new("/x/a.tar.gz"), false), "archive");
        assert_eq!(kind_of(Path::new("/x/a"), true), "folder");
        assert_eq!(kind_of(Path::new("/x/README"), false), "file");
    }
}

//! Keeping the clipboard history on disk, encrypted, so it survives logging out
//!. Without a key (no keyring, or it stays locked) the history lives
//! in memory only and nothing is written.
//!
//! Layout of the history folder (only the owner can open it):
//! - `index.puck`: the list of items (excerpts, sources, times, pins), encrypted;
//! - `items/ID.puck`: one item's full contents, encrypted; ID is random.
//!
//! Each file is `PUCKCLIP` + format byte + 24-byte nonce + XChaCha20-Poly1305
//! ciphertext. The file's role and id are bound into the encryption, so a file
//! renamed or swapped for another fails to open instead of showing wrong data.
//! The 32-byte key comes from the desktop keyring (see `key`).
use crate::{Content, Error, Result, history::History};
use chacha20poly1305::{
    KeyInit, XChaCha20Poly1305, XNonce,
    aead::{Aead, Payload},
};
use std::{
    collections::HashMap,
    fs::{self, DirBuilder, OpenOptions},
    io::Write,
    os::unix::fs::{DirBuilderExt, OpenOptionsExt},
    path::{Path, PathBuf},
};

const MAGIC: &[u8; 8] = b"PUCKCLIP";
const FORMAT: u8 = 1;

/// Where item contents and the index are kept.
pub trait Store: Send {
    /// Whether this store survives a restart.
    fn persistent(&self) -> bool;
    fn load(&self) -> Result<History>;
    fn save(&mut self, history: &History) -> Result<()>;
    fn put(&mut self, id: &str, contents: &[Content]) -> Result<()>;
    fn get(&self, id: &str) -> Result<Vec<Content>>;
    fn remove(&mut self, id: &str);
}

/// Session-only history: nothing written to disk.
#[derive(Default)]
pub struct Memory {
    items: HashMap<String, Vec<Content>>,
}

impl Store for Memory {
    fn persistent(&self) -> bool {
        false
    }
    fn load(&self) -> Result<History> {
        Ok(History::default())
    }
    fn save(&mut self, _: &History) -> Result<()> {
        Ok(())
    }
    fn put(&mut self, id: &str, contents: &[Content]) -> Result<()> {
        self.items.insert(id.to_string(), contents.to_vec());
        Ok(())
    }
    fn get(&self, id: &str) -> Result<Vec<Content>> {
        self.items
            .get(id)
            .cloned()
            .ok_or_else(|| Error(format!("no stored contents for item {id}")))
    }
    fn remove(&mut self, id: &str) {
        self.items.remove(id);
    }
}

/// The encrypted folder.
pub struct Encrypted {
    dir: PathBuf,
    cipher: XChaCha20Poly1305,
}

/// Whether a history folder already holds saved data (then a missing key must not
/// be replaced by a new one, which would make that data unreadable).
pub fn has_data(dir: &Path) -> bool {
    dir.join("index.puck").exists()
}

impl Encrypted {
    pub fn open(dir: &Path, key: &[u8; 32]) -> Result<Self> {
        DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(dir.join("items"))?;
        Ok(Self {
            dir: dir.to_path_buf(),
            cipher: XChaCha20Poly1305::new(key.into()),
        })
    }

    fn item_path(&self, id: &str) -> Result<PathBuf> {
        if id.is_empty() || !id.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(Error(format!("not an item id: {id:?}")));
        }
        Ok(self.dir.join("items").join(format!("{id}.puck")))
    }

    fn seal(&self, role: &str, plain: &[u8]) -> Result<Vec<u8>> {
        let mut nonce = [0u8; 24];
        getrandom::fill(&mut nonce).map_err(|e| Error(e.to_string()))?;
        let sealed = self
            .cipher
            .encrypt(
                XNonce::from_slice(&nonce),
                Payload {
                    msg: plain,
                    aad: role.as_bytes(),
                },
            )
            .map_err(|_| Error("encryption failed".into()))?;
        let mut out = Vec::with_capacity(9 + 24 + sealed.len());
        out.extend_from_slice(MAGIC);
        out.push(FORMAT);
        out.extend_from_slice(&nonce);
        out.extend_from_slice(&sealed);
        Ok(out)
    }

    fn open_sealed(&self, role: &str, data: &[u8]) -> Result<Vec<u8>> {
        if data.len() < 33 || &data[..8] != MAGIC || data[8] != FORMAT {
            return Err(Error("not a Puck clipboard file".into()));
        }
        self.cipher
            .decrypt(
                XNonce::from_slice(&data[9..33]),
                Payload {
                    msg: &data[33..],
                    aad: role.as_bytes(),
                },
            )
            .map_err(|_| Error("cannot decrypt (wrong key or damaged file)".into()))
    }

    fn write(&self, path: &Path, data: &[u8]) -> Result<()> {
        let part = path.with_extension("part");
        let mut f = OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&part)?;
        f.write_all(data)?;
        f.sync_all()?;
        fs::rename(&part, path)?;
        Ok(())
    }
}

/// Item contents as bytes: for each content, mime length, mime, truncated flag,
/// data length, data (lengths little-endian u32/u64).
fn encode(contents: &[Content]) -> Vec<u8> {
    let mut out = Vec::new();
    for c in contents {
        out.extend_from_slice(&(c.mime.len() as u32).to_le_bytes());
        out.extend_from_slice(c.mime.as_bytes());
        out.push(c.truncated as u8);
        out.extend_from_slice(&(c.bytes.len() as u64).to_le_bytes());
        out.extend_from_slice(&c.bytes);
    }
    out
}

fn decode(mut data: &[u8]) -> Result<Vec<Content>> {
    let bad = || Error("damaged item contents".into());
    let take = |n: usize, data: &mut &[u8]| -> Result<Vec<u8>> {
        if data.len() < n {
            return Err(bad());
        }
        let (head, rest) = data.split_at(n);
        *data = rest;
        Ok(head.to_vec())
    };
    let mut out = Vec::new();
    while !data.is_empty() {
        let n = u32::from_le_bytes(take(4, &mut data)?.try_into().unwrap()) as usize;
        let mime = String::from_utf8(take(n, &mut data)?).map_err(|_| bad())?;
        let truncated = take(1, &mut data)?[0] != 0;
        let n = u64::from_le_bytes(take(8, &mut data)?.try_into().unwrap()) as usize;
        let bytes = take(n, &mut data)?;
        out.push(Content {
            mime,
            bytes,
            truncated,
        });
    }
    Ok(out)
}

impl Store for Encrypted {
    fn persistent(&self) -> bool {
        true
    }

    /// The saved history. Items whose contents file is missing are dropped.
    fn load(&self) -> Result<History> {
        let path = self.dir.join("index.puck");
        if !path.exists() {
            return Ok(History::default());
        }
        let plain = self.open_sealed("index", &fs::read(&path)?)?;
        let mut history: History =
            serde_json::from_slice(&plain).map_err(|e| Error(format!("damaged index: {e}")))?;
        history
            .entries
            .retain(|e| self.item_path(&e.id).map(|p| p.exists()).unwrap_or(false));
        Ok(history)
    }

    fn save(&mut self, history: &History) -> Result<()> {
        let plain = serde_json::to_vec(history).map_err(|e| Error(e.to_string()))?;
        let sealed = self.seal("index", &plain)?;
        self.write(&self.dir.join("index.puck"), &sealed)
    }

    fn put(&mut self, id: &str, contents: &[Content]) -> Result<()> {
        let path = self.item_path(id)?;
        let sealed = self.seal(&format!("item {id}"), &encode(contents))?;
        self.write(&path, &sealed)
    }

    fn get(&self, id: &str) -> Result<Vec<Content>> {
        let data = fs::read(self.item_path(id)?)?;
        decode(&self.open_sealed(&format!("item {id}"), &data)?)
    }

    fn remove(&mut self, id: &str) {
        if let Ok(path) = self.item_path(id) {
            let _ = fs::remove_file(path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Clip, history::Recorded};
    use std::os::unix::fs::PermissionsExt;
    use std::time::SystemTime;

    fn text(s: &str) -> Vec<Content> {
        vec![Content {
            mime: "text/plain".into(),
            bytes: s.as_bytes().to_vec(),
            truncated: false,
        }]
    }

    #[test]
    fn saves_encrypted_and_reloads() {
        let dir = tempfile::tempdir().unwrap();
        let key = [7u8; 32];
        let mut store = Encrypted::open(dir.path(), &key).unwrap();
        let mut h = History::default();
        let clip = Clip {
            at: SystemTime::now(),
            formats: vec!["text/plain".into()],
            contents: text("Synthetic secret-looking text 12345"),
            cleared: false,
            secret: false,
            from_puck: false,
            existing: false,
        };
        let Recorded::New(id) = h.record(&clip, 1, None) else {
            panic!()
        };
        store.put(&id, &clip.contents).unwrap();
        store.save(&h).unwrap();

        // Nothing readable on disk, and only the owner may open it.
        for path in [dir.path().join("index.puck"), store.item_path(&id).unwrap()] {
            let bytes = fs::read(&path).unwrap();
            assert!(!bytes.windows(9).any(|w| w == b"Synthetic"));
            assert_eq!(
                fs::metadata(&path).unwrap().permissions().mode() & 0o777,
                0o600
            );
        }
        assert_eq!(
            fs::metadata(dir.path().join("items"))
                .unwrap()
                .permissions()
                .mode()
                & 0o777,
            0o700
        );

        let again = Encrypted::open(dir.path(), &key).unwrap();
        assert_eq!(again.load().unwrap(), h);
        assert_eq!(again.get(&id).unwrap(), clip.contents);

        // The wrong key opens nothing.
        let wrong = Encrypted::open(dir.path(), &[8u8; 32]).unwrap();
        assert!(wrong.load().is_err());
        assert!(wrong.get(&id).is_err());
    }

    #[test]
    fn swapped_files_and_bad_ids_are_refused() {
        let dir = tempfile::tempdir().unwrap();
        let mut store = Encrypted::open(dir.path(), &[1u8; 32]).unwrap();
        store.put("aa", &text("one")).unwrap();
        store.put("bb", &text("two")).unwrap();
        fs::copy(
            store.item_path("aa").unwrap(),
            store.item_path("bb").unwrap(),
        )
        .unwrap();
        assert!(store.get("bb").is_err());
        assert!(store.put("../x", &text("no")).is_err());
    }

    #[test]
    fn missing_item_files_are_dropped_on_load() {
        let dir = tempfile::tempdir().unwrap();
        let mut store = Encrypted::open(dir.path(), &[2u8; 32]).unwrap();
        let mut h = History::default();
        for s in ["a", "b"] {
            let clip = Clip {
                at: SystemTime::now(),
                formats: vec![],
                contents: text(s),
                cleared: false,
                secret: false,
                from_puck: false,
                existing: false,
            };
            let Recorded::New(id) = h.record(&clip, 1, None) else {
                panic!()
            };
            store.put(&id, &clip.contents).unwrap();
        }
        store.save(&h).unwrap();
        store.remove(&h.entries[0].id.clone());
        assert_eq!(store.load().unwrap().entries.len(), 1);
    }

    #[test]
    fn contents_round_trip() {
        let c = vec![
            Content {
                mime: "image/png".into(),
                bytes: vec![0, 1, 2, 255],
                truncated: true,
            },
            Content {
                mime: "text/plain".into(),
                bytes: vec![],
                truncated: false,
            },
        ];
        assert_eq!(decode(&encode(&c)).unwrap(), c);
        assert!(decode(&[1, 0, 0]).is_err());
    }
}

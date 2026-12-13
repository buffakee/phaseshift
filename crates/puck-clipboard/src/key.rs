//! The key that encrypts the saved clipboard history, kept in the desktop keyring
//! (oo7, GNOME Keyring, KWallet or any other Secret Service), never in a file.
//!
//! Uses the standard `secret-tool` program (libsecret) with the attributes
//! `application=puck purpose=clipboard-history-key`. The key travels only through
//! the program's input and output, never its arguments. If the keyring is locked,
//! the desktop may ask the user to unlock it; if there is no keyring, or no answer
//! in time, the caller keeps the history in memory only.
use crate::{Error, Result};
use std::{
    io::{Read, Write},
    process::{Command, Stdio},
    time::{Duration, Instant},
};

const ATTRIBUTES: [&str; 4] = ["application", "puck", "purpose", "clipboard-history-key"];
const LABEL: &str = "Puck clipboard history key";
/// Long enough for the user to answer an unlock prompt.
const TIMEOUT: Duration = Duration::from_secs(60);

fn run(args: &[&str], input: Option<&[u8]>) -> Result<(bool, Vec<u8>)> {
    let mut child = Command::new("secret-tool")
        .args(args)
        .stdin(if input.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| Error(format!("cannot run secret-tool (package libsecret): {e}")))?;
    if let Some(data) = input {
        child.stdin.take().expect("piped").write_all(data)?;
    }
    let deadline = Instant::now() + TIMEOUT;
    let status = loop {
        if let Some(status) = child.try_wait()? {
            break status;
        }
        if Instant::now() >= deadline {
            let _ = child.kill();
            let _ = child.wait();
            return Err(Error("the keyring did not answer in time (locked?)".into()));
        }
        std::thread::sleep(Duration::from_millis(50));
    };
    let mut out = Vec::new();
    child.stdout.take().expect("piped").read_to_end(&mut out)?;
    Ok((status.success(), out))
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn unhex(text: &[u8]) -> Option<[u8; 32]> {
    let text = std::str::from_utf8(text).ok()?.trim();
    if text.len() != 64 {
        return None;
    }
    let mut out = [0u8; 32];
    for (i, b) in out.iter_mut().enumerate() {
        *b = u8::from_str_radix(&text[2 * i..2 * i + 2], 16).ok()?;
    }
    Some(out)
}

/// The stored key, if the keyring has one.
pub fn lookup() -> Result<Option<[u8; 32]>> {
    let mut args = vec!["lookup"];
    args.extend(ATTRIBUTES);
    let (ok, out) = run(&args, None)?;
    if !ok || out.is_empty() {
        // secret-tool reports "not found" and "no keyring" alike; tell them apart
        // by whether the keyring answers a search at all.
        let mut search = vec!["search", "--all"];
        search.extend(ATTRIBUTES);
        let (answers, _) = run(&search, None)?;
        if !answers {
            return Err(Error("no desktop keyring answered".into()));
        }
        return Ok(None);
    }
    unhex(&out)
        .map(Some)
        .ok_or_else(|| Error("the keyring's Puck clipboard key is malformed".into()))
}

/// The key, creating and storing a new one if the keyring has none. With
/// `may_create` false (saved history exists but its key is gone) no new key is
/// made, so the saved files are left as they are.
pub fn load_or_create(may_create: bool) -> Result<[u8; 32]> {
    if let Some(key) = lookup()? {
        return Ok(key);
    }
    if !may_create {
        return Err(Error(
            "saved clipboard history exists but its key is not in the keyring; \
             the files are left untouched and history is kept for this session only"
                .into(),
        ));
    }
    let mut key = [0u8; 32];
    getrandom::fill(&mut key).map_err(|e| Error(e.to_string()))?;
    let mut args = vec!["store", "--label", LABEL];
    args.extend(ATTRIBUTES);
    let (ok, _) = run(&args, Some(hex(&key).as_bytes()))?;
    // Read it back: only a key the keyring really kept may encrypt anything.
    match (ok, lookup()?) {
        (true, Some(stored)) if stored == key => Ok(key),
        _ => Err(Error("the keyring did not keep the new key".into())),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hex_round_trip() {
        let key: [u8; 32] = std::array::from_fn(|i| (i * 7) as u8);
        assert_eq!(unhex(hex(&key).as_bytes()), Some(key));
        assert_eq!(unhex(b"abc"), None);
        assert_eq!(unhex(format!("{}\n", hex(&key)).as_bytes()), Some(key));
    }
}

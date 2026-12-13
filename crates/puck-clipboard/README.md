# puck-clipboard

Puck's own clipboard history. Standard Wayland protocol only
(`ext-data-control-v1`), so it is not tied to Umbriel. The service runs it with
`--clipboard on` (`crates/puck-service/src/clipboard.rs`).

- `src/lib.rs`: `Watcher`: hears every copy, reads the useful formats (`wanted`),
  skips password-manager secrets, and puts Puck's own copies on the clipboard with a
  private mark so they are not recorded twice.
- `src/history.rs`: what is kept: newest first, repeats merged (keeping the first
  source), at most 100 unpinned items by default, pins never trimmed. Pure, unit-tested.
- `src/store.rs`: saving, encrypted (XChaCha20-Poly1305), in a folder only you
  can open: `index.puck` plus one `items/ID.puck` per item. `Memory` when not saving.
- `src/key.rs`: the encryption key, kept in the desktop keyring through `secret-tool`.
  No keyring, or saved history whose key is gone: this session only, files untouched.
- `src/keeper.rs`: all of the above at work, one thread.
- `src/bin/puck-clipboard.rs`: `watch`, `copy-text` and `keep` for checks. Uses the
  session in `WAYLAND_DISPLAY`: point it at a private headless Umbriel in tests.
- `tests/headless_check.py` (watching) and `tests/keeper_check.py` (saved history,
  private keyring).

# Puck core — plain-language map

This crate is the part of Puck that remembers things and decides whether changes
are valid. It does not draw the dashboard or connect to a window manager.

- **`layout.rs`** describes each module: its unique ID, type, position, size and
  settings. It rejects overlapping or invalid placements before saving.
- **`storage.rs`** owns one data folder. Only one cooperating Puck process can write
  there at a time. It saves a new file before replacing the old one, remembers the
  previous layout and refuses changes based on stale state.
- **`notes.rs`** manages the notes collection: ordinary Markdown files with readable
  names in one folder. It lists and creates notes, refuses names that could reach
  other files, and checks that a note still matches the version the editor opened
  before replacing it. A dashboard tile only *shows* a note; notes are not tiles.
- **`desktop.rs`** says what Puck needs from any desktop, in compositor-neutral
  terms: which windows are parked, which workspace the dashboard was summoned from,
  bringing a window back, and what the adapter can honestly do. It contains no
  window-manager code; the Umbriel version is the separate `puck-umbriel` crate.
- **`tests/persistence.rs`** demonstrates important failure and restart behaviour.

## Adding a module

Keep persistent identity separate from the view. Add a built-in descriptor in
`registry()`, give its settings an explicit typed validation layer when implementing
them, and implement operations through the service rather than arbitrary UI file
writes. Preserve unknown module kinds and settings on load/save.

Do not put every future module's logic in `layout.rs`. Split substantial modules
into their own Rust module/crate when their responsibilities justify it. A descriptor
is not an executable plugin loader or a sandbox. The version-1 contract can evolve,
but update docs/PROTOCOL.md, tests and the UI together.

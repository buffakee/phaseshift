# puck-capture

Real images of single windows, including hidden (parked) ones, for Puck's previews. Standard Wayland protocols only, so it is not tied to Umbriel:
`ext-foreign-toplevel-list-v1`, `ext-foreign-toplevel-image-capture-source-v1`,
`ext-image-copy-capture-v1`.

- `src/lib.rs`: `Capturer` (connect, list windows, capture one), `Frame` (shrink to
  fit, write PNG atomically).
- `src/bin/puck-capture.rs`: `puck-capture list` and `puck-capture shot ID OUT.png
  [--max WxH]`, read only, for checks. It uses the session in `WAYLAND_DISPLAY`: point
  it at a private headless Umbriel in tests.

Used by the service's preview keeper (`crates/puck-service/src/previews.rs`).

# Fake Umbriel (tests only)

A pretend Umbriel socket that answers the handful of requests Puck sends, so Rust
tests can check Puck's own logic quickly, including failures that are hard to cause
in a real compositor. It is not a compositor, is never shipped, and proves nothing
about real Umbriel; `crates/puck-umbriel/tests/headless_umbriel.py` does that.

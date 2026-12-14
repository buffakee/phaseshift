#!/bin/sh
# The demo studio: the README's made-up demo desktop, opened as a window on your
# desktop, for adjusting by hand and taking pictures. It runs its own private Umbriel,
# Puck and browser profile; your own desktop, Puck and data are not touched.
#   sh scripts/demo/studio.sh [FOLDER]     pictures go to FOLDER (default ~/Pictures/phaseshift-studio)
cd "$(dirname "$0")/../.." || exit 1
mkdir -p /tmp/puck-tests
cargo build --workspace --locked -q || exit 1
exec /usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- \
    /usr/bin/python3 scripts/demo/make_media.py "${1:-$HOME/Pictures/phaseshift-studio}" --studio

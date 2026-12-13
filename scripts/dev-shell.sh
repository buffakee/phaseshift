#!/usr/bin/env bash
# Development launcher: starts the Puck service (if it is not already running on
# the development socket) and the provisional Quickshell window as its client.
# A service started here is stopped again when the window exits. Nothing is
# installed, and the normal desktop configuration is not touched.
set -euo pipefail
root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
export PUCK_SOURCE_ROOT="$root"
service="${PUCK_SERVICE:-$root/target/debug/puck-service}"
ctl="${PUCK_CTL:-$root/target/debug/puckctl}"
export PUCK_STATE_DIR="${PUCK_STATE_DIR:-$root/.dev-state}"
# A development socket, separate from a future installed service's default one.
export PUCK_SOCKET="${PUCK_SOCKET:-${XDG_RUNTIME_DIR:?XDG_RUNTIME_DIR is not set}/puck/dev.sock}"
if [[ ! -x "$service" || ! -x "$ctl" ]]; then
    printf '%s\n' 'Build first: cargo build --workspace --locked' >&2
    exit 1
fi
if ! command -v quickshell >/dev/null; then
    printf '%s\n' 'Quickshell is required for the provisional UI (tested with the Fedora 0.2.1 package); it is not installed by this script.' >&2
    exit 1
fi
started=""
if ! "$ctl" --socket "$PUCK_SOCKET" snapshot >/dev/null 2>&1; then
    "$service" --state-dir "$PUCK_STATE_DIR" --socket "$PUCK_SOCKET" &
    started=$!
    trap 'kill "$started" 2>/dev/null || true' EXIT
fi
# Reload the interface when a file changes (the live launcher does not).
PUCK_WATCH_FILES=1 quickshell -p "$root/ui/shell.qml" "$@"

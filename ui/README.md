# Interface source guide

Read `Dashboard.qml` to see how the visible desktop is assembled and `NoteCard.qml`
to see one module. These files use Qt Quick Controls rather than fixed palette
colours or a bundled font. Colours come from `Theme.qml` (see `../appearance/README.md`).

`Bridge.qml` translates UI requests into the private Rust protocol. It connects to
the separately running Puck service over its private Unix socket, reconnects if the
service restarts, and applies layout changes made by other clients. No network
server is exposed. `shell.qml` is a provisional Quickshell windowed host (Quickshell 0.2.1).
`ParkedWindows.qml` is the parked-windows area; `ParkedLayout.js` works out where its
tiles go; `PlacementEditor.qml` is the shared position/size editor shown in Edit layout.

`workshop/` holds the Workshop theme's objects (the wooden desk, sticky paper, cork
board, CRT monitor, radio and so on), its shaders and its bundled handwriting font
(Caveat, OFL). Each module loads its Workshop face by file only while that theme is
chosen, so the other themes never load them. Its fixed layout is `workshopLayout` in
`Dashboard.qml`; `tests/tst_workshop.qml` checks it.

The host, bridge, hide/reopen, reconnection, notes and the parked-windows area are
checked in a private headless Umbriel by `tests/host_check.py` (see docs/DEVELOPMENT.md).

## Adding a visual module

1. Give the view explicit instance and backend properties.
2. Add the built-in descriptor/typed operations on the Rust side.
3. Add explicit kind-to-component selection to Dashboard; never execute an arbitrary
   file path from saved settings as QML.
4. Keep unsaved drafts in the component until a successful response. Dashboard keeps
   views in a model keyed by tile id and updates them in place, so layout changes do
   not recreate them; keep it that way. Handle service disconnection explicitly.
5. Use Qt palette/control/font roles and keyboard-accessible controls.
6. Provide a source-navigation action and focused component tests.

`tests/tst_*.qml` use a synthetic protocol responder with real Qt widgets: editor
state, layout guards, parked-tile proportions, click-to-retrieve and empty states.
They do not prove Quickshell transport or compositor behaviour; `tests/host_check.py`
does that, in isolation.

Quickshell 0.2.1 notes for anyone editing the bridge: its `Socket` cannot retry after
a failed connection, so `Bridge.qml` makes a fresh Socket per attempt; a local
connection can complete during the connect call, so the socket is stored before it
is told to connect. `IpcHandler` functions need typed arguments and results; helper
functions live outside the handler.
The starter uses numeric placement and explicit Save; dragging, autosave, note
renaming/pins, a recent-notes view and a durable unsaved-draft lifecycle are not
completed features.

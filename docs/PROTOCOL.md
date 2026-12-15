# Interface ↔ service protocol — version 19

This is how Puck's interface (and `puckctl`, and the tests) talk to `puck-service`.
The version is `PROTOCOL_VERSION` in `crates/puck-service/src/lib.rs`. Changes are
additive where possible: new fields are optional, so older clients keep working.
Notes like "(version 14)" say when something was added.

Transport: UTF-8 JSON-lines over a private Unix socket owned by the long-running
Rust service (`puck-service`). Default socket: `$XDG_RUNTIME_DIR/puck/puck.sock`
(the folder is created private to the user); `--socket PATH` overrides it and the
development launcher uses `$XDG_RUNTIME_DIR/puck/dev.sock`. This is a local
development interface, not a public or network API. Diagnostics go to stderr.

One service owns one explicit state directory (enforced by `writer.lock`) and one
socket. A live socket is never replaced; a stale socket file left by a stopped
service is. Several clients may connect at once (the dashboard, `puckctl`, tests),
up to 32. A client that stops reading for 2 seconds is disconnected.

Each request is one JSON object with a non-negative integer `id` and a `method`.
Each reply echoes the `id`. A reply has `id: null` only when the line was not a
JSON object at all. Unknown methods or fields are refused with an error reply.
Lines over 2 MiB get an error and close that connection; other connections and
the service continue.

Success: `{"id":1,"ok":true,"result":{...}}`

Failure: `{"id":1,"ok":false,"error":"human-readable reason"}`

Events have no `id` and are never replies. Clients ignore event kinds they do not
know.

- `{"event":"dashboard","dashboard":{...}}`, sent to every *other* connected client
  after a committed layout change. Clients ignore events whose `revision` is older
  than the layout they already hold.
- `{"event":"desktop","desktop":{...}}`, sent to *every* client whenever the desktop
  status (below) changes: a window parked, retrieved or closed, the dashboard shown or
  hidden, the compositor connected or lost. It is the full status, not a change list;
  replace what you hold with it.
- `{"event":"clipboard","clipboard":{...}}` (version 7), sent to *every* client
  whenever the clipboard history (below) changes. Also the full status; replace it.
- `{"event":"browser","browser":{...}}` (version 13), sent to *every* client whenever
  the Mini browser's status (below) changes. The full status; replace it.
- `{"event":"todo","todo":{"items":[...]}}` and `{"event":"shelf","shelf":{"items":[...]}}`
  (version 14), sent to every *other* client after the to-do list or the file shelf
  changes. The full list; replace it.
- `{"event":"notifications","notifications":{...}}` and
  `{"event":"calendar","calendar":{...}}` (version 14), sent to *every* client
  whenever that status (below) changes. The full status; replace it.

## Methods

| Method | Additional request fields | Result |
|---|---|---|
| `snapshot` | none | `protocol_version`, `dashboard`, `modules` (descriptors), `capabilities`, `desktop` (status), `clipboard` (status, version 7), `browser` (status, version 13), `todo`, `shelf`, `notifications`, `calendar` (version 14) |
| `list_notes` | none | `{notes: [{name, modified, opened, recent, pinned, preview, title}], pinned: [names in pin order], cards: {"place number": name}}`, most recently used first (`recent`, version 8); times are Unix seconds or null; `preview` (start of the first line with text) and `cards` (which note each note card shows) since version 9; `title` (the name the user gave the note, or null) since version 15 |
| `title_note` | `note`, `title` | `{note, title}`; gives a note its own name, at most 80 characters, spaces collapsed; kept in `notes-meta.json`, not in the file. `""` (or only spaces) removes it, so the note is named by its first line again; `title` is then null (version 15) |
| `create_note` | `slot` (optional), `text` (optional) | `{note: name, slot}`; a note holding `text`, named by local date and time (`2026-12-05 14.32.md`), put on note card `slot` (default: the front card, see below). Refused if that card already shows a note (version 9; version 8 took no parameters) |
| `free_card` | none | `{slot}`; "+": empties the front card for a new note (version 9) |
| `pin_note` | `note`, `pinned` bool | `{pinned: [names], cards}`; at most one fewer than the stickies on the dashboard (was 4), one more is refused; pinned notes move to the rightmost cards (version 9) |
| `open_note` | `note` | `{opened: name, cards}`; brings an older note back onto the front card; counts as just used, file untouched |
| `add_note` | `revision`, `placement` | committed dashboard; creates an empty note (date-and-time name since version 9) and a tile showing it |
| `show_note` | `revision`, `note`, `placement` | committed dashboard; tile for an existing note |
| `add_module` | `revision`, `kind`, `placement`, optional `place` (version 17, see Layout) | committed dashboard; places a built-in tile that is not a note: `"parked_windows"` or `"clipboard"` (version 7), at most one of each per dashboard, or `"recent_note"` (version 8; takes the first free place), or the widgets `"clock"` (version 10), `"focus_timer"` and `"now_playing"` (version 12) (several allowed, from 80×32), or `"mini_browser"` (version 13, at most one), or `"system_monitor"`, `"calculator"`, `"todo"`, `"file_shelf"` (modules) and the widgets `"notifications"`, `"calendar"` (version 14, at most one of each). Since version 19 `remove` also accepts the parked-windows area, which is added once and not forced back. Since version 18 any of these may be placed several times except `"parked_windows"`, `"terminal"` and `"mini_browser"`; and `"notes"`, a Notes collection, with optional `count` (1–12 stickies, default 3) |
| `set_options` | `revision`, `module`, `options` (object) | committed dashboard; replaces one tile's own settings, kept as `settings.options`; `{}` goes back to the module's defaults. Checked per module (`check_options` in `crates/puck-core/src/layout.rs`): `clock` `format` ("system", "12h", "24h"), `seconds`, `date`; `focus_timer` `focus_minutes` (1–180), `short_break_minutes` (1–60), `long_break_minutes` (1–120); `system_monitor` `gauges` (from "cpu", "temperature", "memory", "disk"), `network`; `system_toggles` `hidden` (from "wifi", "bluetooth", "brightness", "audio", "night_light", "dnd", "power_profile", "caffeine", "power"; at least one shown). Any other key, or options on another module, is refused (version 19) |
| `set_notes_count` | `revision`, `module`, `count` (1–12) | committed dashboard; how many stickies a `notes` tile holds: new ones take the first free card places at its right end, fewer drops the rightmost (their notes stay, among the older notes) (version 18) |
| `place` | `revision`, `module` UUID, `placement` | committed dashboard |
| `arrange` | `revision`, `placements: [{module, placement, place?}]` (`place`: version 17; absent leaves it as it was) | committed dashboard; moves several tiles in one change, checked as a whole (no overlap in between); refused as a whole otherwise (version 11) |
| `reset_layout` | `revision` | committed dashboard; forgets every tile's `place` (the user's own layout), so the dashboard goes back to Puck's layout (version 17) |
| `remove` | `revision`, `module` UUID | committed dashboard; the note file is kept. Any tile can be removed, the parked-windows area too (version 19) |
| `read_note` | `note` file name | `{text: string or null}` |
| `widget_state` | `module` UUID of a widget | `{state: object}`: what that widget saved about itself, `{}` when nothing (version 12) |
| `save_widget_state` | `module` UUID of a widget, `state` JSON object (at most 4 KiB) | `{saved:true}`; kept in `widgets.json` beside the layout, **not** a layout change (no revision, no event); states of widgets no longer on the dashboard are dropped (version 12) |
| `save_note` | `note` file name, `expected: string or null`, `text` | `{saved:true}` |
| `list_parked` | none | the desktop status (below) |
| `retrieve` | `window` id from the parked list | `{window, workspace:{id,name,output}, to_origin}` once confirmed |
| `borrow` | `window` id from the parked list | the window's `borrowed` entry (below) once it is over the dashboard; shows a parked window over the dashboard, 85 % of its size, centred, with the keyboard, without bringing it back (Alt+click). Only while the dashboard shows; one at a time (a second is refused); needs the Umbriel adapter (version 16) |
| `return_borrowed` | none | `{window}`: the id put back among the parked windows, or null when none was in use (version 16) |
| `dock_terminal` | `area`: `{x, y, width, height}` in the dashboard window, or null; optional `opacity` 0–1; optional `font_size` in points; optional `palette` (`"green_phosphor"`); optional `effect` (`"crt"`) | `{window, opened, moved, covered}`; puts the docked terminal over that area, starting it if needed; with null keeps it out of sight behind the dashboard. `opacity`: the background opacity Alacritty is started with (the dashboard's card opacity); used only when the terminal is started. `font_size` (from the style file's `terminal_font_size`): Alacritty is started with `-o font.size=N` (kept within 4–72); also only at start. `palette`: Alacritty is started with that fixed set of colours (every colour a shade of green on a near-black screen) and a little padding; any other value is refused; also only at start. `effect` (the Workshop theme's CRT tube): `"crt"` has Umbriel draw Puck's `puck-crt` window effect over the terminal's window (curved glass, glow, scanlines); absent takes Puck's effect off again; any other value is refused. Unlike the rest, applied every time the terminal is placed. A desktop that cannot (the preset not installed) leaves the terminal plain and logs why; the reply is the same. Only while the dashboard shows; needs the Umbriel adapter (version 11) |
| `browser_dock` | `area`: `{x, y, width, height}` in the dashboard window, or null | `{window, opened, moved, covered}`, as `dock_terminal`, for the Mini browser: starts Chromium if needed and puts its window over that area; null keeps it out of sight behind the dashboard. With an area it needs the Umbriel adapter (version 13) |
| `browser_go` | `address`: what was typed | `{address, error}`: the address opened (a web address as typed, a site name with `https://`, anything else as a search), and Chromium's error text or null (version 13) |
| `browser_back` / `browser_forward` | none | `{moved: bool}`: false when there is nothing further that way (version 13) |
| `browser_reload` | none | `{reloaded: true}` (version 13) |
| `browser_focus` | `page` bool | null; gives the keyboard to the page (true) or to the dashboard (false), for Puck's URL bar (version 13). PhaseShift no longer sends it (on desktops where the cursor follows focus, it moved the pointer); kept for other clients |
| `recover_all` | none | every parked window brought back onto one workspace; see [Recovery](#recovery-bring-every-parked-window-back) |
| `clipboard_list` | none | the clipboard status (below) |
| `clipboard_copy` | `item` id | null; that item is on the clipboard again and moves to the top |
| `clipboard_pin` | `item`, `pinned` bool | null; pinned items are kept beyond the limit and listed first, the most recently pinned first |
| `clipboard_delete` | `item` | null; removed from the history and from disk |
| `clipboard_clear` | `keep_pinned` bool | `{removed: count}` |
| `todo_list` | none | `{items: [{index, text, done}]}`, or `{items: [], problem}` when `todo.md` cannot be read (version 14) |
| `todo_add` | `text` | `{items}`; added at the end, not done |
| `todo_done` | `index`, `done` bool, `expected` (optional: the item's text as last read) | `{items}`; refused if `expected` no longer matches (changed elsewhere) |
| `todo_edit` | `index`, `text`, `expected` (optional) | `{items}`; as `todo_done` |
| `todo_delete` | `index`, `expected` (optional) | `{items}`; as `todo_done` |
| `todo_clear_done` | none | `{items}`; every done item removed |
| `shelf_list` | none | `{items: [{id, path, name, uri, exists, is_dir, size, kind, added}]}` (version 14) |
| `shelf_add` | `files`: absolute paths or `file://` addresses | `{added: count, items}`; each must exist; already shelved ones are skipped; at most 100 on the shelf |
| `shelf_remove` | `item` id | `{items}`; only the reference goes, never the file |
| `shelf_clear` | none | `{items: []}` |
| `notifications_list` | none | the notifications status (below) (version 14) |
| `notifications_dismiss` | `item` id | the notifications status; taken off Puck's list only |
| `notifications_clear` | none | the notifications status, with no items |
| `calendar_status` | none | the calendar status (below) (version 14) |
| `calendar_add` | `address` (`https://`, `http://` or `webcal://`), `name` (optional) | the calendar status; fetched straight away |
| `calendar_remove` | `index` in `calendars` | the calendar status |
| `calendar_refresh` | none | the calendar status; every calendar fetched again |

## Clipboard history (version 7)

Off unless the service is started with `--clipboard on` (the live launcher does).
Status (`snapshot.clipboard`, `clipboard_list`, `clipboard` events):

```json
{"enabled": true, "running": true, "saving": true, "problem": null, "limit": 200,
 "items": [{"id": "9f…", "kind": "text", "excerpt": "first 500 characters",
            "image_size": null, "formats": ["text/plain", "text/html"], "bytes": 42,
            "truncated": false, "first_copied_ms": 1764900000000,
            "last_copied_ms": 1764900300000, "times": 2, "pinned": false, "pinned_ms": 0,
            "source": {"window": "17", "app_id": "dev.zed.Zed", "title": "notes.md",
                       "how_known": "inferred: the focused window when the copy arrived"}}]}
```

- `enabled`: started with `--clipboard on`. `running`: the clipboard is being
  watched now (false while it cannot connect; `problem` says why). `saving`: the
  history is saved encrypted and survives logout; false means kept in memory for this
  session only, with `problem` giving the reason (no keyring, key missing).
- `items`: pinned items first, the most recently pinned first (`pinned_ms`, when it
  was pinned), then the others newest
  first. Copying a pinned item again leaves it in place. `kind`: `text`, `link` (one web address, or a non-file
  `text/uri-list`), `files` (`file://` entries in `excerpt`), `rich` (offered
  `text/html`), `image` (`image_size` [w, h] when PNG), `secret` (a copy marked
  by a password manager; `excerpt` is empty, it has `expires_ms`, when it is forgotten,
  60 seconds after the last copy; never saved to disk and cannot be pinned). The limit
  is 100 unpinned items (was 50 by default); passwords do not count towards it. Image items among the newest
  60 also have `image`: the path of a private file (`SOCKET.clipboard/ID.ext`, in the
  runtime folder) that the dashboard can show; removed when the item goes.
- `source` is a guess, never proof (the clipboard does not say who copied), or null
  when unknown (for example what was already copied when Puck started). Repeats keep
  the first source. Copies marked secret by a password manager are `secret` items,
  kept only briefly (above); only their text is read.
- Requests while off or not running fail with a reason in `error`.
- `clipboard_copy` offers the kept text under every common plain-text name
  (`text/plain;charset=utf-8`, `text/plain`, `UTF8_STRING`, `STRING`, `TEXT`), whichever
  one it was kept as, and hands each paste over on its own thread.

## Desktop: parked windows and retrieval

The service talks to the compositor only through an adapter. It starts with none
(`--desktop none`, the default). `--desktop umbriel` follows Umbriel; see
[DEVELOPMENT.md](DEVELOPMENT.md#desktop-adapter) for its options.

Desktop status (from `list_parked`, `snapshot.desktop` and `desktop` events):

```json
{"connected": true, "dashboard_visible": true,
 "parked": [{"id": "fc42…", "app_id": "org.gnome.TextEditor", "title": "Notes",
             "pid": 4242, "width": 800, "height": 600, "parent": null, "urgent": false,
             "preview": {"path": "/run/user/1000/puck/puck.sock.previews/fc42….png",
                         "width": 800, "height": 600, "serial": 7}}],
 "origin": {"id": "DP-1:2", "name": "2", "output": "DP-1"},
 "terminal": {"id": "627a…", "x": 2077, "y": 65, "width": 360, "height": 360,
              "visible": true, "minimized": false, "docked": true},
 "borrowed": null}
```

- `preview` (version 6): a real image of the window, or null until one exists or
  when capturing is impossible (then `capabilities.hidden_capture` is false). A PNG,
  scaled down to fit 800×800 with the window's proportions, in a private folder next
  to the socket (in memory under `$XDG_RUNTIME_DIR`). Captured once when the window is
  parked; refreshed about once a second while the dashboard shows; never while it is
  hidden. The file is replaced whole; `serial` increases with each new image (reload
  when it changes). Deleted when the window is no longer parked. Paths belong to this
  service run; do not store them.
- `connected`: the adapter is following the compositor right now. While false,
  `parked` is empty and `origin` null: Puck does not claim what it cannot see.
- `parked`: windows in Puck's parked collection, oldest first. `width`/`height` are
  the window's size in logical pixels (preview aspect ratio). `pid` is null when the
  application reports none. `parent` names the main window of a dialog (for example a
  save prompt that joined its parked parent), else null. Window ids belong to the
  current compositor session; never store them.
- `dashboard_visible` and `origin`: while the dashboard is showing, `origin` is the
  workspace it was summoned from, by the compositor's stable id plus its current name
  and monitor. Null while hidden.
- `terminal` (version 11): the docked terminal's window while it is open, else
  null. `x`/`y` on screen; `docked`: it is in the dashboard's scratchpad, so shown and
  hidden with it.
- `browser` (version 13): the Mini browser's window, in the same form as
  `terminal`, while Chromium is running and its window is there, else null.
- `borrowed` (version 16): the parked window in use over the dashboard, once it
  is there: `{id, x, y, width, height, visible}`, with `x`/`y` **inside the dashboard
  window** (where the dashboard leaves its see-through, click-through spot), else null.
  Each parked entry also has `borrowed` (bool): true for that window, which stays in the
  `parked` list, in its place, also while it is on its way there and back.
- `settings` (version 17): Puck's own settings window while it is over the
  dashboard, in the same form as `borrowed` (`id` is the compositor's window id), else
  null. The dashboard leaves its see-through, click-through spot there.

`borrow` takes the window through the summoning workspace, because Umbriel does not
move a window from one scratchpad straight into another: the dashboard hides for a moment on the way there and back,
and `dashboard_visible` reports that. A failed step puts the window back parked. The
Umbriel adapter writes which window is in use to `SOCKET.borrowed` next to the socket,
so a restarted service and `puckctl recover-all` without the service know it.
`retrieve` and `recover_all` also take a window in use (it comes back tiled if it was).

`retrieve` brings a parked window back and replies only after the compositor reports
it out of the parked collection and on the target workspace, or with an error. The
target is `origin` while the dashboard is showing; otherwise (for example a retrieval
from `puckctl`), or if that workspace has gone, the currently focused workspace, and
the reply says `to_origin: false`. Retrieving a window that is not parked is refused
without any compositor action. One retrieval runs at a time. On Umbriel, retrieving
while the dashboard is showing also hides it.

## Recovery: bring every parked window back

`recover_all` is the recovery shortcut. It brings every parked window
back, oldest first, one after another, each with the same confirmed steps as
`retrieve`, all onto one workspace:

- normally a **new workspace**: the empty workspace that a monitor with dynamic
  workspaces always keeps at its end, on the monitor that has keyboard focus. Umbriel
  adds another empty one after it as soon as it gains a window. The user is taken to
  it (each move is an ordinary, non-silent move).
- if that monitor has a **fixed list** of workspaces (its `workspaces` setting is a
  count or a list of names), there is no spare one, so the **current workspace** is
  used and `note` says why. The same happens, with its own note, if a dynamic
  monitor's last workspace is somehow not empty.

Puck asks Umbriel which model the monitor uses with a read-only `config-get` of
`output."NAME".workspaces`; Umbriel reports that key as unknown when it is not set
(dynamic, the default).

```json
{"workspace": {"id": "DP-1:7", "name": "4", "output": "DP-1"},
 "new_workspace": true, "note": null,
 "recovered": [{"window": "fc42…", "app_id": "org.gnome.TextEditor", "title": "Notes"}],
 "failed": [{"window": "9a01…", "app_id": "firefox", "title": "Bank",
             "error": "the window was revealed but did not take keyboard focus, so it was not moved; it is still parked"}]}
```

A window that fails **stays parked** and is listed in `failed` with the reason; the
others still come back. Nothing parked is a success with empty lists and
`workspace: null`, and no compositor action. It shares `retrieve`'s one-at-a-time
lock. Refused outright (an error reply, nothing moved) only when the adapter is not
connected or Umbriel reports no focused workspace. While the dashboard is showing,
revealing the first parked window hides it, as with `retrieve`.

### `puckctl recover-all`

What the recovery key runs (through Umbriel's `spawn`). It asks the service first
(`list_parked`, 2-second limit, then `recover_all` with 10 s + 15 s per window). If
the service is **not running, not answering in time, or not following Umbriel**, it
does the recovery itself: it follows Umbriel directly through the same
`puck-umbriel` code (socket from `--umbriel-socket`, else `$UMBRIEL_SOCKET`, else
`$XDG_RUNTIME_DIR/umbriel-$WAYLAND_DISPLAY.sock`; parked scratchpad from
`--parked-scratchpad`, default `puck-parked`). If the service answered with an error,
puckctl reports it and does not race it.

```text
puckctl [--socket PATH] recover-all [--json] [--direct]
                                    [--umbriel-socket PATH] [--parked-scratchpad NAME]
```

It prints a plain-language report ("Brought back 2 of 3 parked windows to a new
workspace 4 on DP-1." followed by one line per window, failures marked STILL PARKED).
`--json` prints the result above plus `via` (`"service"` or `"direct"`) and
`fallback_reason`. `--direct` skips the service. Exit status 0 means nothing is left
parked; 1 means a window failed or recovery could not run.

### Last resort, with no Puck code at all

If Puck's own recovery cannot run, remove the `[[scratchpad]] name = "puck-parked"`
entry from Umbriel's configuration and reload it (`umbriel msg config-reload`, or
save the file: Umbriel watches it). Umbriel then returns that scratchpad's windows to
the workspaces they were parked from, still open; nothing is closed. If Puck's setup
was tried with `umbriel config-replace` instead of editing the file, replacing back
to the original file does the same. Checked in a private headless Umbriel.

### `puckctl park`

Parking has no service-protocol method.
The park key (Alt+Shift+E by default) runs `puckctl park`, which talks directly
to Umbriel; the service notices the resulting membership change through its events.
It works with the service stopped.

```text
puckctl park [--json] [--no-notify] [--umbriel-socket PATH]
             [--parked-scratchpad NAME] [--dashboard-scratchpad NAME]
```

The command refuses when the dashboard has focus, when there is no focused window,
or when it is already parked. It does not park the window hidden behind Puck. A
focused visible window on another monitor can still be parked. Exit status 0 means
a window was parked; 1 means none was parked or an error occurred. It prints a
report (or JSON with `--json`); unless `--no-notify` is given, it also says why it refused in a
desktop notification (through `notify-send`, when installed).

Capabilities (`snapshot.capabilities`) describe the configured adapter, not whether it
is reachable (that is `desktop.connected`): `backend` (`"none"` or `"umbriel"`),
`independent_parking`, `parked_list`, `summon_origin`, `retrieve`, and
`hidden_capture` (previews: true once the service has connected to window capture, version 6). With no adapter all are false.

## Notes

Notes are an independent collection: plain `.md` files directly inside the state
directory's `notes/` folder, identified by file name (for example `Untitled 2.md`).
Names must end in `.md`, must not start with `.`, and must not contain `/`, `\` or
control characters; anything else is refused, so requests cannot reach other files.
A note tile stores its note name in `settings.note`. At most one tile per note.
Tiles saved before version 2 have no `settings.note`; they show `<tile id>.md`,
which is the file the earlier scheme wrote, so no migration is needed.

For notes, `null` means no file; `""` means an existing empty file. Pass the last read
or successfully saved text as `expected`. Do not convert missing to empty before
saving. Writes limited to 1 MiB.

## Note cards (version 9)

A `recent_note` module is a note card with `settings.slot` (0–31, each at most once).
The service keeps which note each card shows (`cards` in `STATE/notes-meta.json`) and
reports it in `list_notes`; notes stay on the card where they were written. Rules:

- "Left to right" means the cards' positions on screen (x, then y, then place number).
- **Notes collection (version 18).** A `notes` module holds several cards, its
  stickies: `settings.slots` lists their places (0–31, 1–12 of them), left to right.
  Each is a card exactly like a `recent_note` (the same places, never shared between
  tiles), so pinned notes go to the rightmost and new notes to the leftmost empty sticky
  within the whole order; the tile counts from its own position, its stickies in their
  order. On first start of version 18 the longest row of `recent_note` cards side by side
  becomes one `notes` tile (as tall as its shortest card), once (`notes_collection` in
  `setup.json`); a new dashboard starts with one `notes` tile of five stickies.
- Pinned notes (at most one fewer than the stickies) sit on the rightmost cards, the first pinned far right.
  An unpinned note on a card a pinned note needs swaps into the card that pinned
  note came from; failing that it takes the leftmost free card, else it becomes an
  older note.
- The **front card** (`create_note` without `slot`, `free_card`, `open_note`) is the
  leftmost empty card, else the leftmost card whose note is not pinned (that note
  becomes an older note). Refused if every card holds a pinned note.
- Notes on fixed `note` tiles (older layouts), vanished files and removed cards drop
  out. Notes that appear in the folder from elsewhere do not take a card.
- When `cards` was never saved (layouts from before version 9), the service fills the
  cards once at start with the most recently used unpinned notes from the left.
- The service adds five cards once, below everything, the first time it starts on a
  layout (`cards_added`), and the clipboard tile once (`clipboard_added` in
  `STATE/setup.json`), so tiles the user removes are not added back.

The dashboard creates a note only when text is typed into an empty card
(`create_note` with that card's `slot`), then saves automatically with `save_note`.

## Layout

Placement: `{x:0,y:0,width:520,height:440}` in logical pixels. Modules are at
least 120×100, widgets at least 80×32, at most 4096×4096; positions 0–16384. Tiles
may not overlap.

Every layout mutation supplies the last acknowledged revision. A rejected operation
does not advance the revision, mutate the in-memory layout or create a note file.
Unknown saved module kinds and settings survive. Notes tiles are created
with `add_note`/`show_note`, every other kind with `add_module`. The service adds the
parked-windows area once, when it starts on a layout that has none (below the other
tiles; a committed change, revision + 1); after that it can be removed and is not
forced back. `snapshot.modules` lists the built-in kinds.

**The user's own layout (version 17).** A tile's `settings.place` is
`{left, top, right, bottom}`, parts of the screen from 0 to 1, where the screen counts
one 6-pixel gap wider and taller than it is and `right`/`bottom` include the gap to the
next tile. The service only checks and keeps it; the dashboard turns places into pixels
for its screen (`ui/LayoutPlan.js`) and sends those back with `arrange`. No tile with a
place: Puck's own layout. An earlier Puck ignores the setting.

## Responsibilities and limits

UI responsibilities: keep drafts until a successful save, display failures, keep
existing module views when the layout changes (update them in place by tile id),
disable writes while disconnected, and reconnect when the service returns.
Do not transport capture frames as JSON. Capture requires a native renderer path.

No command execution or arbitrary file paths are exposed. Clipboard collection is
only the opt-in history above; clients cannot read arbitrary clipboard contents. The
only window operations are `retrieve` of a currently parked window and `recover_all`
of all of them. Source paths in module descriptors are relative to this
checkout, not proof of an installed source version.

`puckctl METHOD ['{"field":...}']` sends one request (it adds `id` and `method`)
and prints the result, or the error with exit status 1. It is meant for compositor
shortcuts, scripts, recovery and development checks. `puckctl recover-all` and
`puckctl park` have the additional command-line behaviour described above.

## Mini browser (version 13)

The service runs Chromium's app window (no tabs, no toolbar) in Puck's own profile
(`STATE_DIR/browser/profile`, named `PuckMiniBrowser`; never the person's own
Chromium) and steers it over a private DevTools pipe (`--remote-debugging-pipe`; no
network port). It starts Chromium when `browser_dock` first asks with an area, and
closes it when the service stops. `--browser off` turns the Mini browser off; it is
also off when Chromium is not found (`--browser-command` names another program).

Mini browser status (from `snapshot.browser` and `browser` events):

```json
{"enabled": true, "running": true, "pid": 5150,
 "address": "https://en.wikipedia.org/wiki/Puck", "title": "Puck - Wikipedia",
 "failed": false, "pointer_on_page": true, "bar_requests": 3, "problem": null}
```

- `enabled`: false when the Mini browser is off; `problem` then says why.
- `address`: the page shown, or null for an empty page (nothing opened yet). It is
  remembered in `STATE_DIR/browser/browser.json` and opened again at the next start.
- `failed`: the last page could not be loaded (Chromium shows its own error page,
  where Puck's page helper cannot run); the dashboard then shows its URL bar.
- `pointer_on_page`, `bar_requests`: reported by a small helper Puck adds to every page
  in a script world of its own (the site cannot see or change it). `bar_requests`
  counts each time Alt was held with the pointer on the page; the dashboard
  opens its URL bar when it goes up.
- `problem`: why Chromium could not start or be set up, in plain words, else null.

The Umbriel adapter recognises the window by Chromium's process id. Its Wayland app
id is `chrome-<page>-PuckMiniBrowser` (Chromium ignores `--class` in app mode);
Puck's Umbriel file has a rule that opens it floating in the dashboard's scratchpad.


## To-do, file shelf, notifications and calendar (version 14)

- **To-do** lives in `STATE_DIR/todo.md`, a Markdown checklist (`- [ ] text`,
  `- [x] text`); other lines in the file are kept as they are. `index` counts the
  checklist items only, from 0.
- **File shelf** references live in `STATE_DIR/shelf.json`. `exists` is false when the
  file was moved, renamed or deleted since; `kind` (image, video, audio, pdf, archive,
  text, code, document, folder, file) only chooses an icon. Puck never copies, moves
  or deletes a shelved file.
- **Notifications status** (`--notifications on`; off by default):

  ```json
  {"enabled": true, "running": true, "problem": null,
   "items": [{"id": "7", "app": "Mail", "icon": "mail-unread", "summary": "New message",
              "body": "From Sam", "urgency": 1, "time": 1796680000, "closed": false}]}
  ```

  Newest first, at most 50, in memory only. Read by watching the session bus
  (`busctl --user monitor`, read-only); `running` is false while that watcher is being
  restarted (after 5 seconds). `closed`: the desktop closed it (the pop-up went).
- **Calendar status** (`--calendar on`, `--calendar-config PATH`; off by default):

  ```json
  {"enabled": true, "calendars": [{"name": "Work", "site": "calendar.google.com"}],
   "events": [{"calendar": "Work", "title": "Dentist", "location": "High St",
               "start": 1796720000, "end": 1796721800, "all_day": false}],
   "fetching": false, "updated": 1796680000, "problem": null}
  ```

  Events from now to 14 days ahead (at most 40), repeats expanded, in start order;
  times are Unix seconds (an all-day event starts at local midnight). The addresses
  themselves stay in the calendar file (readable only by the user) and are never sent to clients;
  `site` is only the address's host.

Not a version change: the optional `palette` and `effect` of `dock_terminal`.
Additive: older clients leave them out; an older service refuses a request that has
them (unknown field), so PhaseShift sends them only in the Workshop theme.

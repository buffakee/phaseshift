import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "LayoutPlan.js" as LayoutPlan

// The settings window's Arrange page: a small map of PhaseShift. Drag a tile to
// a free spot, or onto another tile to swap the two; drag its edges to resize (the
// neighbours follow); add and remove tiles at the side. Every change is saved at once
// and PhaseShift follows. What each drag does to the tiles is worked out in
// LayoutPlan.js; `info` (Dashboard.qml's `layoutInfo`) says where everything is.
Pane {
    id: page
    required property var bridge
    property Theme theme: Theme {}
    // {width, height, gap, own, tiles: [{id, kind, x, y, width, height}], waiting: [...]}
    property var info: ({ width: 1280, height: 800, gap: 6, own: false, tiles: [], waiting: [] })
    // The dashboard removes tiles: it first saves a note still being typed.
    signal removeRequested(string moduleId)

    property string selected: ""
    readonly property var selectedTile: LayoutPlan.find(shownTiles, selected)
    property string message: ""
    property bool saving: false
    // The tiles while a drag is under way, and until it is saved; else null.
    property var draft: null
    readonly property var shownTiles: draft !== null ? draft : info.tiles
    // Earlier layouts, newest last: a list of tiles, or null for Puck's own layout.
    property var history: []
    readonly property int snap: 12

    readonly property var names: ({
        parked_windows: "Parked windows", notes: "Notes", recent_note: "Single note card", note: "Note",
        clipboard: "Clipboard",
        system_toggles: "System toggles", terminal: "Terminal", mini_browser: "Mini browser",
        system_monitor: "System monitor", calculator: "Calculator", todo: "To-do",
        file_shelf: "File drag transit", clock: "Clock", focus_timer: "Focus timer",
        now_playing: "Now playing", calendar: "Calendar", notifications: "Notifications" })
    function nameOf(kind) { return names[kind] || kind; }
    // One each of these (crates/puck-core/src/layout.rs SINGLE_KINDS): the terminal and the
    // Mini browser are one real window each; any number of the rest.
    readonly property var single: ["terminal", "mini_browser", "parked_windows"]
    // What can be added: tiles there is no room for at the moment, then every module.
    readonly property var addable: {
        const present = {};
        for (const t of info.tiles.concat(info.waiting)) present[t.kind] = true;
        const list = info.waiting.map(t => ({ kind: t.kind, id: t.id }));
        for (const kind of ["notes", "recent_note", "clipboard", "todo", "terminal", "mini_browser", "system_toggles",
                            "system_monitor", "calculator", "file_shelf", "focus_timer", "now_playing",
                            "calendar", "notifications", "clock"])
            if (!present[kind] || single.indexOf(kind) < 0) list.push({ kind: kind, id: "" });
        // The parked-windows area, once it has been removed.
        if (!present.parked_windows) list.push({ kind: "parked_windows", id: "" });
        return list;
    }

    // --- Saving ------------------------------------------------------------------------
    function placeOf(t) { return LayoutPlan.toPlace(t, info.width, info.height, info.gap); }
    function rectOf(t) { return { x: t.x, y: t.y, width: t.width, height: t.height }; }
    // One layout change at a time. PhaseShift may be fitting itself just now; then the
    // change waits for it. `done` gets whether it was saved.
    property var queued: null
    function send(method, parameters, done) {
        if (!bridge.ready) { message = "Puck's service is not answering."; draft = null; return; }
        saving = true;
        if (bridge.busy) { queued = { method: method, parameters: parameters, done: done }; retry.restart(); return; }
        bridge.change(method, parameters, ok => {
            page.saving = false;
            if (!ok) page.message = "Not saved: " + page.bridge.error;
            if (done) done(ok);
        });
    }
    Timer {
        id: retry
        interval: 100
        onTriggered: { const q = page.queued; page.queued = null; if (q) page.send(q.method, q.parameters, q.done); }
    }
    function arrangement(tiles) {
        return { placements: tiles.map(t => ({ module: t.id, placement: rectOf(t), place: placeOf(t) })) };
    }
    // The Workshop theme places every module itself: tiles can still be added,
    // removed and set up here, but not moved or resized.
    readonly property string fixedMessage: "The Workshop theme places every module itself. "
        + "Your own layout is kept and comes back with the Default or System theme."
    // Save a finished drag; `say` is shown once it is saved.
    function save(tiles, say) {
        if (info.fixed) { draft = null; message = fixedMessage; return; }
        const before = info.own ? LayoutPlan.copy(info.tiles) : null;
        draft = tiles;
        send("arrange", arrangement(tiles), ok => {
            page.draft = null;
            if (ok) { page.history = page.history.concat([before]).slice(-30); page.message = say; }
        });
    }
    function undo() {
        if (history.length === 0 || saving) return;
        const last = history[history.length - 1];
        const done = ok => { page.draft = null; if (ok) { page.history = page.history.slice(0, -1); page.message = "Undone."; } };
        if (last === null) send("reset_layout", {}, done);
        else { draft = last; send("arrange", arrangement(last), done); }
    }
    function reset() {
        if (!info.own || saving) return;
        const before = LayoutPlan.copy(info.tiles);
        send("reset_layout", {}, ok => {
            if (ok) { page.history = page.history.concat([before]); page.message = "Back to Puck's own layout."; }
        });
    }
    // Windows parked now (the parked-windows area may be removed too).
    readonly property int parkedCount: bridge.desktop && bridge.desktop.parked ? bridge.desktop.parked.length : 0
    // Removing the parked-windows area while windows are parked asks first.
    property bool askingParked: false
    function remove() {
        if (!selectedTile || saving) return;
        if (selectedTile.kind === "parked_windows" && parkedCount > 0) { askingParked = true; message = ""; return; }
        removeNow();
    }
    function removeNow() {
        askingParked = false;
        if (!selectedTile) return;
        message = selectedTile.kind === "parked_windows"
            ? "Parked windows removed. Alt+Shift+E parks nothing until you add the area back; Mod+Ctrl+E still brings parked windows back."
            : nameOf(selectedTile.kind) + " removed. Anything in it is kept.";
        history = [];
        const id = selected;
        selected = "";
        removeRequested(id);
    }
    // Bring every parked window back to the workspace (the same as Mod+Ctrl+E), then remove.
    function bringBackAndRemove() {
        askingParked = false;
        saving = true;
        message = "Bringing the parked windows back\u2026";
        bridge.request("recover_all", {}, reply => {
            page.saving = false;
            if (!reply.ok) { page.message = "They could not all be brought back, so the area stays: " + reply.error; return; }
            page.removeNow();
        });
    }
    onSelectedChanged: askingParked = false
    function add(entry) {
        if (saving) return;
        // A new Notes tile starts with three stickies; the count is changed below.
        const count = entry.kind === "notes" && entry.id === "" ? 3 : undefined;
        const spot = LayoutPlan.freeSpot(info.tiles, entry.kind, info.width, info.height, info.gap, count);
        if (spot === null) {
            message = "No free space big enough for " + nameOf(entry.kind) + ". Remove a tile first, or drag an edge at the side of the screen inwards.";
            return;
        }
        const tile = Object.assign({ id: entry.id, kind: entry.kind }, spot);
        const finish = ok => { if (ok) { page.history = []; page.message = page.nameOf(entry.kind) + " added."; } };
        const put = () => entry.id !== "" ? send("arrange", arrangement([tile]), finish)
            : send("add_module", Object.assign({ kind: entry.kind, placement: rectOf(tile), place: placeOf(tile) },
                                               count ? { count: count } : {}), finish);
        // The first own change fixes every other tile where it is now.
        if (info.own) put();
        else send("arrange", arrangement(info.tiles), ok => { if (ok) put(); });
    }

    // --- The selected tile's own settings ------------------------------------
    // Kept as `settings.options` on the tile; the service checks them (crates/puck-core/
    // src/layout.rs check_options). A value back at its default is left out.
    readonly property var selectedOptions: {
        const m = (bridge.dashboard.modules || []).find(m => m.id === selected);
        return m && m.settings && m.settings.options ? m.settings.options : ({});
    }
    readonly property var optionDefaults: ({
        format: "system", seconds: false, date: true,
        focus_minutes: 25, short_break_minutes: 5, long_break_minutes: 15,
        gauges: ["cpu", "temperature", "memory", "disk"], network: true, hidden: [] })
    readonly property var hasOptions: ["clock", "focus_timer", "system_monitor", "system_toggles"]
    function optionOf(key) {
        return selectedOptions[key] !== undefined ? selectedOptions[key] : optionDefaults[key];
    }
    function setOption(key, value) {
        if (!selectedTile || saving) return;
        const next = Object.assign({}, selectedOptions);
        if (JSON.stringify(value) === JSON.stringify(optionDefaults[key])) delete next[key];
        else next[key] = value;
        if (JSON.stringify(next) === JSON.stringify(selectedOptions)) return;
        send("set_options", { module: selected, options: next }, ok => { if (ok) page.message = "Saved."; });
    }
    // A name in a list option, switched on or off; lists keep a fixed order.
    function switchIn(key, name, on, order) {
        const now = optionOf(key);
        setOption(key, order.filter(n => n === name ? on : now.indexOf(n) >= 0));
    }

    // How many stickies a Notes tile holds. Fewer keeps their notes (among the
    // older notes). More need more room: the tile grows into free space beside it where
    // it can, without moving anything else.
    readonly property int maxStickies: 12
    function setStickies(count) {
        const t = selectedTile;
        if (!t || t.kind !== "notes" || saving || count < 1 || count > maxStickies || count === t.count) return;
        const id = t.id, W = info.width, H = info.height, gap = info.gap;
        send("set_notes_count", { module: id, count: count }, ok => {
            if (!ok) return;
            page.history = [];
            let said = count + (count === 1 ? " sticky" : " stickies") + " on this Notes tile.";
            const need = LayoutPlan.usableSize("notes", count);
            let tiles = LayoutPlan.copy(page.info.tiles);
            LayoutPlan.find(tiles, id).count = count;
            const before = JSON.stringify(tiles);
            for (const [side, extent, sign] of [["right", "width", 1], ["left", "width", -1],
                                                ["bottom", "height", 1], ["top", "height", -1]]) {
                const short = need[extent] - LayoutPlan.find(tiles, id)[extent];
                if (short > 0) tiles = LayoutPlan.resize(tiles, id, side, sign * short, W, H, gap, 0, false).tiles;
            }
            const now = LayoutPlan.find(tiles, id);
            const cramped = now.width < need.width || now.height < need.height;
            if (cramped) said += " Make the tile bigger to give them room.";
            if (JSON.stringify(tiles) !== before) page.save(tiles, said + (cramped ? "" : " Made bigger to fit them."));
            else page.message = said;
        });
    }

    // --- Dragging ------------------------------------------------------------------------
    // Called by the map with distances in PhaseShift's pixels.
    property var dragResult: null            // what letting go now would do
    property string limit: ""                // the tile that stops the edge being dragged
    function dragTo(id, dx, dy, px, py) {
        if (info.fixed) { dragResult = null; return; }
        const t = LayoutPlan.find(info.tiles, id);
        dragResult = LayoutPlan.drop(info.tiles, id, t.x + dx, t.y + dy, px, py, info.width, info.height, info.gap, snap);
    }
    function dropNow() {
        if (info.fixed) { dragResult = null; message = fixedMessage; return; }
        const result = dragResult;
        dragResult = null;
        if (result === null) { message = "It does not fit there: the space is smaller than the smallest size it works at. Drop it on a bigger free spot, or on another tile to swap them."; return; }
        const t = LayoutPlan.find(info.tiles, selected), now = LayoutPlan.find(result.tiles, selected);
        if (t.x === now.x && t.y === now.y) return;
        save(result.tiles, result.what === "swapped"
            ? "Swapped with " + nameOf(LayoutPlan.find(info.tiles, result.other).kind) + "."
              + (result.pushed ? " The tiles around them made room." : "")
            : result.shrunk ? "Moved, and made smaller to fit the space." : "Moved.");
    }
    // `together` (Shift held): the tiles sharing the edge follow it.
    function resizeTo(id, sides, dx, dy, together) {
        if (info.fixed) { message = fixedMessage; return; }
        let tiles = info.tiles, stopped = "";
        for (const side of sides) {
            const done = LayoutPlan.resize(tiles, id, side, side === "left" || side === "right" ? dx : dy,
                                           info.width, info.height, info.gap, snap, !!together);
            tiles = done.tiles;
            stopped = done.limit || stopped;
        }
        draft = tiles;
        limit = stopped;
        message = stopped !== "" ? nameOf(LayoutPlan.find(tiles, stopped).kind) + " cannot be any smaller." : "";
    }
    function resizeDone() {
        limit = "";
        if (draft === null) return;
        if (JSON.stringify(draft) === JSON.stringify(info.tiles)) { draft = null; return; }
        save(draft, message !== "" ? message : "Resized.");
    }

    font.family: theme.fontFamily !== "" ? theme.fontFamily : Qt.application.font.family
    padding: 16
    background: Rectangle { color: page.theme.surface }
    palette.window: theme.surface
    palette.windowText: theme.text
    palette.base: theme.surfaceContainerLow
    palette.text: theme.text
    palette.button: theme.surfaceContainerHigh
    palette.buttonText: theme.text
    palette.highlight: theme.primary
    palette.highlightedText: theme.primaryText
    palette.light: theme.surfaceContainerHighest
    palette.midlight: theme.surfaceContainerHigh
    palette.mid: theme.outlineVariant
    palette.dark: theme.shadow
    palette.shadow: theme.shadow
    palette.placeholderText: theme.mutedText

    component ActionButton: AbstractButton {
        id: action
        implicitWidth: label.implicitWidth + 24
        implicitHeight: label.implicitHeight + 14
        hoverEnabled: true
        Accessible.name: text
        background: Rectangle {
            radius: Math.min(height / 2, page.theme.controlRadius)
            color: action.down ? page.theme.surfaceContainerHighest
                 : action.hovered && action.enabled ? page.theme.surfaceContainerHigh : page.theme.surfaceContainer
            border.width: action.visualFocus ? 2 : 1
            border.color: action.visualFocus ? page.theme.primary : page.theme.outlineVariant
        }
        contentItem: Label {
            id: label
            text: action.text
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            color: page.theme.text
            opacity: action.enabled ? 1 : 0.4
        }
    }

    contentItem: GridLayout {
        id: grid
        // A narrow window puts the list of tiles under the map.
        columns: page.width >= 700 ? 2 : 1
        columnSpacing: 16
        rowSpacing: 12

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 10
            Label {
                text: "Arrange PhaseShift"
                font.bold: true
                font.pointSize: Qt.application.font.pointSize * page.theme.headingScale
            }
            Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: page.theme.mutedText
                text: "Drag a tile onto another to swap them, or to a free spot. Drag an edge to resize: empty space is fine. Hold Shift while dragging an edge to move the tiles next to it along. Each tile stops at the smallest size it still works at. Changes are saved as you make them."
            }
            Item {
                id: mapArea
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumHeight: 200
                Rectangle {
                    id: map
                    objectName: "arrangeMap"
                    readonly property real scaling: Math.min((mapArea.width - 8) / page.info.width,
                                                             (mapArea.height - 8) / page.info.height)
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: page.info.width * scaling + 8
                    height: page.info.height * scaling + 8
                    color: page.theme.surfaceContainerLow
                    border.width: 1
                    border.color: page.theme.outlineVariant
                    Repeater {
                        // By place in the list, so a tile keeps its pointer while the list changes.
                        model: page.info.tiles.length
                        Rectangle {
                            id: tile
                            required property int index
                            readonly property var home: page.info.tiles[index]
                            readonly property string moduleId: home ? home.id : ""
                            readonly property var now: LayoutPlan.find(page.shownTiles, moduleId) || home
                            readonly property bool chosen: page.selected === moduleId
                            readonly property bool target: page.dragResult !== null && page.dragResult.what === "swapped"
                                                           && page.dragResult.other === moduleId
                            property point shift: Qt.point(0, 0)        // while being moved, map pixels
                            objectName: "arrangeTile_" + (home ? home.kind : "")
                            visible: !!home
                            x: now ? 4 + now.x * map.scaling + shift.x : 0
                            y: now ? 4 + now.y * map.scaling + shift.y : 0
                            width: now ? now.width * map.scaling : 0
                            height: now ? now.height * map.scaling : 0
                            z: mover.pressed ? 3 : chosen ? 2 : 1
                            opacity: mover.moving ? 0.8 : 1
                            color: target ? page.theme.surfaceContainerHighest
                                 : mover.containsMouse || chosen ? page.theme.surfaceContainerHigh : page.theme.surfaceContainer
                            readonly property bool stopping: page.limit !== "" && page.limit === moduleId
                            border.width: chosen || target || stopping ? 2 : 1
                            border.color: stopping ? page.theme.error : target ? page.theme.tertiary : chosen ? page.theme.primary : page.theme.tileOutline
                            activeFocusOnTab: true
                            Accessible.role: Accessible.Button
                            Accessible.name: home ? page.nameOf(home.kind) : ""
                            onActiveFocusChanged: if (activeFocus) page.selected = moduleId
                            Keys.onDeletePressed: page.remove()
                            Label {
                                anchors.fill: parent
                                anchors.margins: 4
                                text: tile.home ? page.nameOf(tile.home.kind) + (tile.home.kind === "notes" ? " (" + (tile.home.count || 0) + ")" : "") : ""
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                                wrapMode: Text.Wrap
                                elide: Text.ElideRight
                                font.pointSize: Math.max(7, Qt.application.font.pointSize * page.theme.detailScale)
                            }
                            MouseArea {
                                id: mover
                                anchors.fill: parent
                                hoverEnabled: true
                                enabled: !page.saving
                                cursorShape: moving ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                                property point from
                                property bool moving: false
                                onPressed: mouse => {
                                    tile.forceActiveFocus();
                                    page.selected = tile.moduleId;
                                    page.message = "";
                                    from = mapToItem(map, mouse.x, mouse.y);
                                }
                                onPositionChanged: mouse => {
                                    if (!pressed) return;
                                    const p = mapToItem(map, mouse.x, mouse.y);
                                    if (!moving && Math.abs(p.x - from.x) + Math.abs(p.y - from.y) < 6) return;
                                    moving = true;
                                    tile.shift = Qt.point(p.x - from.x, p.y - from.y);
                                    page.dragTo(tile.moduleId, tile.shift.x / map.scaling, tile.shift.y / map.scaling,
                                                (p.x - 4) / map.scaling, (p.y - 4) / map.scaling);
                                }
                                onReleased: {
                                    const was = moving;
                                    moving = false;
                                    tile.shift = Qt.point(0, 0);
                                    if (was) page.dropNow();
                                }
                                onCanceled: { moving = false; tile.shift = Qt.point(0, 0); page.dragResult = null; }
                            }
                            // The edges and corners: an 8-pixel band just inside the tile.
                            Repeater {
                                model: [["left"], ["right"], ["top"], ["bottom"], ["left", "top"], ["right", "top"],
                                        ["left", "bottom"], ["right", "bottom"]]
                                MouseArea {
                                    id: edge
                                    required property var modelData
                                    readonly property bool l: modelData.indexOf("left") >= 0
                                    readonly property bool r: modelData.indexOf("right") >= 0
                                    readonly property bool t: modelData.indexOf("top") >= 0
                                    readonly property bool b: modelData.indexOf("bottom") >= 0
                                    readonly property int band: 8
                                    objectName: "edge_" + modelData.join("_")
                                    x: r ? tile.width - band : 0
                                    y: b ? tile.height - band : 0
                                    width: l || r ? band : tile.width
                                    height: t || b ? band : tile.height
                                    enabled: !page.saving
                                    cursorShape: (l && t) || (r && b) ? Qt.SizeFDiagCursor : (r && t) || (l && b) ? Qt.SizeBDiagCursor
                                               : l || r ? Qt.SizeHorCursor : Qt.SizeVerCursor
                                    property point from
                                    onPressed: mouse => {
                                        tile.forceActiveFocus();
                                        page.selected = tile.moduleId;
                                        page.message = "";
                                        from = mapToItem(map, mouse.x, mouse.y);
                                    }
                                    onPositionChanged: mouse => {
                                        if (!pressed) return;
                                        const p = mapToItem(map, mouse.x, mouse.y);
                                        page.resizeTo(tile.moduleId, modelData, (p.x - from.x) / map.scaling, (p.y - from.y) / map.scaling,
                                                      (mouse.modifiers & Qt.ShiftModifier) !== 0);
                                    }
                                    onReleased: page.resizeDone()
                                    onCanceled: { page.draft = null; page.limit = ""; }
                                }
                            }
                        }
                    }
                }
            }
            Label {
                objectName: "arrangeMessage"
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                // Keeps its line, so nothing jumps when a message comes or goes.
                text: page.message !== "" ? page.message : page.info.fixed ? page.fixedMessage
                    : page.selectedTile ? page.nameOf(page.selectedTile.kind) : " "
                color: page.message !== "" ? page.theme.text : page.theme.mutedText
            }
            // Removing the parked-windows area while windows are parked.
            ColumnLayout {
                objectName: "parkedAsk"
                visible: page.askingParked
                Layout.fillWidth: true
                spacing: 6
                Label {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    color: page.theme.text
                    text: (page.parkedCount === 1 ? "1 window is" : page.parkedCount + " windows are")
                          + " parked. Without this area you cannot see them. Bring them back to your workspace first?"
                }
                Flow {
                    Layout.fillWidth: true
                    spacing: 8
                    ActionButton { objectName: "parkedBringBack"; text: "Bring back and remove"; onClicked: page.bringBackAndRemove() }
                    ActionButton { objectName: "parkedKeep"; text: "Remove, keep them parked"; onClicked: page.removeNow() }
                    ActionButton { objectName: "parkedCancel"; text: "Cancel"; onClicked: page.askingParked = false }
                }
            }
            // A Notes tile's stickies.
            RowLayout {
                objectName: "stickiesRow"
                visible: page.selectedTile !== null && page.selectedTile.kind === "notes"
                spacing: 8
                Label { text: "Stickies on this tile"; color: page.theme.text }
                ActionButton {
                    objectName: "stickiesFewer"
                    text: "−"
                    Accessible.name: "Fewer stickies"
                    enabled: !page.saving && page.selectedTile !== null && (page.selectedTile.count || 1) > 1
                    onClicked: page.setStickies((page.selectedTile.count || 1) - 1)
                }
                Label {
                    objectName: "stickiesCount"
                    text: page.selectedTile ? String(page.selectedTile.count || 0) : ""
                    font.bold: true
                    color: page.theme.text
                    horizontalAlignment: Text.AlignHCenter
                    Layout.minimumWidth: 24
                }
                ActionButton {
                    objectName: "stickiesMore"
                    text: "+"
                    Accessible.name: "More stickies"
                    enabled: !page.saving && page.selectedTile !== null && (page.selectedTile.count || 1) < page.maxStickies
                    onClicked: page.setStickies((page.selectedTile.count || 1) + 1)
                }
            }
            Flow {
                Layout.fillWidth: true
                spacing: 8
                ActionButton {
                    objectName: "arrangeRemove"
                    text: "Remove tile"
                    // The parked windows too, (it asks first when windows are parked).
                    enabled: page.selectedTile !== null && !page.saving && !page.askingParked
                    onClicked: page.remove()
                }
                ActionButton { objectName: "arrangeUndo"; text: "Undo"; enabled: page.history.length > 0 && !page.saving; onClicked: page.undo() }
                ActionButton { objectName: "arrangeReset"; text: "Use Puck's own layout"; enabled: page.info.own && !page.saving && !page.info.fixed; onClicked: page.reset() }
            }
        }
        ColumnLayout {
            Layout.fillHeight: grid.columns === 2
            Layout.fillWidth: grid.columns === 1
            Layout.preferredWidth: 210
            Layout.maximumWidth: grid.columns === 2 ? 210 : Infinity
            Layout.preferredHeight: grid.columns === 2 ? -1 : 180
            spacing: 10
            // The selected tile's own settings.
            Label {
                text: page.selectedTile ? page.nameOf(page.selectedTile.kind) + " settings" : ""
                font.bold: true
                visible: page.selectedTile !== null && page.hasOptions.indexOf(page.selectedTile.kind) >= 0
            }
            Loader {
                objectName: "tileOptions"
                Layout.fillWidth: true
                active: page.selectedTile !== null && page.hasOptions.indexOf(page.selectedTile.kind) >= 0
                visible: active
                sourceComponent: !page.selectedTile ? null
                    : page.selectedTile.kind === "clock" ? clockOptions
                    : page.selectedTile.kind === "focus_timer" ? timerOptions
                    : page.selectedTile.kind === "system_monitor" ? monitorOptions
                    : page.selectedTile.kind === "system_toggles" ? togglesOptions : null
            }
            Label { text: "Add a tile"; font.bold: true }
            ListView {
                id: adding
                objectName: "arrangeAdd"
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 6
                boundsBehavior: Flickable.StopAtBounds
                model: page.addable
                delegate: ActionButton {
                    required property var modelData
                    objectName: "add_" + modelData.kind
                    width: ListView.view.width
                    text: page.nameOf(modelData.kind) + (modelData.id !== "" ? " (hidden: no room)" : "")
                    Accessible.name: "Add " + text
                    enabled: !page.saving
                    onClicked: page.add(modelData)
                }
            }
        }
    }

    // --- The option panels ---------------------------------------------------
    component OptionCheck: CheckBox {
        id: check
        property string key: ""
        property string name: ""                     // in a list option; "" for a yes/no one
        property var order: []
        property bool inverted: false                // the list names the ones left off
        objectName: "option_" + key + (name !== "" ? "_" + name : "")
        palette.windowText: page.theme.text
        checked: {
            const value = page.optionOf(key);
            if (name === "") return value === true;
            return (value.indexOf(name) >= 0) !== inverted;
        }
        onToggled: {
            if (name === "") { page.setOption(key, checked); return; }
            page.switchIn(key, name, checked !== inverted, order);
        }
    }
    component OptionMinutes: RowLayout {
        property string key: ""
        property alias text: caption.text
        property int from: 1
        property int to: 60
        Label { id: caption; color: page.theme.text; Layout.fillWidth: true; wrapMode: Text.Wrap }
        SpinBox {
            objectName: "option_" + parent.key
            from: parent.from; to: parent.to
            editable: true
            value: page.optionOf(parent.key)
            onValueModified: page.setOption(parent.key, value)
            Layout.preferredWidth: 110
        }
    }
    Component {
        id: clockOptions
        ColumnLayout {
            spacing: 2
            ComboBox {
                objectName: "option_format"
                Layout.fillWidth: true
                readonly property var values: ["system", "24h", "12h"]
                model: ["Time as the desktop shows it", "24-hour", "12-hour"]
                currentIndex: Math.max(0, values.indexOf(page.optionOf("format")))
                onActivated: index => page.setOption("format", values[index])
            }
            OptionCheck { key: "seconds"; text: "Seconds" }
            OptionCheck { key: "date"; text: "Date (when there is room)" }
        }
    }
    Component {
        id: timerOptions
        ColumnLayout {
            spacing: 2
            OptionMinutes { key: "focus_minutes"; text: "Focus, minutes"; to: 180 }
            OptionMinutes { key: "short_break_minutes"; text: "Short break"; to: 60 }
            OptionMinutes { key: "long_break_minutes"; text: "Long break"; to: 120 }
        }
    }
    Component {
        id: monitorOptions
        ColumnLayout {
            spacing: 0
            readonly property var order: ["cpu", "temperature", "memory", "disk"]
            OptionCheck { key: "gauges"; name: "cpu"; order: parent.order; text: "Processor" }
            OptionCheck { key: "gauges"; name: "temperature"; order: parent.order; text: "Temperature" }
            OptionCheck { key: "gauges"; name: "memory"; order: parent.order; text: "Memory" }
            OptionCheck { key: "gauges"; name: "disk"; order: parent.order; text: "Disk" }
            OptionCheck { key: "network"; text: "Network speed" }
        }
    }
    Component {
        id: togglesOptions
        ColumnLayout {
            spacing: 0
            readonly property var order: ["wifi", "bluetooth", "brightness", "audio", "night_light", "dnd",
                                          "power_profile", "caffeine", "power"]
            readonly property var labels: ["Wi-Fi", "Bluetooth", "Brightness", "Audio", "Night light",
                                           "Do Not Disturb", "Power profile", "Caffeine", "Power"]
            Repeater {
                model: parent.order
                OptionCheck {
                    required property int index
                    required property string modelData
                    key: "hidden"; name: modelData; order: parent.order; inverted: true
                    text: parent.labels[index]
                    // The last one shown stays (a tile with no buttons does nothing).
                    enabled: !checked || page.optionOf("hidden").length < 8
                }
            }
        }
    }
}

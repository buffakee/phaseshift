import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes
import "LayoutPlan.js" as LayoutPlan
import "workshop"
import "workshop/Metrics.js" as Metrics

Pane {
    id: dashboard
    required property var bridge
    property bool editing: false
    // Optional app id → {name, icon} lookup, passed to the parked-windows area.
    property var appInfo: null
    // Live state and actions for the system toggles tile (SystemControls.qml in the
    // real window, a pretend object in tests). Without it that tile says so.
    property var system: null
    // Live state and actions for the now-playing widget (MediaControls.qml in the real
    // window, a pretend object in tests).
    property var media: null
    // The waveform's bar heights for Now playing (shell.qml's Spectrum; tests: pretend).
    property var spectrum: null
    // Site icons for links in the clipboard (shell.qml's SiteIcons; tests: none).
    property var siteIcons: null
    // Live numbers for the System monitor (SystemStats.qml in the real window, a
    // pretend object in tests). Without it that tile says so.
    property var stats: null
    // Do Not Disturb for the notifications widget (DoNotDisturb.qml; tests: pretend).
    property var dnd: null
    // An icon name or file path → an image address, for notification icons (shell.qml
    // gives the desktop's icon theme). Null: the widget's plain default.
    property var iconSource: null
    // Ask the window to hide PhaseShift, or to show it again.
    signal dismissRequested()
    signal summonRequested()
    // A file from the shelf is being dragged out. PhaseShift hides at once,
    // the way the Puck key hides it, so the workspace is there (undimmed) to drop on.
    // If the drag is cancelled, PhaseShift comes back; if the file was taken, it stays
    // away. Nothing is made invisible or click-through any more, so a drag that never
    // reports its end leaves only an ordinary hidden PhaseShift: the Puck key brings it
    // back as usual (the earlier see-through approach could get stuck).
    property bool dragOut: false
    function shelfDrag(active, dropped) {
        if (active) {
            dragOut = true;
            if (shown) dismissRequested();
            return;
        }
        const wasOut = dragOut;
        dragOut = false;
        if (wasOut && !dropped && !shown) summonRequested();
    }
    // Sends desktop notifications (shell.qml's notifier); tests listen to `notified`.
    property var notifier: null
    signal notified(string title, string body)
    function notify(title, body) {
        notified(title, body);
        if (notifier) notifier.send(title, body);
    }
    // Whether PhaseShift is on screen. Hiding saves every note card at once; showing
    // again reads notes that may have been edited elsewhere meanwhile.
    property bool shown: true
    signal sourceRequested(string relativePath)

    // --- Look ------------------------------------------------------------------
    // Colours and style from the theme (Theme.qml; shell.qml feeds it the desktop's
    // files). Every control inside takes these palette colours; tiles also get the
    // theme for their cards. PhaseShift's own background is see-through by default,
    // so the workspace shows around the tiles.
    property Theme theme: Theme {}
    // Gaps match a tiled Umbriel desktop: 6 px between tiles, 6 px from the
    // screen edge (Umbriel: gap 0, 3 px borders that show only when focused, 3 px struts).
    // Both can be changed on the Appearance page (style file `tile_gap`, `outer_margin`).
    // The layout is kept as parts of the screen, so tiles keep their places.
    padding: theme.outerMargin       // a margin of workspace around the tiles
    onPaddingChanged: scheduleDock()
    Connections {                    // Workshop's monitor moves the terminal
        target: dashboard.theme
        function onWorkshopChanged() { dashboard.scheduleDock(); }
    }
    onTileGapChanged: scheduleDock()
    font.family: theme.fontFamily !== "" ? theme.fontFamily : Qt.application.font.family
    font.pointSize: Qt.application.font.pointSize * theme.textScale
    palette.window: theme.surface
    palette.windowText: theme.text
    palette.base: theme.surfaceContainerLow
    palette.alternateBase: theme.surfaceContainer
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
    palette.toolTipBase: theme.surfaceContainerHigh
    palette.toolTipText: theme.text
    palette.link: theme.primary
    palette.brightText: theme.primaryText

    // Tiles are kept in a model keyed by tile id. A layout change updates the
    // existing cards in place, so open editors and unsaved drafts survive it.
    ListModel { id: tiles }

    function noteNameOf(module) {
        if (module.kind !== "note") return "";
        // Tiles saved before notes became a collection used "<tile id>.md".
        return (module.settings && typeof module.settings.note === "string")
            ? module.settings.note : module.id + ".md";
    }
    function syncTiles() {
        const modules = bridge.dashboard.modules || [];
        const wanted = {};
        for (const module of modules) wanted[module.id] = module;
        for (let i = tiles.count - 1; i >= 0; --i)
            if (!wanted[tiles.get(i).moduleId]) tiles.remove(i);
        const row = {};
        for (let i = 0; i < tiles.count; ++i) row[tiles.get(i).moduleId] = i;
        for (const module of modules) {
            const values = {
                moduleId: module.id, kind: module.kind, noteName: noteNameOf(module),
                slot: module.kind === "recent_note" && module.settings ? Number(module.settings.slot) : -1,
                // The tile's own options, as text: a list model keeps no objects.
                optionsJson: JSON.stringify((module.settings || {}).options || {}),
                slotList: module.kind === "notes" && module.settings && module.settings.slots
                          ? module.settings.slots.join(",") : "",
                px: module.placement.x, py: module.placement.y,
                pw: module.placement.width, ph: module.placement.height
            };
            if (row[module.id] === undefined) { tiles.append(values); continue; }
            for (const key in values)
                if (tiles.get(row[module.id])[key] !== values[key])
                    tiles.setProperty(row[module.id], key, values[key]);
        }
        scheduleDock();
    }
    Connections {
        target: dashboard.bridge
        function onDashboardChanged() { dashboard.syncTiles(); }
    }
    Component.onCompleted: syncTiles()

    // --- The docked terminal ---------------------------------------------
    // The terminal tile asks the service to put the real Alacritty over it while
    // PhaseShift shows; while the layout is being edited (or, should it ever happen,
    // the tile is not fully on screen) it is kept behind PhaseShift instead (painted
    // over, PhaseShift on top). While it is there, PhaseShift paints nothing over it
    // (the background below leaves a hole) and the window lets clicks there through
    // to it (shell.qml's input mask uses `hole`).
    property var holeRect: null              // {x, y, width, height} in this item
    property string terminalMessage: ""
    property string lastDockKey: ""
    readonly property var terminalWindow: bridge.desktop ? bridge.desktop.terminal || null : null
    readonly property bool holeActive: holeRect !== null && terminalWindow !== null
        && terminalWindow.docked && terminalWindow.visible
    function terminalTile() {
        for (let i = 0; i < cards.count; ++i) {
            const loader = cards.itemAt(i);
            if (loader && loader.kind === "terminal") return loader;
        }
        return null;
    }
    // The part of PhaseShift where tiles are seen.
    function viewRect() { return viewport.mapToItem(dashboard, 0, 0, viewport.width, viewport.height); }
    function scheduleDock() { dockTimer.restart(); }
    Timer { id: dockTimer; interval: 250; onTriggered: { dashboard.dockTerminal(false); dashboard.dockBrowser(false); } }
    // Each time PhaseShift opens, the docked windows are checked a few more times over
    // the next seconds and put back if they slipped: a browser that has only just been
    // started can move after it was placed (seen live after a restart; Puck's two quick
    // tries both came too early). Only after an opening, never all the time. A check
    // finds the window in place and does nothing (`dock` in crates/puck-umbriel); a
    // closed one is left closed.
    property int settleChecks: 0
    readonly property int settleChecksPerOpening: 3
    Timer {
        id: settleTimer
        objectName: "dockSettleTimer"
        interval: 1500
        onTriggered: {
            if (!dashboard.shown || dashboard.editing || dashboard.settleChecks <= 0) return;
            dashboard.settleChecks -= 1;
            // Only a window that is there: a dock request opens a missing one, and one
            // the user has just closed must stay closed.
            if (dashboard.holeActive) dashboard.dockTerminal(true);
            if (dashboard.browserActive) dashboard.dockBrowser(true);
            if (dashboard.settleChecks > 0) restart();
        }
    }
    function dockTerminal(force) {
        const tile = terminalTile();
        const connected = !!(bridge.desktop && bridge.desktop.connected);
        if (!tile || !shown || !connected) {
            if (!connected) {
                holeRect = null;
                terminalMessage = "The terminal is placed here by Puck's Umbriel adapter, which is not "
                                + "connected (Puck starts it with --desktop umbriel).";
            }
            if (!shown) lastDockKey = "";
            return;
        }
        const r = tile.mapToItem(dashboard, 0, 0, tile.width, tile.height);
        const v = viewRect();
        const inView = r.x >= v.x - 0.5 && r.y >= v.y - 0.5
            && r.x + r.width <= v.x + v.width + 0.5 && r.y + r.height <= v.y + v.height + 0.5;
        // Workshop: the terminal goes on the CRT monitor's screen, inside its case.
        const screen = theme.workshop ? Metrics.crtScreen(r.width, r.height) : { x: 0, y: 0, width: r.width, height: r.height };
        const area = !editing && inView
            ? { x: Math.round(r.x + screen.x), y: Math.round(r.y + screen.y),
                width: Math.round(screen.width), height: Math.round(screen.height) }
            : null;
        const key = JSON.stringify(area);
        if (key === lastDockKey && !force) return;
        lastDockKey = key;
        if (!area) holeRect = null;
        terminalMessage = area ? "Opening the terminal…"
            : editing ? "The terminal is hidden while you edit the layout."
            : "The terminal shows when this whole area is on screen.";
        // The terminal's background follows the tiles' card opacity, and its text
        // size the style file's `terminal_font_size`, when Puck starts it.
        const look = { area: area, opacity: theme.cardOpacity };
        if (theme.terminalFontSize > 0) look.font_size = theme.terminalFontSize;
        // Workshop: an opaque screen under the CRT tube that Umbriel draws over
        // the terminal's window: curved glass, pixel transparency, glow and scanlines
        //. The terminal keeps its own colours. The tube is put on and taken off at once; the
        // opacity applies when Puck starts its terminal (Puck never closes it).
        if (theme.workshop) { look.opacity = 1; look.effect = "crt"; }
        bridge.request("dock_terminal", look, reply => {
            if (key !== dashboard.lastDockKey) return;     // a newer request replaced it
            if (!reply.ok) {
                dashboard.holeRect = null;
                dashboard.terminalMessage = "The terminal could not be placed: " + reply.error;
                dashboard.lastDockKey = "";
            } else if (area) {
                dashboard.holeRect = area;
                dashboard.terminalMessage = "";
            }
        });
    }
    onEditingChanged: scheduleDock()
    onWidthChanged: scheduleDock()
    onHeightChanged: scheduleDock()
    Connections {
        target: dashboard.bridge
        function onDesktopChanged() {
            if (!dashboard.bridge.desktop || !dashboard.bridge.desktop.connected) {
                dashboard.lastDockKey = "";
                dashboard.lastBrowserKey = "";
            }
            if (dashboard.lastDockKey === "" || dashboard.lastBrowserKey === "") dashboard.scheduleDock();
        }
    }

    // --- The Mini browser ------------------------------------------------
    // Docked like the terminal: the service starts Chromium's app window (in Puck's own
    // profile) and the desktop adapter places it over the Mini browser tile while
    // PhaseShift shows. PhaseShift leaves a second see-through, click-through spot there
    // (`browserHole`). While Puck's URL bar is open the page is placed below it (the
    // tile minus the bar's strip) rather than under it: where the desktop's focus
    // follows the pointer, the page would otherwise be lifted over the bar.
    property var browserRect: null           // {x, y, width, height} in this item
    property string browserMessage: ""
    property string lastBrowserKey: ""
    property bool browserBarOpen: false
    readonly property int browserBarHeight: 40
    readonly property var browserWindow: bridge.desktop ? bridge.desktop.browser || null : null
    readonly property bool browserActive: browserRect !== null && browserWindow !== null
        && browserWindow.docked && browserWindow.visible
    function browserTile() {
        for (let i = 0; i < cards.count; ++i) {
            const loader = cards.itemAt(i);
            if (loader && loader.kind === "mini_browser") return loader;
        }
        return null;
    }
    // `then` runs once the page is where it should be (or nothing had to change).
    function dockBrowser(force, then) {
        const tile = browserTile();
        const connected = !!(bridge.desktop && bridge.desktop.connected);
        const done = () => { if (then) then(); };
        if (!tile || !shown || !connected) {
            if (!connected) {
                browserRect = null;
                browserMessage = "The browser is placed here by Puck's Umbriel adapter, which is not "
                               + "connected (Puck starts it with --desktop umbriel).";
            }
            if (!shown) lastBrowserKey = "";
            done();
            return;
        }
        if (bridge.browser && bridge.browser.enabled === false) {
            browserRect = null;
            browserMessage = bridge.browser.problem || "The Mini browser is off.";
            done();
            return;
        }
        const r = tile.mapToItem(dashboard, 0, 0, tile.width, tile.height);
        const v = viewRect();
        const inView = r.x >= v.x - 0.5 && r.y >= v.y - 0.5
            && r.x + r.width <= v.x + v.width + 0.5 && r.y + r.height <= v.y + v.height + 0.5;
        const bar = browserBarOpen ? browserBarHeight : 0;
        const area = !editing && inView
            ? { x: Math.round(r.x), y: Math.round(r.y) + bar, width: Math.round(r.width),
                height: Math.round(r.height) - bar }
            : null;
        const key = JSON.stringify(area);
        if (key === lastBrowserKey && !force) { done(); return; }
        lastBrowserKey = key;
        if (!area) browserRect = null;
        if (!browserActive || !area) browserMessage = area ? "Opening the browser…"
            : editing ? "The browser is hidden while you edit the layout."
            : "The browser shows when this whole area is on screen.";
        bridge.request("browser_dock", { area: area }, reply => {
            if (key !== dashboard.lastBrowserKey) return;  // a newer request replaced it
            if (!reply.ok) {
                dashboard.browserRect = null;
                dashboard.browserMessage = "The browser could not be placed: " + reply.error;
                dashboard.lastBrowserKey = "";
            } else if (area) {
                dashboard.browserRect = area;
                dashboard.browserMessage = "";
                done();
            }
        });
    }
    // The bar opened or folded: the page moves below it or back up. The keyboard is
    // not moved: asking Umbriel to focus a window also moves the pointer to that
    // window's centre on desktops set to "cursor follows focus", which
    // threw the pointer to the middle of the screen whenever Alt opened the bar. Clicking
    // the address field gives PhaseShift the keyboard, and pointing or clicking back on
    // the page gives it back, the ordinary way. (`browser_focus` stays in the protocol.)
    function setBrowserBar(open) {
        if (open === browserBarOpen) return;
        browserBarOpen = open;
        dockBrowser(false, () => {});
    }
    function browserRequest(method, parameters) {
        bridge.request(method, parameters || {}, reply => {
            if (!reply.ok) bridge.error = reply.error;
        });
    }
    // Alt while PhaseShift has the keyboard (the page's helper sees Alt only while
    // the page has it).
    property bool altHeld: false
    // Whether PhaseShift itself feels the pointer. The Mini browser's page and the docked
    // terminal are cut out of PhaseShift's input region, so while this is true the
    // pointer is not on the page: Alt then never opens the browser's bar.
    HoverHandler { id: pointerHover; objectName: "pointerHover" }
    readonly property bool pointerOnPhaseShift: pointerHover.hovered
    Keys.onPressed: event => { if (event.key === Qt.Key_Alt) altHeld = true; }
    Keys.onReleased: event => { if (event.key === Qt.Key_Alt) altHeld = false; }
    // The see-through, click-through spot, in this item's (and the window's)
    // coordinates; empty when there is none. shell.qml cuts it out of the window's
    // input region.
    readonly property rect hole: holeActive
        ? Qt.rect(holeRect.x, holeRect.y, holeRect.width, holeRect.height) : Qt.rect(0, 0, 0, 0)
    // The Mini browser's spot: where its page is (below Puck's URL bar while that is open).
    readonly property rect browserHole: browserActive
        ? Qt.rect(browserRect.x, browserRect.y, browserRect.width, browserRect.height)
        : Qt.rect(0, 0, 0, 0)
    // --- A parked window in use over PhaseShift (Alt+click its tile) ------
    // The real window sits over PhaseShift, large and centred, with the keyboard. The
    // desktop draws whichever window has focus on top, and with focus following the
    // pointer PhaseShift takes it as soon as the pointer leaves the window, so PhaseShift
    // leaves a see-through, click-through spot where the window is (`borrowHole`;
    // shell.qml cuts it out of what PhaseShift paints and of its input region). A click
    // anywhere on PhaseShift beside it puts it back among the parked windows
    // and does nothing else. Hiding PhaseShift takes it along; it is there again
    // next time.
    readonly property var borrowedWindow: bridge.desktop && bridge.desktop.connected
        ? bridge.desktop.borrowed || null : null
    readonly property bool borrowActive: borrowedWindow !== null && !!borrowedWindow.visible
    readonly property rect borrowHole: borrowActive
        ? Qt.rect(borrowedWindow.x, borrowedWindow.y, borrowedWindow.width, borrowedWindow.height)
        : Qt.rect(0, 0, 0, 0)
    property bool borrowBusy: false          // a trip there or back is under way
    function borrowWindow(window, then) {
        if (borrowBusy || !bridge.ready) return;
        borrowBusy = true;
        bridge.request("borrow", { window: window }, reply => {
            dashboard.borrowBusy = false;
            if (then) then(reply);
        });
    }
    function returnBorrowed() {
        if (borrowBusy || !bridge.ready) return;
        borrowBusy = true;
        bridge.request("return_borrowed", {}, reply => {
            dashboard.borrowBusy = false;
            if (!reply.ok) dashboard.bridge.error = "Could not put the window back: " + reply.error;
        });
    }
    // Puck Settings over PhaseShift, in the same way: a see-through, click-through
    // spot where the desktop says it is, and a click on PhaseShift beside it closes it
    // (changes there are already saved). `settingsOpen` is set by shell.qml.
    property bool settingsOpen: false
    signal settingsCloseRequested()
    readonly property var settingsReport: bridge.desktop && bridge.desktop.connected
        ? bridge.desktop.settings || null : null
    readonly property bool settingsActive: settingsOpen && settingsReport !== null && !!settingsReport.visible
    readonly property rect settingsHole: settingsActive
        ? Qt.rect(settingsReport.x, settingsReport.y, settingsReport.width, settingsReport.height)
        : Qt.rect(0, 0, 0, 0)
    MouseArea {
        objectName: "settingsCatcher"
        parent: dashboard
        anchors.fill: parent
        z: 1000
        visible: dashboard.settingsOpen
        acceptedButtons: Qt.AllButtons
        onPressed: dashboard.settingsCloseRequested()
    }
    MouseArea {
        objectName: "borrowCatcher"
        parent: dashboard                    // the whole window, margins included
        anchors.fill: parent
        z: 1000
        visible: dashboard.borrowedWindow !== null
        acceptedButtons: Qt.AllButtons
        onPressed: dashboard.returnBorrowed()
    }

    // The background, painted around both spots (all of it when there are none): one
    // shape, the whole window with the spots left out (even-odd filling). In the
    // Workshop theme it is filled with the wooden desk instead of a colour.
    background: Shape {
        id: backdrop
        readonly property rect h: dashboard.hole
        readonly property rect b: dashboard.browserHole
        Loader {
            id: deskLoader
            active: dashboard.theme.workshop
            width: dashboard.width
            height: dashboard.height
            sourceComponent: WoodDesk { objectName: "woodDesk" }
        }
        ShapePath {
            fillColor: dashboard.theme.workshop ? "#3a2416" : dashboard.theme.backgroundFill
            fillItem: dashboard.theme.workshop && deskLoader.item ? deskLoader.item.texture : null
            strokeColor: "transparent"
            strokeWidth: 0
            fillRule: ShapePath.OddEvenFill
            PathRectangle { x: 0; y: 0; width: dashboard.width; height: dashboard.height }
            PathRectangle { x: backdrop.h.x; y: backdrop.h.y; width: backdrop.h.width; height: backdrop.h.height }
            PathRectangle { x: backdrop.b.x; y: backdrop.b.y; width: backdrop.b.width; height: backdrop.b.height }
        }
        // The docked terminal and Mini browser are real windows over their tiles, so
        // their light accent outline is drawn just outside them; the focus
        // highlight on them is Umbriel's own border (focus follows the pointer there).
        Repeater {
            model: [backdrop.h, backdrop.b, dashboard.borrowHole, dashboard.settingsHole]
            Rectangle {
                required property rect modelData
                objectName: "dockedOutline"
                visible: modelData.width > 0
                x: modelData.x - dashboard.theme.borderWidth
                y: modelData.y - dashboard.theme.borderWidth
                width: modelData.width + 2 * dashboard.theme.borderWidth
                height: modelData.height + 2 * dashboard.theme.borderWidth
                color: "transparent"
                border.width: dashboard.theme.borderWidth
                border.color: dashboard.theme.tileOutline
            }
        }
        // The tile under the pointer gets the desktop's focus highlight: 3 px in
        // the tertiary colour, in the gap around the tile, as Umbriel draws it around
        // the focused window. Drawn here, behind the tiles and outside the clipped
        // viewport, so it also shows in the margin at the screen's edge.
        Rectangle {
            objectName: "tileHighlight"
            readonly property Item target: dashboard.hoveredTile
            readonly property int w: dashboard.theme.highlightWidth
            // Not on the Workshop desk: its objects are not windows.
            visible: target !== null && !dashboard.editing && !dashboard.theme.workshop
            x: target ? dashboard.leftPadding + canvas.x + target.x - w : 0
            y: target ? dashboard.topPadding + canvas.y + target.y - w : 0
            width: target ? target.width + 2 * w : 0
            height: target ? target.height + 2 * w : 0
            color: "transparent"
            border.width: w
            border.color: dashboard.theme.highlight
        }
    }
    // The tile the pointer is over, or null.
    property Item hoveredTile: null

    // --- Note cards ---------------------------------------------------
    // Which note each card shows: {card place number: note name}. The service keeps
    // it, so notes stay where they were written; pinned notes are on the rightmost
    // cards. Nothing here re-sorts cards.
    readonly property var arrangement: bridge.cards || ({})
    function noteInfo(name) {
        for (const note of bridge.notes) if (note.name === name) return note;
        return null;
    }
    // Every tile's item, with a Notes tile's stickies in its place.
    function cardItems() {
        const all = [];
        for (let i = 0; i < cards.count; ++i) {
            const loader = cards.itemAt(i);
            if (!loader || !loader.item) continue;
            if (loader.kind === "notes") all.push(...loader.item.stickies());
            else all.push(loader.item);
        }
        return all;
    }
    function flushAll() {
        for (const item of cardItems()) if (item.flush) item.flush();
    }
    function refreshCards() {
        for (const item of cardItems()) if (item.refresh) item.refresh();
    }
    onShownChanged: {
        scheduleDock();
        settleChecks = shown ? settleChecksPerOpening : 0;
        if (shown) settleTimer.restart(); else settleTimer.stop();
        if (!shown) { flushAll(); return; }
        // Shown again while a shelf drag never reported its end: forget it.
        dragOut = false;
        // Coming back: notes may have been edited elsewhere.
        bridge.refreshNotes(function() { dashboard.refreshCards(); });
    }
    // The card currently showing a note, if any.
    function cardShowing(note) {
        return cardItems().find(item => item.noteName === note) || null;
    }
    function cardInSlot(slot) {
        return cardItems().find(item => item.recentCard && item.slot === slot) || null;
    }
    function focusCard(card) {
        if (!card) return;
        const editor = card.editorItem();
        if (editor) editor.forceActiveFocus();
    }
    // Ask the service for a change of cards, then show the new cards. Unsaved text
    // is sent first (requests are answered in order).
    function cardsRequest(method, parameters, done) {
        if (!bridge.ready) return;
        flushAll();
        bridge.request(method, parameters, function(reply) {
            if (!reply.ok) { bridge.error = reply.error; return; }
            bridge.error = "";
            bridge.refreshNotes(function() { if (done) done(reply.result); });
        });
    }
    // "+": a new note at the front. The leftmost empty card, or else the leftmost
    // note that is not pinned goes to the older notes and its card is emptied.
    function addNote() {
        cardsRequest("free_card", {}, result => dashboard.focusCard(dashboard.cardInSlot(result.slot)));
    }
    function setPinned(note, pinned) {
        cardsRequest("pin_note", { note: note, pinned: pinned });
    }
    // A note's own name; "" lets it be named by its first line again.
    function setTitle(note, title) {
        cardsRequest("title_note", { note: note, title: title });
    }
    function openOlder(note) {
        if (!note) return;
        cardsRequest("open_note", { note: note }, () => dashboard.focusCard(dashboard.cardShowing(note)));
    }

    function cardFor(moduleId) {
        for (let i = 0; i < cards.count; ++i) {
            const loader = cards.itemAt(i);
            if (loader && loader.moduleId === moduleId) return loader.item;
        }
        return null;
    }
    function change(method, parameters, done) {
        if (!bridge.ready || bridge.busy) { if (done) done(false); return; }
        bridge.change(method, parameters, done);
    }

    // --- Widgets ------------------------------------------------------
    // Widgets are placed freely: dragged while editing the layout, snapping to an
    // 8-pixel grid and to the edges of nearby tiles (6 pixels apart, like the rest of
    // the layout). A spot that overlaps anything is refused and the widget goes back.
    readonly property int snapDistance: 12
    readonly property int tileGap: theme.tileGap
    readonly property var widgetSizes: ({ clock: { width: 240, height: 96 },
                                          focus_timer: { width: 320, height: 120 },
                                          now_playing: { width: 320, height: 120 },
                                          notifications: { width: 320, height: 120 },
                                          calendar: { width: 320, height: 120 } })
    function overlapsAny(moduleId, p) {
        return (bridge.dashboard.modules || []).some(m => m.id !== moduleId
            && p.x < m.placement.x + m.placement.width && m.placement.x < p.x + p.width
            && p.y < m.placement.y + m.placement.height && m.placement.y < p.y + p.height);
    }
    // The nearest of `candidates` within snapping distance of `value`, else `value`
    // on the 8-pixel grid.
    function snapValue(value, candidates) {
        let best = null;
        for (const c of candidates)
            if (Math.abs(c - value) <= snapDistance && (best === null || Math.abs(c - value) < Math.abs(best - value)))
                best = c;
        return best !== null ? best : Math.round(value / 8) * 8;
    }
    // Every value `pick` gives for each placement, as one list (this JavaScript engine
    // has no Array.prototype.flat helpers).
    function edges(placements, pick) {
        return placements.reduce((all, o) => all.concat(pick(o)), []);
    }
    function snapPlacement(moduleId, p, resizing) {
        const others = (bridge.dashboard.modules || []).filter(m => m.id !== moduleId).map(m => m.placement);
        const out = { x: p.x, y: p.y, width: p.width, height: p.height };
        if (resizing) {
            const right = snapValue(p.x + p.width, edges(others, o => [o.x - tileGap, o.x + o.width]));
            const bottom = snapValue(p.y + p.height, edges(others, o => [o.y - tileGap, o.y + o.height]));
            out.width = Math.max(80, right - p.x);
            out.height = Math.max(32, bottom - p.y);
        } else {
            out.x = Math.max(0, snapValue(p.x, edges(others, o => [o.x, o.x + o.width + tileGap,
                                                                    o.x - p.width - tileGap, o.x + o.width - p.width])));
            out.y = Math.max(0, snapValue(p.y, edges(others, o => [o.y, o.y + o.height + tileGap,
                                                                    o.y - p.height - tileGap, o.y + o.height - p.height])));
        }
        return out;
    }
    function resetDrag(tile) { tile.dx = 0; tile.dy = 0; tile.dw = 0; tile.dh = 0; }
    // While dragging: show where the widget would land.
    function dragWidget(tile, a, b, resizing) {
        const p = resizing ? { x: tile.px, y: tile.py, width: tile.pw + a, height: tile.ph + b }
                           : { x: tile.px + a, y: tile.py + b, width: tile.pw, height: tile.ph };
        const s = snapPlacement(tile.moduleId, p, resizing);
        tile.dx = s.x - tile.px; tile.dy = s.y - tile.py;
        tile.dw = s.width - tile.pw; tile.dh = s.height - tile.ph;
    }
    // Let go: save the new place, or go back if it overlaps.
    function dropWidget(tile) {
        const p = { x: tile.px + tile.dx, y: tile.py + tile.dy, width: tile.pw + tile.dw, height: tile.ph + tile.dh };
        if (tile.dx === 0 && tile.dy === 0 && tile.dw === 0 && tile.dh === 0) return;
        if (overlapsAny(tile.moduleId, p)) {
            bridge.error = "That spot overlaps something, so the widget went back. Widgets can go anywhere free.";
            resetDrag(tile);
            return;
        }
        change("place", { module: tile.moduleId, placement: p }, () => dashboard.resetDrag(tile));
    }
    // --- The layout --------------------------------------------
    // PhaseShift is laid out like the reference layout drawing (the design
    // drawing; every zone has its tile), fitted to the screen: system toggles (above a System monitor place)
    // and clipboard as narrow columns at the left with File drag transit below them; five note cards across the top;
    // To-do at the top right with the terminal below it; Mini browser and Calculator
    // under the first card; parked windows in the middle; focus timer, now playing,
    // calendar and desktop notifications along the bottom.
    // A zone whose tile was removed is `reserved`: drawn as a quiet outline, kept free. Note
    // cards keep their left-to-right order. Anything else (old single-note tiles,
    // clocks) stays where it is unless it would overlap; then it goes below the
    // screen (kept, not shown). PhaseShift applies this by itself whenever its size
    // or its set of tiles changes (`arrangeNow`), as one `arrange` change.
    // Returns {placements: [{module, placement}], reserved: [{name, rect}]}.
    property bool autoArrange: true              // tests of other things turn it off
    function overlapping(a, b) {
        return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
    }
    function referenceLayout(width, height) {
        const g = tileGap, modules = bridge.dashboard.modules || [];
        const W = Math.max(800, Math.floor(width)), H = Math.max(500, Math.floor(height));
        const placements = [], reserved = [];
        const rect = (x, y, w, h) => ({ x: Math.round(x), y: Math.round(y), width: Math.round(w), height: Math.round(h) });
        const take = kind => modules.find(m => m.kind === kind);
        const put = (m, r) => { if (m) placements.push({ module: m.id, placement: r }); };
        const zone = (name, r) => reserved.push({ name: name, rect: r });
        // Proportions measured from the reference layout drawing.
        // Left: two narrow columns, File drag transit below them. The toggles take the
        // top half of the first column; the bottom half, the same size, is kept for
        // System monitor modules.
        // The clipboard column is wider than drawn (rows need room, above all
        // on a laptop screen): at least 190 px, 9 % of the width on large screens.
        const togglesW = Math.max(120, W * 0.059), clipW = Math.max(190, W * 0.09);
        const columnsH = Math.max(200, Math.min(H * 0.83, H - 100 - g));
        const togglesH = (columnsH - g) / 2;
        // A zone whose tile was removed keeps its place as an outline.
        const putOr = (kind, name, r) => { const m = take(kind); if (m) put(m, r); else zone(name, r); };
        put(take("system_toggles"), rect(0, 0, togglesW, togglesH));
        putOr("system_monitor", "System monitor", rect(0, Math.round(togglesH) + g, togglesW, togglesH));
        put(take("clipboard"), rect(togglesW + g, 0, clipW, columnsH));
        putOr("file_shelf", "File drag transit", rect(0, columnsH + g, togglesW + g + clipW, H - columnsH - g));
        // The rest starts right after the columns (the note buttons are a hover menu on
        // each card now, and take no space).
        const left = Math.round(togglesW + g + clipW) + g;
        // Right column: To-do above the terminal; wide enough for the terminal to be
        // comfortable to work in (23 % of the screen, at least 240 px).
        const rightW = Math.max(240, W * 0.23), rightX = W - rightW;
        const cardH = Math.max(100, H * 0.177);
        const todoH = Math.max(100, H * 0.246);
        putOr("todo", "To-do", rect(rightX, 0, rightW, todoH));
        // The note cards across the top, up to the right column; old order kept. A Notes
        // tile takes the room of as many cards as it has stickies.
        // Cards already below the screen count as leftmost, so the same ones stay hidden.
        const hidden = m => m.placement.y >= H ? 0 : 1;
        const weight = m => m.kind === "notes" ? Math.max(1, ((m.settings || {}).slots || []).length) : 1;
        const allCards = modules.filter(m => m.kind === "recent_note" || m.kind === "notes")
            .sort((a, b) => hidden(a) - hidden(b) || a.placement.x - b.placement.x || a.placement.y - b.placement.y);
        const cardsW = rightX - g - left;
        // On a narrow screen only as many cards as fit at the smallest size; the
        // leftmost others go below the screen (kept; pinned notes are on the right).
        const fit = Math.max(1, Math.floor((cardsW + g) / (120 + g)));
        let cards = allCards.slice();
        while (cards.length > 1 && cards.reduce((n, m) => n + weight(m), 0) > fit) cards.shift();
        const units = Math.max(1, cards.reduce((n, m) => n + weight(m), 0));
        const cardW = (cardsW - (units - 1) * g) / units;
        let taken = 0;
        cards.forEach(m => {
            const w = weight(m);
            put(m, rect(left + taken * (cardW + g), 0, w * cardW + (w - 1) * g, cardH));
            taken += w;
        });
        // The bottom strip, from the parked windows' left edge to the right edge.
        const stripH = Math.max(100, H * 0.163), stripY = H - stripH;
        const midY = Math.round(cardH) + g, midBottom = Math.round(stripY) - g;
        // Under the first card: Mini browser above Calculator.
        const sideW = Math.max(160, W * 0.153);
        // The Calculator is a real keypad now: a little taller than drawn.
        const calcY = Math.max(midY + 100 + g, H * 0.72);
        const browser = take("mini_browser");
        if (browser) put(browser, rect(left, midY, sideW, calcY - g - midY));
        else zone("Mini browser", rect(left, midY, sideW, calcY - g - midY));
        putOr("calculator", "Calculator", rect(left, calcY, sideW, H - calcY));
        // Parked windows in the middle; the terminal below To-do, both ending above the strip.
        const parkedX = left + Math.round(sideW) + g;
        putOr("parked_windows", "Parked windows", rect(parkedX, midY, rightX - g - parkedX, midBottom - midY));
        const terminal = take("terminal");
        const termY = Math.round(todoH) + g;
        // Without the terminal its place stays free, under the To-do column.
        if (terminal) put(terminal, rect(rightX, termY, rightW, midBottom - termY));
        else zone("Terminal", rect(rightX, termY, rightW, midBottom - termY));
        // The strip's places; a place without its widget stays free. The
        // Calendar place takes the Calendar, or a clock where there is none.
        // Now playing is bigger than the others.
        // Equal places on a screen too small for that (every place at least 120 px).
        const unit = (W - parkedX - 3 * g) / 4;
        const shares = unit * 0.8 >= 120 ? [0.8, 1.35, 1.0, 0.85] : [1, 1, 1, 1];
        let stripX = parkedX;
        [["Focus timer", ["focus_timer"]], ["Now playing", ["now_playing"]], ["Calendar", ["calendar", "clock"]],
         ["Desktop notifications", ["notifications"]]].forEach((place, i) => {
            const w = i === 3 ? W - Math.round(stripX) : unit * shares[i];
            const r = rect(stripX, stripY, w, stripH);
            stripX += w + g;
            const widget = place[1].map(take).find(m => m);
            if (widget) put(widget, r);
            else zone(place[0], r);
        });
        placeLeftovers(placements, reserved, H);
        return { placements: placements, reserved: reserved };
    }
    // Tiles a layout has no place for: left where they are unless they would overlap
    // something; then below the screen (kept, not shown).
    function placeLeftovers(placements, reserved, H) {
        const g = tileGap, modules = bridge.dashboard.modules || [];
        const taken = placements.map(p => p.placement).concat(reserved.map(r => r.rect));
        let x = 0, y = H + 4 * g;
        for (const m of modules) {
            if (placements.some(p => p.module === m.id)) continue;
            if (!taken.some(t => overlapping(t, m.placement))) { taken.push(m.placement); continue; }
            let spot = { x: x, y: y, width: m.placement.width, height: m.placement.height };
            while (taken.some(t => overlapping(t, spot))) spot = Object.assign({}, spot, { y: spot.y + 4 * g });
            placements.push({ module: m.id, placement: spot });
            taken.push(spot);
            x = spot.x + spot.width + g;
            y = spot.y;
        }
    }
    // The user's own layout, made in the settings window: every tile with a
    // saved `place` goes there, fitted to this screen; no outlines for empty spots.
    // Null when there is none, or when this screen is too small for it.
    readonly property bool ownLayoutSaved: (bridge.dashboard.modules || []).some(m => m.settings && m.settings.place)
    function ownLayout(width, height) {
        const W = Math.max(800, Math.floor(width)), H = Math.max(500, Math.floor(height));
        const placed = (bridge.dashboard.modules || []).filter(m => m.settings && m.settings.place);
        if (placed.length === 0) return null;
        const placements = LayoutPlan.fit(placed, W, H, tileGap);
        if (placements === null) return null;
        placeLeftovers(placements, [], H);
        return { placements: placements, reserved: [] };
    }
    // The Workshop theme's own layout, fixed to the theme: every object where it looks best on the desk, at proportions of the
    // screen, with the theme's wider gap. The user's own layout is kept, unused, for the
    // other themes. Left: the clipboard and the calculator. Middle: the sticky notes
    // across the top, the Mini browser and the bulletin board of parked windows, then
    // the clock, the radio, the calendar and the dials. Right: the terminal's monitor
    // (about 4:3), the control panel, the inbox, and beside it the to-do list over the
    // file tray.
    function workshopLayout(width, height) {
        const g = tileGap, modules = bridge.dashboard.modules || [];
        const W = Math.max(800, Math.floor(width)), H = Math.max(500, Math.floor(height));
        const placements = [], reserved = [];
        const R = Math.round;
        // From edges, so neighbours are exactly one gap apart after rounding.
        const box = (x0, y0, x1, y1) => ({ x: R(x0), y: R(y0), width: R(x1) - R(x0), height: R(y1) - R(y0) });
        const take = kind => modules.find(m => m.kind === kind);
        const put = (m, r) => { if (m) placements.push({ module: m.id, placement: r }); };
        const putOr = (kinds, name, r) => {
            const m = kinds.map(take).find(found => found);
            if (m) put(m, r); else reserved.push({ name: name, rect: r });
        };
        const leftW = Math.max(220, W * 0.155), rightW = Math.max(300, W * 0.245);
        const rightX = W - rightW, midX = leftW + g, midEnd = rightX - g;

        // Left column: the clipboard, then the calculator.
        const clipEnd = H * 0.53;
        putOr(["clipboard"], "Clipboard", box(0, 0, leftW, clipEnd));
        putOr(["calculator"], "Calculator", box(0, clipEnd + g, leftW, H));

        // Right column: the monitor keeps about 4:3 with its bezel, then the control panel,
        // then the inbox beside the to-do list and the file tray.
        const termEnd = Math.min(H * 0.47, rightW * 0.80);
        const panelEnd = termEnd + g + Math.max(150, H * 0.22);
        putOr(["terminal"], "Terminal", box(rightX, 0, W, termEnd));
        putOr(["system_toggles"], "Control panel", box(rightX, termEnd + g, W, panelEnd));
        // The inbox a little wider than the list and tray, for two columns of letters.
        const trayEnd = rightX + (rightW - g) * 0.6;
        const todoEnd = panelEnd + g + (H - panelEnd - g) * 0.55;
        putOr(["notifications"], "Inbox", box(rightX, panelEnd + g, trayEnd, H));
        putOr(["todo"], "To-do", box(trayEnd + g, panelEnd + g, W, todoEnd));
        putOr(["file_shelf"], "File tray", box(trayEnd + g, todoEnd + g, W, H));

        // Middle: sticky notes across the top; old left-to-right order kept. A Notes tile
        // takes the room of as many notes as it has stickies.
        const notesEnd = Math.max(150, H * 0.22);
        const hidden = m => m.placement.y >= H ? 0 : 1;
        const weight = m => m.kind === "notes" ? Math.max(1, ((m.settings || {}).slots || []).length) : 1;
        let cards = modules.filter(m => m.kind === "recent_note" || m.kind === "notes")
            .sort((a, b) => hidden(a) - hidden(b) || a.placement.x - b.placement.x || a.placement.y - b.placement.y);
        const fit = Math.max(1, Math.floor((midEnd - midX + g) / (130 + g)));
        while (cards.length > 1 && cards.reduce((n, m) => n + weight(m), 0) > fit) cards.shift();
        const units = Math.max(1, cards.reduce((n, m) => n + weight(m), 0));
        const unitW = (midEnd - midX - (units - 1) * g) / units;
        let taken = 0;
        cards.forEach(m => {
            const w = weight(m), x0 = midX + taken * (unitW + g);
            put(m, box(x0, 0, x0 + w * unitW + (w - 1) * g, notesEnd));
            taken += w;
        });

        // The bottom row: clock, radio, calendar, dials.
        const stripY = H - Math.max(130, H * 0.20);
        const shares = [0.85, 1.35, 0.9, 1.0];
        const total = shares.reduce((a, b) => a + b, 0);
        const stripW = midEnd - midX - 3 * g;
        let x0 = midX;
        [[["focus_timer"], "Clock"], [["now_playing"], "Radio"], [["calendar", "clock"], "Calendar"],
         [["system_monitor"], "Dials"]].forEach((place, i) => {
            const x1 = i === 3 ? midEnd : x0 + stripW * shares[i] / total;
            putOr(place[0], place[1], box(x0, stripY, x1, H));
            x0 = x1 + g;
        });

        // Between them: the Mini browser and the bulletin board.
        const browserEnd = midX + Math.max(260, (midEnd - midX) * 0.34);
        putOr(["mini_browser"], "Mini browser", box(midX, notesEnd + g, browserEnd, stripY - g));
        putOr(["parked_windows"], "Bulletin board", box(browserEnd + g, notesEnd + g, midEnd, stripY - g));
        placeLeftovers(placements, reserved, H);
        return { placements: placements, reserved: reserved };
    }
    // The layout in use: the Workshop theme's own; else the user's own, else the reference.
    readonly property var reference: theme.workshop ? workshopLayout(viewport.width, viewport.height)
                                     : ownLayout(viewport.width, viewport.height)
                                       || referenceLayout(viewport.width, viewport.height)
    // What the settings window shows and edits: PhaseShift's size and where each tile
    // on screen goes.
    readonly property var layoutInfo: {
        const W = Math.max(800, Math.floor(viewport.width)), H = Math.max(500, Math.floor(viewport.height));
        const wanted = {};
        for (const p of reference.placements) wanted[p.module] = p.placement;
        const tiles = [], waiting = [];
        for (const m of bridge.dashboard.modules || []) {
            const p = wanted[m.id] || m.placement;
            const item = { id: m.id, kind: m.kind, x: p.x, y: p.y, width: p.width, height: p.height };
            if (m.kind === "notes") item.count = ((m.settings || {}).slots || []).length;
            (p.x + p.width <= W && p.y + p.height <= H ? tiles : waiting).push(item);
        }
        // `fixed`: the theme places everything itself, so there is nothing to arrange.
        return { width: W, height: H, gap: tileGap, own: ownLayoutSaved, fixed: theme.workshop, waiting: waiting,
                 tiles: LayoutPlan.withLimits(LayoutPlan.valid(tiles, W, H, tileGap) ? tiles
                                              : LayoutPlan.tidy(tiles, W, H, tileGap) || tiles) };
    }
    property int arrangeFailures: 0
    function arrangeNow() {
        if (!autoArrange || editing || !bridge.ready || viewport.width < 400 || viewport.height < 300) return;
        if (bridge.busy) { arrangeTimer.restart(); return; }
        const current = {};
        for (const m of bridge.dashboard.modules || []) current[m.id] = m.placement;
        const same = (a, b) => a && a.x === b.x && a.y === b.y && a.width === b.width && a.height === b.height;
        const moves = reference.placements.filter(p => !same(current[p.module], p.placement));
        if (moves.length === 0) { arrangeFailures = 0; return; }
        change("arrange", { placements: moves }, ok => {
            if (ok) dashboard.arrangeFailures = 0;
            else if (++dashboard.arrangeFailures < 3) arrangeTimer.restart();
        });
    }
    Timer { id: arrangeTimer; interval: 300; onTriggered: dashboard.arrangeNow() }
    onReferenceChanged: arrangeTimer.restart()
    onAutoArrangeChanged: arrangeTimer.restart()

    // The first free spot for a new widget, from the top left, left to right, keeping
    // the usual gap from its neighbours.
    function freeSpot(width, height) {
        const across = Math.max(width, dashboard.width - gutter - 32);
        for (let y = 0; y < 8000; y += 16)
            for (let x = 0; x + width <= across; x += 16)
                if (!overlapsAny("", { x: x - tileGap, y: y - tileGap, width: width + 2 * tileGap,
                                       height: height + 2 * tileGap })) return { x: x, y: y };
        return { x: 0, y: 8000 };
    }
    function addWidget(kind) {
        const size = widgetSizes[kind];
        const spot = freeSpot(size.width, size.height);
        change("add_module", { kind: kind, placement: { x: spot.x, y: spot.y, width: size.width, height: size.height } });
    }
    function removeTile(moduleId) {
        const card = cardFor(moduleId);
        if (card && (card.dirty || card.saving)) {
            if (card.flush) card.flush();
            bridge.error = "Saving this note first; remove the card again in a moment. The note itself is always kept.";
            return;
        }
        change("remove", { module: moduleId });
    }
    // Notes on no card or tile right now (the older notes), most recently used first.
    readonly property var olderNotes: {
        const onCards = {};
        for (const module of bridge.dashboard.modules) onCards[noteNameOf(module)] = true;
        for (const slot in arrangement) onCards[arrangement[slot]] = true;
        return bridge.notes.filter(note => !onCards[note.name]);
    }
    readonly property var notesOffDashboard: olderNotes.map(note => note.name)
    // Nothing sits left of the cards any more (the note buttons are a hover menu
    // on each card); kept so positions read the same.
    readonly property int gutter: 0
    function shortDate(seconds) {
        return seconds ? new Date(seconds * 1000).toLocaleString(Qt.locale(), Locale.ShortFormat) : "";
    }

    // PhaseShift is one fixed screen, like a desktop: nothing scrolls, and
    // there are no development buttons.
    Item {
        id: viewport
        anchors.fill: parent
        clip: true
        ThemedPopup {
            id: olderPopup
            objectName: "olderPopup"
            theme: dashboard.theme
            // Opened from a note card's hover menu, just below that card.
            property var atCard: null
            x: atCard ? Math.min(atCard.mapToItem(viewport, 0, 0).x, viewport.width - width) : 0
            y: atCard ? atCard.mapToItem(viewport, 0, atCard.height).y + 4 : 0
            width: 360
            height: Math.min(420, olderList.contentHeight + topPadding + bottomPadding)
            padding: 6
            ListView {
                id: olderList
                anchors.fill: parent
                clip: true
                model: dashboard.olderNotes
                boundsBehavior: Flickable.StopAtBounds
                delegate: ItemDelegate {
                    required property var modelData
                    objectName: "olderNote"
                    width: ListView.view.width
                    text: (modelData.title || modelData.preview || "Empty note") + "\n" + dashboard.shortDate(modelData.modified)
                    Accessible.name: "Bring back: " + (modelData.title || modelData.preview || "empty note")
                    onClicked: { olderPopup.close(); dashboard.openOlder(modelData.name); }
                }
            }
        }
        // Zones of the reference not built yet: quiet outlines, kept free.
        Repeater {
            model: dashboard.reference.reserved
            Item {
                id: zoneItem
                required property var modelData
                objectName: "reservedZone"
                property string zone: modelData.name
                x: dashboard.gutter + modelData.rect.x
                y: modelData.rect.y
                width: modelData.rect.width
                height: modelData.rect.height
                // See-through like the rest of PhaseShift's background; only the dashed
                // outline and the name are drawn.
                Shape {
                    anchors.fill: parent
                    opacity: 0.8
                    ShapePath {
                        strokeColor: dashboard.theme.outlineVariant
                        strokeWidth: 1.5
                        strokeStyle: ShapePath.DashLine
                        dashPattern: [6, 4]
                        fillColor: "transparent"
                        startX: 1; startY: 1
                        PathLine { x: zoneItem.width - 1; y: 1 }
                        PathLine { x: zoneItem.width - 1; y: zoneItem.height - 1 }
                        PathLine { x: 1; y: zoneItem.height - 1 }
                        PathLine { x: 1; y: 1 }
                    }
                }
                // On a small backing, so the name stays readable over any wallpaper.
                Label {
                    anchors.centerIn: parent
                    text: zoneItem.zone
                    color: dashboard.theme.mutedText
                    leftPadding: 10; rightPadding: 10; topPadding: 4; bottomPadding: 4
                    background: Rectangle {
                        radius: height / 2
                        color: Qt.alpha(dashboard.theme.surfaceContainer, 0.85)
                    }
                }
            }
        }
        Item {
            id: canvas
            x: dashboard.gutter
            Repeater {
                id: cards
                model: tiles
                Loader {
                    id: tile
                    objectName: "tile_" + kind      // for inspection (the host check)
                    required property string moduleId
                    required property string kind
                    required property string noteName
                    required property int slot
                    required property string slotList
                    required property string optionsJson
                    readonly property var options: JSON.parse(optionsJson)
                    required property int px
                    required property int py
                    required property int pw
                    required property int ph
                    // Offsets while a widget is being dragged or resized.
                    property real dx: 0
                    property real dy: 0
                    property real dw: 0
                    property real dh: 0
                    x: px + dx; y: py + dy; width: pw + dw; height: ph + dh
                    z: dx !== 0 || dy !== 0 || dw !== 0 || dh !== 0 ? 10 : 0
                    // Pointer over this tile: PhaseShift highlights it.
                    HoverHandler {
                        onHoveredChanged: {
                            if (hovered) dashboard.hoveredTile = tile;
                            else if (dashboard.hoveredTile === tile) dashboard.hoveredTile = null;
                        }
                    }
                    sourceComponent: kind === "note" ? noteComponent
                                   : kind === "recent_note" ? recentComponent
                                   : kind === "notes" ? notesComponent
                                   : kind === "parked_windows" ? parkedComponent
                                   : kind === "clipboard" ? clipboardComponent
                                   : kind === "clock" ? clockComponent
                                   : kind === "focus_timer" ? focusTimerComponent
                                   : kind === "now_playing" ? nowPlayingComponent
                                   : kind === "system_toggles" && dashboard.system ? togglesComponent
                                   : kind === "terminal" ? terminalComponent
                                   : kind === "mini_browser" ? browserComponent
                                   : kind === "system_monitor" && dashboard.stats ? monitorComponent
                                   : kind === "calculator" ? calculatorComponent
                                   : kind === "todo" ? todoComponent
                                   : kind === "file_shelf" ? shelfComponent
                                   : kind === "notifications" ? notificationsComponent
                                   : kind === "calendar" ? calendarComponent
                                   : unavailable
                    Component {
                        id: noteComponent
                        NoteCard {
                            theme: dashboard.theme
                            noteName: tile.noteName
                            modified: { const info = dashboard.noteInfo(activeName); return info && info.modified ? info.modified : 0; }
                            givenTitle: { const info = dashboard.noteInfo(activeName); return info && info.title ? info.title : ""; }
                            onTitleRequested: title => dashboard.setTitle(activeName, title)
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            bridge: dashboard.bridge
                            editing: dashboard.editing
                            onSourceRequested: dashboard.sourceRequested("ui/NoteCard.qml")
                            onRemoveRequested: dashboard.removeTile(tile.moduleId)
                            onPlacementRequested: placement => dashboard.change("place", { module: tile.moduleId, placement: placement })
                        }
                    }
                    Component {
                        id: recentComponent
                        NoteCard {
                            id: recentCardItem
                            theme: dashboard.theme
                            noteName: dashboard.arrangement[tile.slot] || ""
                            recentCard: true
                            slot: tile.slot
                            pinned: activeName !== "" && dashboard.bridge.pinnedNotes.indexOf(activeName) >= 0
                            modified: { const info = dashboard.noteInfo(activeName); return info && info.modified ? info.modified : 0; }
                            givenTitle: { const info = dashboard.noteInfo(activeName); return info && info.title ? info.title : ""; }
                            onTitleRequested: title => dashboard.setTitle(activeName, title)
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            bridge: dashboard.bridge
                            editing: dashboard.editing
                            onSourceRequested: dashboard.sourceRequested("ui/NoteCard.qml")
                            onRemoveRequested: dashboard.removeTile(tile.moduleId)
                            onPlacementRequested: placement => dashboard.change("place", { module: tile.moduleId, placement: placement })
                            onPinRequested: pinned => dashboard.setPinned(activeName, pinned)
                            olderCount: dashboard.olderNotes.length
                            onNewNoteRequested: dashboard.addNote()
                            onOlderNotesRequested: { olderPopup.atCard = recentCardItem; olderPopup.open(); }
                            onSavedNote: dashboard.bridge.refreshNotes()
                        }
                    }
                    // The Notes collection: its stickies side by side, or
                    // in rows when the tile is tall, each a note card in the same order as
                    // the others (pinned notes on the right, new ones on the left).
                    Component {
                        id: notesComponent
                        Item {
                            id: collection
                            objectName: "notesCollection"
                            readonly property var slots: tile.slotList === "" ? [] : tile.slotList.split(",").map(Number)
                            readonly property var grid: LayoutPlan.stickyGrid(slots.length, width, height, LayoutPlan.stickyGap)
                            function stickies() {
                                const all = [];
                                for (let i = 0; i < stickyRepeater.count; ++i)
                                    if (stickyRepeater.itemAt(i)) all.push(stickyRepeater.itemAt(i));
                                return all;
                            }
                            Repeater {
                                id: stickyRepeater
                                model: collection.slots
                                NoteCard {
                                    id: sticky
                                    required property int index
                                    required property int modelData
                                    objectName: "sticky_" + index
                                    x: (index % collection.grid.columns) * (collection.grid.width + LayoutPlan.stickyGap)
                                    y: Math.floor(index / collection.grid.columns) * (collection.grid.height + LayoutPlan.stickyGap)
                                    width: collection.grid.width
                                    height: collection.grid.height
                                    theme: dashboard.theme
                                    noteName: dashboard.arrangement[modelData] || ""
                                    recentCard: true
                                    slot: modelData
                                    pinned: activeName !== "" && dashboard.bridge.pinnedNotes.indexOf(activeName) >= 0
                                    modified: { const info = dashboard.noteInfo(activeName); return info && info.modified ? info.modified : 0; }
                                    givenTitle: { const info = dashboard.noteInfo(activeName); return info && info.title ? info.title : ""; }
                                    onTitleRequested: title => dashboard.setTitle(activeName, title)
                                    placement: ({ x: tile.px + x, y: tile.py + y, width: width, height: height })
                                    bridge: dashboard.bridge
                                    editing: false
                                    onSourceRequested: dashboard.sourceRequested("ui/NoteCard.qml")
                                    onPinRequested: pinned => dashboard.setPinned(activeName, pinned)
                                    olderCount: dashboard.olderNotes.length
                                    onNewNoteRequested: dashboard.addNote()
                                    onOlderNotesRequested: { olderPopup.atCard = sticky; olderPopup.open(); }
                                    onSavedNote: dashboard.bridge.refreshNotes()
                                }
                            }
                        }
                    }
                    Component {
                        id: parkedComponent
                        ParkedWindows {
                            theme: dashboard.theme
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            bridge: dashboard.bridge
                            editing: dashboard.editing
                            appInfo: dashboard.appInfo
                            borrowBusy: dashboard.borrowBusy
                            onBorrowRequested: (window, then) => dashboard.borrowWindow(window, then)
                            onSourceRequested: dashboard.sourceRequested("ui/ParkedWindows.qml")
                            onPlacementRequested: placement => dashboard.change("place", { module: tile.moduleId, placement: placement })
                        }
                    }
                    Component {
                        id: clipboardComponent
                        ClipboardHistory {
                            theme: dashboard.theme
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            bridge: dashboard.bridge
                            appInfo: dashboard.appInfo
                            siteIcons: dashboard.siteIcons
                            editing: dashboard.editing
                            onSourceRequested: dashboard.sourceRequested("ui/ClipboardHistory.qml")
                            onRemoveRequested: dashboard.removeTile(tile.moduleId)
                            onPlacementRequested: placement => dashboard.change("place", { module: tile.moduleId, placement: placement })
                        }
                    }
                    Component {
                        id: clockComponent
                        ClockWidget {
                            theme: dashboard.theme
                            options: tile.options
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            editing: dashboard.editing
                            onDragBy: (dx, dy) => dashboard.dragWidget(tile, dx, dy, false)
                            onResizeBy: (dw, dh) => dashboard.dragWidget(tile, dw, dh, true)
                            onReleased: dashboard.dropWidget(tile)
                            onRemoveRequested: dashboard.change("remove", { module: tile.moduleId })
                        }
                    }
                    Component {
                        id: focusTimerComponent
                        FocusTimer {
                            theme: dashboard.theme
                            options: tile.options
                            bridge: dashboard.bridge
                            moduleId: tile.moduleId
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            editing: dashboard.editing
                            onFinished: (title, body) => dashboard.notify(title, body)
                            onDragBy: (dx, dy) => dashboard.dragWidget(tile, dx, dy, false)
                            onResizeBy: (dw, dh) => dashboard.dragWidget(tile, dw, dh, true)
                            onReleased: dashboard.dropWidget(tile)
                            onRemoveRequested: dashboard.change("remove", { module: tile.moduleId })
                        }
                    }
                    Component {
                        id: nowPlayingComponent
                        NowPlaying {
                            theme: dashboard.theme
                            media: dashboard.media
                            spectrum: dashboard.spectrum
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            editing: dashboard.editing
                            onDragBy: (dx, dy) => dashboard.dragWidget(tile, dx, dy, false)
                            onResizeBy: (dw, dh) => dashboard.dragWidget(tile, dw, dh, true)
                            onReleased: dashboard.dropWidget(tile)
                            onRemoveRequested: dashboard.change("remove", { module: tile.moduleId })
                        }
                    }
                    Component {
                        id: togglesComponent
                        SystemToggles {
                            theme: dashboard.theme
                            options: tile.options
                            system: dashboard.system
                            dnd: dashboard.dnd
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            editing: dashboard.editing
                            onSourceRequested: dashboard.sourceRequested("ui/SystemToggles.qml")
                            onRemoveRequested: dashboard.removeTile(tile.moduleId)
                            onPlacementRequested: placement => dashboard.change("place", { module: tile.moduleId, placement: placement })
                        }
                    }
                    Component {
                        id: terminalComponent
                        TerminalArea {
                            theme: dashboard.theme
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            editing: dashboard.editing
                            docked: dashboard.holeActive
                            canOpen: dashboard.holeRect !== null && dashboard.terminalWindow === null
                            message: canOpen ? "The terminal was closed. It opens again the next time PhaseShift shows."
                                             : dashboard.terminalMessage
                            onOpenRequested: dashboard.dockTerminal(true)
                            onSourceRequested: dashboard.sourceRequested("ui/TerminalArea.qml")
                            onRemoveRequested: dashboard.removeTile(tile.moduleId)
                            onPlacementRequested: placement => dashboard.change("place", { module: tile.moduleId, placement: placement })
                        }
                    }
                    Component {
                        id: browserComponent
                        MiniBrowser {
                            theme: dashboard.theme
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            editing: dashboard.editing
                            docked: dashboard.browserActive
                            status: dashboard.bridge.browser
                            altHeld: dashboard.altHeld
                            pointerOnPhaseShift: dashboard.pointerOnPhaseShift
                            canOpen: dashboard.browserRect !== null && dashboard.browserWindow === null
                                     && !dashboard.bridge.browser.running
                            message: canOpen ? "The browser was closed. It opens again the next time PhaseShift shows."
                                             : dashboard.browserMessage
                            onBarOpenChanged: dashboard.setBrowserBar(barOpen)
                            onGo: address => dashboard.browserRequest("browser_go", { address: address })
                            onBack: dashboard.browserRequest("browser_back")
                            onForward: dashboard.browserRequest("browser_forward")
                            onReload: dashboard.browserRequest("browser_reload")
                            onOpenRequested: dashboard.dockBrowser(true)
                            onSourceRequested: dashboard.sourceRequested("ui/MiniBrowser.qml")
                            onRemoveRequested: dashboard.removeTile(tile.moduleId)
                            onPlacementRequested: placement => dashboard.change("place", { module: tile.moduleId, placement: placement })
                        }
                    }
                    Component {
                        id: monitorComponent
                        SystemMonitor {
                            theme: dashboard.theme
                            options: tile.options
                            stats: dashboard.stats
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            editing: dashboard.editing
                            onSourceRequested: dashboard.sourceRequested("ui/SystemMonitor.qml")
                            onRemoveRequested: dashboard.removeTile(tile.moduleId)
                            onPlacementRequested: placement => dashboard.change("place", { module: tile.moduleId, placement: placement })
                        }
                    }
                    Component {
                        id: calculatorComponent
                        Calculator {
                            theme: dashboard.theme
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            editing: dashboard.editing
                            onSourceRequested: dashboard.sourceRequested("ui/Calculator.qml")
                            onRemoveRequested: dashboard.removeTile(tile.moduleId)
                            onPlacementRequested: placement => dashboard.change("place", { module: tile.moduleId, placement: placement })
                        }
                    }
                    Component {
                        id: todoComponent
                        TodoList {
                            theme: dashboard.theme
                            bridge: dashboard.bridge
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            editing: dashboard.editing
                            onSourceRequested: dashboard.sourceRequested("ui/TodoList.qml")
                            onRemoveRequested: dashboard.removeTile(tile.moduleId)
                            onPlacementRequested: placement => dashboard.change("place", { module: tile.moduleId, placement: placement })
                        }
                    }
                    Component {
                        id: shelfComponent
                        FileShelf {
                            theme: dashboard.theme
                            bridge: dashboard.bridge
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            editing: dashboard.editing
                            onDragOut: (active, dropped) => dashboard.shelfDrag(active, dropped)
                            onSourceRequested: dashboard.sourceRequested("ui/FileShelf.qml")
                            onRemoveRequested: dashboard.removeTile(tile.moduleId)
                            onPlacementRequested: placement => dashboard.change("place", { module: tile.moduleId, placement: placement })
                        }
                    }
                    Component {
                        id: notificationsComponent
                        Notifications {
                            theme: dashboard.theme
                            bridge: dashboard.bridge
                            dnd: dashboard.dnd
                            iconResolver: dashboard.iconSource
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            editing: dashboard.editing
                            onDragBy: (dx, dy) => dashboard.dragWidget(tile, dx, dy, false)
                            onResizeBy: (dw, dh) => dashboard.dragWidget(tile, dw, dh, true)
                            onReleased: dashboard.dropWidget(tile)
                            onRemoveRequested: dashboard.change("remove", { module: tile.moduleId })
                        }
                    }
                    Component {
                        id: calendarComponent
                        CalendarWidget {
                            theme: dashboard.theme
                            bridge: dashboard.bridge
                            placement: ({ x: tile.px, y: tile.py, width: tile.pw, height: tile.ph })
                            editing: dashboard.editing
                            onDragBy: (dx, dy) => dashboard.dragWidget(tile, dx, dy, false)
                            onResizeBy: (dw, dh) => dashboard.dragWidget(tile, dw, dh, true)
                            onReleased: dashboard.dropWidget(tile)
                            onRemoveRequested: dashboard.change("remove", { module: tile.moduleId })
                        }
                    }
                    Component { id: unavailable; Label { text: "Unavailable module: " + tile.kind; wrapMode: Text.Wrap } }
                }
            }
        }
    }
    // A problem, only while there is one (no status line otherwise).
    Label {
        objectName: "problemMessage"
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 8
        width: Math.min(implicitWidth, parent.width - 32)
        visible: text !== ""
        text: dashboard.bridge.error || ""
        wrapMode: Text.Wrap
        padding: 8
        background: Rectangle { color: dashboard.theme.surfaceContainerHigh; radius: dashboard.theme.controlRadius
                                border.color: dashboard.theme.error; border.width: 1 }
        color: dashboard.theme.text
    }
}

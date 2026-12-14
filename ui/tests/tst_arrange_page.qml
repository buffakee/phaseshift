import QtQuick
import QtTest
import ".."
import "../LayoutPlan.js" as LayoutPlan

// The user's own layout: LayoutPlan.js's geometry, and the settings window's
// Arrange page driven with the pointer. The service here is a pretend one that applies
// changes the way the real one does.
TestCase {
    id: test
    name: "ArrangePage"
    width: 1000; height: 760
    visible: true
    when: windowShown

    QtObject {
        id: backend
        property bool ready: true
        property bool busy: false
        property string error: ""
        property var notes: []
        property var pinnedNotes: []
        property var cards: ({})
        property var dashboard: ({ revision: 0, modules: [] })
        property var capabilities: ({ backend: "none", retrieve: false })
        property var desktop: ({ connected: false, parked: [] })
        property var clipboard: ({ enabled: false, items: [] })
        property var changes: []
        function refreshNotes(done) { if (done) done(true); }
        property var requests: []
        function request(method, p, callback) {
            requests.push(method);
            if (method === "recover_all") { desktop = { connected: true, parked: [] }; callback({ ok: true, result: {} }); return; }
            callback({ ok: false, error: "unexpected " + method });
        }
        function change(method, p, done) {
            changes.push({ method: method, params: p });
            const next = JSON.parse(JSON.stringify(dashboard));
            if (method === "arrange")
                for (const moved of p.placements) {
                    const m = next.modules.find(m => m.id === moved.module);
                    m.placement = moved.placement;
                    if (moved.place) m.settings.place = moved.place;
                }
            if (method === "reset_layout") for (const m of next.modules) delete m.settings.place;
            if (method === "remove") next.modules = next.modules.filter(m => m.id !== p.module);
            if (method === "add_module") {
                const settings = p.place ? { place: p.place } : {};
                if (p.kind === "notes") settings.slots = Array.from({ length: p.count || 3 }, (_, i) => 20 + i);
                next.modules.push({ id: "new" + next.revision, kind: p.kind, placement: p.placement, settings: settings });
            }
            if (method === "set_options") {
                const m = next.modules.find(m => m.id === p.module);
                if (Object.keys(p.options).length === 0) delete m.settings.options;
                else m.settings.options = p.options;
            }
            if (method === "set_notes_count") {
                const m = next.modules.find(m => m.id === p.module);
                const slots = m.settings.slots.slice(0, p.count);
                while (slots.length < p.count) slots.push(Math.max(...slots) + 1);
                m.settings.slots = slots;
            }
            next.revision += 1;
            dashboard = next;
            if (done) done(true);
        }
    }
    Component { id: dashboardFactory; Dashboard { width: 1440; height: 920; bridge: backend; shown: true; visible: false } }
    Component { id: pageFactory; ArrangePage { width: 980; height: 740; bridge: backend } }

    readonly property var kinds: ["parked_windows", "clipboard", "system_toggles", "terminal", "focus_timer", "now_playing",
        "mini_browser", "system_monitor", "calculator", "todo", "file_shelf", "notifications", "calendar"]
    function init() {
        const modules = kinds.map((kind, i) => ({ id: kind, kind: kind, settings: {},
            placement: { x: i * 500, y: 3000, width: 400, height: 400 } }));
        for (let i = 0; i < 5; ++i)
            modules.push({ id: "card" + i, kind: "recent_note", settings: { slot: i },
                           placement: { x: i * 260, y: 2000, width: 240, height: 280 } });
        backend.changes = [];
        backend.requests = [];
        backend.desktop = { connected: false, parked: [] };
        backend.error = "";
        backend.busy = false;
        backend.dashboard = { revision: 1, schema_version: 1, modules: modules };
    }
    function open() {
        const d = createTemporaryObject(dashboardFactory, test);
        tryVerify(() => backend.changes.length === 1, 3000);      // fitted itself to its size
        const p = createTemporaryObject(pageFactory, test, { info: Qt.binding(() => d.layoutInfo) });
        compare(d.layoutInfo.tiles.length, kinds.length + 5);
        waitForRendering(p);
        return { d: d, p: p };
    }
    function rect(tiles, id) { const t = tiles.find(t => t.id === id); return [t.x, t.y, t.width, t.height]; }
    function checkValid(info) { verify(LayoutPlan.valid(info.tiles, info.width, info.height, info.gap)); }
    // Drag with the pointer, by PhaseShift pixels.
    function drag(p, item, dx, dy, modifiers) {
        const s = findChild(p, "arrangeMap").scaling, x = item.width / 2, y = item.height / 2;
        const from = item.mapToItem(p, x, y), held = modifiers || Qt.NoModifier;
        mousePress(p, from.x, from.y, Qt.LeftButton, held);
        for (let i = 1; i <= 4; ++i) mouseMove(p, from.x + dx * s * i / 4, from.y + dy * s * i / 4, -1, Qt.LeftButton, held);
        mouseRelease(p, from.x + dx * s, from.y + dy * s, Qt.LeftButton, held);
    }

    // --- Geometry ---------------------------------------------------------------------
    function test_places_come_back_to_the_same_pixels_and_fit_other_screens() {
        const o = open(), info = o.d.layoutInfo;
        const placed = info.tiles.map(t => ({ id: t.id, kind: t.kind,
            settings: { place: LayoutPlan.toPlace(t, info.width, info.height, info.gap) } }));
        for (const p of LayoutPlan.fit(placed, info.width, info.height, info.gap))
            compare([p.placement.x, p.placement.y, p.placement.width, p.placement.height], rect(info.tiles, p.module), p.module);
        // Other screens: no overlap, nothing under its smallest size, also where plain
        // scaling would make the narrow columns too narrow.
        for (const size of [[2544, 1376], [1904, 1016], [1262, 726], [1024, 700]]) {
            const at = LayoutPlan.fit(placed, size[0], size[1], info.gap);
            verify(at !== null, size);
            // The smallest screen goes below the usable sizes, down to what the service takes.
            const kindOf = p => placed.find(m => m.id === p.module).kind;
            verify(LayoutPlan.valid(at.map(p => Object.assign({ id: p.module, kind: kindOf(p),
                least: size[0] > 1100 ? LayoutPlan.usableSize(kindOf(p)) : LayoutPlan.minSize(kindOf(p)) }, p.placement)),
                size[0], size[1], info.gap), size);
        }
        // And from a large screen down to the laptop.
        const big = LayoutPlan.fit(placed, 2544, 1376, info.gap).map(p => ({ id: p.module,
            kind: placed.find(m => m.id === p.module).kind,
            settings: { place: LayoutPlan.toPlace(p.placement, 2544, 1376, info.gap) } }));
        verify(LayoutPlan.fit(big, 1440, 920, info.gap) !== null);
        compare(LayoutPlan.fit(placed, 500, 400, info.gap), null, "too small says so");
    }
    function test_with_shift_resizing_takes_the_neighbours_along_and_stops_at_their_smallest() {
        const a = { id: "a", kind: "todo", x: 0, y: 0, width: 497, height: 1000 };
        const b = { id: "b", kind: "clipboard", x: 503, y: 0, width: 497, height: 497 };
        const c = { id: "c", kind: "terminal", x: 503, y: 503, width: 497, height: 497 };
        let t = LayoutPlan.resize([a, b, c], "a", "right", 100, 1000, 1000, 6, 0, true).tiles;
        compare(rect(t, "a"), [0, 0, 597, 1000]);
        compare(rect(t, "b"), [603, 0, 397, 497]);
        compare(rect(t, "c"), [603, 503, 397, 497]);
        const far = LayoutPlan.resize([a, b, c], "b", "left", 5000, 1000, 1000, 6, 0, true);   // as far as it goes
        t = far.tiles;
        compare(far.limit, "c", "the terminal has the larger smallest size (190)");
        compare(rect(t, "b"), [810, 0, 190, 497]);
        compare(rect(t, "c")[0], 810);
        compare(rect(t, "a")[2], 804);
        // An edge at the screen's side leaves free space behind.
        t = LayoutPlan.resize([a, b, c], "b", "right", -200, 1000, 1000, 6, 0, true).tiles;
        compare(rect(t, "b"), [503, 0, 297, 497]);
        compare(rect(t, "c"), [503, 503, 497, 497]);
        const spot = LayoutPlan.freeSpot(t, "clock", 1000, 1000, 6);
        compare([spot.x, spot.width], [806, 194]);
        compare(LayoutPlan.freeSpot([a, b, c], "clock", 1000, 1000, 6), null);
    }

    // Without Shift an edge moves only its own tile, leaving empty space, and stops
    // at the next tile, the screen's edge or the tile's smallest size.
    function test_an_edge_alone_leaves_empty_space_and_stops_at_neighbours() {
        const a = { id: "a", kind: "todo", x: 0, y: 0, width: 497, height: 1000 };
        const b = { id: "b", kind: "clipboard", x: 503, y: 0, width: 497, height: 497 };
        const c = { id: "c", kind: "terminal", x: 503, y: 503, width: 497, height: 497 };
        // Smaller: the neighbours stay; empty space opens.
        let r = LayoutPlan.resize([a, b, c], "a", "right", -200, 1000, 1000, 6, 0);
        compare(rect(r.tiles, "a"), [0, 0, 297, 1000]);
        compare(rect(r.tiles, "b"), [503, 0, 497, 497]);
        compare(r.limit, "");
        verify(LayoutPlan.valid(r.tiles, 1000, 1000, 6));
        // Bigger again: stops a gap before the clipboard and the terminal.
        r = LayoutPlan.resize(r.tiles, "a", "right", 900, 1000, 1000, 6, 0);
        compare(rect(r.tiles, "a"), [0, 0, 497, 1000]);
        // Its top edge down, as far as it goes: its smallest height (150), marked.
        r = LayoutPlan.resize([a, b, c], "a", "top", 5000, 1000, 1000, 6, 0);
        compare(rect(r.tiles, "a"), [0, 850, 497, 150]);
        compare(r.limit, "a");
        // The clipboard's left edge leftwards: blocked by the To-do at once.
        r = LayoutPlan.resize([a, b, c], "b", "left", -100, 1000, 1000, 6, 0);
        compare(rect(r.tiles, "b"), [503, 0, 497, 497]);
        // Snapping: an edge near another tile's edge lines up with it.
        const d = { id: "d", kind: "clock", x: 0, y: 0, width: 300, height: 100 };
        const e = { id: "e", kind: "clock", x: 0, y: 200, width: 500, height: 100 };
        r = LayoutPlan.resize([d, e], "d", "right", 195, 1000, 1000, 6, 8);
        compare(rect(r.tiles, "d")[2], 500, "lined up with the tile below");
    }
    function test_a_tile_dropped_in_a_smaller_space_shrinks_to_fit() {
        // An empty column 288 px wide between the To-do and the clipboard; the Calculator
        // (300 wide) is dragged from under the clipboard to the top of that column.
        const a = { id: "a", kind: "todo", x: 0, y: 0, width: 400, height: 1000 };
        const b = { id: "b", kind: "clipboard", x: 700, y: 0, width: 300, height: 500 };
        const m = { id: "m", kind: "calculator", x: 700, y: 506, width: 300, height: 494 };
        let r = LayoutPlan.drop([a, b, m], "m", 406, 0, 556, 247, 1000, 1000, 6, 0);
        compare(r.what, "moved");
        verify(r.shrunk);
        compare(rect(r.tiles, "m"), [406, 0, 288, 494]);
        verify(LayoutPlan.valid(r.tiles, 1000, 1000, 6));
        // A column narrower than its smallest width (160): it does not go there.
        const b2 = { id: "b", kind: "clipboard", x: 506, y: 0, width: 494, height: 500 };
        const m2 = { id: "m", kind: "calculator", x: 506, y: 506, width: 494, height: 494 };
        compare(LayoutPlan.drop([a, b2, m2], "m", 406, 0, 450, 247, 1000, 1000, 6, 0), null);
    }

    // --- The page -----------------------------------------------------------------------
    function test_dropping_a_tile_on_another_swaps_them() {
        const o = open();
        const todo = rect(o.d.layoutInfo.tiles, "todo"), calc = rect(o.d.layoutInfo.tiles, "calculator");
        drag(o.p, findChild(o.p, "arrangeTile_todo"), calc[0] + calc[2] / 2 - todo[0] - todo[2] / 2,
             calc[1] + calc[3] / 2 - todo[1] - todo[3] / 2);
        compare(backend.changes[1].method, "arrange");
        compare(rect(o.d.layoutInfo.tiles, "todo"), calc);
        compare(rect(o.d.layoutInfo.tiles, "calculator"), todo);
        compare(o.p.message, "Swapped with Calculator.");
        verify(o.d.layoutInfo.own);
        checkValid(o.d.layoutInfo);
        wait(700);
        compare(backend.changes.length, 2, "PhaseShift leaves it alone");
        // On another screen size it is still this arrangement.
        o.d.width = 2560; o.d.height = 1400;
        tryVerify(() => backend.changes.length === 3, 3000);
        verify(rect(o.d.layoutInfo.tiles, "todo")[0] < rect(o.d.layoutInfo.tiles, "calculator")[0]);
        checkValid(o.d.layoutInfo);
    }
    function test_dragging_an_edge_resizes_undo_and_reset() {
        const o = open();
        const before = JSON.stringify(o.d.layoutInfo.tiles);
        const parked = rect(o.d.layoutInfo.tiles, "parked_windows"), term = rect(o.d.layoutInfo.tiles, "terminal");
        // On its own, the terminal's left edge cannot go left: the parked windows are there.
        drag(o.p, findChild(findChild(o.p, "arrangeTile_terminal"), "edge_left"), -40, 0);
        compare(rect(o.d.layoutInfo.tiles, "terminal"), term);
        compare(rect(o.d.layoutInfo.tiles, "parked_windows"), parked);
        // With Shift held, the parked windows' edge follows.
        // (A small step: the note cards above the To-do are near their smallest width.)
        drag(o.p, findChild(findChild(o.p, "arrangeTile_terminal"), "edge_left"), -16, 0, Qt.ShiftModifier);
        const wider = rect(o.d.layoutInfo.tiles, "terminal");
        verify(wider[2] > term[2] + 10);
        verify(rect(o.d.layoutInfo.tiles, "parked_windows")[2] < parked[2] - 10);
        compare(wider[0] + wider[2], term[0] + term[2], "its far side stays");
        checkValid(o.d.layoutInfo);
        mouseClick(findChild(o.p, "arrangeUndo"));
        compare(JSON.stringify(o.d.layoutInfo.tiles), before);
        compare(o.d.layoutInfo.own, false, "back to following Puck's layout");
        compare(findChild(o.p, "arrangeUndo").enabled, false);
        drag(o.p, findChild(findChild(o.p, "arrangeTile_terminal"), "edge_left"), -16, 0, Qt.ShiftModifier);
        mouseClick(findChild(o.p, "arrangeReset"));
        compare(JSON.stringify(o.d.layoutInfo.tiles), before);
        mouseClick(findChild(o.p, "arrangeUndo"));
        verify(o.d.layoutInfo.own, "a reset can be undone");
        compare(rect(o.d.layoutInfo.tiles, "terminal"), wider);
    }
    // Made narrower on its own, the terminal leaves empty space; nothing moves in.
    function test_an_edge_on_its_own_leaves_empty_space() {
        const o = open();
        const parked = rect(o.d.layoutInfo.tiles, "parked_windows"), term = rect(o.d.layoutInfo.tiles, "terminal");
        drag(o.p, findChild(findChild(o.p, "arrangeTile_parked_windows"), "edge_right"), -60, 0);
        const narrower = rect(o.d.layoutInfo.tiles, "parked_windows");
        verify(narrower[2] < parked[2] - 50 && narrower[0] === parked[0], narrower);
        compare(rect(o.d.layoutInfo.tiles, "terminal"), term);
        checkValid(o.d.layoutInfo);
        // The terminal grows into it, on its own, up to the parked windows.
        drag(o.p, findChild(findChild(o.p, "arrangeTile_terminal"), "edge_left"), -200, 0);
        compare(rect(o.d.layoutInfo.tiles, "terminal")[0], narrower[0] + narrower[2] + o.d.layoutInfo.gap);
        checkValid(o.d.layoutInfo);
    }
    // Each tile stops at the smallest size it still works at.
    function test_tiles_stop_at_their_smallest_usable_size() {
        const o = open();
        for (const t of o.d.layoutInfo.tiles) {          // Puck's own layout respects them on this screen
            const least = LayoutPlan.usableSize(t.kind);
            verify(t.width >= least.width && t.height >= least.height, t.kind + " " + t.width + "x" + t.height);
        }
        // The Calculator's top edge, pulled down to the bottom.
        o.p.resizeTo("calculator", ["top"], 0, 2000);
        compare(o.p.limit, "calculator");
        compare(o.p.message, "Calculator cannot be any smaller.");
        o.p.resizeDone();
        compare(o.p.limit, "");
        compare(rect(o.d.layoutInfo.tiles, "calculator")[3], LayoutPlan.usableSize("calculator").height);
        checkValid(o.d.layoutInfo);
        // The Calculator needs 220 px of height: dropped in the low strip, the others make room.
        const strip = rect(o.d.layoutInfo.tiles, "now_playing");
        o.p.selected = "calculator";
        o.p.dragTo("calculator", 0, 0, strip[0] + 5, strip[1] + 5);
        compare(o.p.dragResult.what, "swapped");
        verify(o.p.dragResult.pushed);
        o.p.dropNow();
        verify(o.p.message.indexOf("made room") > 0, o.p.message);
        verify(rect(o.d.layoutInfo.tiles, "calculator")[3] >= 220);
        checkValid(o.d.layoutInfo);
        for (const t of o.d.layoutInfo.tiles) {
            const least = LayoutPlan.usableSize(t.kind);
            verify(t.width >= least.width && t.height >= least.height, t.kind + " " + t.width + "x" + t.height);
        }
    }
    function test_remove_and_add() {
        const o = open();
        let removed = "";
        o.p.removeRequested.connect(id => { removed = id; o.d.removeTile(id); });
        // Any module may be added again, but not a second terminal or Mini browser.
        verify(findChild(o.p, "add_calculator") !== null, "a second Calculator may be added");
        compare(findChild(o.p, "add_terminal"), null, "one terminal");
        compare(findChild(o.p, "add_mini_browser"), null, "one Mini browser");
        verify(findChild(o.p, "add_notes") !== null);
        mouseClick(findChild(o.p, "arrangeTile_parked_windows"));
        verify(findChild(o.p, "arrangeRemove").enabled, "the parked windows may be removed");
        compare(findChild(o.p, "add_parked_windows"), null, "one parked-windows area");
        const calc = rect(o.d.layoutInfo.tiles, "calculator");
        // No room for anything more yet.
        mouseClick(findChild(o.p, "add_recent_note"));
        verify(o.p.message.indexOf("No free space") === 0, o.p.message);
        compare(backend.changes.length, 1);
        mouseClick(findChild(o.p, "arrangeTile_calculator"));
        mouseClick(findChild(o.p, "arrangeRemove"));
        compare(removed, "calculator");
        tryVerify(() => findChild(o.p, "add_calculator") !== null);
        o.p.add({ kind: "calculator", id: "" });
        const back = o.d.layoutInfo.tiles.find(t => t.kind === "calculator");
        compare([back.x, back.y, back.width, back.height], calc, "into the space it left");
        checkValid(o.d.layoutInfo);
    }
    // A Notes tile shows its stickies; the settings window changes how many.
    function test_a_notes_tile_holds_its_stickies_and_their_number_changes() {
        const modules = kinds.map((kind, i) => ({ id: kind, kind: kind, settings: {},
            placement: { x: i * 500, y: 3000, width: 400, height: 400 } }));
        modules.push({ id: "notes", kind: "notes", settings: { slots: [0, 1, 2, 3, 4] },
                       placement: { x: 0, y: 2000, width: 1264, height: 280 } });
        backend.dashboard = { revision: 1, schema_version: 1, modules: modules };
        const d = createTemporaryObject(dashboardFactory, test);
        tryVerify(() => backend.changes.length === 1, 3000);
        const p = createTemporaryObject(pageFactory, test, { info: Qt.binding(() => d.layoutInfo) });
        waitForRendering(p);
        const tile = d.layoutInfo.tiles.find(t => t.id === "notes");
        compare(tile.count, 5);
        compare(tile.y, 0, "across the top, where the cards were");
        const collection = findChild(d, "notesCollection");
        tryCompare(collection.stickies(), "length", 5);
        // Side by side, each a note card on its own place, in order.
        const stickies = collection.stickies();
        for (let i = 0; i < 5; ++i) {
            compare(stickies[i].slot, i);
            verify(stickies[i].recentCard);
            if (i > 0) verify(stickies[i].x > stickies[i - 1].x);
        }
        compare(d.cardInSlot(3), stickies[3]);
        compare(findChild(p, "stickiesRow").visible, false);
        mouseClick(findChild(p, "arrangeTile_notes"));
        compare(findChild(p, "stickiesRow").visible, true);
        compare(findChild(p, "stickiesCount").text, "5");
        mouseClick(findChild(p, "stickiesFewer"));
        compare(backend.changes[1].method, "set_notes_count");
        compare(backend.changes[1].params.count, 4);
        tryCompare(findChild(p, "stickiesCount"), "text", "4");
        tryCompare(collection.stickies(), "length", 4);
        verify(p.message.indexOf("4 stickies") === 0, p.message);
        mouseClick(findChild(p, "stickiesMore"));
        tryCompare(findChild(p, "stickiesCount"), "text", "5");
        // A new Notes tile starts with three.
        p.add({ kind: "notes", id: "" });
        const added = backend.changes.find(c => c.method === "add_module");
        if (added) compare(added.params.count, 3);
    }
    // Removing the parked-windows area while windows are parked asks first; it can
    // bring them back, then remove it, and then the area can be added again.
    function test_removing_the_parked_area_asks_when_windows_are_parked() {
        const o = open();
        o.p.removeRequested.connect(id => o.d.removeTile(id));
        backend.desktop = { connected: true, parked: [{ id: "w1" }, { id: "w2" }] };
        mouseClick(findChild(o.p, "arrangeTile_parked_windows"));
        mouseClick(findChild(o.p, "arrangeRemove"));
        compare(findChild(o.p, "parkedAsk").visible, true);
        compare(backend.changes.length, 1, "nothing removed yet");
        mouseClick(findChild(o.p, "parkedCancel"));
        compare(findChild(o.p, "parkedAsk").visible, false);
        mouseClick(findChild(o.p, "arrangeRemove"));
        mouseClick(findChild(o.p, "parkedBringBack"));
        compare(backend.requests.filter(m => m !== "widget_state"), ["recover_all"]);
        tryVerify(() => !o.d.layoutInfo.tiles.some(t => t.kind === "parked_windows"));
        verify(o.p.message.indexOf("Parked windows removed") === 0, o.p.message);
        tryVerify(() => findChild(o.p, "add_parked_windows") !== null);
    }
    function test_removing_the_parked_area_with_nothing_parked_does_not_ask() {
        const o = open();
        o.p.removeRequested.connect(id => o.d.removeTile(id));
        mouseClick(findChild(o.p, "arrangeTile_parked_windows"));
        mouseClick(findChild(o.p, "arrangeRemove"));
        compare(findChild(o.p, "parkedAsk").visible, false);
        verify(backend.requests.indexOf("recover_all") < 0);
        tryVerify(() => !o.d.layoutInfo.tiles.some(t => t.kind === "parked_windows"));
    }
    // A selected tile shows its own settings; changes are saved on the tile and the
    // module follows them; a value back at its default is left out.
    function test_a_tile_has_its_own_settings_which_the_module_follows() {
        const o = open();
        const optionsOf = id => (backend.dashboard.modules.find(m => m.id === id).settings.options);
        compare(findChild(o.p, "tileOptions").visible, false);
        // System toggles: leave Wi-Fi and Power off this tile.
        mouseClick(findChild(o.p, "arrangeTile_system_toggles"));
        tryVerify(() => findChild(o.p, "option_hidden_wifi") !== null);
        const wifi = findChild(o.p, "option_hidden_wifi");
        verify(wifi.checked);
        mouseClick(wifi);
        compare(backend.changes[backend.changes.length - 1].method, "set_options");
        compare(JSON.stringify(optionsOf("system_toggles")), JSON.stringify({ hidden: ["wifi"] }));
        wait(400);       // two quick clicks would be one double-click to the test's pointer
        mouseClick(findChild(o.p, "option_hidden_power"));
        compare(JSON.stringify(optionsOf("system_toggles")), JSON.stringify({ hidden: ["wifi", "power"] }));
        // (The toggles and monitor themselves are checked in their own tests.)
        wait(400);
        mouseClick(findChild(o.p, "option_hidden_wifi"));
        wait(400);
        mouseClick(findChild(o.p, "option_hidden_power"));
        compare(optionsOf("system_toggles"), undefined, "back to the defaults: nothing kept");
        // System monitor: two gauges, no network line.
        mouseClick(findChild(o.p, "arrangeTile_system_monitor"));
        tryVerify(() => findChild(o.p, "option_gauges_cpu") !== null);
        mouseClick(findChild(o.p, "option_gauges_temperature"));
        wait(400);
        mouseClick(findChild(o.p, "option_gauges_disk"));
        wait(400);
        mouseClick(findChild(o.p, "option_network"));
        compare(JSON.stringify(optionsOf("system_monitor")), JSON.stringify({ gauges: ["cpu", "memory"], network: false }));
        // Focus timer: 50 minutes of focus; a fresh session shows it.
        mouseClick(findChild(o.p, "arrangeTile_focus_timer"));
        tryVerify(() => findChild(o.p, "option_focus_minutes") !== null);
        o.p.setOption("focus_minutes", 50);
        compare(JSON.stringify(optionsOf("focus_timer")), JSON.stringify({ focus_minutes: 50 }));
        tryCompare(findChild(o.d, "timerTime"), "text", "50:00");
    }
    // Stickies take the shape of the tile: a row when wide, rows when tall.
    function test_sticky_grid_follows_the_shape() {
        compare(LayoutPlan.stickyGrid(5, 1264, 280, 6).columns, 5);
        compare(LayoutPlan.stickyGrid(4, 500, 500, 6).columns, 2);
        compare(LayoutPlan.stickyGrid(3, 240, 700, 6).columns, 1);
        compare(LayoutPlan.usableSize("notes", 3).width, 3 * 130 + 2 * 6);
        compare(LayoutPlan.usableSize("notes", 5).height, 2 * 100 + 6);
    }
    function test_a_drop_with_no_room_goes_back_and_a_busy_service_is_waited_for() {
        const o = open();
        // Nudged 30 px down into the tile below: moved, and made shorter to fit.
        const todo = rect(o.d.layoutInfo.tiles, "todo");
        drag(o.p, findChild(o.p, "arrangeTile_todo"), 0, 30);
        compare(backend.changes.length, 2, "one when it opened, one for the move");
        verify(o.p.message.indexOf("made smaller to fit") > 0, o.p.message);
        const nudged = rect(o.d.layoutInfo.tiles, "todo");
        verify(nudged[1] > todo[1] && nudged[1] + nudged[3] === todo[1] + todo[3], JSON.stringify([todo, nudged]));
        checkValid(o.d.layoutInfo);
        backend.busy = true;
        drag(o.p, findChild(findChild(o.p, "arrangeTile_todo"), "edge_top"), 0, -20);
        compare(backend.changes.length, 2);
        verify(o.p.saving);
        backend.busy = false;
        tryCompare(o.p, "saving", false, 2000);
        compare(backend.changes.length, 3);
        compare(o.p.draft, null);
    }
}

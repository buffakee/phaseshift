import QtQuick
import QtTest
import ".."

// Widgets on PhaseShift: the clock, free placement, snapping and refusal
// of overlapping spots, against a pretend service.
TestCase {
    id: test
    name: "Widgets"
    width: 1400; height: 900
    visible: true
    when: windowShown

    function tile(id, kind, x, y, w, h) {
        return { id: id, kind: kind, settings: {}, placement: { x: x, y: y, width: w, height: h } };
    }
    QtObject {
        id: backend
        property bool ready: true
        property bool busy: false
        property string error: ""
        property var notes: []
        property var pinnedNotes: []
        property var cards: ({})
        property var changes: []
        property var dashboard: ({})
        property var capabilities: ({ backend: "none", retrieve: false })
        property var desktop: ({ connected: false, parked: [] })
        property var clipboard: ({ enabled: false, items: [] })
        function refreshNotes(done) { if (done) done(true); }
        function request(method, p, callback) { callback({ ok: false, error: "unexpected " + method }); }
        function change(method, p, done) {
            changes.push({ method: method, params: p });
            const next = JSON.parse(JSON.stringify(dashboard));
            if (method === "add_module") next.modules.push(tile("w" + next.modules.length, p.kind, p.placement.x, p.placement.y, p.placement.width, p.placement.height));
            else if (method === "place") next.modules.find(m => m.id === p.module).placement = p.placement;
            else if (method === "remove") next.modules = next.modules.filter(m => m.id !== p.module);
            next.revision += 1;
            dashboard = next;
            if (done) done(true);
        }
    }
    Component { id: factory; Dashboard { autoArrange: false; width: 1300; height: 860; bridge: backend; shown: true } }

    function init() {
        backend.changes = [];
        backend.error = "";
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            tile("area", "parked_windows", 0, 0, 720, 420),
            tile("clock", "clock", 800, 0, 240, 96)
        ] };
    }
    function clockOf(d) { return d.cardFor("clock"); }

    function test_clock_shows_time_and_date_in_the_desktop_format_on_a_card() {
        const d = createTemporaryObject(factory, test);
        const c = clockOf(d);
        verify(c);
        compare(findChild(c, "clockTime").text, new Date().toLocaleTimeString(Qt.locale(), Locale.ShortFormat));
        compare(findChild(c, "clockDate").text, new Date().toLocaleDateString(Qt.locale(), Locale.LongFormat));
        verify(findChild(c, "clockDate").visible);
        verify(findChild(c, "tileCard"));                      // on a card like the tiles
        compare(findChild(c, "widgetMove").visible, false);   // no edit chrome normally
        verify(c.Accessible.name.indexOf(findChild(c, "clockTime").text) === 0);
    }

    function test_a_short_clock_shows_only_the_time() {
        backend.dashboard.modules[1].placement.height = 40;
        backend.dashboard = JSON.parse(JSON.stringify(backend.dashboard));
        const d = createTemporaryObject(factory, test);
        compare(findChild(clockOf(d), "clockDate").visible, false);
    }

    function test_snapping_to_grid_and_to_nearby_edges() {
        const d = createTemporaryObject(factory, test);
        // Free space: the 8-pixel grid.
        compare(d.snapPlacement("clock", { x: 1003, y: 205, width: 240, height: 96 }, false),
                { x: 1000, y: 208, width: 240, height: 96 });
        // Near the parked area's right edge: lands 6 pixels from it, top aligned.
        compare(d.snapPlacement("clock", { x: 731, y: 6, width: 240, height: 96 }, false),
                { x: 726, y: 0, width: 240, height: 96 });
        // Resizing snaps the bottom edge to the area's bottom; never below 80×32.
        compare(d.snapPlacement("clock", { x: 800, y: 0, width: 240, height: 415 }, true),
                { x: 800, y: 0, width: 240, height: 420 });
        compare(d.snapPlacement("clock", { x: 800, y: 0, width: 10, height: 5 }, true),
                { x: 800, y: 0, width: 80, height: 32 });
    }

    function test_dragging_while_editing_moves_and_saves_the_widget() {
        const d = createTemporaryObject(factory, test);
        d.editing = true;
        const move = findChild(clockOf(d), "widgetMove");
        tryVerify(() => move.visible);
        // Pointer positions on PhaseShift itself, which does not move while dragging.
        const at = move.mapToItem(d, 100, 40);
        mousePress(d, at.x, at.y);
        mouseMove(d, at.x + 60, at.y + 100);
        mouseMove(d, at.x + 103, at.y + 205);
        mouseRelease(d, at.x + 103, at.y + 205);
        const placed = backend.changes.filter(c => c.method === "place");
        compare(placed.length, 1);
        compare(placed[0].params.placement, { x: 904, y: 208, width: 240, height: 96 });
        const loader = d.cardFor("clock").parent;
        compare(loader.dx, 0);                             // offsets cleared after saving
        compare(loader.x, 904);
    }

    function test_an_overlapping_spot_is_refused_and_the_widget_goes_back() {
        const d = createTemporaryObject(factory, test);
        d.editing = true;
        const loader = clockOf(d).parent;
        d.dragWidget(loader, -400, 100, false);            // onto the parked area
        d.dropWidget(loader);
        compare(backend.changes.length, 0);
        verify(backend.error.indexOf("overlaps") >= 0, backend.error);
        compare(loader.x, 800);
        compare(loader.y, 0);
    }

    function test_resize_grip_and_remove() {
        const d = createTemporaryObject(factory, test);
        d.editing = true;
        const loader = clockOf(d).parent;
        d.dragWidget(loader, 80, 60, true);
        d.dropWidget(loader);
        compare(backend.changes[0].params.placement, { x: 800, y: 0, width: 320, height: 160 });
        tryCompare(loader, "width", 320);
        mouseClick(findChild(clockOf(d), "widgetRemove"));
        compare(backend.changes[1].method, "remove");
        compare(backend.changes[1].params.module, "clock");
    }

    function test_adding_a_clock_finds_a_free_spot_and_several_are_allowed() {
        const d = createTemporaryObject(factory, test);
        d.addWidget("clock");                 // no button on PhaseShift
        d.addWidget("clock");
        const added = backend.changes.filter(c => c.method === "add_module");
        compare(added.length, 2);
        compare(added[0].params.kind, "clock");
        compare(added[0].params.placement, { x: 736, y: 112, width: 240, height: 96 });
        compare(backend.dashboard.modules.filter(m => m.kind === "clock").length, 3);
        // None of them overlap anything.
        const ms = backend.dashboard.modules;
        for (let i = 0; i < ms.length; ++i)
            for (let j = 0; j < i; ++j) {
                const a = ms[i].placement, b = ms[j].placement;
                verify(!(a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height),
                       ms[i].id + " overlaps " + ms[j].id);
            }
    }
}

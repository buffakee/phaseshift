import QtQuick
import QtTest
import ".."

TestCase {
    id: test
    name: "Dashboard"
    width: 1100; height: 800
    visible: true           // the borrow test clicks with the (synthetic) mouse
    when: windowShown
    function layout(revision, modules) { return { revision: revision, schema_version: 1, modules: modules }; }
    function tile(id, note, x) {
        return { id: id, kind: "note", settings: note ? { note: note } : {},
                 placement: { x: x, y: 0, width: 300, height: 440 } };
    }
    QtObject {
        id: backend
        property bool ready: true
        property bool busy: false
        property string error: ""
        property var changes: []
        property var reads: []
        property var notes: [{ name: "A.md" }, { name: "B.md" }, { name: "Old.md" }]
        property var dashboard: null
        property var hook: null            // a test's own answer to requests, if set
        function request(method, params, callback) {
            if (hook) return hook(method, params, callback);
            if (method === "read_note") reads.push(params.note);
            callback({ ok: true, result: { text: "Saved text of " + params.note } });
        }
        property var lastChange: null
        property var capabilities: ({ backend: "none", retrieve: false })
        property var desktop: ({ connected: false, parked: [] })
        function change(method, params) { changes.push(method); lastChange = params; }
    }
    Component { id: factory; Dashboard { autoArrange: false; width: 1100; height: 800; bridge: backend } }

    function init() {
        backend.hook = null;
        backend.desktop = { connected: false, parked: [] };
        backend.changes = [];
        backend.reads = [];
        backend.error = "";
        backend.dashboard = layout(1, [tile("a", "A.md", 0), tile("b", "B.md", 320)]);
    }

    // Dragging a file off the shelf really hides PhaseShift (no see-through mode);
    // a cancelled drag brings it back, a taken one leaves it away, and a drag that never
    // ends leaves an ordinary hidden PhaseShift.
    function test_shelf_drag_hides_phaseshift_and_cancel_brings_it_back() {
        const d = createTemporaryObject(factory, test, { shown: true });
        let dismissed = 0, summoned = 0;
        d.dismissRequested.connect(() => dismissed++);
        d.summonRequested.connect(() => summoned++);
        d.shelfDrag(true, false);
        compare(dismissed, 1);
        compare(d.opacity, 1, "never made invisible");
        d.shown = false;                    // the desktop hid it
        d.shelfDrag(false, false);          // cancelled
        compare(summoned, 1);
        d.shown = true;
        d.shelfDrag(true, false);
        d.shown = false;
        d.shelfDrag(false, true);           // taken
        compare(summoned, 1, "stays away after a drop");
        d.shown = true;
        d.shelfDrag(true, false);
        d.shown = false;
        d.shown = true;                     // the Puck key, the drag never reported its end
        compare(d.dragOut, false);
        d.shelfDrag(false, false);
        compare(summoned, 1, "a late end changes nothing");
    }

    function test_layout_change_keeps_open_draft() {
        const dashboard = createTemporaryObject(factory, test);
        const card = dashboard.cardFor("a");
        verify(card !== null);
        const editor = findChild(card, "noteEditor");
        compare(editor.text, "Saved text of A.md");
        editor.text = "Unsaved draft";
        // Layout changes (here: from another client) move cards but never rebuild them.
        backend.dashboard = layout(2, [tile("a", "A.md", 640), tile("b", "B.md", 320)]);
        compare(dashboard.cardFor("a"), card);
        compare(editor.text, "Unsaved draft");
        verify(card.dirty);
        compare(card.placement.x, 640);
        compare(backend.reads.length, 2);
        // Other layout operations are not blocked by the draft.
        dashboard.change("place", { module: "b", placement: {} });
        compare(backend.changes, ["place"]);
    }

    function test_removing_tile_with_draft_saves_first() {
        const dashboard = createTemporaryObject(factory, test);
        findChild(dashboard.cardFor("a"), "noteEditor").text = "Unsaved draft";
        dashboard.removeTile("a");
        compare(backend.changes.length, 0);
        verify(backend.error.indexOf("Saving this note first") >= 0);
        dashboard.removeTile("b");
        compare(backend.changes, ["remove"]);
    }

    function test_parked_area_shown_from_layout_with_no_add_button() {
        const dashboard = createTemporaryObject(factory, test);
        compare(findChild(dashboard, "addParkedArea"), null);
        backend.dashboard = layout(2, [tile("a", "A.md", 0),
            { id: "p", kind: "parked_windows", settings: {}, placement: { x: 320, y: 0, width: 400, height: 300 } }]);
        const area = dashboard.cardFor("p");
        verify(area !== null && area.pendingId !== undefined);
        compare(findChild(area, "parkedStatus").text.indexOf("not connected to a window manager") >= 0, true);
    }

    function test_tiles_follow_other_clients_and_legacy_names() {
        const dashboard = createTemporaryObject(factory, test);
        compare(dashboard.notesOffDashboard, ["Old.md"]);
        backend.dashboard = layout(2, [tile("b", "B.md", 320), tile("legacy-id", null, 700)]);
        compare(dashboard.cardFor("a"), null);
        const legacy = dashboard.cardFor("legacy-id");
        verify(legacy !== null);
        compare(legacy.noteName, "legacy-id.md");
        compare(dashboard.notesOffDashboard, ["A.md", "Old.md"]);
    }

    // While a parked window is in use over PhaseShift, PhaseShift leaves a
    // spot for it, and any click on PhaseShift beside it puts it back (and only that).
    function test_borrowed_window_leaves_a_spot_and_a_click_beside_puts_it_back() {
        const asked = [];
        backend.hook = (method, params, callback) => {
            if (method === "read_note") return callback({ ok: true, result: { text: "" } });
            asked.push(method);
            callback({ ok: true, result: { window: "ed" } });
        };
        backend.desktop = { connected: true, dashboard_visible: true, parked: [],
                            borrowed: { id: "ed", x: 80, y: 60, width: 935, height: 680, visible: true } };
        const d = createTemporaryObject(factory, test, { shown: true });
        verify(d.borrowActive);
        compare(d.borrowHole, Qt.rect(80, 60, 935, 680));
        const catcher = findChild(d, "borrowCatcher");
        verify(catcher.visible);
        mouseClick(d, 20, 20);
        compare(asked, ["return_borrowed"]);
        backend.desktop = { connected: true, dashboard_visible: true, parked: [], borrowed: null };
        verify(!d.borrowActive);
        compare(d.borrowHole, Qt.rect(0, 0, 0, 0));
        verify(!catcher.visible);
        backend.hook = null;
        backend.desktop = { connected: false, parked: [] };
    }
}

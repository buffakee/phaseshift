import QtQuick
import QtTest
import ".."

// The docked terminal's tile against a pretend service: what PhaseShift asks
// for, when it leaves a see-through hole, and what the tile says otherwise.
TestCase {
    id: test
    name: "Terminal"
    width: 1000; height: 800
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
        property var dashboard: ({})
        property var capabilities: ({ backend: "umbriel", retrieve: true })
        property var desktop: ({})
        property var clipboard: ({ enabled: false, items: [] })
        property var asked: []
        property bool refuse: false
        function refreshNotes(done) { if (done) done(true); }
        function request(method, p, callback) {
            asked.push({ method: method, params: p });
            if (refuse) { callback({ ok: false, error: "the terminal did not open" }); return; }
            callback({ ok: true, result: { window: "t1", opened: false, moved: true, covered: p.area === null } });
            if (method === "dock_terminal")
                desktop = Object.assign({}, desktop, { terminal: p.area
                    ? { id: "t1", x: p.area.x, y: p.area.y, width: p.area.width, height: p.area.height,
                        visible: true, minimized: false, docked: true }
                    : desktop.terminal });
        }
        function change(method, p, done) { if (done) done(false); }
    }
    Component { id: factory; Dashboard { autoArrange: false; width: 900; height: 700; bridge: backend; shown: true } }

    function init() {
        backend.asked = [];
        backend.refuse = false;
        backend.desktop = { connected: true, dashboard_visible: true, parked: [], terminal: null };
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "term", kind: "terminal", settings: {}, placement: { x: 360, y: 0, width: 480, height: 400 } }] };
    }
    function docks() { return backend.asked.filter(a => a.method === "dock_terminal"); }
    function lastArea() { const d = docks(); return d.length ? d[d.length - 1].params.area : undefined; }

    function test_asks_for_the_tile_area_and_leaves_a_hole() {
        const d = createTemporaryObject(factory, test);
        tryVerify(() => docks().length === 1);
        const tile = d.terminalTile();
        const r = tile.mapToItem(d, 0, 0, tile.width, tile.height);
        compare(lastArea(), { x: Math.round(r.x), y: Math.round(r.y), width: 480, height: 400 });
        tryVerify(() => d.holeActive);
        compare(d.hole.width, 480);
        compare(findChild(tile.item, "terminalPlaceholder").visible, false);   // nothing drawn over it
        // Nothing changes: no further requests.
        wait(400);
        compare(docks().length, 1);
        // No text size chosen: Alacritty's own (nothing sent).
        compare(docks()[0].params.font_size, undefined);
    }

    // With `terminal_font_size` in the style file, the size is sent along.
    function test_the_chosen_text_size_is_sent() {
        const d = createTemporaryObject(factory, test);
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, terminal_font_size: 13.5 })));
        tryVerify(() => docks().length >= 1);
        backend.asked = [];
        d.dockTerminal(true);
        tryVerify(() => docks().length >= 1);
        compare(docks()[0].params.font_size, 13.5);
    }

    // In the Workshop theme the terminal goes on the CRT monitor's screen,
    // opaque, in its own colours under Umbriel's tube effect; the monitor is drawn round
    // it, never over it. Default: as before.
    function test_workshop_puts_it_on_the_crt_screen_in_green_phosphor() {
        // Full size, so the Workshop layout has the terminal wholly on screen.
        const d = createTemporaryObject(factory, test, { width: 1920, height: 1080 });
        tryVerify(() => d.holeActive);
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "workshop" })));
        const tile = d.terminalTile();
        tryVerify(() => docks().length >= 2 && docks()[docks().length - 1].params.effect === "crt",
                  3000, "asked again with the tube");
        const last = docks()[docks().length - 1].params;
        compare(last.opacity, 1);
        compare(last.effect, "crt", "the CRT tube drawn over it");
        compare(last.palette, undefined, "its own colours, not the green phosphor");
        tryVerify(() => {
            const r = tile.mapToItem(d, 0, 0, tile.width, tile.height);
            const a = lastArea();
            return a && a.x === Math.round(r.x + 26) && a.y === Math.round(r.y + 22)
                && a.width === Math.round(r.width - 52) && a.height === Math.round(r.height - 72);
        }, 3000, "inside the case: " + JSON.stringify(lastArea()));
        tryVerify(() => d.holeActive && d.hole.width === lastArea().width);
        const area = tile.item;
        tryVerify(() => findChild(area, "crtCase") !== null, 2000, "the monitor is drawn");
        verify(findChild(area, "crtPowerLamp").color.g > 0.9, "lit while the terminal shows");
        verify(!findChild(area, "crtGlass").visible, "no glass drawn over the terminal");
        verify(!findChild(area, "terminalPlaceholder").visible);
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => docks()[docks().length - 1].params.effect === undefined, 3000, "no tube in Default");
        compare(docks()[docks().length - 1].params.palette, undefined);
        tryVerify(() => findChild(area, "crtCase") === null);
        tryVerify(() => {
            const r = d.terminalTile().mapToItem(d, 0, 0, d.terminalTile().width, d.terminalTile().height);
            return lastArea() && lastArea().width === Math.round(r.width);
        }, 3000, "the whole tile again");
    }

    function test_editing_the_layout_hides_it_and_shows_the_tile() {
        const d = createTemporaryObject(factory, test);
        tryVerify(() => d.holeActive);
        d.editing = true;
        tryVerify(() => lastArea() === null);
        verify(!d.holeActive);
        const tile = d.terminalTile().item;
        verify(findChild(tile, "terminalPlaceholder").visible);
        verify(findChild(tile, "terminalMessage").text.indexOf("edit the layout") >= 0);
        d.editing = false;
        tryVerify(() => d.holeActive);
    }

    function test_partly_off_screen_hides_it() {
        backend.dashboard.modules[0].placement.y = 600;          // reaches below the view
        backend.dashboard = JSON.parse(JSON.stringify(backend.dashboard));
        const d = createTemporaryObject(factory, test);
        tryVerify(() => docks().length === 1);
        compare(lastArea(), null);
        verify(!d.holeActive);
        verify(findChild(d.terminalTile().item, "terminalMessage").text.indexOf("whole area is on screen") >= 0);
    }

    function test_without_the_umbriel_adapter_it_says_so_and_asks_nothing() {
        backend.desktop = { connected: false, parked: [] };
        const d = createTemporaryObject(factory, test);
        wait(400);
        compare(docks().length, 0);
        verify(findChild(d.terminalTile().item, "terminalMessage").text.indexOf("--desktop umbriel") >= 0);
    }

    function test_a_refusal_is_shown() {
        backend.refuse = true;
        const d = createTemporaryObject(factory, test);
        tryVerify(() => docks().length >= 1);
        tryVerify(() => findChild(d.terminalTile().item, "terminalMessage").text.indexOf("did not open") >= 0);
        verify(!d.holeActive);
    }

    function test_closed_terminal_offers_to_open_it_again() {
        const d = createTemporaryObject(factory, test);
        tryVerify(() => d.holeActive);
        backend.desktop = Object.assign({}, backend.desktop, { terminal: null });   // typed "exit"
        verify(!d.holeActive);
        const button = findChild(d.terminalTile().item, "terminalOpen");
        tryVerify(() => button.visible);
        const before = docks().length;
        mouseClick(button);
        compare(docks().length, before + 1);
        tryVerify(() => d.holeActive);
    }

    function test_hidden_phaseshift_asks_again_when_shown() {
        const d = createTemporaryObject(factory, test);
        tryVerify(() => docks().length === 1);
        d.shown = false;
        wait(400);
        d.shown = true;
        tryVerify(() => docks().length === 2);
    }
}

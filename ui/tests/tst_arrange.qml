import QtQuick
import QtTest
import ".."

// PhaseShift's layout: one fixed screen arranged like
// the reference layout drawing, applied by itself; zones not built yet drawn as
// outlines; no development buttons.
TestCase {
    id: test
    name: "Arrange"
    width: 1000; height: 700
    visible: true
    when: windowShown

    function tile(id, kind, x, y, w, h, settings) {
        return { id: id, kind: kind, settings: settings || {}, placement: { x: x, y: y, width: w, height: h } };
    }
    QtObject {
        id: backend
        property bool ready: true
        property bool busy: false
        property string error: ""
        property var notes: []
        property var pinnedNotes: []
        property var cards: ({})
        property var dashboard: ({})
        property var capabilities: ({ backend: "none", retrieve: false })
        property var desktop: ({ connected: false, parked: [] })
        property var clipboard: ({ enabled: false, items: [] })
        property var changes: []
        function refreshNotes(done) { if (done) done(true); }
        function request(method, p, callback) { callback({ ok: false, error: "unexpected " + method }); }
        // Applies `arrange` like the service does.
        function change(method, p, done) {
            changes.push({ method: method, params: p });
            const next = JSON.parse(JSON.stringify(dashboard));
            if (method === "arrange")
                for (const moved of p.placements) next.modules.find(m => m.id === moved.module).placement = moved.placement;
            next.revision += 1;
            dashboard = next;
            if (done) done(true);
        }
    }
    Component { id: factory; Dashboard { width: 900; height: 650; bridge: backend; shown: true } }

    function init() {
        backend.changes = [];
        backend.error = "";
        const modules = [tile("parked", "parked_windows", 0, 0, 720, 420)];
        // Cards in a scrambled order of places; their left-to-right order must stay.
        [3, 0, 4, 1, 2].forEach((slot, i) => modules.push(tile("card" + slot, "recent_note", i * 256, 436, 240, 280, { slot: slot })));
        modules.push(tile("clip", "clipboard", 0, 732, 520, 440));
        modules.push(tile("toggles", "system_toggles", 536, 732, 240, 600));
        modules.push(tile("term", "terminal", 792, 732, 480, 600));
        modules.push(tile("web", "mini_browser", 1300, 732, 240, 440));
        modules.push(tile("clock", "clock", 1300, 0, 240, 96));          // overlaps the cards' row
        modules.push(tile("old", "note", 3000, 3000, 320, 240, { note: "Old.md" }));   // already out of the way
        backend.dashboard = { revision: 3, schema_version: 1, modules: modules };
    }
    function placed(list, id) { const p = list.find(o => o.module === id); return p ? p.placement : null; }
    function overlap(a, b) {
        return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
    }
    function checkFits(layout, W, H) {
        const rects = layout.placements.map(p => ({ id: p.module, r: p.placement }))
            .concat(layout.reserved.map(z => ({ id: z.name, r: z.rect })));
        for (let i = 0; i < rects.length; ++i) {
            const r = rects[i].r;
            if (r.y < H) {                       // below the screen means kept, not shown
                verify(r.x >= 0 && r.y >= 0 && r.x + r.width <= W && r.y + r.height <= H, rects[i].id + " " + JSON.stringify(r));
                verify(r.width >= 120 && r.height >= 100, rects[i].id + " too small " + JSON.stringify(r));
            }
            for (let j = 0; j < i; ++j)
                verify(!overlap(r, rects[j].r), rects[i].id + " overlaps " + rects[j].id);
        }
    }
    function zoneRect(layout, name) { const z = layout.reserved.find(z => z.name === name); return z ? z.rect : null; }

    // the reference layout drawing.
    function test_reference_layout_fills_a_1920_by_1040_screen() {
        const d = createTemporaryObject(factory, test, { autoArrange: false });
        const W = 1904, H = 1016;
        const layout = d.referenceLayout(W, H);
        checkFits(layout, W, H);
        const list = layout.placements;
        // Narrow columns at the left, File drag transit below them.
        const toggles = placed(list, "toggles"), clip = placed(list, "clip");
        compare(toggles.x, 0);
        compare(clip.y, 0);
        verify(clip.x > toggles.x + toggles.width);
        verify(toggles.width < 140);
        verify(clip.width >= 190, "the clipboard column is wider than drawn");
        // Toggles: the top half of the column; System monitor below, the same size.
        const columnH = Math.round(H * 0.83);
        verify(Math.abs(toggles.height - (columnH - 6) / 2) <= 1);
        verify(Math.abs(clip.height - columnH) <= 1);
        const monitor = zoneRect(layout, "System monitor");
        compare(monitor.x, 0);
        compare(monitor.y, toggles.height + 6);
        compare(monitor.width, toggles.width);
        compare(monitor.height, toggles.height);
        verify(Math.abs(monitor.y + monitor.height - clip.height) <= 1);
        const drag = zoneRect(layout, "File drag transit");
        compare(drag.y, clip.height + 6);
        compare(drag.y + drag.height, H);
        compare(drag.x + drag.width, clip.x + clip.width);
        // To-do at the top right, the terminal below it.
        const todo = zoneRect(layout, "To-do"), term = placed(list, "term");
        compare(todo.y, 0);
        compare(todo.x + todo.width, W);
        compare(term.x, todo.x);
        compare(term.y, todo.y + todo.height + 6);
        // Five cards across the top, old left-to-right order, up to the To-do column.
        const cards = ["card3", "card0", "card4", "card1", "card2"].map(id => placed(list, id));
        for (let i = 1; i < 5; ++i) verify(cards[i].x > cards[i - 1].x);
        compare(cards[0].x, clip.x + clip.width + 6);                  // no "+" column any more
        verify(Math.abs(cards[4].x + cards[4].width + 6 - todo.x) <= 1);
        // Mini browser above Calculator under the first card; parked windows beside them.
        compare(zoneRect(layout, "Mini browser"), null, "the tile takes its place");
        const browser = placed(list, "web"), calc = zoneRect(layout, "Calculator");
        compare(browser.x, cards[0].x);
        compare(browser.y, Math.round(cards[0].height) + 6);
        compare(calc.x, browser.x);
        compare(calc.y, browser.y + browser.height + 6);
        compare(calc.y + calc.height, H);
        const parked = placed(list, "parked");
        compare(parked.x, browser.x + browser.width + 6);
        compare(parked.y, browser.y);
        compare(parked.x + parked.width + 6, term.x);
        compare(parked.y + parked.height, term.y + term.height);
        // The strip: four places from the parked windows' left edge to the right edge.
        const timerPlace = zoneRect(layout, "Focus timer"), mediaPlace = zoneRect(layout, "Now playing"),
              notices = zoneRect(layout, "Desktop notifications"), clock = placed(list, "clock");
        compare(timerPlace.x, parked.x);
        compare(timerPlace.y, parked.y + parked.height + 6);
        verify(timerPlace.x < mediaPlace.x && mediaPlace.x < clock.x && clock.x < notices.x);
        compare(clock.y, timerPlace.y);
        compare(notices.x + notices.width, W);
        compare(notices.y + notices.height, H);
        compare(layout.reserved.map(z => z.name).sort(), ["Calculator", "Desktop notifications", "File drag transit",
                                                          "Focus timer", "Now playing", "System monitor", "To-do"]);
        // The old note tile stays put.
        compare(placed(list, "old"), null);
    }

    function test_strip_widgets_take_their_places() {
        const modules = backend.dashboard.modules.slice();
        modules.push(tile("timer", "focus_timer", 0, 1400, 320, 120));
        modules.push(tile("media", "now_playing", 400, 1400, 320, 120));
        modules.push(tile("clock2", "clock", 800, 1400, 240, 96));       // a second clock: not in the strip
        backend.dashboard = { revision: 3, schema_version: 1, modules: modules };
        const d = createTemporaryObject(factory, test, { autoArrange: false });
        const layout = d.referenceLayout(1904, 1016);
        checkFits(layout, 1904, 1016);
        compare(layout.reserved.map(z => z.name).sort(), ["Calculator", "Desktop notifications", "File drag transit",
                                                          "System monitor", "To-do"]);
        const timer = placed(layout.placements, "timer"), media = placed(layout.placements, "media"),
              clock = placed(layout.placements, "clock");
        verify(timer.x < media.x && media.x < clock.x);
        verify(timer.y === media.y && media.y === clock.y && clock.y + clock.height === 1016);
        verify(media.width > timer.width * 1.5, "Now playing is the biggest place");
        // Not overlapping anything, so the second clock stays where it was.
        compare(placed(layout.placements, "clock2"), null);
    }

    // Every zone of the drawing gets its tile; the Calendar takes the clock's
    // place, and the clock, overlapping nothing, stays where it was.
    function test_the_last_zones_take_their_places() {
        const modules = backend.dashboard.modules.filter(m => m.kind !== "clock");
        modules.push(tile("timer", "focus_timer", 0, 1400, 320, 120));
        modules.push(tile("media", "now_playing", 400, 1400, 320, 120));
        modules.push(tile("monitor", "system_monitor", 0, 2000, 160, 400));
        modules.push(tile("calc", "calculator", 200, 2000, 240, 240));
        modules.push(tile("todo", "todo", 500, 2000, 280, 260));
        modules.push(tile("shelf", "file_shelf", 800, 2000, 280, 160));
        modules.push(tile("notes", "notifications", 1100, 2000, 320, 120));
        modules.push(tile("cal", "calendar", 1500, 2000, 320, 120));
        modules.push(tile("clock", "clock", 1500, 2400, 240, 96));
        backend.dashboard = { revision: 3, schema_version: 1, modules: modules };
        const d = createTemporaryObject(factory, test, { autoArrange: false });
        for (const size of [[1904, 1016], [1262, 726]]) {
            const layout = d.referenceLayout(size[0], size[1]);
            checkFits(layout, size[0], size[1]);
            compare(layout.reserved.length, 0, "no outline left: " + layout.reserved.map(z => z.name));
            const list = layout.placements, at = id => placed(list, id);
            const toggles = at("toggles"), clip = at("clip");
            compare(at("monitor").x, 0);
            compare(at("monitor").y, toggles.height + 6);
            compare(at("monitor").height, toggles.height);
            compare(at("shelf").y, clip.height + 6);
            compare(at("shelf").x + at("shelf").width, clip.x + clip.width);
            compare(at("todo").y, 0);
            compare(at("todo").x + at("todo").width, size[0]);
            compare(at("calc").x, at("web").x);
            compare(at("calc").y + at("calc").height, size[1]);
            const strip = ["timer", "media", "cal", "notes"].map(at);
            for (let i = 1; i < 4; ++i) { verify(strip[i].x > strip[i - 1].x); compare(strip[i].y, strip[0].y); }
            compare(strip[3].x + strip[3].width, size[0]);
            compare(at("clock"), null, "the clock is not moved into the strip");
        }
    }

    function test_without_the_mini_browser_its_place_stays_free() {
        backend.dashboard = { revision: 3, schema_version: 1,
                              modules: backend.dashboard.modules.filter(m => m.kind !== "mini_browser") };
        const d = createTemporaryObject(factory, test, { autoArrange: false });
        const layout = d.referenceLayout(1904, 1016);
        checkFits(layout, 1904, 1016);
        const place = zoneRect(layout, "Mini browser"), calc = zoneRect(layout, "Calculator");
        verify(place !== null);
        compare(calc.x, place.x);
        compare(calc.y, place.y + place.height + 6);
    }

    function test_without_the_terminal_its_place_stays_free() {
        backend.dashboard = { revision: 3, schema_version: 1,
                              modules: backend.dashboard.modules.filter(m => m.kind !== "terminal") };
        const d = createTemporaryObject(factory, test, { autoArrange: false });
        const layout = d.referenceLayout(1904, 1016);
        checkFits(layout, 1904, 1016);
        const place = zoneRect(layout, "Terminal"), todo = zoneRect(layout, "To-do");
        verify(place);
        compare(place.x, todo.x);
        compare(placed(layout.placements, "parked").x + placed(layout.placements, "parked").width + 6, todo.x);
    }

    function test_a_small_screen_still_fits() {
        const d = createTemporaryObject(factory, test, { autoArrange: false });
        checkFits(d.referenceLayout(1262, 726), 1262, 726);
        const cardsShown = l => l.placements.filter(p => p.module.indexOf("card") === 0 && p.placement.y < 600);
        compare(cardsShown(d.referenceLayout(1262, 726)).length, 5);
        // Too narrow for five cards: as many as fit, the rightmost (pinned side) kept on screen.
        const small = d.referenceLayout(1024, 600);
        checkFits(small, 1024, 600);
        const shown = cardsShown(small);
        verify(shown.length >= 2 && shown.length < 5, shown.length);
        verify(shown.some(p => p.module === "card2"));                   // the rightmost card
    }

    function test_phaseshift_arranges_itself_once_and_stays() {
        const d = createTemporaryObject(factory, test);
        tryVerify(() => backend.changes.length === 1, 3000);
        compare(backend.changes[0].method, "arrange");
        const want = d.referenceLayout(d.viewRect().width, d.viewRect().height).placements;
        for (const p of want)
            compare(backend.dashboard.modules.find(m => m.id === p.module).placement, p.placement, p.module);
        wait(800);
        compare(backend.changes.length, 1);                              // settled: nothing more
        // A new size arranges again.
        d.width = 1200;
        tryVerify(() => backend.changes.length === 2, 3000);
    }

    function test_reserved_zones_drawn_and_no_development_buttons() {
        const d = createTemporaryObject(factory, test, { autoArrange: false });
        const zones = [];
        for (const name of ["File drag transit", "To-do", "Calculator", "Focus timer",
                            "Now playing", "Desktop notifications", "System monitor"]) zones.push(name);
        let found = 0;
        const walk = item => {
            if (item.objectName === "reservedZone") { verify(zones.indexOf(item.zone) >= 0, item.zone); found++; }
            for (let i = 0; i < item.children.length; ++i) walk(item.children[i]);
        };
        walk(d);
        compare(found, 7);                       // the clock and the Mini browser fill their places
        for (const name of ["editLayout", "arrangeButton", "addClock", "hideButton"])
            compare(findChild(d, name), null, name);
    }

    function test_a_problem_shows_only_while_there_is_one() {
        const d = createTemporaryObject(factory, test, { autoArrange: false });
        const message = findChild(d, "problemMessage");
        compare(message.visible, false);
        backend.error = "The Puck service is not answering.";
        verify(message.visible);
        backend.error = "";
        compare(message.visible, false);
    }
}

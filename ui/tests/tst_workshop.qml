import QtQuick
import QtTest
import ".."
import "../LayoutPlan.js" as LayoutPlan

// The Workshop theme: its choice in the style file, its own spacing, its fixed
// layout and the sticky-note face. How it looks is checked by eye; these check what
// can be measured.
TestCase {
    id: test
    name: "Workshop"
    width: 1400; height: 800
    visible: true
    when: windowShown

    function tile(id, kind, settings) {
        return { id: id, kind: kind, settings: settings || {}, placement: { x: 0, y: 4000, width: 200, height: 200 } };
    }
    function everyModule() {
        const list = [tile("parked", "parked_windows"), tile("clip", "clipboard"), tile("toggles", "system_toggles"),
                      tile("monitor", "system_monitor"), tile("term", "terminal"), tile("web", "mini_browser"),
                      tile("calc", "calculator"), tile("todo", "todo"), tile("shelf", "file_shelf"),
                      tile("timer", "focus_timer"), tile("radio", "now_playing"), tile("cal", "calendar"),
                      tile("inbox", "notifications")];
        for (let i = 0; i < 5; ++i) list.push(tile("card" + i, "recent_note", { slot: i }));
        return list;
    }
    QtObject {
        id: backend
        property bool ready: true
        property bool busy: false
        property string error: ""
        property var notes: [{ name: "a.md", recent: 2, modified: 0, preview: "Kept", pinned: true, title: null }]
        property var pinnedNotes: ["a.md"]
        property var cards: ({ 0: "a.md" })
        property var dashboard: ({ revision: 1, schema_version: 1, modules: [] })
        property var capabilities: ({ backend: "none", retrieve: false })
        property var desktop: ({ connected: false, parked: [] })
        property var clipboard: ({ enabled: false, items: [] })
        property var browser: ({ enabled: false, running: false, address: null, title: "", problem: "" })
        property var calendar: ({ enabled: false, calendars: [], events: [] })
        property var notifications: ({ enabled: false, items: [] })
        property var shelf: ({ items: [] })
        property var todo: ({ items: [] })
        function refreshNotes(done) { if (done) done(true); }
        property var asked: []               // every request, for the board's test
        function request(method, p, callback) {
            asked.push(method + " " + JSON.stringify(p));
            if (method === "retrieve") callback({ ok: true, result: {} });
            else if (method === "shelf_remove") callback({ ok: true, result: { items: shelf.items.filter(i => i.id !== p.item) } });
            else if (method === "read_note") callback({ ok: true, result: { text: "Kept\nhere" } });
            else if (method === "todo_done") {
                const items = todo.items.map(i => i.index === p.index ? Object.assign({}, i, { done: p.done }) : i);
                callback({ ok: true, result: { items: items } });
            }
            else callback({ ok: false, error: "unexpected " + method });
        }
        function change(method, p, done) {
            const next = JSON.parse(JSON.stringify(backend.dashboard));
            if (method === "arrange")
                for (const moved of p.placements) next.modules.find(m => m.id === moved.module).placement = moved.placement;
            next.revision += 1;
            backend.dashboard = next;
            if (done) done(true);
        }
    }
    Component { id: themeFactory; Theme {} }
    Component { id: dashboardFactory; Dashboard { width: 1300; height: 760; bridge: backend; shown: true } }
    function workshopTheme() {
        const t = createTemporaryObject(themeFactory, test);
        verify(t.applyStyle(JSON.stringify({ version: 1, theme: "workshop", tile_gap: 10, outer_margin: 2 })));
        return t;
    }
    // A dashboard with its own theme switched to Workshop.
    function workshopDashboard() {
        const d = createTemporaryObject(dashboardFactory, test, { autoArrange: false });
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "workshop" })));
        return d;
    }
    function init() {
        backend.dashboard = { revision: 1, schema_version: 1, modules: everyModule() };
    }

    function test_the_style_file_chooses_it_and_it_sets_its_own_spacing() {
        const t = workshopTheme();
        compare(t.themeChoice, "workshop");
        verify(t.workshop);
        compare(t.tileGap, t.workshopGap, "more air: the theme's own gap");
        compare(t.outerMargin, t.workshopMargin);
        verify(t.tileGap > 6 && t.outerMargin > 6);
        // The user's own spacing is kept for the other themes.
        compare(t.styleTileGap, 10);
        compare(t.styleOuterMargin, 2);
        verify(t.applyStyle(JSON.stringify({ version: 1, theme: "default", tile_gap: 10 })));
        compare(t.tileGap, 10);
        compare(t.applyStyle(JSON.stringify({ version: 1, theme: "wood" })), false);
        compare(t.themeChoice, "default");
    }

    function overlap(a, b) {
        return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
    }
    function checkLayout(d, W, H) {
        const layout = d.workshopLayout(W, H);
        const g = d.tileGap;
        compare(layout.reserved.length, 0, "every place has its module");
        const rects = layout.placements.map(p => ({ id: p.module, r: p.placement }));
        // Every module has its place; on a small screen only sticky notes may wait below
        // it (kept, not shown), as in the other layouts.
        for (const m of backend.dashboard.modules)
            if (m.kind !== "recent_note")
                verify(rects.some(o => o.id === m.id), W + "×" + H + ": " + m.id + " placed");
        verify(rects.filter(o => o.id.indexOf("card") === 0).length >= 4, W + "×" + H + ": at least four notes");
        for (let i = 0; i < rects.length; ++i) {
            const r = rects[i].r;
            verify(r.x >= 0 && r.y >= 0 && r.x + r.width <= W && r.y + r.height <= H,
                   W + "×" + H + ": " + rects[i].id + " on screen " + JSON.stringify(r));
            // Neighbours keep the whole gap between them.
            const widened = { x: r.x - g + 1, y: r.y - g + 1, width: r.width + 2 * g - 2, height: r.height + 2 * g - 2 };
            for (let j = 0; j < i; ++j)
                verify(!overlap(widened, rects[j].r), W + "×" + H + ": " + rects[i].id + " too close to " + rects[j].id);
        }
        return layout;
    }
    function test_the_layout_fits_common_screens_with_air_between() {
        const d = workshopDashboard();
        for (const size of [[1840, 1000], [1200, 640], [2480, 1360], [3360, 1360], [1400, 880]]) checkLayout(d, size[0], size[1]);
    }
    function test_on_a_1080p_screen_every_object_has_room_to_work() {
        const d = workshopDashboard();
        const layout = checkLayout(d, 1840, 1000);
        for (const p of layout.placements) {
            const kind = backend.dashboard.modules.find(m => m.id === p.module).kind;
            const least = LayoutPlan.smallest[kind];
            verify(p.placement.width >= least[0] && p.placement.height >= least[1],
                   kind + " " + JSON.stringify(p.placement) + " smaller than " + least);
        }
        // The terminal's monitor is about 4:3; the bulletin board is the biggest object.
        const at = id => layout.placements.find(p => p.module === id).placement;
        const term = at("term");
        verify(Math.abs(term.width / term.height - 4 / 3) < 0.15, JSON.stringify(term));
        const area = r => r.width * r.height;
        for (const p of layout.placements) verify(area(at("parked")) >= area(p.placement), p.module);
        // The inbox stands tall in the right column; the dials sit in the bottom row
        //.
        const inbox = at("inbox"), dials = at("monitor"), clock = at("timer");
        verify(inbox.height > inbox.width * 1.3, "a tall inbox " + JSON.stringify(inbox));
        verify(inbox.x > term.x - 1, "in the right column");
        compare(dials.y, clock.y, "the dials in the bottom row");
        // The calculator under the clipboard, wider than the right column's narrow slot,
        // where the to-do list sits over the file tray.
        const calc = at("calc"), clip = at("clip"), todo = at("todo"), shelf = at("shelf");
        compare(calc.x, clip.x);
        verify(calc.y > clip.y + clip.height, "under the clipboard");
        verify(calc.height / calc.width < 2.1, "not stretched " + JSON.stringify(calc));
        verify(todo.x > inbox.x + inbox.width && shelf.x === todo.x && shelf.y > todo.y + todo.height,
               "to-do over the file tray beside the inbox");
                // Five sticky notes across the top, roughly square.
        for (let i = 0; i < 5; ++i) {
            const c = at("card" + i);
            compare(c.y, 0);
            verify(c.width / c.height > 0.8 && c.width / c.height < 1.25, JSON.stringify(c));
        }
    }
    function test_it_is_used_instead_of_the_users_layout_and_cannot_be_dragged() {
        const modules = everyModule();
        // An own layout saved earlier stays saved, unused.
        modules[0].settings = { place: { x: 0, y: 0, width: 4, height: 4 } };
        backend.dashboard = { revision: 1, schema_version: 1, modules: modules };
        const d = workshopDashboard();
        verify(d.ownLayoutSaved);
        compare(JSON.stringify(d.reference), JSON.stringify(d.workshopLayout(d.width - 2 * d.padding, d.height - 2 * d.padding)));
        verify(d.layoutInfo.fixed);
        verify(d.layoutInfo.own, "the user's layout is still there for the other themes");
    }

    function test_note_cards_are_sticky_notes() {
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "card0", kind: "recent_note", settings: { slot: 0 }, placement: { x: 0, y: 0, width: 220, height: 220 } },
            { id: "card1", kind: "recent_note", settings: { slot: 1 }, placement: { x: 260, y: 0, width: 220, height: 220 } }] };
        const d = workshopDashboard();
        const theme = d.theme;
        const pinned = d.cardInSlot(0), empty = d.cardInSlot(1);
        verify(pinned && empty);
        tryVerify(() => findChild(pinned, "stickyPaper") !== null);
        verify(!findChild(pinned, "tileCard").visible, "the paper instead of the card");
        verify(findChild(pinned, "stickyTape").visible, "a pinned note is taped down");
        verify(!findChild(empty, "stickyTape").visible);
        compare(String(findChild(pinned, "noteEditor").color), String(pinned.ink));
        verify(String(pinned.ink) !== String(theme.text), "dark ink, not the theme's text colour");
        // Written by hand: title and text in the bundled Caveat font.
        tryVerify(() => findChild(pinned, "noteEditor").font.family === "Caveat", 2000, findChild(pinned, "noteEditor").font.family);
        compare(findChild(pinned, "noteTitle").font.family, "Caveat");
        // Small writing and slim margins.
        verify(pinned.handFont.pointSize <= pinned.font.pointSize * 1.35, "small writing");
        verify(pinned.leftPadding <= 10 && pinned.rightPadding <= 10, "slim margins");
        // Never scrolls sideways: not with a word too long
        // for a line, nor on a note as narrow as on the 1440-point laptop.
        const scroll = findChild(pinned, "noteScroll");
        const editor = findChild(pinned, "noteEditor");
        const flick = scroll.contentItem;
        const kept = editor.text;
        // A sideways swipe (a trackpad's) leaves it where it was.
        const sideways = () => {
            mouseWheel(flick, flick.width / 2, Math.min(20, flick.height / 2), -240, 0);
            const moved = flick.contentX !== 0;
            flick.contentX = 0;
            return moved || flick.contentWidth > flick.width + 0.5;
        };
        editor.text = "Thisisawordtoolongforanyonelineofastickynote_honestly_it_goes_on\n" + kept;
        wait(100);
        verify(!sideways(), "a long word: " + flick.contentWidth + " in " + flick.width);
        editor.text = kept;
        pinned.width = 120;
        empty.width = 110;
        wait(200);      // the text wraps again at the new width
        verify(!sideways(), "a narrow note: " + flick.contentWidth + " in " + flick.width);
        const blank = findChild(empty, "noteScroll").contentItem;
        mouseWheel(blank, blank.width / 2, 10, -240, 0);
        compare(blank.contentX, 0, "an empty narrow note stays put");
        verify(findChild(pinned, "noteTitle").font.bold);
        const defaultFamily = Qt.application.font.family;
        // Back to the Default theme: the ordinary card again.
        verify(theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => findChild(pinned, "stickyPaper") === null);
        verify(findChild(pinned, "tileCard").visible);
        verify(findChild(pinned, "noteEditor").font.family !== "Caveat", "the desktop's font again");
        verify(findChild(pinned, "noteTitle").font.family !== "Caveat");
    }

    // The clipboard: the board and clip instead of the card, its rows in ink on the
    // paper with a pencil line under each; back to the card in the Default theme.
    function test_the_clipboard_is_a_clipboard() {
        backend.clipboard = { enabled: true, running: true, saving: true, problem: "", items: [
            { id: 1, kind: "text", excerpt: "Synthetic entry", pinned: true, times: 1, bytes: 15, truncated: false,
              formats: ["text/plain"], first_copied_ms: 0, last_copied_ms: 0, source: null }] };
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "clip", kind: "clipboard", settings: {}, placement: { x: 0, y: 0, width: 280, height: 500 } }] };
        const d = workshopDashboard();
        const area = d.cardFor("clip");
        verify(area);
        tryVerify(() => findChild(area, "clipboardClip") !== null, 2000, "the clip is drawn");
        verify(findChild(area, "clipboardPaper"));
        verify(!findChild(area, "tileCard").visible);
        tryVerify(() => findChild(area, "clipboardRule") !== null);
        verify(findChild(area, "clipboardRule").visible, "a pencil line under the row");
        compare(String(findChild(area, "clipboardHeadline").color), String(area.ink));
        verify(area.topPadding >= 58, "the writing starts below the clip");
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => findChild(area, "clipboardClip") === null);
        verify(findChild(area, "tileCard").visible);
        verify(!findChild(area, "clipboardRule").visible);
        backend.clipboard = { enabled: false, items: [] };
    }

    // The calculator: the case instead of the card, a grey-green LCD with dark
    // figures, raised keys that go down when pressed; the keys still work.
    function test_the_calculator_is_a_desk_calculator() {
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "calc", kind: "calculator", settings: {}, placement: { x: 0, y: 0, width: 200, height: 360 } }] };
        const d = workshopDashboard();
        const calc = d.cardFor("calc");
        verify(calc);
        tryVerify(() => findChild(calc, "calculatorCase") !== null, 2000, "the case is drawn");
        verify(!findChild(calc, "tileCard").visible);
        verify(calc.keypad, "the keys fit in the Workshop layout's calculator");
        compare(String(findChild(calc, "calcInput").color), String(calc.lcdInk));
        const seven = findChildren(calc, "calcKey").find(k => k.label === "7");
        verify(seven && seven.travel > 0, "a raised key");
        mouseClick(seven);
        mouseClick(findChildren(calc, "calcKey").find(k => k.label === "+"));
        mouseClick(findChildren(calc, "calcKey").find(k => k.label === "5"));
        compare(calc.live.answer, "12");
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => findChild(calc, "calculatorCase") === null);
        verify(findChild(calc, "tileCard").visible);
        compare(seven.travel, 0);
    }
    // On a narrow calculator the
    // keys still show, and the lettering stays clear of the solar window.
    function test_a_narrow_desk_calculator_keeps_its_keys() {
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "calc", kind: "calculator", settings: {}, placement: { x: 0, y: 0, width: 133, height: 330 } }] };
        const d = workshopDashboard();
        const calc = d.cardFor("calc");
        tryVerify(() => findChild(calc, "calculatorCase") !== null, 2000, "the case is drawn");
        tryCompare(calc, "width", 133);
        verify(calc.keypad, "keys on a " + calc.width + " × " + calc.height + " calculator");
        tryVerify(() => findChildren(calc, "calcKey").every(k => k.visible && k.width >= 18 && k.height >= 18), 2000);
        const brand = findChildren(calc, "calculatorBrand")[0], solar = findChildren(calc, "calculatorSolar")[0];
        verify(brand.x + brand.width <= solar.x, "lettering " + (brand.x + brand.width) + " clear of the solar window " + solar.x);
        verify(brand.contentWidth <= brand.width + 0.5);
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => !calc.keypad, 2000, "Default keeps its own rule for a narrow tile");
    }
    // The control panel on the laptop's size: lamps without names, faders that end short
    // of the knob, nothing overlapping.
    function test_a_small_control_panel_is_uncluttered() {
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "toggles", kind: "system_toggles", settings: {}, placement: { x: 0, y: 0, width: 330, height: 180 } }] };
        const d = createTemporaryObject(dashboardFactory, test, { autoArrange: false, system: pretendSystem });
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "workshop" })));
        const area = d.cardFor("toggles");
        tryVerify(() => findChild(area, "lampWifi") !== null && findChild(area, "deckFaders").width > 0, 2000);
        // Words only: the symbols on the lamps are icon-font characters, not lettering.
        const texts = item => (item.text !== undefined && item.visible && typeof item.text === "string" && item.text !== ""
                               && item.objectName !== "noctaliaGlyph" ? [item.text] : [])
            .concat(Array.from(item.children).reduce((all, c) => all.concat(texts(c)), []));
        compare(texts(findChild(area, "deckLamps")).length, 0, "no names on the lamps");
        compare(texts(findChild(area, "deckPower")).filter(t => t !== "").length, 0, "no name on the power button");
        verify(findChild(area, "lampWifi").Accessible.name.indexOf("Wi-Fi") === 0, "it still names itself");
        const box = i => i.mapToItem(area, 0, 0, i.width, i.height);
        const faders = box(findChild(area, "deckFaders")), knob = box(findChild(area, "deckKnob")),
              power = box(findChild(area, "deckPower")), lamps = box(findChild(area, "deckLamps"));
        verify(faders.x + faders.width <= knob.x, "faders end before the knob");
        verify(knob.x + knob.width <= power.x + 0.5, "the knob is clear of the power button");
        verify(lamps.y + lamps.height <= Math.min(faders.y, knob.y), "the lamps are above the rest");
        verify(findChild(area, "fader_volume").parent.width > 60, "the volume slot has room to move");
        verify(lamps.x >= 0 && lamps.x + lamps.width <= area.width, "the lamps fit the plate");
        // No problem line under the controls in Workshop.
        const problem = findChild(area, "togglesProblem");
        verify(!problem || !problem.visible, "no problem line");
        // Each is a toggle switch under its lamp: up and lit when on, down and dark when
        // off; the lamp carries the function's symbol.
        const wifi = findChild(area, "lampWifi");
        const lever = findChildren(wifi, "stationLever")[0];
        verify(wifi.on);
        tryCompare(lever.transform[0], "yScale", 1, 1000, "thrown up when on");
        const symbol = findChildren(wifi, "stationSymbol")[0];
        verify(symbol.item && symbol.item.name === "wifi", "the Wi-Fi symbol on the glass");
        const lamp = box(findChildren(wifi, "stationLamp")[0]), sw = box(findChildren(wifi, "stationSwitch")[0]);
        verify(lamp.y + lamp.height <= sw.y + 0.5, "the lamp above its switch");
        verify(sw.y + sw.height <= Math.min(faders.y, knob.y) + 0.5, "the switch clear of the faders");
        mouseClick(lever);
        compare(pretendSystem.wifiOn, false, "the lever switches it");
        verify(!wifi.on);
        tryCompare(lever.transform[0], "yScale", -1, 1000, "thrown down when off");
        compare(wifi.Accessible.checked, false);
        mouseClick(wifi);
        compare(pretendSystem.wifiOn, true);
        for (const name of ["lampWifi", "lampBluetooth", "lampSound", "lampNight", "lampDnd", "lampCaffeine"]) {
            const st = findChild(area, name);
            if (!st.visible) continue;
            const r = box(st);
            verify(r.x >= 0 && r.x + r.width <= area.width && r.y >= 0, name + " on the plate " + JSON.stringify(r));
        }
    }
    // The clock's phase names fit their glass at the laptop's size, not cut short.
    function test_a_small_clock_fits_its_phase_names() {
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "timer", kind: "focus_timer", settings: {}, placement: { x: 0, y: 0, width: 140, height: 170 } }] };
        const d = workshopDashboard();
        tryVerify(() => findChildren(d, "clockLampName").length === 3 && findChildren(d, "clockLampName")[0].width > 0, 2000);
        const glass = findChildren(d, "clockDisplay")[0];
        for (const name of findChildren(d, "clockLampName")) {
            verify(!name.truncated, name.text + " is not cut short");
            verify(name.contentWidth <= name.width + 0.5, name.text + " fits its share");
            const r = name.mapToItem(glass, 0, 0, name.width, name.height);
            verify(r.x >= 0 && r.x + r.width <= glass.width, name.text + " on the glass");
        }
    }
    // The to-do list: a pad of ruled scratch paper; each item written on its rules,
    // its box drawn in pen in the margin and, when done, ticked in ink and struck through.
    function test_the_todo_list_is_ruled_scratch_paper() {
        backend.todo = { items: [
            { index: 0, text: "Synthetic open item", done: false },
            { index: 1, text: "Synthetic done item", done: true }] };
        backend.asked = [];
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "todo", kind: "todo", settings: {}, placement: { x: 0, y: 0, width: 220, height: 180 } }] };
        const d = workshopDashboard();
        const pad = d.cardFor("todo");
        tryVerify(() => findChild(pad, "scratchPaper") !== null, 2000, "the pad is drawn");
        verify(!findChild(pad, "tileCard").visible);
        tryVerify(() => findChildren(pad, "todoItem").length === 2 && findChildren(pad, "todoPenMark").every(m => m.item !== null), 2000);
        tryVerify(() => findChildren(pad, "padRules")[0].count > 2, 2000, "ruled");
        const rows = findChildren(pad, "todoItem");
        const open = rows.find(r => !r.modelData.done), done = rows.find(r => r.modelData.done);
        for (const r of rows) compare(r.height % pad.pitch, 0, "a row is a whole number of lines");
        verify(!findChildren(open, "penTick")[0].visible, "no tick on an open item");
        verify(findChildren(done, "penTick")[0].visible, "a pen tick on a done item");
        verify(findChildren(done, "todoPenStrike")[0].visible && !findChildren(open, "todoPenStrike")[0].visible);
        verify(!findChildren(done, "todoText")[0].font.strikeout, "struck in pen, not in type");
        // The writing starts after the red margin, the box sits in the margin.
        const margin = findChild(pad, "scratchMargin");
        const text = findChildren(open, "todoText")[0], box = findChildren(open, "todoBox")[0];
        const mx = margin.mapToItem(pad, 0, 0).x;
        verify(text.mapToItem(pad, 0, 0).x > mx, "writing after the margin");
        verify(box.mapToItem(pad, box.width, 0).x < mx, "the box in the margin");
        // Space-saving: a narrow margin, small boxes, and the
        // writing runs to the right edge (the ✕ lies over it while pointed at).
        verify(mx <= 26, "a narrow margin: " + mx);
        verify(box.width <= 12);
        const right = text.mapToItem(pad, text.width, 0).x;
        verify(right >= pad.width - pad.rightPadding - 4, "writing to the edge: " + right + " of " + pad.width);
        // The rows sit on the rules: each row's bottom is a rule.
        const rule = findChildren(pad, "padRules")[0].itemAt(0);
        compare(Math.round(rule.mapToItem(pad, 0, 0).y + 1), Math.round(rows[0].mapToItem(pad, 0, rows[0].height).y), "the first line on the first rule");
        verify(!findChildren(pad, "todoAdd")[0].background.visible, "written straight on the paper");
        // Written by hand: the bundled Caveat font, and the rules spaced for it.
        tryVerify(() => text.font.family === "Caveat", 2000, "handwriting: " + text.font.family);
        compare(findChildren(pad, "todoAdd")[0].font.family, "Caveat");
        for (const r of findChildren(pad, "todoItem")) compare(r.height % pad.pitch, 0);
        mouseClick(box);
        verify(backend.asked.some(a => a.indexOf("todo_done") === 0 && a.indexOf('"done":true') > 0), backend.asked.join("; "));
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => findChild(pad, "scratchPaper") === null);
        tryVerify(() => findChildren(pad, "todoPenMark").every(m => m.item === null));
        verify(findChildren(pad, "todoText").some(t => t.font.strikeout), "type strike-through again");
        verify(findChildren(pad, "todoText").every(t => t.font.family !== "Caveat"), "the desktop's font again");
        const adder = findChildren(pad, "todoAdd")[0];
        verify(adder.background !== null && adder.background.visible, "the add box keeps its own background in Default");
        backend.todo = { items: [] };
    }
    function findChildren(item, name) {
        let found = item.objectName === name ? [item] : [];
        for (const child of item.children) found = found.concat(findChildren(child, name));
        return found;
    }

    // The bulletin board: the cork board instead of the card; each parked window a
    // print with a pin and a steady tilt; clicking a print still brings the window back.
    function test_parked_windows_are_pinned_to_a_cork_board() {
        backend.asked = [];
        backend.capabilities = { backend: "test", retrieve: true };
        backend.desktop = { connected: true, origin: null, parked: [
            { id: "41", title: "Synthetic A", app_id: "a", width: 800, height: 600 },
            { id: "42", title: "Synthetic B", app_id: "b", width: 600, height: 900 }] };
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "parked", kind: "parked_windows", settings: {}, placement: { x: 0, y: 0, width: 900, height: 600 } }] };
        const d = workshopDashboard();
        const area = d.cardFor("parked");
        tryVerify(() => findChild(area, "corkFrame") !== null, 2000, "the board is drawn");
        verify(!findChild(area, "tileCard").visible);
        const prints = findChildren(area, "parkedTile");
        compare(prints.length, 2);
        for (const print of prints) {
            verify(findChild(print, "parkedPin").visible, "pinned");
            verify(findChild(print, "parkedPrint").visible);
            verify(Math.abs(print.rotation) <= 1.5);
        }
        const tilt = prints[0].rotation;
        backend.desktop = Object.assign({}, backend.desktop);      // a status update
        compare(prints[0].rotation, tilt, "the tilt stays the same");
        mouseClick(prints[0]);
        verify(backend.asked.some(a => a.indexOf("retrieve") === 0 && a.indexOf("41") > 0), backend.asked.join("; "));
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => findChild(area, "corkFrame") === null);
        compare(prints[0].rotation, 0);
        verify(!findChild(prints[0], "parkedPin").visible);
        backend.capabilities = { backend: "none", retrieve: false };
        backend.desktop = { connected: false, parked: [] };
    }

    // The control panel: lamps, faders, the knob and the power button do what the
    // ordinary toggles do, through the same `system`; a hidden toggle stays hidden.
    QtObject {
        id: pretendSystem
        property var calls: []
        property bool wifiAvailable: true
        property bool wifiOn: true
        property bool bluetoothAvailable: true
        property bool bluetoothOn: false
        property bool audioAvailable: true
        property bool muted: false
        property real volume: 0.4
        property bool brightnessAvailable: true
        property real brightness: 0.7
        property bool nightLightOn: false
        property bool nightLightKnown: true
        property string problem: "synthetic: a problem the control panel does not print"
        property string powerProfile: "balanced"
        property var powerProfiles: ["power-saver", "balanced", "performance"]
        property bool powerProfileAvailable: true
        property bool caffeineOn: false
        property bool caffeineKnown: true
        function setPowerProfile(p) { calls.push("profile " + p); powerProfile = p; }
        function setCaffeine(on) { calls.push("caffeine " + on); caffeineOn = on; }
        function setWifi(on) { calls.push("wifi " + on); wifiOn = on; }
        function setBluetooth(on) { calls.push("bluetooth " + on); bluetoothOn = on; }
        function setMuted(on) { calls.push("mute " + on); muted = on; }
        function setVolume(v) { calls.push("volume " + Math.round(v * 100)); volume = v; }
        function setBrightness(v) { calls.push("brightness " + Math.round(v * 100)); brightness = v; }
        function setNightLight(on) { calls.push("night " + on); nightLightOn = on; }
        function session(action) { calls.push("session " + action); }
        function openPowerMenu(failed) { calls.push("power menu"); }
    }
    function test_the_control_panel_has_lamps_faders_and_a_knob() {
        pretendSystem.calls = [];
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "toggles", kind: "system_toggles", settings: { options: { hidden: ["caffeine"] } },
              placement: { x: 0, y: 0, width: 460, height: 230 } }] };
        const d = createTemporaryObject(dashboardFactory, test, { autoArrange: false, system: pretendSystem });
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "workshop" })));
        const area = d.cardFor("toggles");
        tryVerify(() => findChild(area, "controlPlate") !== null, 2000, "the plate is drawn");
        tryVerify(() => findChild(area, "lampWifi") !== null, 2000, "the controls are mounted");
        verify(!findChild(area, "tileCard").visible);
        const wifi = findChild(area, "lampWifi");
        verify(wifi.on);
        tryVerify(() => findChild(area, "workshopDeck").width > 300, 2000, "laid out on the plate");
        mouseClick(wifi);
        compare(pretendSystem.wifiOn, false);
        verify(!wifi.on, "the lamp goes out");
        verify(!findChild(area, "lampCaffeine").visible, "hidden in the tile's settings");
        const knob = findChild(area, "deckKnob");
        mouseClick(knob, knob.width / 2, 50);
        compare(pretendSystem.powerProfile, "performance");
        const cap = findChild(area, "fader_volume");
        const track = cap.parent;
        mouseClick(track, track.width - 2, track.height / 2);
        compare(Math.round(pretendSystem.volume * 100), 100);
        mouseClick(findChild(area, "deckPower"));
        verify(pretendSystem.calls.indexOf("power menu") >= 0, pretendSystem.calls.join("; "));
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => findChild(area, "controlPlate") === null);
        verify(findChild(area, "toggleWifi").visible, "the ordinary buttons are back");
        verify(findChild(area, "lampWifi") === null);
    }

    // The system dials: one needle meter per gauge, its needle following the
    // reading; network speeds on label tape; rings and text again in Default.
    QtObject {
        id: pretendStats
        property var cpu: 0.25
        property var temperature: null
        property var memory: ({ total: 16e9, used: 8e9, fraction: 0.5 })
        property var disk: ({ size: 5e11, used: 4.6e11, fraction: 0.92 })
        property var network: ({ down: 1500000, up: 20000 })
        property string problem: ""
    }
    function test_the_system_monitor_is_a_bank_of_dials() {
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "monitor", kind: "system_monitor", settings: {},
              placement: { x: 0, y: 0, width: 200, height: 420 } }] };
        const d = createTemporaryObject(dashboardFactory, test, { autoArrange: false, stats: pretendStats });
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "workshop" })));
        const area = d.cardFor("monitor");
        tryVerify(() => findChild(area, "dialHousing") !== null, 2000, "the case is drawn");
        tryVerify(() => findChildren(area, "dialNeedle").length === 4, 2000, "four meters");
        verify(!findChild(area, "tileCard").visible);
        const cpu = findChildren(findChildren(area, "gauge_cpu")[0], "dialNeedle")[0];
        const temp = findChildren(findChildren(area, "gauge_temperature")[0], "dialNeedle")[0];
        // 150° + 240° × reading + 90°; an unknown reading rests at zero.
        tryCompare(cpu, "rotation", 150 + 240 * 0.25 + 90, 2000);
        tryCompare(temp, "rotation", 150 + 90, 2000);
        compare(findChildren(findChildren(area, "gauge_temperature")[0], "dialValue")[0].text, "–");
        pretendStats.cpu = 0.75;       // a new reading (the tile draws its gauges afresh)
        tryVerify(() => {
            const needle = findChildren(findChildren(area, "gauge_cpu")[0], "dialNeedle")[0];
            return needle && Math.abs(needle.rotation - (150 + 240 * 0.75 + 90)) < 0.01;
        }, 2000, "the needle follows the reading");
        verify(findChild(area, "networkTapes").visible);
        const tapes = findChildren(area, "labelTapeText").map(t => t.text);
        compare(tapes.length, 2);
        verify(tapes[0].indexOf("▼") === 0 && tapes[0].indexOf("/S") > 0, tapes.join(" | "));
        verify(!findChild(area, "networkRow").visible);
        // The speeds changing size never moves the meters, nor pushes them out of the case.
        const where = () => ["cpu", "temperature", "memory", "disk"].map(n => {
            const g = findChildren(area, "gauge_" + n)[0];
            const r = g.mapToItem(area, 0, 0, g.width, g.height);
            return [Math.round(r.x), Math.round(r.y), Math.round(r.width)];
        });
        wait(50);
        const before = JSON.stringify(where());
        pretendStats.network = { down: 123456789012, up: 98765432109 };
        tryVerify(() => findChildren(area, "labelTapeText")[0].text.indexOf("GB") > 0
                     || findChildren(area, "labelTapeText")[0].text.length > 9, 2000);
        wait(50);
        compare(JSON.stringify(where()), before, "the meters stay where they were");
        for (const t of findChildren(area, "networkTapes")[0].children.filter(c => c.item)) {
            const r = t.mapToItem(area, 0, 0, t.width, t.height);
            verify(r.x >= 0 && r.x + r.width <= area.width + 0.5, "tape inside the case");
        }
        for (const g of where()) verify(g[0] >= 0 && g[0] + g[2] <= area.width + 0.5, "meter inside the case: " + g);
        pretendStats.network = { down: 1500000, up: 20000 };
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => findChild(area, "dialHousing") === null);
        compare(findChildren(area, "dialNeedle").length, 0);
        verify(findChild(area, "networkRow").visible, "the text speeds are back");
        verify(findChild(area, "gaugeText").visible);
        pretendStats.cpu = 0.25;
    }

    // The desk calendar: the pad, the month on the band, today's day number big,
    // the events in ink; "Today" and the date line again in Default.
    function test_the_calendar_is_a_page_a_day_desk_calendar() {
        const today = new Date(2026, 11, 14, 10, 0), day = new Date(2026, 11, 14).getTime() / 1000;
        backend.calendar = { enabled: true, calendars: [{ name: "Synthetic", site: "example.invalid" }], problem: "",
            events: [{ title: "Synthetic event", start: day + 12 * 3600, end: day + 13 * 3600, all_day: false, calendar: "Synthetic" }] };
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "cal", kind: "calendar", settings: {}, placement: { x: 0, y: 0, width: 300, height: 200 } }] };
        const d = workshopDashboard();
        const cal = findChildren(d, "calendarEvents")[0].parent.parent.parent;
        cal.clock = () => today.getTime();
        cal.now = today;
        tryVerify(() => findChildren(cal, "calendarBand").length === 1, 2000, "the pad is drawn");
        compare(findChildren(cal, "calendarDayNumber")[0].text, "14");
        verify(findChildren(cal, "calendarDayNumber")[0].visible);
        verify(findChildren(cal, "calendarMonth")[0].text.indexOf("2026") > 0);
        verify(!findChildren(cal, "calendarToday")[0].visible);
        tryVerify(() => findChildren(cal, "calendarEventTitle").length === 1);
        const title = findChildren(cal, "calendarEventTitle")[0];
        compare(title.text, "Synthetic event");
        verify(Qt.colorEqual(title.color, "#2b2418"), "ink on paper");
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => findChildren(cal, "calendarBand").length === 0);
        verify(findChildren(cal, "calendarToday")[0].visible, "the Today line is back");
        verify(!findChildren(cal, "calendarDayNumber")[0].visible);
        verify(Qt.colorEqual(title.color, d.theme.text));
        backend.calendar = { enabled: false, calendars: [], events: [] };
    }

    // The in-tray: the tray, an envelope per notification (airmail when urgent),
    // a steady tilt, ink on paper; dismissing still asks the service; plain rows in Default.
    function test_notifications_are_letters_in_an_in_tray() {
        backend.asked = [];
        backend.notifications = { enabled: true, problem: "", items: [
            { id: 7, app: "Synthetic", summary: "Plain", body: "One", icon: "", time: 0, urgency: 1 },
            { id: 8, app: "Synthetic", summary: "Urgent", body: "Two", icon: "", time: 0, urgency: 2 },
            { id: 9, app: "Other", summary: "Third", body: "", icon: "", time: 0, urgency: 1 }] };
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "inbox", kind: "notifications", settings: {}, placement: { x: 0, y: 0, width: 230, height: 360 } }] };
        const d = workshopDashboard();
        tryVerify(() => findChildren(d, "inTray").length === 1, 2000, "the tray is drawn");
        tryVerify(() => findChildren(d, "notificationLetter").length === 3, 2000, "three letters");
        // No row above the letters: Clear and the bell lie over them, only while pointed at.
        mouseMove(d, d.width - 2, d.height - 2);
        const header = findChildren(d, "notificationsHeader")[0];
        tryVerify(() => !header.visible, 1000, "the bell hides away from the tray");
        verify(findChildren(d, "workshopLetters")[0].y < 1, "the letters start at the top");
        const letters = findChildren(d, "notificationLetter");
        const urgent = letters.find(l => l.note.urgency === 2), plain = letters.find(l => l.note.id === 7),
              third = letters.find(l => l.note.id === 9);
        // Two columns of envelope-shaped letters (about 3 : 2).
        const at = l => l.mapToItem(d, 0, 0);
        verify(Math.abs(at(plain).y - at(urgent).y) < 4 && at(urgent).x > at(plain).x + plain.width / 2, "side by side");
        verify(at(third).y > at(plain).y + plain.height, "the third on the next row");
        verify(plain.width / plain.height > 1.3 && plain.width / plain.height < 1.6, "envelope proportions " + plain.width + "×" + plain.height);
        verify(findChildren(urgent, "letterAirmail")[0].visible && !findChildren(plain, "letterAirmail")[0].visible);
        verify(Math.abs(plain.rotation) <= 0.9);
        verify(Qt.colorEqual(findChildren(plain, "notificationSummary")[0].color, "#2b2418"), "ink");
        verify(Qt.colorEqual(findChildren(urgent, "notificationSummary")[0].color, "#a8291d"), "urgent in red");
        verify(findChildren(plain, "notificationStamp")[0].visible, "a stamp");
        verify(findChildren(plain, "letterPostmark")[0].visible, "postmarked");
        compare(findChildren(plain, "letterSender")[0].text, "Synthetic", "the sender as return address");
        // Nothing written past the envelope's edge.
        for (const l of letters) for (const t of ["notificationSummary", "notificationBody"]) {
            const item = findChildren(l, t)[0];
            if (!item.visible) continue;
            const r = item.mapToItem(l, 0, 0, item.width, item.height);
            verify(r.y + r.height <= l.height + 0.5, t + " inside the envelope");
        }
        mouseMove(plain, plain.width / 2, plain.height / 2);
        const x = findChildren(plain, "letterDismiss")[0];
        tryVerify(() => x.visible);
        tryVerify(() => header.visible && header.opacity === 1, 1000, "the bell shows near the tray");
        verify(findChildren(d, "notificationsClear")[0].visible);
        mouseClick(x, x.width / 2, x.height / 2);
        verify(backend.asked.some(a => a.indexOf("notifications_dismiss") === 0 && a.indexOf("7") > 0), backend.asked.join("; "));
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => findChildren(d, "inTray").length === 0);
        compare(findChildren(d, "notificationLetter").length, 0);
        tryVerify(() => findChildren(d, "notificationRow").length === 3, 2000, "the ordinary list again");
        verify(header.visible, "Default keeps its row");
        const rowY = () => findChildren(d, "notificationRow")[0].mapToItem(header, 0, 0).y;
        tryVerify(() => rowY() >= header.height, 1000, "the list under it: " + rowY() + " / " + header.height);
        compare(findChildren(d, "notificationRow")[0].rotation, 0);
        backend.notifications = { enabled: false, items: [] };
    }

    // The radio: cabinet, title on the dial, needle tuned by the title, knobs that
    // play, pause and skip; the ordinary buttons again in Default.
    QtObject {
        id: pretendMedia
        property var calls: []
        property bool available: true
        property string title: "Synthetic track"
        property string artist: "Synthetic artist"
        property string identity: "Player"
        property bool playing: false
        property bool canToggle: true
        property bool canNext: true
        property bool canPrevious: true
        function toggle() { calls.push("toggle"); playing = !playing; }
        function next() { calls.push("next"); }
        function previous() { calls.push("previous"); }
    }
    function test_now_playing_is_a_radio() {
        pretendMedia.calls = [];
        pretendMedia.playing = false;
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "radio", kind: "now_playing", settings: {}, placement: { x: 0, y: 0, width: 340, height: 200 } }] };
        const d = createTemporaryObject(dashboardFactory, test, { autoArrange: false, media: pretendMedia });
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "workshop" })));
        tryVerify(() => findChildren(d, "radioCabinet").length === 1, 2000, "the cabinet is drawn");
        tryVerify(() => findChildren(d, "radioPlayPause").length === 1 && findChildren(d, "radioPlayPause")[0].width > 20, 2000);
        compare(findChildren(d, "radioTitle")[0].text, "Synthetic track");
        const needle = findChildren(d, "radioNeedle")[0];
        wait(1200);                                     // it swings to its station first
        const tuned = needle.x;
        verify(tuned > findChildren(d, "radioDial")[0].width * 0.05);
        mouseClick(findChildren(d, "radioPlayPause")[0]);
        verify(pretendMedia.playing, pretendMedia.calls.join(";"));
        mouseClick(findChildren(d, "radioNext")[0]);
        mouseClick(findChildren(d, "radioPrevious")[0]);
        compare(pretendMedia.calls.join(";"), "toggle;next;previous");
        wait(1000);                                     // the needle stays tuned
        compare(needle.x, tuned);
        verify(!findChildren(d, "mediaPlayPause")[0].visible);
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => findChildren(d, "radioCabinet").length === 0);
        compare(findChildren(d, "radioPlayPause").length, 0);
        tryVerify(() => findChildren(d, "mediaPlayPause")[0].visible, 2000, "the ordinary buttons are back");
    }

    // The file tray: the felt tray, a sheet for a file and a manila folder for a
    // folder, a steady tilt, ink names; ✕ still takes a file off; plain chips in Default.
    function test_shelved_files_lie_in_a_felt_tray() {
        backend.asked = [];
        backend.shelf = { items: [
            { id: 1, name: "synthetic.pdf", path: "/synthetic/synthetic.pdf", uri: "file:///synthetic/synthetic.pdf", kind: "pdf", exists: true, is_dir: false, size: 1000 },
            { id: 2, name: "Synthetic", path: "/synthetic/Synthetic", uri: "file:///synthetic/Synthetic", kind: "folder", exists: true, is_dir: true, size: 0 }] };
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "shelf", kind: "file_shelf", settings: {}, placement: { x: 0, y: 0, width: 420, height: 220 } }] };
        const d = workshopDashboard();
        const area = d.cardFor("shelf");
        tryVerify(() => findChild(area, "fileTray") !== null, 2000, "the tray is drawn");
        verify(!findChild(area, "tileCard").visible);
        tryVerify(() => findChildren(area, "fileCardSheet").length === 1 && findChildren(area, "fileCardFolder").length === 1,
                  2000, "a sheet and a folder");
        const chips = findChildren(area, "shelfItem");
        compare(chips.length, 2);
        verify(Math.abs(chips[0].rotation) <= 2.8);
        verify(Qt.colorEqual(findChildren(chips[0], "shelfName")[0].color, "#2b2418"), "ink");
        const remove = findChildren(chips[0], "shelfRemove")[0];
        mouseMove(chips[0], chips[0].width / 2, chips[0].height / 2);
        tryVerify(() => remove.visible);
        mouseClick(remove, remove.width / 2, remove.height / 2);
        verify(backend.asked.some(a => a.indexOf("shelf_remove") === 0), backend.asked.join("; "));
        tryCompare(backend.shelf.items, "length", 1);
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => findChild(area, "fileTray") === null);
        compare(findChildren(area, "fileCardFolder").length, 0);
        compare(findChildren(area, "shelfItem")[0].rotation, 0);
        backend.shelf = { items: [] };
    }

    // The LED clock: the case, red digits showing the time left, lamps for the
    // phase, keys that start, pause and skip; the ordinary look again in Default.
    function test_the_focus_timer_is_an_led_clock() {
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "timer", kind: "focus_timer", settings: {}, placement: { x: 0, y: 0, width: 240, height: 200 } }] };
        const d = workshopDashboard();
        tryVerify(() => findChildren(d, "clockCase").length === 1, 2000, "the case is drawn");
        tryVerify(() => findChildren(d, "clockStart").length === 1 && findChildren(d, "clockStart")[0].width > 20, 2000);
        const front = findChildren(d, "workshopClock")[0].item;
        const timer = front.timer;
        compare(JSON.stringify(front.digits), "[2,5,0,0]");
        compare(findChildren(d, "clockDigit")[0].lit, "abdeg", "a lit 2");
        const lamps = findChildren(d, "clockLamps")[0].children;
        verify(lamps[0].on && !lamps[1].on);
        mouseClick(findChildren(d, "clockStart")[0]);
        verify(timer.running);
        compare(findChildren(d, "clockStart")[0].text, "PAUSE");
        mouseClick(findChildren(d, "clockStart")[0]);
        verify(!timer.running);
        mouseClick(findChildren(d, "clockSkip")[0]);
        compare(timer.phase, "short_break");
        verify(lamps[1].on && !lamps[0].on);
        compare(JSON.stringify(front.digits), "[-1,5,0,0]", "a blank first digit under ten minutes");
        verify(!findChildren(d, "timerTime")[0].visible);
        verify(d.theme.applyStyle(JSON.stringify({ version: 1, theme: "default" })));
        tryVerify(() => findChildren(d, "clockCase").length === 0);
        compare(findChildren(d, "clockStart").length, 0);
        tryVerify(() => findChildren(d, "timerTime")[0].visible, 2000, "the ordinary look is back");
    }
}

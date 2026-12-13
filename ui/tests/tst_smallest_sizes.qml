import QtQuick
import QtTest
import ".."
import "../LayoutPlan.js" as LayoutPlan

// Every tile at its smallest size (LayoutPlan.js `smallest`), with contents: nothing
// may be drawn outside the tile, at that size and at that height or width with more room
// the other way. Pretend data only. The terminal and the Mini browser are real windows
// over their tiles and are not drawn here.

TestCase {
    id: test
    name: "SmallestSizes"; width: 900; height: 900; visible: true; when: windowShown
    Theme { id: th }
    readonly property double t0: Date.now()
    function clip(id, kind, excerpt, extra) {
        return Object.assign({ id: id, kind: kind, excerpt: excerpt, image_size: null, formats: ["text/plain"], bytes: 9, truncated: false,
            first_copied_ms: t0, last_copied_ms: t0, times: 1, source: { window: "7", app_id: "editor", title: "E", how_known: "" }, pinned: false }, extra || {});
    }
    function win(id, t, w, h) { return { id: id, app_id: "app", title: t, width: w, height: h, floating: true, parent: "", urgent: false }; }
    QtObject {
        id: svc
        property bool ready: true
        property bool busy: false
        property string error: ""
        property var capabilities: ({ backend: "umbriel", retrieve: true })
        property var desktop: ({ connected: true, dashboard_visible: true, origin: { id: "1", name: "2", output: "D" },
            parked: [test.win("t", "Document", 400, 800), test.win("w", "Browser", 1200, 700), test.win("d", "Player", 600, 400)] })
        property var clipboard: ({ enabled: true, running: true, saving: true, problem: null, items: [
            test.clip("a", "text", "Synthetic note text that is fairly long"), test.clip("b", "link", "https://example.org/page", { pinned: true }),
            test.clip("c", "files", "file:///tmp/x/Report.txt"), test.clip("d", "text", "Another copied line")] })
        property var todo: ({ items: [{ index: 0, text: "Buy oat milk and bread", done: false }, { index: 1, text: "Call the garage", done: true }, { index: 2, text: "Write report", done: false }] })
        property var shelf: ({ items: [{ id: "1", name: "Report draft.pdf", path: "/x", uri: "file:///x", exists: true, is_dir: false, size: 1200, kind: "text", added: 0 },
                                       { id: "2", name: "photo.png", path: "/y", uri: "file:///y", exists: true, is_dir: false, size: 1200, kind: "text", added: 0 }] })
        property var notifications: ({ enabled: true, running: true, problem: "", items: [
            { id: "2", app: "Mail", icon: "", summary: "New message", body: "From Sam", urgency: 1, time: test.t0 / 1000 - 30, closed: false },
            { id: "1", app: "Chat", icon: "", summary: "Hello", body: "Lunch today?", urgency: 1, time: test.t0 / 1000 - 7200, closed: false }] })
        property var calendar: ({ enabled: true, calendars: [{ name: "Home", site: "x" }], fetching: false, updated: 1, problem: "", events: [
            { title: "Dentist", start: test.t0/1000 + 3600, end: test.t0/1000 + 7200, all_day: false, place: "High St", location: "High St", calendar: 0 },
            { title: "Team call", start: test.t0/1000 + 90000, end: test.t0/1000 + 93000, all_day: false, place: "", location: "", calendar: 0 }] })
        property var notes: []
        property var pinnedNotes: []
        function request(m, p, cb) {
            if (m === "read_note") cb({ ok: true, result: { text: "Shopping\noat milk, bread, eggs\nand something for the weekend" } });
            else if (m === "widget_state") cb({ ok: true, result: { state: {} } });
            else cb({ ok: true, result: {} });
        }
        function refreshNotes(d) { if (d) d(true); }
    }
    QtObject { id: sys
        property var calls: []
        property bool wifiAvailable: true; property bool wifiOn: true; property bool bluetoothAvailable: true; property bool bluetoothOn: false
        property bool audioAvailable: true; property bool muted: false; property real volume: 0.4; property bool brightnessAvailable: true
        property real brightness: 0.7; property bool nightLightOn: false; property bool nightLightKnown: false; property string problem: ""
        property string powerProfile: "balanced"; property var powerProfiles: ["power-saver", "balanced"]; property bool powerProfileAvailable: true
        property bool caffeineOn: false; property bool caffeineKnown: false }
    QtObject { id: dndObj; property bool available: true; property bool on: false }
    QtObject { id: st; property var cpu: 0.42; property var temperature: 63.4; property var memory: ({ total: 16e9, used: 12e9, fraction: 0.75 })
        property var disk: ({ size: 5e11, used: 4.6e11, fraction: 0.92 }); property var network: ({ down: 1500000, up: 20000 }); property string problem: "" }
    QtObject { id: mediaObj; property bool available: true; property bool playing: true; property var ran: []; property string identity: "P"; property string title: "Synthetic Song"; property string artist: "Test Band"
        property string artUrl: ""; property string playerName: "P"; property bool canPrevious: true; property bool canNext: true; property bool canToggle: true; property var player: ({}) }
    readonly property var none: ({ x: 0, y: 0, width: 1, height: 1 })
    Component { id: cNote; NoteCard { theme: th; noteName: "a.md"; recentCard: true; bridge: svc; placement: test.none; modified: 1 } }
    Component { id: cClip; ClipboardHistory { theme: th; bridge: svc; placement: test.none; appInfo: id => ({ name: "Editor", icon: "" }) } }
    Component { id: cTog; SystemToggles { theme: th; system: sys; dnd: dndObj; placement: test.none } }
    Component { id: cMon; SystemMonitor { theme: th; stats: st; placement: test.none } }
    Component { id: cCalc; Calculator { theme: th; placement: test.none } }
    Component { id: cTodo; TodoList { theme: th; bridge: svc; placement: test.none } }
    Component { id: cShelf; FileShelf { theme: th; bridge: svc; placement: test.none } }
    Component { id: cPark; ParkedWindows { theme: th; bridge: svc; placement: test.none } }
    Component { id: cTimer; FocusTimer { theme: th; bridge: svc; moduleId: "t"; placement: test.none } }
    Component { id: cNow; NowPlaying { theme: th; media: mediaObj; placement: test.none } }
    Component { id: cCal; CalendarWidget { theme: th; bridge: svc; placement: test.none } }
    Component { id: cNotif; Notifications { theme: th; bridge: svc; dnd: dndObj; placement: test.none } }
    Component { id: cClock; ClockWidget { theme: th; placement: test.none } }

    function leaves(item, tile, clipRect, out) {
        for (let i = 0; i < item.children.length; ++i) {
            const c = item.children[i];
            if (!c.visible || c.opacity === 0 || c.width <= 0 || c.height <= 0) continue;
            let clipNow = clipRect;
            const r = c.mapToItem(tile, 0, 0, c.width, c.height);
            let x2 = r.x + r.width, y2 = r.y + r.height, x1 = r.x, y1 = r.y;
            if (clipRect) { x2 = Math.min(x2, clipRect[2]); y2 = Math.min(y2, clipRect[3]); x1 = Math.max(x1, clipRect[0]); y1 = Math.max(y1, clipRect[1]); }
            const drawn = (c.text !== undefined && c.text !== "" && c.contentWidth !== undefined) || (c.radius !== undefined && c.color !== undefined && (c.color.a > 0 || (c.border && c.border.width > 0 && c.border.color.a > 0)))
                || c.objectName === "fallbackIcon" || c.objectName === "noctaliaGlyph";
            if (drawn && x2 > x1 && y2 > y1) out.push([x1, y1, x2, y2, c.text ? String(c.text).slice(0, 20) : c.objectName || "box"]);
            if (c.clip) clipNow = [x1, y1, x2, y2];
            leaves(c, tile, clipNow, out);
        }
        return out;
    }
    function over(t) {
        return leaves(t, t, null, []).filter(r => r[0] < -1 || r[1] < -1 || r[2] > t.width + 1 || r[3] > t.height + 1);
    }
    readonly property var parts: ({ recent_note: cNote, clipboard: cClip, system_toggles: cTog, system_monitor: cMon,
        calculator: cCalc, todo: cTodo, file_shelf: cShelf, parked_windows: cPark, focus_timer: cTimer,
        now_playing: cNow, calendar: cCal, notifications: cNotif, clock: cClock })
    function test_everything_stays_inside_data() { return Object.keys(parts).map(kind => ({ tag: kind })); }
    function test_everything_stays_inside(row) {
        const least = LayoutPlan.usableSize(row.tag);
        for (const size of [[least.width, least.height], [least.width, 600], [600, least.height], [330, least.height]]) {
            const t = createTemporaryObject(parts[row.tag], test, { width: size[0], height: size[1] });
            wait(150);
            verify(leaves(t, t, null, []).length > 0, "something is drawn");
            compare(over(t).map(b => b[4] + " " + b.slice(0, 4).map(Math.round)), [], size.join("x"));
            t.destroy();
        }
    }
    // The check itself notices a tile that is too small.
    function test_the_check_notices_a_tile_too_small() {
        const t = createTemporaryObject(cTog, test, { width: 120, height: 90 });
        wait(150);
        verify(over(t).length > 0);
    }
    function test_the_calculator_keeps_its_keys_at_its_smallest() {
        const least = LayoutPlan.usableSize("calculator");
        const t = createTemporaryObject(cCalc, test, { width: least.width, height: least.height });
        verify(findChild(t, "calcKeypad").visible);
        for (const key of ["1", "+", "2", "="]) t.press(key);
        compare(t.history.length, 1);
        wait(50);
        verify(findChild(t, "calcKeypad").visible, "also after a sum");
        compare(over(t).length, 0);
    }
}

import QtQuick
import QtTest
import ".."
import "../ParkedLayout.js" as ParkedLayout

TestCase {
    id: test
    name: "ParkedWindows"
    width: 900; height: 600
    visible: true           // tiles are clicked with the (synthetic) mouse
    when: windowShown

    function win(id, title, w, h, extra) {
        return Object.assign({ id: id, app_id: "org.example." + title, title: title, pid: 1,
                               width: w, height: h, parent: null, urgent: false }, extra || {});
    }
    QtObject {
        id: backend
        property bool ready: true
        property var capabilities: ({ backend: "umbriel", retrieve: true })
        property var desktop: null
        property var requests: []
        property var pending: null      // callback of the retrieval in flight
        function request(method, params, callback) {
            requests.push({ method: method, params: params });
            pending = callback;
        }
    }
    Component {
        id: factory
        ParkedWindows {
            width: 800; height: 500
            bridge: backend
            placement: ({ x: 0, y: 0, width: 800, height: 500 })
        }
    }
    function init() {
        backend.ready = true;
        backend.capabilities = { backend: "umbriel", retrieve: true };
        backend.requests = [];
        backend.pending = null;
        backend.desktop = { connected: true, dashboard_visible: true,
                            origin: { id: "DP-1:2", name: "2", output: "DP-1" },
                            parked: [win("t", "Tall", 400, 800), win("w", "Wide", 1200, 400), win("d", "Save?", 300, 200, { parent: "w" })] };
    }
    function tiles(area) {
        const found = [];
        const walk = item => {
            if (item.objectName === "parkedTile") found.push(item);
            for (let i = 0; i < item.children.length; ++i) walk(item.children[i]);
        };
        walk(area);
        return found.sort((a, b) => a.index - b.index);
    }
    function statusOf(area) { return findChild(area, "parkedStatus").text; }

    function test_tiles_keep_proportions_and_labels() {
        const area = createTemporaryObject(factory, test);
        const shown = tiles(area);
        compare(shown.length, 3);
        compare(shown[0].Accessible.name, "Bring back Tall");
        fuzzyCompare(shown[0].width / shown[0].height, 0.5, 0.02);
        fuzzyCompare(shown[1].width / shown[1].height, 3, 0.05);
        // No words on the area when windows are parked; the destination is
        // still known, for screen readers.
        compare(statusOf(area), "");
        verify(!findChild(area, "parkedStatus").visible);
        verify(area.destinationText.indexOf("workspace 2 on DP-1") >= 0);
        // A dialog says whose it is; other tiles name their application.
        const texts = [];
        const walk = item => { if (item.text !== undefined) texts.push(item.text); for (const c of item.children) walk(c); };
        walk(shown[2]);
        verify(texts.indexOf("Dialog of Wide") >= 0, JSON.stringify(texts));
        texts.length = 0;
        walk(shown[0]);
        verify(texts.indexOf("org.example.Tall") >= 0, JSON.stringify(texts));
    }

    function test_click_retrieves_one_at_a_time_and_reports_failure() {
        const area = createTemporaryObject(factory, test);
        let shown = tiles(area);
        mouseClick(shown[1]);
        compare(backend.requests.length, 1);
        compare(backend.requests[0].method, "retrieve");
        compare(backend.requests[0].params.window, "w");
        compare(area.pendingId, "w");
        verify(!shown[0].enabled);          // nothing else while one is on its way
        mouseClick(shown[0]);
        compare(backend.requests.length, 1);
        backend.pending({ ok: false, error: "the window did not arrive" });
        compare(area.pendingId, "");
        verify(statusOf(area).indexOf("Could not bring back “Wide”") >= 0);
        verify(shown[0].enabled);
        // Success: the tile goes when the service's desktop event says so.
        mouseClick(shown[0]);
        backend.pending({ ok: true, result: { to_origin: true } });
        backend.desktop = Object.assign({}, backend.desktop, { parked: [win("w", "Wide", 1200, 400)] });
        compare(tiles(area).length, 1);
        compare(area.message, "");
    }

    function test_empty_and_unavailable_states_show_no_tiles() {
        const area = createTemporaryObject(factory, test);
        backend.desktop = Object.assign({}, backend.desktop, { parked: [] });
        compare(statusOf(area), "");                      // nothing parked: no words
        verify(!findChild(area, "parkedStatus").visible);
        backend.desktop = { connected: false, dashboard_visible: false, parked: [win("x", "Stale", 10, 10)], origin: null };
        compare(tiles(area).length, 0);     // never a list Puck cannot currently see
        verify(statusOf(area).indexOf("Lost contact") === 0);
        backend.capabilities = { backend: "none", retrieve: false };
        verify(statusOf(area).indexOf("not connected to a window manager") >= 0);
        backend.ready = false;
        verify(statusOf(area).indexOf("Waiting for the Puck service") === 0);
    }

    function test_service_down_disables_clicks() {
        const area = createTemporaryObject(factory, test);
        backend.ready = false;
        mouseClick(tiles(area)[0]);
        compare(backend.requests.length, 0);
    }

    function test_arrangement() {
        const sizes = [{ width: 400, height: 800 }, { width: 1200, height: 400 }, { width: 500, height: 500 },
                       { width: 0, height: 0 }, { width: 100000, height: 10 }];
        const result = ParkedLayout.arrange(sizes, 700, 400, 10, 300);
        compare(result.rects.length, 5);
        for (let i = 0; i < sizes.length; ++i) {
            const r = result.rects[i];
            verify(r.x >= 0 && r.y >= 0 && r.x + r.width <= 700 + 1 && r.y + r.height <= 400 + 1, JSON.stringify(r));
            for (let j = 0; j < i; ++j) {
                const o = result.rects[j];
                verify(!(r.x < o.x + o.width && o.x < r.x + r.width && r.y < o.y + o.height && o.y < r.y + r.height),
                       "tiles " + i + " and " + j + " overlap");
            }
        }
        fuzzyCompare(result.rects[0].width / result.rects[0].height, 0.5, 0.03);
        fuzzyCompare(result.rects[3].width / result.rects[3].height, 1, 0.03);   // unknown size: square
        fuzzyCompare(result.rects[4].width / result.rects[4].height, 4, 0.05);   // extreme shape clamped
        compare(result.contentHeight, 400);
        // One window is capped rather than filling the whole area.
        const single = ParkedLayout.arrange([{ width: 800, height: 600 }], 700, 400, 10, 300);
        compare(single.rects[0].height, 300);
        // Too many to fit at a readable size: rows keep the minimum and the area scrolls.
        const many = [];
        for (let k = 0; k < 60; ++k) many.push({ width: 800, height: 600 });
        const crowded = ParkedLayout.arrange(many, 300, 200, 8, 300);
        compare(crowded.rects[0].height, ParkedLayout.MIN_ROW);
        verify(crowded.contentHeight > 200);
        compare(ParkedLayout.arrange([], 300, 200, 8, 300).rects.length, 0);
    }
    // Real images: a tile with a captured image shows it, takes its proportions
    // and names the window along the bottom; a new serial swaps in the next image
    // without the tile ever going blank.
    function fixture(name) { return Qt.resolvedUrl(name).toString().replace("file://", ""); }
    function images(tile) {
        const found = [];
        const walk = item => { if (item.objectName === "previewImage") found.push(item); for (const c of item.children) walk(c); };
        walk(tile);
        return found;
    }
    function test_preview_image_shown_with_its_proportions_and_refreshed_without_blank() {
        backend.desktop = { connected: true, dashboard_visible: true, origin: null,
                            parked: [win("p", "Pictured", 900, 900,
                                         { preview: { path: fixture("preview-a.png"), width: 160, height: 80, serial: 1 } }),
                                     win("n", "Plain", 400, 400)] };
        const area = createTemporaryObject(factory, test);
        const shown = tiles(area);
        compare(shown.length, 2);
        tryVerify(() => shown[0].showsImage, 3000, "the image did not load");
        verify(!shown[1].showsImage, "a window without an image keeps the labelled tile");
        fuzzyCompare(shown[0].width / shown[0].height, 2, 0.05);     // the image's 160×80, not 900×900
        const visibleImages = () => images(tiles(area)[0]).filter(i => i.visible && i.status === Image.Ready);
        compare(visibleImages().length, 1);
        verify(visibleImages()[0].source.toString().indexOf("preview-a.png?1") >= 0);
        const texts = [];
        const walk = item => { if (item.visible && item.text !== undefined) texts.push(item.text); for (const c of item.children) walk(c); };
        walk(shown[0]);
        verify(texts.indexOf("Pictured") >= 0, JSON.stringify(texts));

        // Refresh: same window, next serial, other file. Never zero visible images.
        let blank = false;
        const watcher = Qt.createQmlObject('import QtQuick; Timer { interval: 5; repeat: true; running: true }', test);
        let checks = 0;
        watcher.triggered.connect(() => { checks++; if (visibleImages().length === 0) blank = true; });
        backend.desktop = { connected: true, dashboard_visible: true, origin: null,
                            parked: [win("p", "Pictured", 900, 900,
                                         { preview: { path: fixture("preview-b.png"), width: 160, height: 80, serial: 2 } }),
                                     win("n", "Plain", 400, 400)] };
        const again = tiles(area)[0];
        tryVerify(() => images(again).some(i => i.visible && i.source.toString().indexOf("preview-b.png?2") >= 0), 3000);
        wait(50);
        watcher.destroy();
        verify(checks > 3, "the watcher did not run");
        verify(!blank, "the tile went blank during a refresh");
        verify(shown[0] === tiles(area)[0], "the tile was rebuilt instead of updated");
        mouseClick(again);
        compare(backend.requests[0].params.window, "p");
    }

    // Alt+click (or Alt+Enter) asks to use the window over PhaseShift; a
    // plain click still brings it back. While in use its tile stays, marked, disabled.
    function test_alt_click_borrows_instead_of_retrieving() {
        const area = createTemporaryObject(factory, test);
        const asked = [];
        area.borrowRequested.connect((window, then) => asked.push({ window: window, then: then }));
        mouseClick(tiles(area)[1], 20, 20, Qt.LeftButton, Qt.AltModifier);
        compare(asked.length, 1);
        compare(asked[0].window, "w");
        compare(backend.requests.length, 0, "an Alt+click must not also bring it back");
        compare(area.pendingId, "w");
        verify(!tiles(area)[0].enabled, "one trip at a time");
        asked[0].then({ ok: false, error: "Umbriel refused" });
        compare(area.pendingId, "");
        verify(statusOf(area).indexOf("over PhaseShift: Umbriel refused") >= 0, statusOf(area));

        // The keyboard way: Alt+Enter on a focused tile.
        tiles(area)[0].forceActiveFocus();
        keyClick(Qt.Key_Return, Qt.AltModifier);
        compare(asked.length, 2);
        compare(asked[1].window, "t");
        asked[1].then({ ok: true, result: {} });

        // Plain click: retrieval, as before.
        mouseClick(tiles(area)[0]);
        compare(backend.requests.length, 1);
        compare(backend.requests[0].method, "retrieve");
        backend.pending({ ok: true, result: {} });

        // In use: the tile stays in its place, says so, and cannot be clicked.
        backend.desktop = { connected: true, dashboard_visible: true, origin: null,
                            parked: [win("t", "Tall", 400, 800), win("w", "Wide", 1200, 400, { borrowed: true })] };
        const shown = tiles(area);
        compare(shown.length, 2);
        verify(!shown[1].enabled);
        const texts = [];
        const walk = item => { if (item.visible && item.text !== undefined) texts.push(item.text); for (const c of item.children) walk(c); };
        walk(shown[1]);
        verify(texts.indexOf("In use over PhaseShift") >= 0, JSON.stringify(texts));
        mouseClick(shown[1], 20, 20, Qt.LeftButton, Qt.AltModifier);
        compare(asked.length, 2, "already in use");
    }
}

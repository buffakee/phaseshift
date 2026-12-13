import QtQuick
import QtTest
import ".."

// The Mini browser's tile against a pretend service: docking like the
// terminal, the see-through spot, and Puck's URL bar that stays folded until Alt is
// held over the page (reported by the page helper, or seen by PhaseShift itself).
TestCase {
    id: test
    name: "MiniBrowser"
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
        property var browser: ({})
        property var asked: []
        property bool refuse: false
        function refreshNotes(done) { if (done) done(true); }
        function request(method, p, callback) {
            asked.push({ method: method, params: p });
            if (refuse) { callback({ ok: false, error: "the Mini browser's window did not appear" }); return; }
            callback({ ok: true, result: { window: "b1", opened: false, moved: true, covered: p.area === null } });
            if (method === "browser_dock" && p.area) {
                desktop = Object.assign({}, desktop, { browser:
                    { id: "b1", x: p.area.x, y: p.area.y, width: p.area.width, height: p.area.height,
                      visible: true, minimized: false, docked: true } });
                browser = Object.assign({}, browser, { running: true, pid: 77 });
            }
        }
        function change(method, p, done) { if (done) done(false); }
    }
    // As in shell.qml with PUCK_DEV_IPC=1: the host check's pointer instruments over and
    // behind the dashboard must not keep hover from Puck's URL bar.
    Component { id: factory; Dashboard { autoArrange: false; width: 900; height: 700; bridge: backend; shown: true
        Item { anchors.fill: parent; z: -1; HoverHandler { } }
        Item { anchors.fill: parent; z: 1000; PointHandler { acceptedButtons: Qt.AllButtons } } } }

    function status(extra) {
        return Object.assign({ enabled: true, running: false, pid: null, address: "https://example.org/",
                               title: "Example", failed: false, pointer_on_page: false, bar_requests: 0,
                               problem: null }, extra || {});
    }
    function init() {
        backend.asked = [];
        backend.refuse = false;
        backend.browser = status();
        backend.desktop = { connected: true, dashboard_visible: true, parked: [], terminal: null, browser: null };
        backend.dashboard = { revision: 1, schema_version: 1, modules: [
            { id: "web", kind: "mini_browser", settings: {}, placement: { x: 100, y: 40, width: 240, height: 440 } }] };
    }
    function sent(method) { return backend.asked.filter(a => a.method === method); }
    function last(method) { const s = sent(method); return s.length ? s[s.length - 1].params : undefined; }
    function tileOf(d) { return d.browserTile().item; }

    function test_docks_over_the_tile_and_leaves_the_page_uncovered() {
        const d = createTemporaryObject(factory, test);
        tryVerify(() => sent("browser_dock").length === 1);
        const tile = d.browserTile();
        const r = tile.mapToItem(d, 0, 0, tile.width, tile.height);
        compare(last("browser_dock").area, { x: Math.round(r.x), y: Math.round(r.y), width: 240, height: 440 });
        tryVerify(() => d.browserActive);
        compare(d.browserHole.width, 240);
        compare(d.browserHole.height, 440, "no bar: the whole tile is the page");
        verify(!findChild(tileOf(d), "browserPlaceholder").visible);
        verify(!findChild(tileOf(d), "browserBar").visible, "folded until asked");
        wait(400);
        compare(sent("browser_dock").length, 1, "nothing changed, nothing asked again");
    }

    // Each opening of PhaseShift: placed, then checked three more times (1.5 s apart)
    // with the same place and size, then nothing until PhaseShift opens again.
    function test_checked_a_few_times_after_each_opening_only() {
        const d = createTemporaryObject(factory, test, { shown: false });
        wait(400);
        compare(sent("browser_dock").length, 0, "hidden: nothing placed");
        d.shown = true;
        tryVerify(() => sent("browser_dock").length === 1);
        const first = JSON.stringify(last("browser_dock").area);
        tryVerify(() => sent("browser_dock").length === 4, 6000);
        verify(sent("browser_dock").every(a => JSON.stringify(a.params.area) === first),
               "every check asks for the tile's own place and size");
        wait(2000);
        compare(sent("browser_dock").length, 4, "no checks after the first few seconds");
        d.shown = false;
        const hidden = sent("browser_dock").length;
        wait(2000);
        compare(sent("browser_dock").length, hidden, "no checks while hidden");
        d.shown = true;
        tryVerify(() => sent("browser_dock").length === hidden + 4, 6000);
        wait(2000);
        compare(sent("browser_dock").length, hidden + 4, "the same few checks at the next opening");
        // Closed just after an opening: the checks leave it closed.
        d.shown = false;
        d.shown = true;
        tryVerify(() => d.browserActive);
        const open = sent("browser_dock").length;
        backend.desktop = Object.assign({}, backend.desktop, { browser: null });
        wait(5000);
        compare(sent("browser_dock").length, open, "a closed browser is not opened again by a check");
    }

    function test_alt_over_the_page_opens_the_bar_which_folds_again() {
        const d = createTemporaryObject(factory, test);
        tryVerify(() => d.browserActive);
        const tile = tileOf(d);
        backend.browser = status({ running: true, pid: 77, pointer_on_page: true, bar_requests: 1 });
        tryVerify(() => tile.barOpen);
        verify(findChild(tile, "browserBar").visible);
        compare(findChild(tile, "browserAddress").text, "https://example.org/");
        const top = Math.round(d.browserTile().mapToItem(d, 0, 0).y);
        // The page is moved below the bar (never under it). The keyboard is not moved:
        // that would throw the pointer to the screen's centre.
        compare(last("browser_dock").area.y, top + 40);
        compare(last("browser_dock").area.height, 400);
        compare(sent("browser_focus").length, 0);
        compare(d.browserHole.y, top + 40);
        compare(d.browserHole.height, 400, "the bar's strip takes clicks");
        // Not pointed at, nothing typed: it folds and the page moves back up.
        tryVerify(() => !tile.barOpen, 3000);
        compare(last("browser_dock").area.y, top);
        compare(sent("browser_focus").length, 0);
        compare(d.browserHole.height, 440);
    }

    function test_alt_seen_by_phaseshift_holds_the_bar_open() {
        const d = createTemporaryObject(factory, test);
        tryVerify(() => d.browserActive);
        const tile = tileOf(d);
        d.altHeld = true;
        wait(100);
        verify(!tile.barOpen, "the pointer is not on the page");
        d.altHeld = false;
        backend.browser = status({ running: true, pid: 77, pointer_on_page: true });
        d.altHeld = true;
        tryVerify(() => tile.barOpen);
        wait(2000);
        verify(tile.barOpen, "stays while Alt is held");
        d.altHeld = false;
        tryVerify(() => !tile.barOpen, 3000);
    }

    // The page can report "pointer on me" after the pointer has left it; while
    // PhaseShift itself feels the pointer, Alt (seen by PhaseShift or by the page) does
    // nothing.
    function test_alt_elsewhere_on_phaseshift_never_opens_the_bar() {
        const d = createTemporaryObject(factory, test);
        tryVerify(() => d.browserActive);
        const tile = tileOf(d);
        tile.pointerOnPhaseShift = true;
        backend.browser = status({ running: true, pid: 77, pointer_on_page: true });
        d.altHeld = true;
        wait(100);
        verify(!tile.barOpen, "PhaseShift's Alt with the pointer on PhaseShift");
        d.altHeld = false;
        backend.browser = status({ running: true, pid: 77, pointer_on_page: true, bar_requests: 1 });
        wait(100);
        verify(!tile.barOpen, "the page's stale Alt report");
        tile.pointerOnPhaseShift = false;
        backend.browser = status({ running: true, pid: 77, pointer_on_page: true, bar_requests: 2 });
        tryVerify(() => tile.barOpen);
    }

    function test_pointed_at_the_bar_stays_open_after_alt() {
        const d = createTemporaryObject(factory, test);
        tryVerify(() => d.browserActive);
        const tile = tileOf(d);
        backend.browser = status({ running: true, pid: 77, pointer_on_page: true, bar_requests: 1 });
        tryVerify(() => tile.barOpen);
        // The pointer rests on the bar, over the Back button, without clicking.
        const backButton = findChild(tile, "browserBack");
        mouseMove(backButton, backButton.width / 2, backButton.height / 2);
        wait(2500);
        verify(tile.barOpen, "pointed at, so it stays after the moment Alt gives");
        // Off the bar, onto the page (another window here: just away from the bar).
        mouseMove(d, 5, d.height - 5);
        tryVerify(() => !tile.barOpen, 3000);
    }

    function test_typing_an_address_opens_it() {
        const d = createTemporaryObject(factory, test);
        tryVerify(() => d.browserActive);
        const tile = tileOf(d);
        backend.browser = status({ running: true, pid: 77, pointer_on_page: true, bar_requests: 1 });
        tryVerify(() => tile.barOpen);
        // Back, forward, reload and the address side by side (found once all at one spot).
        const xs = ["browserBack", "browserForward", "browserReload", "browserAddress"]
            .map(n => findChild(tile, n).mapToItem(null, 0, 0).x);
        verify(xs[0] < xs[1] && xs[1] < xs[2] && xs[2] < xs[3], JSON.stringify(xs));
        const backButton = findChild(tile, "browserBack");
        mouseClick(backButton);
        compare(sent("browser_back").length, 1);
        verify(tile.barOpen, "pointed at, so it stays");
        const field = findChild(tile, "browserAddress");
        field.forceActiveFocus();
        field.text = "puck dota";
        field.accepted();
        compare(last("browser_go"), { address: "puck dota" });
        verify(!field.activeFocus, "Enter hands the page back");
    }

    function test_an_empty_or_failed_page_shows_the_bar_by_itself() {
        backend.browser = status({ address: null });
        const d = createTemporaryObject(factory, test);
        tryVerify(() => d.browserActive);
        const tile = tileOf(d);
        verify(tile.barOpen, "nothing opened yet: the bar is there to type into");
        compare(findChild(tile, "browserAddress").text, "");
        wait(1800);
        verify(tile.barOpen);
        backend.browser = status({ running: true, address: "https://example.org/" });
        tryVerify(() => !tile.barOpen);
        backend.browser = status({ running: true, address: "https://gone.example/", failed: true });
        tryVerify(() => tile.barOpen);
    }

    function test_editing_hides_it_and_says_why() {
        const d = createTemporaryObject(factory, test);
        tryVerify(() => d.browserActive);
        d.editing = true;
        tryVerify(() => last("browser_dock").area === null);
        verify(!d.browserActive);
        const tile = tileOf(d);
        verify(findChild(tile, "browserPlaceholder").visible);
        verify(findChild(tile, "browserMessage").text.indexOf("edit the layout") >= 0);
        d.editing = false;
        tryVerify(() => d.browserActive);
    }

    function test_closed_refused_or_off_is_explained() {
        const d = createTemporaryObject(factory, test);
        tryVerify(() => d.browserActive);
        // Closed (for example Alt+Q on its window): the button opens it again.
        backend.desktop = Object.assign({}, backend.desktop, { browser: null });
        backend.browser = status({ running: false });
        const tile = tileOf(d);
        tryVerify(() => findChild(tile, "browserOpen").visible);
        verify(findChild(tile, "browserMessage").text.indexOf("was closed") >= 0);
        const before = sent("browser_dock").length;
        mouseClick(findChild(tile, "browserOpen"));
        tryVerify(() => sent("browser_dock").length === before + 1);

        backend.refuse = true;
        backend.desktop = Object.assign({}, backend.desktop, { browser: null });
        d.dockBrowser(true);
        tryVerify(() => findChild(tile, "browserMessage").text.indexOf("did not appear") >= 0);

        backend.refuse = false;
        backend.browser = { enabled: false, running: false, problem: "Chromium was not found" };
        const count = sent("browser_dock").length;
        d.dockBrowser(true);
        compare(findChild(tile, "browserMessage").text, "Chromium was not found");
        compare(sent("browser_dock").length, count, "nothing asked while it is off");
    }
}

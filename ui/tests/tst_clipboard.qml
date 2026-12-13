import QtQuick
import QtTest
import ".."

// ClipboardHistory.qml against a pretend service: synthetic items only.
TestCase {
    id: test
    name: "ClipboardHistory"
    width: 700; height: 600
    visible: true
    when: windowShown

    readonly property double t0: Date.now()
    function item(id, kind, excerpt, extra) {
        return Object.assign({ id: id, kind: kind, excerpt: excerpt, image_size: null,
                               formats: ["text/plain"], bytes: excerpt.length, truncated: false,
                               first_copied_ms: t0 - 120000, last_copied_ms: t0 - 120000, times: 1,
                               source: null, pinned: false }, extra || {});
    }
    QtObject {
        id: backend
        property bool ready: true
        property var clipboard: null
        property var requests: []
        property var reply: ({ ok: true, result: null })
        function request(method, params, callback) {
            requests.push({ method: method, params: params });
            callback(reply);
        }
    }
    Component {
        id: factory
        ClipboardHistory {
            width: 650; height: 550
            bridge: backend
            placement: ({ x: 0, y: 0, width: 650, height: 550 })
            appInfo: id => id === "org.example.Editor" ? { name: "Editor App", icon: "" } : { name: "", icon: "" }
        }
    }
    function init() {
        backend.ready = true;
        backend.requests = [];
        backend.reply = { ok: true, result: null };
        backend.clipboard = { enabled: true, running: true, saving: true, problem: null, items: [
            item("a1", "text", "Synthetic note text\nsecond line",
                 { source: { window: "7", app_id: "org.example.Editor", title: "Editor", how_known: "inferred: x" },
                   times: 3, formats: ["text/plain", "text/html"] }),
            item("b2", "link", "https://example.org/page", { pinned: true }),
            item("c3", "files", "file:///tmp/synthetic/Report%20draft.txt\r\nfile:///tmp/synthetic/b.png\r\n"),
            item("d4", "image", "", { image_size: [160, 80], formats: ["image/png"], bytes: 269,
                                      image: Qt.resolvedUrl("preview-a.png").toString().replace("file://", "") })
        ] };
    }
    function rows(area) {
        const found = [];
        const walk = it => {
            if (it.objectName === "clipboardItem") found.push(it);
            for (let i = 0; i < it.children.length; ++i) walk(it.children[i]);
        };
        walk(area);
        return found.sort((a, b) => a.index - b.index);
    }
    function statusOf(area) { return findChild(area, "clipboardStatus"); }
    // A tile with all rows created and laid out.
    function make() {
        const area = createTemporaryObject(factory, test);
        tryVerify(() => rows(area).length === 4 && rows(area)[3].y > 0);
        return area;
    }

    // Each row shows only what it is (an icon or picture on the left, the content
    // on top) and the app it came from below; nothing else.
    function test_rows_show_each_kind_readably() {
        const area = make();
        const shown = rows(area);
        compare(shown.length, 4);
        compare(area.headline(shown[0].modelData), "Synthetic note text second line");
        compare(area.subline(shown[0].modelData), "Editor App", "the desktop's name for the app");
        compare(findChild(shown[0], "clipboardSource").text, "Editor App");
        compare(findChild(shown[0], "clipboardKindIcon").name, "align-left");
        compare(area.headline(shown[1].modelData), "example.org/page");
        compare(findChild(shown[1], "clipboardKindIcon").name, "link");
        compare(findChild(shown[1], "clipboardSource").visible, false, "no source known: no second line");
        compare(area.headline(shown[2].modelData), "2 files: Report draft.txt, b.png");
        compare(findChild(shown[2], "clipboardKindIcon").name, "files");
        compare(area.headline(shown[3].modelData), "Screenshot", "an image on its own");
        tryVerify(() => findChild(shown[3], "clipboardImage").status === Image.Ready);
        compare(findChild(shown[3], "clipboardKindIcon").visible, false, "the thumbnail instead");
        compare(statusOf(area).text, "");   // nothing to say when all is well
        // No heading, icon or count any more.
        compare(findChild(area, "clipboardIcon"), null);
        compare(findChild(area, "clipboardCount"), null);
        const top = rows(area)[0].mapToItem(area, 0, 0).y;
        mouseClick(rows(area)[1]);
        compare(statusOf(area).text, "Copied. Paste it anywhere.");
        wait(20);
        compare(rows(area)[0].mapToItem(area, 0, 0).y, top);   // the message did not move the list
    }

    // Rows have no fill, only an outline; pinned: bolder; pointed at: filled.
    function test_rows_are_outlined_pinned_bolder_filled_on_hover() {
        const area = make();
        mouseMove(area, area.width - 2, area.height - 2);
        wait(50);
        const plain = findChild(rows(area)[0], "clipboardRowBackground");
        const pinned = findChild(rows(area)[1], "clipboardRowBackground");
        compare(plain.color.a, 0, "no fill");
        compare(plain.border.width, 1);
        compare(pinned.border.width, 2);
        compare(String(pinned.border.color), String(area.theme.primary));
        mouseMove(rows(area)[0], 20, 10);
        tryVerify(() => plain.color.a > 0, 1000, "filled while pointed at");
    }

    // An image that came with other formats is "Image"; a password is dots, with
    // a key icon, and cannot be pinned.
    function test_images_with_other_formats_and_passwords() {
        backend.clipboard = Object.assign({}, backend.clipboard, { items: [
            item("p1", "secret", "", { source: { app_id: "org.example.Vault", title: "Vault" }, expires_ms: t0 + 60000 }),
            item("i2", "image", "", { formats: ["text/html", "image/png"], image_size: [10, 10] })
        ] });
        const area = createTemporaryObject(factory, test);
        tryVerify(() => rows(area).length === 2);
        const shown = rows(area);
        compare(area.headline(shown[0].modelData), "••••••••");
        compare(findChild(shown[0], "clipboardKindIcon").name, "key");
        compare(findChild(shown[0], "clipboardSource").text, "org.example.Vault");
        verify(shown[0].Accessible.name.indexOf("password") >= 0);
        mouseMove(shown[0], 20, 10);
        wait(50);
        compare(findChild(shown[0], "clipboardPin").visible, false);
        verify(findChild(shown[0], "clipboardDelete").visible);
        compare(area.headline(shown[1].modelData), "Image");
    }

    function test_details_say_the_source_is_a_guess() {
        const area = make();
        const d = rows(area)[0].Accessible.description;
        verify(d.indexOf("Probably copied from: Editor (org.example.Editor)") === 0, d);
        verify(d.indexOf("A guess: this window had focus") > 0, d);
        verify(d.indexOf("Copied 3 times") > 0, d);
        verify(d.indexOf("Formats: text/plain, text/html") > 0, d);
        verify(rows(area)[2].Accessible.description.indexOf("Copied from: unknown") === 0);
    }

    function test_click_copies_and_buttons_pin_and_delete() {
        const area = make();
        mouseClick(rows(area)[1]);
        compare(backend.requests[0].method, "clipboard_copy");
        compare(backend.requests[0].params.item, "b2");
        compare(statusOf(area).text, "Copied. Paste it anywhere.");
        // Pin and ✕ appear on the row pointed at.
        mouseMove(rows(area)[0], 10, 10);
        tryVerify(() => findChild(rows(area)[0], "clipboardPin").visible);
        wait(50);                                       // laid out where it appears
        mouseClick(findChild(rows(area)[0], "clipboardPin"));
        compare(backend.requests[1].method, "clipboard_pin");
        compare(backend.requests[1].params, { item: "a1", pinned: true });
        verify(findChild(rows(area)[1], "clipboardPin").Accessible.name.indexOf("Unpin") === 0);
        mouseMove(rows(area)[2], 10, 10);
        const del = findChild(rows(area)[2], "clipboardDelete");
        tryVerify(() => del.visible);
        wait(50);
        mouseClick(del);
        compare(backend.requests[2].method, "clipboard_delete");
        compare(backend.requests[2].params.item, "c3");
    }

    // Pin and ✕ show only on the row pointed at, as plain text centred on the row,
    // and nothing sticks out of a narrow column.
    function findAllLabels(item) {
        let found = [];
        for (let i = 0; i < item.children.length; ++i) {
            const c = item.children[i];
            if (c.text !== undefined && c.elide !== undefined && c.visible && c.text !== "") found.push(c);
            found = found.concat(findAllLabels(c));
        }
        return found;
    }
    function test_row_buttons_only_on_hover_plain_and_centred() {
        const area = make();
        mouseMove(area, 1, 1);
        for (const row of rows(area)) {
            compare(findChild(row, "clipboardPin").visible, false);
            compare(findChild(row, "clipboardDelete").visible, false);
        }
        const row = rows(area)[3];                      // the image row
        mouseMove(row, 20, 10);
        const del = findChild(row, "clipboardDelete");
        tryVerify(() => del.visible);
        wait(50);
        compare(findChild(rows(area)[0], "clipboardDelete").visible, false);
        // The buttons float over the row's end: the text keeps the whole width.
        const actions = findChild(row, "clipboardActions");
        verify(actions.visible);
        verify(Math.abs(actions.mapToItem(row, actions.width, 0).x - (row.width - 2)) <= 1);
        const mid = del.mapToItem(row, 0, del.height / 2).y;
        verify(Math.abs(mid - row.height / 2) <= 2, "✕ centre " + mid + " of " + row.height);
        verify(del.background.color.a === 0 || del.hovered, "no box behind ✕ until pointed at");
        // A narrow column: every part of the row stays inside it.
        area.width = 140;
        wait(50);
        mouseMove(row, 20, 10);
        tryVerify(() => del.visible);
        wait(50);
        for (const label of findAllLabels(row)) {
            const right = label.mapToItem(row, label.width, 0).x;
            verify(right <= row.width + 0.5, "text " + label.text + " ends at " + right + " of " + row.width);
        }
        const clear = findChild(area, "clipboardClear");
        mouseMove(area, 10, 10);
        tryCompare(clear, "opacity", 1);
        verify(clear.mapToItem(area, clear.width, 0).x <= area.width + 0.5, "the bin inside the tile");
        for (const name of ["clipboardImage", "clipboardPin", "clipboardDelete"]) {
            const item = findChild(row, name);
            const right = item.mapToItem(row, item.width, 0).x;
            verify(right <= row.width + 0.5, name + " ends at " + right + " of " + row.width);
        }
    }

    // Rows are centred in the tile, the same margin on both sides, also when
    // there are enough to scroll (the scroll bar sits in the tile's margin).
    function test_rows_are_centred_with_or_without_a_scroll_bar() {
        const area = make();
        for (const scrolled of [false, true]) {
            if (scrolled) {
                const many = [];
                for (let i = 0; i < 30; ++i) many.push(item("m" + i, "text", "Synthetic line " + i));
                backend.clipboard = Object.assign({}, backend.clipboard, { items: many });
                tryVerify(() => findChild(area, "clipboardScrollBar").policy !== 2);   // not AlwaysOff
                wait(50);
            }
            const row = rows(area)[0];
            const left = row.mapToItem(area, 0, 0).x;
            const right = area.width - (left + row.width);
            verify(Math.abs(left - right) <= 1, (scrolled ? "scrolling: " : "") + left + " vs " + right);
            const bar = findChild(area, "clipboardScrollBar");
            if (scrolled) verify(bar.x >= left + row.width, "the scroll bar is beside the rows, not over them");
        }
    }

    // Clear is a bin icon in the corner; it floats, so the rows never move.
    function test_clear_asks_first_and_keeps_pins() {
        const area = make();
        mouseMove(area, area.width - 2, area.height - 2);
        wait(50);
        const firstRow = rows(area)[0];
        const before = firstRow.mapToItem(area, 0, 0).y;
        const clear = findChild(area, "clipboardClear");
        mouseMove(area, 10, 10);
        tryCompare(clear, "opacity", 1);
        compare(clear.iconName, "trash");
        compare(firstRow.mapToItem(area, 0, 0).y, before, "the rows stay where they were");
        verify(clear.width <= 30);
        mouseClick(clear);
        compare(backend.requests.length, 0);
        const popup = findChild(area, "clipboardClearPopup");
        tryVerify(() => popup.opened);
        compare(firstRow.mapToItem(area, 0, 0).y, before, "asking does not move them either");
        mouseClick(findChild(popup.contentItem, "clipboardClearConfirm"));
        compare(backend.requests[0].method, "clipboard_clear");
        compare(backend.requests[0].params.keep_pinned, true);
        tryVerify(() => !popup.visible);
    }

    function test_failures_are_shown() {
        const area = make();
        backend.reply = { ok: false, error: "no clipboard item b2" };
        mouseClick(rows(area)[1]);
        compare(statusOf(area).text, "no clipboard item b2");
    }

    function test_states_are_explained() {
        const area = make();
        backend.clipboard = { enabled: true, running: true, saving: false, problem: "no desktop keyring answered", items: [] };
        compare(statusOf(area).text, "Kept until you log out, not saved: no desktop keyring answered");
        backend.clipboard = { enabled: true, running: true, saving: true, problem: null, items: [] };
        compare(statusOf(area).text, "Nothing copied yet. What you copy appears here.");
        backend.clipboard = { enabled: false, running: false, saving: false, problem: "off", items: [] };
        compare(statusOf(area).text, "Clipboard history is off in this Puck service.");
        backend.clipboard = { enabled: true, running: false, saving: false, problem: "cannot watch the clipboard: x", items: [] };
        compare(statusOf(area).text, "cannot watch the clipboard: x");
        backend.ready = false;
        compare(statusOf(area).text, "Waiting for the Puck service…");
    }
}

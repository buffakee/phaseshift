import QtQuick
import QtTest
import ".."

// Note cards on PhaseShift against a pretend service. The pretend service
// keeps cards the way the real one does (crates/puck-core/src/notes.rs, tested in
// crates/puck-service/tests/protocol.rs); here the dashboard and cards are tested.
TestCase {
    id: test
    name: "NoteCards"
    width: 1400; height: 800
    visible: true
    when: windowShown

    function card(id, slot) {
        return { id: id, kind: "recent_note", settings: { slot: slot },
                 placement: { x: slot * 256, y: 0, width: 240, height: 280 } };
    }
    QtObject {
        id: backend
        property bool ready: true
        property bool busy: false
        property string error: ""
        // The pretend notes folder: name → {text, recent}. Higher recent = newer.
        property var files: ({})
        property var pins: []
        property var titles: ({})          // name → given title
        property var cardMap: ({})          // slot → note
        property int clock: 100
        property int created: 0
        property var requests: []
        property var notes: []
        property var pinnedNotes: []
        property var cards: ({})
        property var dashboard: ({ revision: 1, schema_version: 1,
                                   modules: [card("c0", 0), card("c1", 1), card("c2", 2)] })
        property var capabilities: ({ backend: "none", retrieve: false })
        property var desktop: ({ connected: false, parked: [] })
        property var clipboard: ({ enabled: false, items: [] })
        function listing() {
            return Object.keys(files).sort((a, b) => files[b].recent - files[a].recent)
                .map(n => ({ name: n, recent: files[n].recent, modified: files[n].recent * 1000000,
                             preview: files[n].text.split("\n")[0], pinned: pins.indexOf(n) >= 0,
                             title: titles[n] || null }));
        }
        function refreshNotes(done) {
            pinnedNotes = pins.slice();
            cards = Object.assign({}, cardMap);
            notes = listing();
            if (done) done(true);
        }
        function touch(name, text) {
            const next = Object.assign({}, files);
            next[name] = { text: text === undefined ? (files[name] ? files[name].text : "") : text, recent: ++clock };
            files = next;
        }
        // Pins on the rightmost cards, first pinned far right; a displaced note swaps.
        function settle() {
            const order = [0, 1, 2];
            const next = {};
            const was = {};
            for (const s in cardMap) was[cardMap[s]] = Number(s);
            pins.forEach((p, i) => next[order[order.length - 1 - i]] = p);
            const pinSlots = pins.map((p, i) => order[order.length - 1 - i]);
            const displaced = [];
            for (const s of order) {
                const n = cardMap[s];
                if (!n || pins.indexOf(n) >= 0) continue;
                if (pinSlots.indexOf(s) >= 0) displaced.push([s, n]); else next[s] = n;
            }
            for (const [s, n] of displaced) {
                const q = was[next[s]];
                if (q !== undefined && pinSlots.indexOf(q) < 0 && next[q] === undefined) next[q] = n;
                else { const free = order.find(o => pinSlots.indexOf(o) < 0 && next[o] === undefined); if (free !== undefined) next[free] = n; }
            }
            cardMap = next;
        }
        function front() {
            const order = [0, 1, 2];
            const empty = order.find(s => cardMap[s] === undefined);
            return empty !== undefined ? empty : order.find(s => pins.indexOf(cardMap[s]) < 0);
        }
        function request(method, p, callback) {
            requests.push({ method: method, params: p });
            if (method === "read_note") callback({ ok: true, result: { text: files[p.note] ? files[p.note].text : null } });
            else if (method === "save_note") {
                if ((files[p.note] ? files[p.note].text : null) !== p.expected) { callback({ ok: false, error: "conflict: note changed externally; local text was not written" }); return; }
                touch(p.note, p.text); callback({ ok: true, result: { saved: true } });
            } else if (method === "create_note") {
                if (cardMap[p.slot] !== undefined) { callback({ ok: false, error: "this card already shows a note; your text was not saved" }); return; }
                const name = "2026-12-05 14.3" + (created++) + ".md";
                touch(name, p.text);
                const m = Object.assign({}, cardMap); m[p.slot] = name; cardMap = m;
                callback({ ok: true, result: { note: name, slot: p.slot } });
            } else if (method === "free_card") {
                const s = front();
                const m = Object.assign({}, cardMap); delete m[s]; cardMap = m;
                callback({ ok: true, result: { slot: s } });
            } else if (method === "pin_note") {
                if (p.pinned && pins.length >= 4) { callback({ ok: false, error: "you can pin up to 4 notes; unpin one first" }); return; }
                pins = p.pinned ? pins.concat([p.note]) : pins.filter(n => n !== p.note);
                settle();
                callback({ ok: true, result: { pinned: pins, cards: cardMap } });
            } else if (method === "title_note") {
                const t = Object.assign({}, titles);
                const given = p.title.trim();
                if (given === "") delete t[p.note]; else t[p.note] = given;
                titles = t;
                callback({ ok: true, result: { note: p.note, title: given || null } });
            } else if (method === "open_note") {
                touch(p.note);
                const m = Object.assign({}, cardMap); m[front()] = p.note; cardMap = m;
                callback({ ok: true, result: { cards: cardMap } });
            } else callback({ ok: false, error: "unexpected " + method });
        }
        function change() {}
    }
    Component { id: factory; Dashboard { autoArrange: false; width: 1300; height: 760; bridge: backend; shown: true } }

    function init() {
        backend.files = {};
        backend.pins = [];
        backend.titles = {};
        backend.clock = 100;
        backend.created = 0;
        backend.requests = [];
        for (const n of ["Oldest", "Older", "Middle", "Newer", "Newest"]) backend.touch(n + ".md", "text of " + n);
        backend.cardMap = { 0: "Newest.md", 1: "Newer.md", 2: "Middle.md" };
        backend.refreshNotes();
        backend.error = "";
    }
    function shown(dashboard) {
        return [0, 1, 2].map(s => dashboard.arrangement[s] || "");
    }
    function editorOf(card) { return findChild(card, "noteEditor"); }
    // A line of a card's corner menu; opens the menu so the line can show.
    function menuEntry(card, name) {
        const menu = findChild(card, "noteMenu");
        menu.popup.open();
        return findChild(menu.popup.contentItem, name);
    }

    function test_cards_show_the_services_cards_with_preview_and_date_not_file_name() {
        const d = createTemporaryObject(factory, test);
        compare(shown(d), ["Newest.md", "Newer.md", "Middle.md"]);
        compare(d.notesOffDashboard, ["Older.md", "Oldest.md"]);
        const c0 = d.cardFor("c0");
        tryCompare(editorOf(c0), "text", "text of Newest");
        compare(findChild(c0, "noteTitle").text, "text of Newest");
        verify(findChild(c0, "noteTitle").text.indexOf(".md") < 0);
        // The date is no longer beside the title; only its tooltip has it.
        verify(findChild(c0, "noteEdited").text.indexOf("Last edited ") === 0);
    }

    function test_title_is_the_start_of_the_first_line_with_text() {
        const d = createTemporaryObject(factory, test);
        const c = d.cardFor("c1");
        editorOf(c).text = "\n# Shopping list for the weekend trip away\n- milk";
        compare(findChild(c, "noteTitle").text, "Shopping list for the…");
    }

    // A name given to a note stays while its text changes; emptying the name
    // lets the first line name it again. Escape leaves the name as it was.
    function test_a_given_name_stays_until_emptied() {
        const d = createTemporaryObject(factory, test);
        const c = d.cardFor("c0");
        tryCompare(editorOf(c), "text", "text of Newest");
        const title = findChild(c, "noteTitle"), field = findChild(c, "noteTitleField");
        verify(!field.visible);
        mouseDoubleClickSequence(title, 5, title.height / 2);
        tryVerify(() => c.renaming, 3000, "double-click starts renaming");
        tryVerify(() => field.visible && field.activeFocus, 3000, "field focused");
        compare(field.text, "text of Newest");            // starts from what it shows
        field.selectAll();
        keyClick(Qt.Key_Delete);
        field.insert(0, "Trip plans");
        keyClick(Qt.Key_Return);
        tryVerify(() => !field.visible);
        tryCompare(title, "text", "Trip plans");
        compare(backend.titles["Newest.md"], "Trip plans");
        // Editing the note does not rename it.
        editorOf(c).text = "Something else entirely";
        compare(title.text, "Trip plans");
        // The older-notes list and the menu use the given name too; Rename opens the field.
        const menu = findChild(c, "noteMenu");
        const p = editorOf(c).mapToItem(d, 10, 30);
        mouseMove(d, p.x, p.y);
        tryCompare(menu.button, "opacity", 1);
        mouseClick(menu.button);
        tryVerify(() => menu.popup.opened);
        const rb = findChild(menu.popup.contentItem, "renameButton");
        // The menu takes a few frames to grow to its full height.
        wait(150);
        mouseClick(rb);
        tryVerify(() => c.renaming, 3000, "Rename starts renaming");
        tryVerify(() => field.visible && field.activeFocus, 3000, "field focused after Rename");
        compare(field.text, "Trip plans");
        field.selectAll();
        keyClick(Qt.Key_Delete);
        keyClick(Qt.Key_Escape);                          // Escape: nothing changes
        tryVerify(() => !field.visible);
        compare(title.text, "Trip plans");
        compare(backend.titles["Newest.md"], "Trip plans");
        // Emptied and confirmed: named by its first line again.
        mouseDoubleClickSequence(title, 5, title.height / 2);
        tryVerify(() => field.visible && field.activeFocus);
        field.selectAll();
        keyClick(Qt.Key_Delete);
        keyClick(Qt.Key_Return);
        tryVerify(() => !field.visible);
        tryCompare(title, "text", "Something else entirely");
        verify(backend.titles["Newest.md"] === undefined);
        // An untouched automatic name stays automatic (nothing is sent).
        const before = backend.requests.filter(r => r.method === "title_note").length;
        mouseDoubleClickSequence(title, 5, title.height / 2);
        tryVerify(() => field.visible && field.activeFocus);
        keyClick(Qt.Key_Return);
        tryVerify(() => !field.visible);
        compare(backend.requests.filter(r => r.method === "title_note").length, before);
    }

    function test_note_card_margins_are_half_the_usual() {
        const d = createTemporaryObject(factory, test);
        const c = d.cardFor("c0");
        compare(c.leftPadding, Math.round(d.theme.padding / 2));
        compare(c.topPadding, Math.round(d.theme.padding / 2));
        compare(editorOf(c).topPadding, 2);
    }

    function test_typing_into_an_empty_card_creates_the_note_on_that_card() {
        backend.cardMap = { 0: "Newest.md" };            // cards 1 and 2 empty
        backend.refreshNotes();
        const d = createTemporaryObject(factory, test);
        const c2 = d.cardFor("c2");
        compare(c2.empty, true);
        compare(menuEntry(c2, "pinButton").visible, false);
        verify(editorOf(c2).enabled, "an empty card takes typing");
        c2.saveDelay = 50;
        editorOf(c2).text = "Typed straight into the third card";
        tryVerify(() => c2.activeName !== "");
        const name = c2.activeName;
        compare(backend.files[name].text, "Typed straight into the third card");
        compare(backend.requests.filter(r => r.method === "create_note")[0].params.slot, 2);
        // The list catches up; the card keeps its text and does not reload.
        tryCompare(d.arrangement, "2", name);
        compare(editorOf(c2).text, "Typed straight into the third card");
        // Further typing saves into the same note.
        editorOf(c2).text = "Typed straight into the third card, more";
        tryVerify(() => backend.files[name].text === "Typed straight into the third card, more");
        compare(backend.requests.filter(r => r.method === "create_note").length, 1);
        compare(d.cardFor("c1").activeName, "");          // card 1 untouched
    }

    function test_cards_stay_where_written_after_hiding_and_showing() {
        const d = createTemporaryObject(factory, test);
        const c2 = d.cardFor("c2");                       // Middle.md
        tryCompare(editorOf(c2), "text", "text of Middle");
        c2.saveDelay = 100000;
        editorOf(c2).text = "edited while shown";
        d.shown = false;                                  // hiding saves at once
        compare(backend.files["Middle.md"].text, "edited while shown");
        d.shown = true;
        compare(shown(d), ["Newest.md", "Newer.md", "Middle.md"]);   // nothing moved
        compare(editorOf(c2).text, "edited while shown");
    }

    function test_pinned_notes_go_to_the_rightmost_cards_first_pinned_far_right() {
        const d = createTemporaryObject(factory, test);
        d.setPinned("Newest.md", true);                   // on the leftmost card
        compare(shown(d), ["Middle.md", "Newer.md", "Newest.md"]);    // swapped
        verify(d.cardFor("c2").pinned);
        tryCompare(editorOf(d.cardFor("c2")), "text", "text of Newest");
        d.setPinned("Middle.md", true);
        compare(shown(d), ["Newer.md", "Middle.md", "Newest.md"]);
        d.setPinned("Newest.md", false);
        compare(shown(d), ["Newer.md", "Newest.md", "Middle.md"]);
    }

    function test_a_fifth_pin_is_refused_with_a_reason() {
        backend.pins = ["Oldest.md", "Older.md", "Middle.md", "Newer.md"];
        backend.refreshNotes();
        const d = createTemporaryObject(factory, test);
        d.setPinned("Newest.md", true);
        verify(backend.error.indexOf("up to 4") >= 0, backend.error);
    }

    function test_plus_hides_the_leftmost_note_and_focuses_a_new_card() {
        const d = createTemporaryObject(factory, test);
        mouseClick(menuEntry(d.cardFor("c0"), "addNoteButton"));
        compare(shown(d), ["", "Newer.md", "Middle.md"]);
        verify(d.notesOffDashboard.indexOf("Newest.md") >= 0);
        tryVerify(() => editorOf(d.cardFor("c0")).activeFocus);
        compare(backend.files["Newest.md"].text, "text of Newest");   // kept, just older
        // No note file is made until something is typed.
        compare(Object.keys(backend.files).length, 5);
    }

    function test_plus_uses_an_empty_card_without_hiding_anything() {
        backend.cardMap = { 0: "Newest.md", 2: "Middle.md" };
        backend.refreshNotes();
        const d = createTemporaryObject(factory, test);
        d.addNote();
        compare(shown(d), ["Newest.md", "", "Middle.md"]);
        tryVerify(() => editorOf(d.cardFor("c1")).activeFocus);
    }

    function test_typed_text_is_saved_before_plus_hides_the_note() {
        const d = createTemporaryObject(factory, test);
        const c0 = d.cardFor("c0");
        tryCompare(editorOf(c0), "text", "text of Newest");
        c0.saveDelay = 100000;
        editorOf(c0).text = "last words";
        d.addNote();
        compare(backend.files["Newest.md"].text, "last words");
        compare(editorOf(c0).text, "");
    }

    function test_older_notes_button_lists_previews_and_brings_one_back() {
        const d = createTemporaryObject(factory, test);
        const button = menuEntry(d.cardFor("c0"), "olderNotesButton");
        verify(button.visible);
        mouseClick(button);
        const popup = findChild(d, "olderPopup");
        tryVerify(() => popup.opened);
        compare(d.olderNotes[0].preview, "text of Older");
        d.openOlder("Oldest.md");
        compare(shown(d)[0], "Oldest.md");                // the front card
        verify(d.notesOffDashboard.indexOf("Newest.md") >= 0);
        compare(backend.files["Oldest.md"].text, "text of Oldest");   // not edited
    }

    // No buttons take space on PhaseShift; pointing at a card shows one small
    // button in its top-right corner, which opens its menu.
    function test_note_menu_appears_on_hover_and_takes_no_space() {
        const d = createTemporaryObject(factory, test);
        const c0 = d.cardFor("c0"), c1 = d.cardFor("c1");
        tryCompare(editorOf(c0), "text", "text of Newest");
        const menu0 = findChild(c0, "noteMenu"), menu1 = findChild(c1, "noteMenu");
        mouseMove(d, d.width - 2, d.height - 2);
        tryCompare(menu0.button, "opacity", 0);
        // Over the note text, not just the header.
        const p = editorOf(c0).mapToItem(d, 10, 30);
        mouseMove(d, p.x, p.y);
        tryCompare(menu0.button, "opacity", 1);
        compare(menu1.button.opacity, 0);                // only the card pointed at
        // One small button, inside the card, in its top-right corner.
        verify(menu0.width <= 30 && menu0.height <= 30, menu0.width + "×" + menu0.height);
        const r = menu0.mapToItem(c0, 0, 0);
        verify(r.x >= 0 && r.y >= 0 && r.x + menu0.width <= c0.width + 0.5, JSON.stringify(r));
        verify(r.x + menu0.width >= c0.width - 12 && r.y <= 12, JSON.stringify(r));
        // Its menu: new note, older notes, pin.
        mouseClick(menu0.button);
        tryVerify(() => menu0.popup.opened);
        for (const name of ["addNoteButton", "olderNotesButton", "pinButton"])
            verify(findChild(menu0.popup.contentItem, name).visible, name);
        // Older notes opens under that card, and the corner menu closes.
        mouseClick(findChild(menu0.popup.contentItem, "olderNotesButton"));
        tryVerify(() => !menu0.popup.visible);
        const popup = findChild(d, "olderPopup");
        tryVerify(() => popup.opened);
        verify(popup.y >= c0.mapToItem(d, 0, c0.height).y - 16);
        popup.close();
        mouseMove(d, d.width - 2, d.height - 2);
        tryCompare(menu0.button, "opacity", 0);
        // Nothing sits left of the first card any more.
        compare(d.gutter, 0);
    }

    function test_no_older_notes_button_when_there_are_none() {
        backend.files = {};
        backend.cardMap = {};
        backend.refreshNotes();
        const d = createTemporaryObject(factory, test);
        compare(menuEntry(d.cardFor("c0"), "olderNotesButton").visible, false);
        verify(menuEntry(d.cardFor("c0"), "addNoteButton").visible);
        compare(shown(d), ["", "", ""]);
    }
}

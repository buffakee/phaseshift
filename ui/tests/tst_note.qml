import QtQuick
import QtTest
import ".."

TestCase {
    id: test
    name: "NoteCard"
    width: 600; height: 700
    visible: true
    when: windowShown
    QtObject {
        id: backend
        property bool ready: true
        property bool busy: false
        property bool reject: false
        property var saved: null
        function reset() { saved = null; savedNote = ""; reject = false; }
        property string savedNote: ""
        function request(method, params, callback) {
            if (method === "read_note") callback({ok:true, result:{text: params.note === "Shopping list.md" ? "# Existing" : null}});
            else if (reject) callback({ok:false, error:"External edit conflict"});
            else { saved = params.text; savedNote = params.note; callback({ok:true, result:{saved:true}}); }
        }
    }
    function init() { backend.reset(); }
    // A line of the card's corner menu; opens the menu so the line can show.
    function menuEntry(card, name) {
        const menu = findChild(card, "noteMenu");
        menu.popup.open();
        return findChild(menu.popup.contentItem, name);
    }
    Component {
        id: factory
        NoteCard {
            width: 560; height: 640
            bridge: backend
            noteName: "Shopping list.md"
            placement: ({x:0,y:0,width:560,height:640})
        }
    }
    function test_saves_automatically_and_keeps_draft_on_failure() {
        const card = createTemporaryObject(factory, test, { saveDelay: 50 });
        verify(card.loaded);
        compare(findChild(card, "saveButton"), null);   // no Save button any more
        const editor = findChild(card, "noteEditor");
        compare(editor.text, "# Existing");
        backend.reject = true;
        editor.text = "# Draft";
        verify(card.dirty);
        tryVerify(() => card.status.indexOf("Not saved") === 0);
        verify(findChild(card, "noteStatus").visible, "a problem is shown under the card");
        compare(editor.text, "# Draft");
        verify(card.dirty);
        backend.reject = false;
        editor.text = "# Draft, more";
        tryCompare(backend, "saved", "# Draft, more");
        compare(backend.savedNote, "Shopping list.md");
        verify(!card.dirty);
        compare(card.status, "Saved");
        verify(!findChild(card, "noteStatus").visible, "routine saving shows no text");
    }

    function test_flush_saves_at_once() {
        const card = createTemporaryObject(factory, test, { saveDelay: 100000 });
        findChild(card, "noteEditor").text = "# Now";
        card.flush();
        compare(backend.saved, "# Now");
        verify(!card.dirty);
    }

    function test_empty_card_and_switching_notes() {
        const card = createTemporaryObject(factory, test, { noteName: "", recentCard: true });
        verify(card.loaded, "an empty note card takes typing at once");
        verify(!card.dirty);
        compare(card.status, card.emptyText);
        verify(!findChild(card, "noteStatus").visible);
        compare(findChild(card, "noteTitle").text, "New note");
        verify(!menuEntry(card, "pinButton").visible);
        card.noteName = "Shopping list.md";
        verify(card.loaded);
        compare(findChild(card, "noteEditor").text, "# Existing");
        verify(menuEntry(card, "pinButton").visible);
        compare(findChild(card, "noteTitle").text, "Existing");
    }

    function test_a_fixed_tile_never_shows_its_file_name() {
        const card = createTemporaryObject(factory, test);
        compare(findChild(card, "noteTitle").text, "Existing");
        findChild(card, "noteEditor").text = "";
        compare(findChild(card, "noteTitle").text, "Empty note");
    }
}

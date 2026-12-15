import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "workshop"

// A card showing one note from the notes collection (identified by file name).
// Saves automatically a moment after typing stops, and at once when PhaseShift hides
//. A save is refused if the file changed outside Puck since it was read; the
// text typed here is then kept on the card and the card says so.
//
// On a note card (`recentCard`) the service decides which note it shows
// (`noteName`, "" for an empty card). Typing into an empty card creates the note
// there: the first save asks the service for a new note on this card (`slot`). The
// header shows the start of the note, never the file name; when it was last edited
// shows only as a tooltip on it.
// Look: a card like the reference design's notes; the title bold, the text straight on the
// card (no box around it); a pinned note's title is in the accent colour.
// Buttons: none take space on PhaseShift. Pointing at a note card (or tabbing to
// one of its buttons) shows a small menu over its top-right corner: new note, older
// notes, pin.
Tile {
    id: card
    // Half the usual space around the note, so more of it fits. On a
    // Workshop sticky note the text starts below the glue strip and keeps clear of
    // the curled corner.
    padding: Math.round(theme.padding / 2)
    // Sticky notes: slim margins, still clear of the tape and the curled corner.
    leftPadding: onPaper ? 9 : padding
    rightPadding: onPaper ? 8 : padding
    topPadding: onPaper ? Math.max(8, Math.round(height * 0.11) + 2) : padding
    bottomPadding: onPaper ? Math.round(Math.min(width, height) * 0.09) : padding
    // The Workshop theme's paper (ui/workshop/StickyPaper.qml): a colour per card place,
    // tape when pinned, lifted while pointed at. Dark ink on it instead of theme colours.
    readonly property bool onPaper: theme.workshop
    readonly property color ink: onPaper ? "#2b2418" : theme.text
    // Handwriting on the paper: Caveat (ui/workshop/HandFont.qml), larger than the
    // desktop's font as handwriting is; the desktop's font until it is loaded.
    Loader {
        id: handLoader
        active: card.onPaper
        source: card.onPaper ? Qt.resolvedUrl("workshop/HandFont.qml") : ""
    }
    readonly property string handFamily: onPaper && handLoader.item ? handLoader.item.family : ""
    readonly property bool handwritten: handFamily !== ""
    readonly property font handFont: Qt.font({ family: handFamily, pointSize: Math.round(card.font.pointSize * 1.3 * 10) / 10 })
    readonly property font handTitleFont: Qt.font({ family: handFamily, bold: true, pointSize: Math.round(card.font.pointSize * 1.4 * 10) / 10 })
    readonly property color mutedInk: onPaper ? Qt.rgba(0.17, 0.14, 0.09, 0.5) : theme.mutedText
    workshopFace: Component {
        StickyPaper {
            index: card.slot >= 0 ? card.slot : 0
            pinned: card.pinned
            lifted: hover.hovered
        }
    }
    required property string noteName
    required property var placement
    required property var bridge
    property bool editing: false
    // Note cards can create and pin their note; fixed note tiles (older layouts) cannot.
    property bool recentCard: false
    property int slot: -1
    property bool pinned: false
    // When the note was last edited, Unix seconds (from the service's note list).
    property real modified: 0
    // The name the user gave this note, or "" when it is named by its first
    // line. A given name stays whatever the note says; renaming it to nothing lets the
    // first line name it again.
    property string givenTitle: ""
    signal titleRequested(string title)
    property bool renaming: false
    property bool renameAfterMenu: false
    function startRenaming() {
        if (empty || !bridge.ready) return;
        titleField.text = givenTitle !== "" ? givenTitle : preview;
        renaming = true;
        titleField.forceActiveFocus();
        titleField.selectAll();
    }
    function finishRenaming(keep) {
        if (!renaming) return;
        renaming = false;
        if (!keep) return;
        const typed = titleField.text.trim();
        // Unchanged automatic names stay automatic.
        if (typed === givenTitle || (givenTitle === "" && typed === preview)) return;
        titleRequested(typed);
    }
    // When this card last saved, Unix seconds (shown until the list catches up).
    property real savedAt: 0
    property bool loaded: false
    property bool saving: false
    property var original: null
    // The note this card is editing. Follows `noteName`, except right after this card
    // created its note, before the service's list says so.
    property string activeName: ""
    property bool dirty: loaded && editor.text !== (original === null ? "" : original)
    // What the card is doing; kept for inspection and tests. Only problems are shown
    // under the card (saving is automatic and needs no message).
    property string status: "Loading note…"
    property bool problem: false
    // How long after the last keystroke a save starts.
    property int saveDelay: 800
    signal sourceRequested()
    signal removeRequested()
    signal placementRequested(var placement)
    signal pinRequested(bool pinned)
    signal savedNote()
    // The hover menu's other buttons: a new note, and the older notes.
    signal newNoteRequested()
    signal olderNotesRequested()
    property int olderCount: 0

    readonly property string emptyText: "Click here and type. It saves by itself."
    readonly property bool empty: activeName === ""

    // The start of the first line with text, without Markdown marks.
    function previewOf(text) {
        const lines = text.split(/\r?\n/);
        for (const raw of lines) {
            const line = raw.trim().replace(/^[#\-*> ]+/, "").trim();
            if (line === "") continue;
            if (line.length <= 28) return line;
            // Cut at a word when one ends late enough, so words are not chopped.
            const cut = line.slice(0, 28);
            const space = cut.lastIndexOf(" ");
            return (space >= 12 && line[28] !== " " ? cut.slice(0, space) : cut).trim() + "…";
        }
        return "";
    }
    readonly property string preview: previewOf(editor.text)
    readonly property real edited: Math.max(modified, savedAt)
    readonly property string editedText: edited > 0
        ? new Date(edited * 1000).toLocaleString(Qt.locale(), Locale.ShortFormat) : ""

    function load() {
        loaded = false;
        problem = false;
        original = null;
        editor.text = "";
        activeName = noteName;
        savedAt = 0;
        if (noteName === "") {
            // An empty card: ready for typing; nothing exists until text is typed.
            original = "";
            loaded = recentCard;
            status = recentCard ? emptyText : "No note";
            return;
        }
        status = "Loading note…";
        const name = noteName;
        bridge.request("read_note", { note: name }, function(reply) {
            if (name !== card.activeName) return;        // switched meanwhile
            if (reply.ok) {
                card.original = reply.result.text;
                editor.text = card.original === null ? "" : card.original;
                card.loaded = true;
                card.status = "Saves automatically";
            } else { card.status = reply.error; card.problem = true; }
        });
    }
    // Read the note again if nothing is waiting to be saved (it may have been edited
    // elsewhere, for example in Obsidian, while PhaseShift was hidden).
    function refresh() {
        if (activeName !== "" && !dirty && !saving) load();
    }
    // Save now, if there is anything to save.
    function save() {
        saveTimer.stop();
        if (!dirty || saving || !bridge.ready) return;
        const submitted = editor.text;
        const name = activeName;
        saving = true;
        status = "Saving…";
        problem = false;
        if (name === "") {
            // First text on an empty card: the note is created on this card.
            bridge.request("create_note", { slot: card.slot, text: submitted }, function(reply) {
                card.saving = false;
                if (card.activeName !== "") return;      // the card was given another note
                if (reply.ok) {
                    card.activeName = reply.result.note;
                    card.original = submitted;
                    card.savedAt = Date.now() / 1000;
                    card.status = "Saved";
                    card.savedNote();
                    if (card.dirty) saveTimer.restart();
                } else { card.status = "Not saved: " + reply.error; card.problem = true; }
            });
            return;
        }
        bridge.request("save_note", { note: name, expected: original, text: submitted }, function(reply) {
            card.saving = false;
            if (name !== card.activeName) return;
            if (reply.ok) {
                card.original = submitted;
                card.savedAt = Date.now() / 1000;
                card.status = "Saved";
                card.savedNote();
                if (card.dirty) saveTimer.restart();     // typed more while saving
            } else {
                card.problem = true;
                card.status = reply.error.indexOf("changed externally") >= 0
                    ? "Not saved: this note was changed outside Puck. Your text is kept here."
                    : "Not saved: " + reply.error;
            }
        });
    }
    function flush() { save(); }
    function editorItem() { return editor; }

    property bool started: false        // properties are set; loading may begin
    onNoteNameChanged: {
        if (!started || noteName === activeName) return;
        if (dirty) save();                  // keeps what was typed before switching
        load();
    }
    Component.onCompleted: { started = true; load(); }
    Timer { id: saveTimer; interval: card.saveDelay; onTriggered: card.save() }
    // Text typed while the service was away is saved once it is back.
    Connections {
        target: card.bridge
        function onReadyChanged() { if (card.bridge.ready && card.dirty) saveTimer.restart(); }
    }

    ColumnLayout {
        anchors.fill: parent
        RowLayout {
            Label {
                id: noteTitle
                objectName: "noteTitle"
                visible: !card.renaming
                text: card.givenTitle !== "" ? card.givenTitle
                    : card.preview !== "" ? card.preview : card.empty ? "New note" : "Empty note"
                elide: Text.ElideRight
                Layout.fillWidth: true
                // Double-click the title to rename the note.
                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.LeftButton
                    onDoubleClicked: card.startRenaming()
                }
                font.bold: true
                font.family: card.handwritten ? card.handFamily : card.font.family
                font.pointSize: card.handwritten ? card.handTitleFont.pointSize : Math.round(card.font.pointSize * 1.15)
                // On paper a pinned note shows its tape instead of a coloured title.
                color: card.pinned && !card.onPaper ? card.theme.primary
                     : card.preview === "" && card.givenTitle === "" ? card.mutedInk : card.ink
            }
            TextField {
                id: titleField
                objectName: "noteTitleField"
                visible: card.renaming
                Layout.fillWidth: true
                font: noteTitle.font
                color: card.ink
                placeholderText: "Empty: named by its first line"
                placeholderTextColor: card.mutedInk
                maximumLength: 80
                leftPadding: 2; rightPadding: 2; topPadding: 0; bottomPadding: 0
                background: Rectangle {
                    color: "transparent"
                    radius: 4
                    border.width: 1
                    border.color: card.theme.primary
                }
                Accessible.name: "Note name"
                onAccepted: card.finishRenaming(true)
                Keys.onEscapePressed: card.finishRenaming(false)
                onActiveFocusChanged: if (!activeFocus) card.finishRenaming(true)
            }
            // When it was last edited: no longer written beside the title;
            // shown as a tooltip while the title is pointed at.
            HoverHandler { id: titleHover; target: noteTitle }
            ThemedToolTip {
                objectName: "noteEdited"
                parent: noteTitle
                theme: card.theme
                visible: titleHover.hovered && !card.empty && card.editedText !== ""
                delay: 700
                text: "Last edited " + card.editedText
            }
        }
        // Scrolls up and down only, never sideways: the text is as wide as the note, and a word too
        // long for a line breaks anywhere.
        ScrollView {
            id: noteScroll
            objectName: "noteScroll"
            Layout.fillWidth: true
            Layout.fillHeight: true
            contentWidth: availableWidth
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            // (A Flickable moves sideways whenever its content is not exactly its width,
            // narrower too, so say it outright.)
            Binding { target: noteScroll.contentItem; property: "flickableDirection"; value: Flickable.VerticalFlick }
            TextArea {
                id: editor
                objectName: "noteEditor"
                enabled: card.loaded
                wrapMode: TextEdit.WrapAtWordBoundaryOrAnywhere
                selectByMouse: true
                placeholderText: card.empty ? "Type a note…" : "Write a Markdown note…"
                placeholderTextColor: card.mutedInk
                color: card.ink
                font.family: card.handwritten ? card.handFamily : card.font.family
                font.pointSize: card.handwritten ? card.handFont.pointSize : card.font.pointSize
                selectionColor: card.onPaper ? Qt.rgba(0.17, 0.14, 0.09, 0.22) : card.palette.highlight
                selectedTextColor: card.onPaper ? card.ink : card.palette.highlightedText
                leftPadding: 0; rightPadding: 0; topPadding: 2; bottomPadding: 2
                background: null
                Accessible.name: "Markdown note content"
                // Compared directly: `card.dirty` may not have caught up inside this handler.
                onTextChanged: if (card.loaded && text !== (card.original === null ? "" : card.original)) saveTimer.restart()
                onActiveFocusChanged: if (!activeFocus) card.save()
            }
        }
        Label {
            objectName: "noteStatus"
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            visible: card.problem
            text: card.status
            color: card.onPaper ? "#9b1c1c" : card.theme.error
        }
        PlacementEditor {
            visible: card.editing
            placement: card.placement
            onPlacementRequested: placement => card.placementRequested(placement)
            onRemoveRequested: card.removeRequested()
            onSourceRequested: card.sourceRequested()
        }
    }

    // --- The hover menu -----------------------------------------------------
    // One small button in the card's top-right corner, shown while the card is pointed
    // at; it covers nothing else (the old row of buttons hid the note's first line).
    // Its menu: a new note, the older notes, pin or unpin.
    HoverHandler { id: hover; parent: card }
    readonly property bool menuShown: noteMenu.showing
    Connections {
        target: noteMenu.popup
        function onClosed() {
            if (!card.renameAfterMenu) return;
            card.renameAfterMenu = false;
            card.startRenaming();
        }
    }
    CornerMenu {
        id: noteMenu
        objectName: "noteMenu"
        visible: card.recentCard
        theme: card.theme
        shown: hover.hovered
        tip: "Notes"
        anchors.topMargin: -card.topPadding + 4
        anchors.rightMargin: -card.rightPadding + 4
        menuWidth: 170
        CornerMenuEntry {
            id: addNoteButton
            objectName: "addNoteButton"
            theme: card.theme
            text: "New note"
            iconName: "plus"; fallbackIcon: "list-add"
            enabled: card.bridge.ready
            tip: "If every card is full, the leftmost note moves to the older notes."
            onClicked: card.newNoteRequested()
        }
        CornerMenuEntry {
            id: olderNotesButton
            objectName: "olderNotesButton"
            theme: card.theme
            visible: card.olderCount > 0
            text: "Older notes (" + card.olderCount + ")"
            iconName: "history"; fallbackIcon: "document-open-recent"
            Accessible.name: "Older notes"
            onClicked: card.olderNotesRequested()
        }
        CornerMenuEntry {
            id: renameButton
            objectName: "renameButton"
            theme: card.theme
            visible: !card.empty
            text: "Rename"
            iconName: "pencil"; fallbackIcon: "edit-rename"
            tip: "Give this note its own name (leave it empty to name it by its first line)"
            enabled: card.bridge.ready
            // Once the menu has closed, so closing it does not take the focus back.
            onClicked: { card.renameAfterMenu = true; noteMenu.popup.close(); }
        }
        CornerMenuEntry {
            id: pinButton
            objectName: "pinButton"
            theme: card.theme
            visible: !card.empty
            text: card.pinned ? "Unpin" : "Pin"
            iconName: card.pinned ? "pinned-off" : "pin"; fallbackIcon: "pin"
            Accessible.name: (card.pinned ? "Unpin " : "Pin ") + (card.preview || "this note")
            tip: card.pinned ? "Let this note move freely again" : "Keep this note on the right (all stickies but one can be pinned)"
            enabled: card.bridge.ready
            onClicked: card.pinRequested(!card.pinned)
        }
    }
}

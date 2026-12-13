import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// The settings window's Keys page: Puck's keys. They are Umbriel shortcuts,
// written into Puck's own Umbriel file (puck.toml) by the shortcuts' tool,
// deploy/umbriel/puck-config.py; the user's choice is kept in ~/.config/puck/keys.json.
// Nothing else of the user's keys is ever changed.
// - `keys` asks the tool for Puck's keys now and the user's own keys;
// - Save sends only the keys that changed (`set-keys`); the tool refuses a key without a
//   modifier, one already used (by the user or by Puck), or one Umbriel does not know,
//   and says why per key; when it is fine it updates puck.toml and reloads Umbriel.
Pane {
    id: page
    property Theme theme: Theme {}
    // shell.qml's runCommand(argv, done(exitCode, output)), and the tool's path.
    property var runCommand: (argv, done) => done(1, "")
    property string tool: ""

    // What the tool said: {keys, defaults, labels, phaseshift_only, installed, editable, yours}
    property var info: null
    property var edited: ({})            // role -> chord typed or recorded, not yet saved
    property var problems: ({})          // role -> why the tool refused it
    property string message: ""
    property bool busy: false
    property string recording: ""        // the role whose key is being recorded

    readonly property var roles: ["summon", "park", "recover", "settings"]
    readonly property var titles: ({ summon: "Show or hide PhaseShift", park: "Park the focused window",
                                     recover: "Bring every parked window back", settings: "Open Puck Settings" })
    readonly property var notes: ({
        summon: "Works everywhere. Over PhaseShift it is also the way out of PhaseShift's own keys.",
        park: "Works everywhere; does nothing while PhaseShift shows.",
        recover: "Works everywhere, even when Puck is not running.",
        settings: "Only while PhaseShift shows, so the same key keeps working in your apps." })

    function keyOf(role) {
        if (edited[role] !== undefined) return edited[role];
        return info && info.keys ? info.keys[role] : "";
    }
    readonly property bool changed: Object.keys(edited).some(r => info && info.keys && edited[r] !== info.keys[r])
    readonly property bool usable: !!(info && info.installed && info.editable)

    function load() {
        if (tool === "") return;
        busy = true;
        runCommand(["python3", tool, "keys"], (code, out) => {
            busy = false;
            try { info = JSON.parse(out); }
            catch (e) { info = null; message = "Puck's keys could not be read (the shortcuts' tool did not answer)."; return; }
            // Only a problem is said here; "Saved…" from a save just before stays.
            if (!info.installed)
                message = "Puck's Umbriel setup is not installed, so its keys cannot be changed here (deploy/umbriel/puck-config.py apply).";
            else if (!info.editable)
                message = "Your Puck Umbriel file (puck.toml) was changed by hand, so Puck does not overwrite it. Change the keys there.";
            else if (info.problem)
                message = "Note: " + info.problem + ".";
        });
    }
    Component.onCompleted: load()

    function edit(role, chord) {
        const next = Object.assign({}, edited);
        next[role] = chord;
        edited = next;
        const p = Object.assign({}, problems);
        delete p[role];
        problems = p;
    }
    function save(changes) {
        if (busy) return;
        busy = true;
        message = "Saving…";
        runCommand(["python3", tool, "set-keys", JSON.stringify(changes)], (code, out) => {
            busy = false;
            let result = null;
            try { result = JSON.parse(out); } catch (e) {}
            if (!result) { message = "The shortcuts' tool did not answer; nothing was changed."; return; }
            if (!result.ok) {
                problems = result.problems || {};
                message = result.problem || "Some keys cannot be used; nothing was changed.";
                return;
            }
            problems = ({});
            edited = ({});
            message = result.reloaded === false
                ? "Saved. Umbriel did not load it now; it will at your next login."
                : "Saved. The new keys work now.";
            load();
        });
    }
    function saveEdits() {
        const changes = {};
        for (const role in edited) if (!info || edited[role] !== info.keys[role]) changes[role] = edited[role];
        save(changes);
    }
    function putBack() {
        const changes = {};
        for (const role of roles) changes[role] = null;
        edited = ({});
        save(changes);
    }

    // --- Recording a key ----------------------------------------------------------------
    // Keys Umbriel already uses over PhaseShift never reach this window; those would be
    // refused anyway. Names as Umbriel writes them (its config uses these spellings).
    readonly property var keyNames: ({
        [Qt.Key_Space]: "Space", [Qt.Key_Return]: "Return", [Qt.Key_Enter]: "Return", [Qt.Key_Tab]: "Tab",
        [Qt.Key_Escape]: "Escape", [Qt.Key_Backspace]: "BackSpace", [Qt.Key_Delete]: "Delete",
        [Qt.Key_Insert]: "Insert", [Qt.Key_Home]: "Home", [Qt.Key_End]: "End", [Qt.Key_PageUp]: "Page_Up",
        [Qt.Key_PageDown]: "Page_Down", [Qt.Key_Up]: "Up", [Qt.Key_Down]: "Down", [Qt.Key_Left]: "Left",
        [Qt.Key_Right]: "Right", [Qt.Key_Comma]: "Comma", [Qt.Key_Period]: "Period", [Qt.Key_Slash]: "Slash",
        [Qt.Key_Minus]: "Minus", [Qt.Key_Equal]: "Equal", [Qt.Key_Semicolon]: "Semicolon",
        [Qt.Key_Apostrophe]: "Apostrophe", [Qt.Key_QuoteLeft]: "Grave", [Qt.Key_BracketLeft]: "BracketLeft",
        [Qt.Key_BracketRight]: "BracketRight", [Qt.Key_Backslash]: "Backslash", [Qt.Key_Print]: "Print" })
    function chordOf(key, modifiers) {
        let name = "";
        if (key >= Qt.Key_A && key <= Qt.Key_Z) name = String.fromCharCode(key);
        else if (key >= Qt.Key_0 && key <= Qt.Key_9) name = String.fromCharCode(key);
        else if (key >= Qt.Key_F1 && key <= Qt.Key_F35) name = "F" + (key - Qt.Key_F1 + 1);
        else name = keyNames[key] || "";
        if (name === "") return "";                     // a modifier alone, or a key without a name
        const parts = [];
        if (modifiers & Qt.MetaModifier) parts.push("Super");
        if (modifiers & Qt.ControlModifier) parts.push("Ctrl");
        if (modifiers & Qt.AltModifier) parts.push("Alt");
        if (modifiers & Qt.ShiftModifier) parts.push("Shift");
        return parts.concat([name]).join("+");
    }

    padding: 16
    background: Rectangle { color: page.theme.surface }
    palette.window: theme.surface
    palette.windowText: theme.text
    palette.base: theme.surfaceContainerLow
    palette.text: theme.text
    palette.button: theme.surfaceContainerHigh
    palette.buttonText: theme.text
    palette.highlight: theme.primary
    palette.highlightedText: theme.primaryText
    palette.mid: theme.outlineVariant
    palette.placeholderText: theme.mutedText

    contentItem: Flickable {
        id: flick
        clip: true
        contentWidth: width
        contentHeight: column.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { policy: flick.contentHeight > flick.height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }

        ColumnLayout {
            id: column
            width: Math.min(flick.width - 12, 820)
            spacing: 12
            Label {
                text: "Keys"
                font.bold: true
                font.pointSize: Qt.application.font.pointSize * page.theme.headingScale
            }
            Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: page.theme.mutedText
                text: "Puck's keys are desktop shortcuts in Puck's own Umbriel file. Type a key such as Alt+P, or press Record and then the keys. Your other shortcuts are never changed, and a key you already use is refused."
            }

            Repeater {
                model: page.roles
                delegate: ColumnLayout {
                    id: row
                    required property string modelData
                    readonly property string role: modelData
                    Layout.fillWidth: true
                    spacing: 4
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10
                        Label {
                            text: page.titles[row.role]
                            font.bold: true
                            Layout.preferredWidth: 250
                            elide: Text.ElideRight
                        }
                        TextField {
                            id: field
                            objectName: "key_" + row.role
                            Layout.preferredWidth: 200
                            enabled: page.usable && !page.busy
                            // Follows the saved key unless being typed in (a typed key is `edited`).
                            Binding on text {
                                value: page.recording === row.role ? "" : page.keyOf(row.role)
                                when: !field.activeFocus || page.recording === row.role
                                restoreMode: Binding.RestoreNone
                            }
                            placeholderText: page.recording === row.role ? "Press the keys…" : "e.g. Alt+P"
                            Accessible.name: page.titles[row.role]
                            onTextEdited: page.edit(row.role, text.trim())
                            Keys.onPressed: event => {
                                if (page.recording !== row.role) return;
                                const chord = page.chordOf(event.key, event.modifiers);
                                event.accepted = true;
                                if (chord === "") return;              // wait for a real key
                                page.recording = "";
                                page.edit(row.role, chord);
                                field.text = chord;
                            }
                            onActiveFocusChanged: if (!activeFocus && page.recording === row.role) page.recording = ""
                        }
                        Button {
                            objectName: "record_" + row.role
                            text: page.recording === row.role ? "Cancel" : "Record"
                            enabled: page.usable && !page.busy
                            onClicked: {
                                page.recording = page.recording === row.role ? "" : row.role;
                                if (page.recording !== "") field.forceActiveFocus();
                            }
                        }
                        Label {
                            text: page.info && page.info.defaults && page.keyOf(row.role) !== page.info.defaults[row.role]
                                  ? "Puck's: " + page.info.defaults[row.role] : ""
                            color: page.theme.mutedText
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                        }
                    }
                    Label {
                        Layout.fillWidth: true
                        Layout.leftMargin: 260
                        wrapMode: Text.Wrap
                        color: page.theme.mutedText
                        text: page.notes[row.role]
                    }
                    Label {
                        objectName: "problem_" + row.role
                        Layout.fillWidth: true
                        Layout.leftMargin: 260
                        wrapMode: Text.Wrap
                        visible: text !== ""
                        color: page.theme.error
                        text: page.problems[row.role] || ""
                    }
                }
            }

            RowLayout {
                Layout.topMargin: 8
                spacing: 10
                Button {
                    objectName: "keys_save"
                    text: "Save keys"
                    enabled: page.usable && page.changed && !page.busy
                    onClicked: page.saveEdits()
                }
                Button {
                    objectName: "keys_discard"
                    text: "Undo changes"
                    enabled: page.changed && !page.busy
                    onClicked: { page.edited = ({}); page.problems = ({}); page.message = ""; }
                }
                Button {
                    objectName: "keys_put_back"
                    text: "Put back Puck's keys"
                    enabled: page.usable && !page.busy
                    onClicked: page.putBack()
                }
            }
            Label {
                objectName: "keys_message"
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                visible: text !== ""
                color: Object.keys(page.problems).length > 0 || (page.info && !page.usable) ? page.theme.error
                     : page.theme.mutedText
                text: page.message
            }
        }
    }
}

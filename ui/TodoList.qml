import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "workshop/Metrics.js" as Metrics

// The To-do tile, top right above the terminal. The list is one readable
// Markdown checklist, `todo.md` in Puck's folder (the service keeps it; other lines
// written there in another editor are left alone).
//   - type in "Add a to-do…" and press Enter: a new item at the end
//   - click the box: tick or untick it; ticked items move below the others, struck through
//   - double-click an item's text: change it (Enter keeps, Escape cancels)
//   - pointing at an item shows ✕ to take it off the list
//   - "Clear done" (shown while pointing at the tile, when something is ticked)
// Changes go to the service at once; a list changed elsewhere meanwhile is shown again
// rather than changed in the wrong place.
// Workshop: a pad of ruled scratch paper (ui/workshop/ScratchPad.qml), every item
// written on the blue rules, its box drawn in pen in the margin and ticked in blue ink
// (ui/workshop/PenMark.qml); done items have a pen line through them.
Tile {
    id: todo
    required property var bridge
    required property var placement
    property bool editing: false
    signal sourceRequested()
    signal removeRequested()
    signal placementRequested(var placement)

    readonly property bool onDesk: theme.workshop
    workshopFaceSource: Qt.resolvedUrl("workshop/ScratchPad.qml")
    // Workshop: slim margins and small writing.
    leftPadding: onDesk ? 4 : padding
    rightPadding: onDesk ? 6 : padding
    topPadding: onDesk ? Metrics.scratchPad.gum + 5 : padding
    bottomPadding: onDesk ? 5 : padding
    // On the pad: the distance between rules, from the desktop's font, and where the
    // writing starts (after the red margin line).
    // Handwriting on the pad: Caveat, a little larger than the desktop's font as
    // handwriting is; the desktop's font until it is loaded.
    Loader {
        id: handLoader
        active: todo.onDesk
        source: todo.onDesk ? Qt.resolvedUrl("workshop/HandFont.qml") : ""
    }
    readonly property string handFamily: onDesk && handLoader.item ? handLoader.item.family : ""
    readonly property font handFont: Qt.font({ family: handFamily, pointSize: Math.round(todo.font.pointSize * 1.25 * 10) / 10 })
    readonly property bool handwritten: handFamily !== ""
    FontMetrics { id: handMetrics; font: todo.handwritten ? todo.handFont : todo.font }
    readonly property real pitch: Math.ceil(Math.max(20, handMetrics.height + 7))
    readonly property real writeFrom: Metrics.scratchPad.margin - leftPadding + 5
    readonly property color ink: "#232a45"
    // A steady number from an item's text, so its pen marks look the same every time.
    function seedOf(text) {
        let h = 0;
        for (let i = 0; i < text.length; ++i) h = (h * 31 + text.charCodeAt(i)) % 100003;
        return h;
    }

    property string problem: ""
    readonly property var items: bridge.todo && bridge.todo.items ? bridge.todo.items : []
    // Open items first, ticked ones after, each in the file's order.
    readonly property var shown: items.filter(i => !i.done).concat(items.filter(i => i.done))
    readonly property int openCount: items.filter(i => !i.done).length
    readonly property bool anyDone: items.some(i => i.done)

    function send(method, parameters) {
        if (!bridge.ready) { problem = "The Puck service is not connected."; return; }
        bridge.request(method, parameters, reply => {
            if (reply.ok) {
                todo.bridge.todo = reply.result;
                todo.problem = "";
            } else {
                todo.problem = reply.error;
                // Changed elsewhere: show the list as it is now.
                todo.bridge.request("todo_list", {}, r => { if (r.ok) todo.bridge.todo = r.result; });
            }
        });
    }
    function add(text) { if (text.trim() !== "") send("todo_add", { text: text }); }
    function setDone(item, done) { send("todo_done", { index: item.index, done: done, expected: item.text }); }
    function edit(item, text) {
        if (text.trim() === "" || text === item.text) return;
        send("todo_edit", { index: item.index, text: text, expected: item.text });
    }
    function remove(item) { send("todo_delete", { index: item.index, expected: item.text }); }
    function clearDone() { send("todo_clear_done", {}); }

    HoverHandler { id: tileHover }

    // The pad's rules, under everything, across the whole sheet.
    Loader {
        id: padRules
        objectName: "padRulesLoader"
        active: todo.onDesk
        x: -todo.leftPadding
        y: list.y
        width: todo.width
        height: todo.height - todo.topPadding - list.y
        source: todo.onDesk ? Qt.resolvedUrl("workshop/PadRules.qml") : ""
        Binding { target: padRules.item; when: padRules.status === Loader.Ready; property: "pitch"; value: todo.pitch }
    }
    ColumnLayout {
        anchors.fill: parent
        spacing: todo.onDesk ? 0 : 6
        ListView {
            id: list
            objectName: "todoList"
            Layout.fillWidth: true
            Layout.fillHeight: true
            // On the pad, a whole number of lines, so the add line falls on a rule too.
            Layout.maximumHeight: todo.onDesk
                ? Math.max(todo.pitch, Math.floor((todo.availableHeight - todo.pitch - (problemLabel.visible ? problemLabel.implicitHeight : 0)) / todo.pitch) * todo.pitch)
                : Number.POSITIVE_INFINITY
            clip: true
            spacing: todo.onDesk ? 0 : 2
            snapMode: todo.onDesk ? ListView.SnapToItem : ListView.NoSnap
            model: todo.shown
            boundsBehavior: Flickable.StopAtBounds
            delegate: Item {
                id: row
                required property var modelData
                objectName: "todoItem"
                width: ListView.view.width
                // On the pad: one rule per written line.
                height: todo.onDesk ? Math.max(1, editor.visible ? 1 : itemText.lineCount) * todo.pitch
                    : Math.max(28, (editor.visible ? editor.implicitHeight : itemText.implicitHeight) + 8)
                property bool editingText: false
                HoverHandler { id: rowHover }
                Rectangle {
                    anchors.fill: parent
                    radius: todo.theme.controlRadius
                    color: rowHover.hovered && !todo.onDesk ? todo.theme.innerFill : "transparent"
                }
                AbstractButton {
                    id: box
                    objectName: "todoBox"
                    anchors.left: parent.left
                    anchors.leftMargin: todo.onDesk ? (Metrics.scratchPad.margin - todo.leftPadding - width) / 2 : 4
                    anchors.verticalCenter: todo.onDesk ? undefined : parent.verticalCenter
                    // On the pad: in the margin, on the first line, sitting on its rule.
                    y: todo.onDesk ? todo.pitch - height - 4 : 0
                    width: todo.onDesk ? 12 : 20; height: width
                    checkable: true
                    checked: row.modelData.done
                    Accessible.name: (row.modelData.done ? "Untick " : "Tick ") + row.modelData.text
                    onClicked: todo.setDone(row.modelData, !row.modelData.done)
                    contentItem: Item {}
                    background: Item {
                    // The pen box and tick on the pad.
                    Loader {
                        id: penMark
                        objectName: "todoPenMark"
                        anchors.fill: parent
                        active: todo.onDesk
                        source: todo.onDesk ? Qt.resolvedUrl("workshop/PenMark.qml") : ""
                        Binding { target: penMark.item; when: penMark.status === Loader.Ready; property: "done"; value: row.modelData.done }
                        Binding { target: penMark.item; when: penMark.status === Loader.Ready; property: "seed"; value: todo.seedOf(row.modelData.text) }
                        Binding { target: penMark.item; when: penMark.status === Loader.Ready; property: "hovered"; value: box.hovered }
                    }
                    Rectangle {
                        anchors.fill: parent
                        visible: !todo.onDesk
                        radius: 4
                        color: row.modelData.done ? todo.theme.primary : "transparent"
                        border.width: Math.max(1, todo.theme.borderWidth)
                        border.color: row.modelData.done ? todo.theme.primary
                                    : box.hovered ? todo.theme.primary : todo.theme.mutedText
                        NoctaliaIcon {
                            anchors.centerIn: parent
                            visible: row.modelData.done
                            theme: todo.theme
                            size: 14
                            name: "check"
                            fallbackName: "object-select-symbolic"
                            color: todo.theme.primaryText
                        }
                    }
                    }
                }
                Label {
                    id: itemText
                    objectName: "todoText"
                    visible: !row.editingText
                    anchors.left: todo.onDesk ? parent.left : box.right
                    anchors.leftMargin: todo.onDesk ? todo.writeFrom : 8
                    // On the pad the ✕ lies over the writing while pointed at; it keeps no
                    // room of its own.
                    anchors.right: todo.onDesk ? parent.right : removeButton.left
                    anchors.rightMargin: todo.onDesk ? 2 : 4
                    anchors.verticalCenter: todo.onDesk ? undefined : parent.verticalCenter
                    // On the pad each line is a rule's height, the letters on the rule.
                    y: 0
                    lineHeightMode: todo.onDesk ? Text.FixedHeight : Text.ProportionalHeight
                    lineHeight: todo.onDesk ? todo.pitch : 1
                    topPadding: todo.onDesk ? todo.pitch - handMetrics.height - 4 - (todo.pitch - handMetrics.height) / 2 : 0
                    text: row.modelData.text
                    wrapMode: Text.Wrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                    font.strikeout: row.modelData.done && !todo.onDesk
                    color: todo.onDesk ? (row.modelData.done ? Qt.alpha(todo.ink, 0.55) : todo.ink)
                         : row.modelData.done ? todo.theme.mutedText : todo.theme.text
                    font.family: todo.handwritten ? todo.handFamily : todo.font.family
                    font.pointSize: todo.handwritten ? todo.handFont.pointSize : todo.font.pointSize
                    // A pen line through a done item's first line, on the pad.
                    Rectangle {
                        objectName: "todoPenStrike"
                        visible: todo.onDesk && row.modelData.done
                        x: -2
                        y: parent.topPadding + handMetrics.ascent * 0.62
                        width: Math.min(parent.width, parent.contentWidth) + 4
                        height: 1.5
                        radius: 0.75
                        rotation: -0.8
                        antialiasing: true
                        color: "#1c3aa0"
                        opacity: 0.85
                    }
                    MouseArea {
                        anchors.fill: parent
                        onDoubleClicked: { row.editingText = true; editor.text = row.modelData.text; editor.forceActiveFocus(); editor.selectAll(); }
                    }
                }
                TextField {
                    id: editor
                    objectName: "todoEditor"
                    visible: row.editingText
                    anchors.left: todo.onDesk ? parent.left : box.right
                    anchors.leftMargin: todo.onDesk ? todo.writeFrom - 4 : 4
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    Binding on color { when: todo.onDesk; value: todo.ink; restoreMode: Binding.RestoreBindingOrValue }
                    font.family: todo.handwritten ? todo.handFamily : todo.font.family
                    font.pointSize: todo.handwritten ? todo.handFont.pointSize : todo.font.pointSize
                    Binding { target: editor.background; property: "visible"; when: todo.onDesk && editor.background !== null; value: false; restoreMode: Binding.RestoreBindingOrValue }
                    onAccepted: { todo.edit(row.modelData, text); row.editingText = false; }
                    onActiveFocusChanged: if (!activeFocus) row.editingText = false
                    Keys.onEscapePressed: event => { row.editingText = false; event.accepted = true; }
                }
                Label {
                    id: removeButton
                    objectName: "todoRemove"
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    z: 1
                    // Workshop: a scrap of paper under it, so it reads over the writing.
                    Rectangle {
                        visible: todo.onDesk
                        z: -1
                        anchors.centerIn: parent
                        width: parent.width + 6; height: parent.height
                        radius: 3
                        color: "#fbf7ea"
                    }
                    text: "✕"
                    visible: !row.editingText
                    opacity: rowHover.hovered ? 1 : 0
                    color: todo.onDesk ? (removeArea.containsMouse ? "#b02a1e" : Qt.alpha(todo.ink, 0.6))
                         : removeArea.containsMouse ? todo.theme.error : todo.theme.mutedText
                    MouseArea {
                        id: removeArea
                        anchors.fill: parent
                        anchors.margins: -4
                        hoverEnabled: true
                        enabled: rowHover.hovered
                        cursorShape: Qt.PointingHandCursor
                        onClicked: todo.remove(row.modelData)
                    }
                    Accessible.role: Accessible.Button
                    Accessible.name: "Remove " + row.modelData.text
                }
            }
            Label {
                anchors.centerIn: parent
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                visible: list.count === 0
                text: "Nothing to do."
                font.family: todo.handwritten ? todo.handFamily : todo.font.family
                font.pointSize: todo.handwritten ? todo.handFont.pointSize : todo.font.pointSize
                color: todo.onDesk ? Qt.alpha(todo.ink, 0.5) : todo.theme.mutedText
                wrapMode: Text.Wrap
            }
        }
        TextField {
            id: adder
            objectName: "todoAdd"
            Layout.fillWidth: true
            placeholderText: "Add a to-do…"
            // On the pad: written on the next rule, after the margin.
            Layout.preferredHeight: todo.onDesk ? todo.pitch : -1
            // Only on the pad: elsewhere the style's own values stay.
            Binding on leftPadding { when: todo.onDesk; value: todo.writeFrom; restoreMode: Binding.RestoreBindingOrValue }
            Binding on topPadding { when: todo.onDesk; value: 0; restoreMode: Binding.RestoreBindingOrValue }
            Binding on bottomPadding { when: todo.onDesk; value: 4; restoreMode: Binding.RestoreBindingOrValue }
            Binding on verticalAlignment { when: todo.onDesk; value: TextInput.AlignBottom; restoreMode: Binding.RestoreBindingOrValue }
            Binding on color { when: todo.onDesk; value: todo.ink; restoreMode: Binding.RestoreBindingOrValue }
            font.family: todo.handwritten ? todo.handFamily : todo.font.family
            font.pointSize: todo.handwritten ? todo.handFont.pointSize : todo.font.pointSize
            Binding on placeholderTextColor { when: todo.onDesk; value: Qt.alpha(todo.ink, 0.42); restoreMode: Binding.RestoreBindingOrValue }
            // Its box hidden, not replaced: a control deletes a replaced background.
            Binding { target: adder.background; property: "visible"; when: todo.onDesk && adder.background !== null; value: false; restoreMode: Binding.RestoreBindingOrValue }
            Accessible.name: "New to-do"
            onAccepted: { todo.add(text); text = ""; }
            Keys.onEscapePressed: event => {
                if (text !== "") { text = ""; event.accepted = true; }
                else event.accepted = false;
            }
        }
        Label {
            id: problemLabel
            objectName: "todoProblem"
            Layout.fillWidth: true
            visible: text !== ""
            text: todo.problem || (todo.bridge.todo && todo.bridge.todo.problem) || ""
            wrapMode: Text.Wrap
            color: todo.theme.error
        }
        PlacementEditor {
            visible: todo.editing
            placement: todo.placement
            onPlacementRequested: placement => todo.placementRequested(placement)
            onRemoveRequested: todo.removeRequested()
            onSourceRequested: todo.sourceRequested()
        }
    }
    // No title. Its action is one small icon in the top-right corner
    //, shown while the tile is pointed at and only when something is ticked;
    // it floats, so nothing moves when it appears. How many are left: its tooltip.
    CornerButton {
        id: clearButton
        objectName: "todoClearDone"
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.topMargin: -todo.topPadding + 4
        anchors.rightMargin: -todo.rightPadding + 4
        visible: todo.anyDone
        theme: todo.theme
        shown: tileHover.hovered
        iconName: "clear-all"; fallbackIcon: "edit-clear-all"
        tip: "Clear the ticked items" + (todo.openCount > 0 ? " (" + todo.openCount + " still to do)" : "")
        Accessible.name: "Clear the ticked items"
        onClicked: todo.clearDone()
    }
}

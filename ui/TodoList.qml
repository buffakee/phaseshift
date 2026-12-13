import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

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
Tile {
    id: todo
    required property var bridge
    required property var placement
    property bool editing: false
    signal sourceRequested()
    signal removeRequested()
    signal placementRequested(var placement)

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

    ColumnLayout {
        anchors.fill: parent
        spacing: 6
        ListView {
            id: list
            objectName: "todoList"
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 2
            model: todo.shown
            boundsBehavior: Flickable.StopAtBounds
            delegate: Item {
                id: row
                required property var modelData
                objectName: "todoItem"
                width: ListView.view.width
                height: Math.max(28, (editor.visible ? editor.implicitHeight : itemText.implicitHeight) + 8)
                property bool editingText: false
                HoverHandler { id: rowHover }
                Rectangle {
                    anchors.fill: parent
                    radius: todo.theme.controlRadius
                    color: rowHover.hovered ? todo.theme.innerFill : "transparent"
                }
                AbstractButton {
                    id: box
                    objectName: "todoBox"
                    anchors.left: parent.left
                    anchors.leftMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    width: 20; height: 20
                    checkable: true
                    checked: row.modelData.done
                    Accessible.name: (row.modelData.done ? "Untick " : "Tick ") + row.modelData.text
                    onClicked: todo.setDone(row.modelData, !row.modelData.done)
                    contentItem: Item {}
                    background: Rectangle {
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
                Label {
                    id: itemText
                    objectName: "todoText"
                    visible: !row.editingText
                    anchors.left: box.right
                    anchors.leftMargin: 8
                    anchors.right: removeButton.left
                    anchors.rightMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    text: row.modelData.text
                    wrapMode: Text.Wrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                    font.strikeout: row.modelData.done
                    color: row.modelData.done ? todo.theme.mutedText : todo.theme.text
                    MouseArea {
                        anchors.fill: parent
                        onDoubleClicked: { row.editingText = true; editor.text = row.modelData.text; editor.forceActiveFocus(); editor.selectAll(); }
                    }
                }
                TextField {
                    id: editor
                    objectName: "todoEditor"
                    visible: row.editingText
                    anchors.left: box.right
                    anchors.leftMargin: 4
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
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
                    text: "✕"
                    visible: !row.editingText
                    opacity: rowHover.hovered ? 1 : 0
                    color: removeArea.containsMouse ? todo.theme.error : todo.theme.mutedText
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
                color: todo.theme.mutedText
                wrapMode: Text.Wrap
            }
        }
        TextField {
            id: adder
            objectName: "todoAdd"
            Layout.fillWidth: true
            placeholderText: "Add a to-do…"
            Accessible.name: "New to-do"
            onAccepted: { todo.add(text); text = ""; }
            Keys.onEscapePressed: event => {
                if (text !== "") { text = ""; event.accepted = true; }
                else event.accepted = false;
            }
        }
        Label {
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

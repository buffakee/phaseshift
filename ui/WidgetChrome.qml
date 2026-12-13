import QtQuick
import QtQuick.Controls

// What a widget shows while the layout is being edited: an outline, the whole
// widget as a drag handle, a corner grip to resize, and ✕ to remove. The dashboard
// does the moving and snapping; this only reports how far the pointer went.
// Invisible and inactive otherwise, so the widget itself stays frameless.
Item {
    id: chrome
    anchors.fill: parent
    property bool editing: false
    property string name: "widget"
    property Theme theme: Theme {}      // for its tooltip; the widget passes its own
    visible: editing
    signal dragBy(real dx, real dy)
    signal resizeBy(real dw, real dh)
    signal released()
    signal removeRequested()

    Rectangle {
        anchors.fill: parent
        color: "transparent"
        radius: 0                    // square, like the tiles
        border.width: move.pressed || grip.pressed ? 2 : 1
        border.color: chrome.palette.highlight
    }
    MouseArea {
        id: move
        objectName: "widgetMove"
        anchors.fill: parent
        cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
        property point start
        // Scene coordinates, so the widget moving under the pointer does not matter.
        onPressed: mouse => start = mapToItem(null, mouse.x, mouse.y)
        onPositionChanged: mouse => {
            const p = mapToItem(null, mouse.x, mouse.y);
            chrome.dragBy(p.x - start.x, p.y - start.y);
        }
        onReleased: chrome.released()
    }
    Rectangle {
        objectName: "widgetGrip"
        width: 14; height: 14
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        color: chrome.palette.highlight
        opacity: 0.8
        MouseArea {
            id: grip
            anchors.fill: parent
            anchors.margins: -4
            cursorShape: Qt.SizeFDiagCursor
            property point start
            onPressed: mouse => start = mapToItem(null, mouse.x, mouse.y)
            onPositionChanged: mouse => {
                const p = mapToItem(null, mouse.x, mouse.y);
                chrome.resizeBy(p.x - start.x, p.y - start.y);
            }
            onReleased: chrome.released()
        }
    }
    ToolButton {
        objectName: "widgetRemove"
        anchors.right: parent.right
        anchors.top: parent.top
        text: "✕"
        Accessible.name: "Remove " + chrome.name
        ThemedToolTip { theme: chrome.theme; visible: parent.hovered; text: "Remove this " + chrome.name }
        onClicked: chrome.removeRequested()
    }
}

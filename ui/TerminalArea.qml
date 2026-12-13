import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// The terminal tile. The terminal itself is the user's real Alacritty, a
// separate window that Puck's Umbriel adapter places exactly over this tile; while
// it is there, PhaseShift paints nothing here and lets clicks through to it
// (Dashboard.qml: holeActive, holeRect; shell.qml: the window's input mask). This
// tile is only seen when the terminal is not there, and then says why.
Item {
    id: area
    required property var placement
    property bool editing: false
    // The terminal is showing over this tile (so draw nothing).
    property bool docked: false
    // Why it is not, in plain words.
    property string message: ""
    // The "Open the terminal" button applies (the terminal was closed).
    property bool canOpen: false
    signal openRequested()
    signal sourceRequested()
    signal removeRequested()
    signal placementRequested(var placement)
    property Theme theme: Theme {}

    Tile {
        theme: area.theme
        objectName: "terminalPlaceholder"
        anchors.fill: parent
        visible: !area.docked
        ColumnLayout {
            anchors.fill: parent
            Label {
                objectName: "terminalMessage"
                Layout.fillWidth: true
                text: area.message
                wrapMode: Text.Wrap
                color: area.theme.mutedText
            }
            Button {
                objectName: "terminalOpen"
                visible: area.canOpen && !area.editing
                text: "Open the terminal"
                onClicked: area.openRequested()
            }
            Item { Layout.fillHeight: true }
            PlacementEditor {
                visible: area.editing
                placement: area.placement
                onPlacementRequested: placement => area.placementRequested(placement)
                onRemoveRequested: area.removeRequested()
                onSourceRequested: area.sourceRequested()
            }
        }
    }
}

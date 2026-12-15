import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "workshop/Metrics.js" as Metrics

// The terminal tile. The terminal itself is the user's real Alacritty, a
// separate window that Puck's Umbriel adapter places exactly over this tile; while
// it is there, PhaseShift paints nothing here and lets clicks through to it
// (Dashboard.qml: holeActive, holeRect; shell.qml: the window's input mask). This
// tile is only seen when the terminal is not there, and then says why.
//
// In the Workshop theme the tile is an old CRT monitor (ui/workshop/
// CrtMonitor.qml, loaded by file only in that theme) and the terminal is placed on its
// screen (Dashboard.qml asks for that smaller area and for green phosphor colours).
// The case is always there; the dark glass and the message show while no terminal is.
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
    readonly property bool onDesk: theme.workshop
    readonly property var screen: Metrics.crtScreen(width, height)

    Loader {
        objectName: "workshopMonitor"
        anchors.fill: parent
        active: area.onDesk
        source: area.onDesk ? Qt.resolvedUrl("workshop/CrtMonitor.qml") : ""
        onLoaded: item.on = Qt.binding(() => area.docked)
    }
    // Workshop: the dark glass of a switched-off screen, while no terminal is there.
    Rectangle {
        objectName: "crtGlass"
        visible: area.onDesk && !area.docked
        x: area.screen.x; y: area.screen.y
        width: area.screen.width; height: area.screen.height
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#1b2a1f" }
            GradientStop { position: 1.0; color: "#0b130d" }
        }
    }
    Tile {
        theme: area.theme
        objectName: "terminalPlaceholder"
        x: area.onDesk ? area.screen.x : 0
        y: area.onDesk ? area.screen.y : 0
        width: area.onDesk ? area.screen.width : area.width
        height: area.onDesk ? area.screen.height : area.height
        visible: !area.docked
        // On the monitor's glass in Workshop: no card of its own (an empty face).
        workshopFace: Component { Item {} }
        ColumnLayout {
            anchors.fill: parent
            Label {
                objectName: "terminalMessage"
                Layout.fillWidth: true
                text: area.message
                wrapMode: Text.Wrap
                color: area.onDesk ? "#7dffa0" : area.theme.mutedText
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

import QtQuick
import QtQuick.Effects
import "Metrics.js" as Metrics

// The file shelf in the Workshop theme: a walnut desk tray lined with green felt.
// A rounded rim with a lit top edge, the felt sunk inside it and shaded under the rim,
// and a shadow on the desk. Only the tray: the files are FileShelf.qml's, each a sheet
// of paper or a folder (FileCard.qml) lying on the felt.
// Loaded by file only while the Workshop theme is chosen.
Item {
    id: tray
    readonly property real rim: Metrics.fileTray.rim

    Rectangle {
        objectName: "fileTray"
        anchors.fill: parent
        radius: 12
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#6b4126" }
            GradientStop { position: 1.0; color: "#3f2412" }
        }
        border.width: 1
        border.color: "#24130a"
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: "#000000"
            shadowOpacity: 0.6
            shadowBlur: 0.6
            shadowHorizontalOffset: 3
            shadowVerticalOffset: 8
            autoPaddingEnabled: true
        }
    }
    Rectangle {                         // the rim's lit edge
        anchors.fill: parent
        anchors.margins: 1
        radius: 11
        color: "transparent"
        border.width: 1.5
        border.color: Qt.rgba(1, 0.85, 0.65, 0.28)
    }
    // Grain along the rim.
    Repeater {
        model: 7
        Rectangle {
            required property int index
            x: 6; width: tray.width - 12
            y: 3 + index * (tray.height - 6) / 7
            height: 1
            color: Qt.rgba(0.1, 0.05, 0.02, 0.22)
        }
    }
    // The felt.
    Rectangle {
        objectName: "fileTrayFelt"
        x: tray.rim; y: tray.rim
        width: tray.width - 2 * tray.rim
        height: tray.height - 2 * tray.rim
        radius: 5
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#244a31" }
            GradientStop { position: 1.0; color: "#2f5d3d" }
        }
        border.width: 1
        border.color: "#13261a"
        clip: true
        // The nap: fine speckles.
        Repeater {
            model: Math.max(0, Math.min(260, Math.floor(parent.width * parent.height / 90)))
            Rectangle {
                required property int index
                readonly property real r1: ((index * 7919) % 1000) / 1000
                readonly property real r2: ((index * 104729) % 997) / 997
                x: r1 * parent.width; y: r2 * parent.height
                width: 1.2; height: 1.2
                color: index % 2 ? Qt.rgba(1, 1, 1, 0.07) : Qt.rgba(0, 0, 0, 0.12)
            }
        }
        // Shade under the rim.
        Rectangle { width: parent.width; height: 8; gradient: Gradient {
            GradientStop { position: 0; color: Qt.rgba(0, 0, 0, 0.45) } GradientStop { position: 1; color: "transparent" } } }
        Rectangle { width: 6; height: parent.height; gradient: Gradient { orientation: Gradient.Horizontal
            GradientStop { position: 0; color: Qt.rgba(0, 0, 0, 0.35) } GradientStop { position: 1; color: "transparent" } } }
    }
}

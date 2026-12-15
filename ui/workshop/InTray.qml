import QtQuick
import QtQuick.Effects
import "Metrics.js" as Metrics

// The notifications in the Workshop theme: a wooden desk in-tray seen from above
// and in front. Oak walls round a darker floor, the floor shaded where the walls stand
// over it, and a front lip with a brass label holder reading "IN". Only the tray: the
// letters are LetterGrid.qml's, envelopes lying in it.
// Loaded by file only while the Workshop theme is chosen.
Item {
    id: tray
    readonly property real wall: Metrics.inTray.wall
    readonly property real lip: Metrics.inTray.lip

    Rectangle {
        objectName: "inTray"
        anchors.fill: parent
        radius: 5
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#c99560" }
            GradientStop { position: 1.0; color: "#a8743f" }
        }
        border.width: 1
        border.color: "#5e3a1c"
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
    // Fine grain along the walls.
    Repeater {
        model: 9
        Rectangle {
            required property int index
            x: 2; width: tray.width - 4
            y: 3 + index * (tray.height - 6) / 9
            height: 1
            color: Qt.rgba(0.35, 0.2, 0.08, 0.12 + (index % 3) * 0.04)
        }
    }
    // The floor, sunk inside the walls.
    Rectangle {
        id: floor
        x: tray.wall; y: tray.wall
        width: tray.width - 2 * tray.wall
        height: tray.height - tray.wall - tray.lip
        radius: 2
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#5f3d22" }
            GradientStop { position: 0.25; color: "#7a5030" }
            GradientStop { position: 1.0; color: "#83573a" }
        }
        border.width: 1
        border.color: "#3e2614"
        // Shade under the side walls.
        Rectangle { width: 6; height: parent.height; gradient: Gradient { orientation: Gradient.Horizontal
            GradientStop { position: 0; color: Qt.rgba(0, 0, 0, 0.35) } GradientStop { position: 1; color: "transparent" } } }
        Rectangle { anchors.right: parent.right; width: 6; height: parent.height; gradient: Gradient { orientation: Gradient.Horizontal
            GradientStop { position: 0; color: "transparent" } GradientStop { position: 1; color: Qt.rgba(0, 0, 0, 0.35) } } }
    }
    // The front lip: its top edge catches the light.
    Rectangle {
        y: tray.height - tray.lip
        width: tray.width; height: 2
        color: Qt.rgba(1, 0.9, 0.75, 0.55)
    }
    Rectangle {
        y: tray.height - tray.lip + 2
        width: tray.width; height: 3
        color: Qt.rgba(0, 0, 0, 0.12)
    }
    // The brass label holder.
    Rectangle {
        objectName: "inTrayLabel"
        anchors.horizontalCenter: parent.horizontalCenter
        y: tray.height - tray.lip + (tray.lip - height) / 2 + 1
        width: 46; height: 18
        radius: 2
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#f2d98d" }
            GradientStop { position: 0.5; color: "#c9a14a" }
            GradientStop { position: 1.0; color: "#8f6a22" }
        }
        border.width: 1
        border.color: "#6b4e16"
        Rectangle {                     // the card behind the window
            anchors.fill: parent
            anchors.margins: 3
            color: "#f6f0de"
            Text {
                anchors.centerIn: parent
                text: "IN"
                color: "#2b2418"
                font.bold: true
                font.pixelSize: 10
                font.letterSpacing: 2
            }
        }
        Repeater {                      // rivets
            model: [-1, 1]
            Rectangle {
                required property int modelData
                x: modelData < 0 ? -5 : parent.width + 1
                anchors.verticalCenter: parent.verticalCenter
                width: 4; height: 4; radius: 2
                color: "#b48c3a"
                border.width: 0.6
                border.color: "#6b4e16"
            }
        }
    }
}

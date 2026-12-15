import QtQuick
import QtQuick.Effects

// The system monitor's case in the Workshop theme: a dark green-grey enamelled
// steel box with a lip around its front, four screws and a shadow on the desk. Only the
// case: the meters are Dial.qml, mounted in it by SystemMonitor.qml.
// Loaded by file only while the Workshop theme is chosen.
Item {
    id: housing

    Rectangle {
        objectName: "dialHousing"
        anchors.fill: parent
        radius: 8
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#4b5550" }
            GradientStop { position: 1.0; color: "#2f3633" }
        }
        border.width: 1
        border.color: "#1b201e"
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: "#000000"
            shadowOpacity: 0.6
            shadowBlur: 0.6
            shadowHorizontalOffset: 3
            shadowVerticalOffset: 7
            autoPaddingEnabled: true
        }
    }
    // The lip: lit along the top, then a recessed front panel.
    Rectangle {
        anchors.fill: parent
        anchors.margins: 1
        radius: 7
        color: "transparent"
        border.width: 1.5
        border.color: Qt.rgba(1, 1, 1, 0.16)
    }
    Rectangle {
        anchors.fill: parent
        anchors.margins: 7
        radius: 4
        color: "#353d39"
        border.width: 1
        border.color: Qt.rgba(0, 0, 0, 0.45)
        Rectangle {
            anchors.fill: parent
            anchors.topMargin: 1
            radius: 4
            color: "transparent"
            border.width: 1
            border.color: Qt.rgba(1, 1, 1, 0.06)
        }
    }
    Repeater {
        model: [[0, 0, 30], [1, 0, 110], [0, 1, 70], [1, 1, 160]]
        Item {
            required property var modelData
            width: 8; height: 8
            x: modelData[0] ? housing.width - 2 - width : 2
            y: modelData[1] ? housing.height - 2 - height : 2
            Rectangle {
                anchors.fill: parent
                radius: 4
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "#c9ced3" }
                    GradientStop { position: 1.0; color: "#5c6268" }
                }
            }
            Rectangle { anchors.centerIn: parent; width: 6; height: 1.2; color: "#3a3f44"; rotation: parent.modelData[2] }
        }
    }
}

import QtQuick
import QtQuick.Effects

// The control panel's plate in the Workshop theme: brushed aluminium (brushed.frag)
// with a bevelled edge, a screw in each corner and a shadow on the desk. Only the plate:
// the lamps, faders, knob and button are ControlDeck.qml's, mounted on it.
// Loaded by file only while the Workshop theme is chosen.
Item {
    id: plate

    Rectangle {
        id: body
        objectName: "controlPlate"
        anchors.fill: parent
        radius: 6
        color: "#9aa0a6"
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
    ShaderEffect {
        anchors.fill: parent
        anchors.margins: 1
        property size size: Qt.size(width, height)
        fragmentShader: "brushed.frag.qsb"
        layer.enabled: true
        visible: width > 0 && height > 0
    }
    // The bevel: light along the top and left, dark along the bottom and right.
    Rectangle {
        anchors.fill: parent
        radius: 6
        color: "transparent"
        border.width: 1
        border.color: "#5d6268"
    }
    Rectangle {
        anchors.fill: parent
        anchors.margins: 1
        radius: 5
        color: "transparent"
        border.width: 1.5
        border.color: Qt.rgba(1, 1, 1, 0.45)
    }
    // A screw in each corner, each slot at its own angle.
    Repeater {
        model: [[0, 0, 20], [1, 0, 75], [0, 1, 130], [1, 1, 40]]
        Item {
            required property var modelData
            width: 12; height: 12
            x: modelData[0] ? plate.width - 8 - width : 8
            y: modelData[1] ? plate.height - 8 - height : 8
            Rectangle {
                anchors.fill: parent
                radius: width / 2
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "#e6e9ec" }
                    GradientStop { position: 1.0; color: "#7d838a" }
                }
                border.width: 0.8
                border.color: "#4f545a"
            }
            Rectangle {
                anchors.centerIn: parent
                width: 9; height: 1.6
                color: "#40444a"
                rotation: parent.modelData[2]
                antialiasing: true
            }
        }
    }
}

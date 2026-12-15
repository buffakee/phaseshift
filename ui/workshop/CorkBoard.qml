import QtQuick
import QtQuick.Effects

// The parked-windows tile in the Workshop theme: a cork bulletin board in an oak
// frame, hung on the desk with a shadow. Only the board: the parked windows are
// ParkedWindows.qml's, pinned to it as prints. The cork is drawn by cork.frag, once.
// Loaded by file only while the Workshop theme is chosen.
Item {
    id: board
    readonly property real frame: 16

    // The frame: oak, lit along the top and left, with a shadow on the desk.
    Rectangle {
        id: oak
        objectName: "corkFrame"
        anchors.fill: parent
        radius: 4
        antialiasing: true
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#c99a62" }
            GradientStop { position: 0.5; color: "#b4834d" }
            GradientStop { position: 1.0; color: "#986a39" }
        }
        border.width: 1
        border.color: "#6d4a26"
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: "#000000"
            shadowOpacity: 0.6
            shadowBlur: 0.65
            shadowHorizontalOffset: 3
            shadowVerticalOffset: 8
            autoPaddingEnabled: true
        }
        // A bevel: a light line on the outer edge and a dark one where the cork begins.
        Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: 3
            color: "transparent"
            border.width: 1.5
            border.color: Qt.rgba(1, 0.92, 0.8, 0.35)
        }
        // Mitred corners: faint diagonal joints.
        Repeater {
            model: [[0, 0, 45], [1, 0, -45], [0, 1, -45], [1, 1, 45]]
            Rectangle {
                required property var modelData
                width: board.frame * 1.42
                height: 1
                color: Qt.rgba(0.25, 0.15, 0.05, 0.35)
                x: modelData[0] ? board.width - board.frame * 1.21 : -board.frame * 0.21
                y: modelData[1] ? board.height - board.frame / 2 : board.frame / 2
                rotation: modelData[2]
                antialiasing: true
            }
        }
    }
    // The cork.
    ShaderEffect {
        objectName: "cork"
        x: board.frame
        y: board.frame
        width: board.width - 2 * board.frame
        height: board.height - 2 * board.frame
        visible: width > 0 && height > 0
        property size size: Qt.size(width, height)
        fragmentShader: "cork.frag.qsb"
        layer.enabled: true
        Rectangle {
            anchors.fill: parent
            color: "transparent"
            border.width: 1
            border.color: Qt.rgba(0.2, 0.12, 0.05, 0.6)
        }
    }
}

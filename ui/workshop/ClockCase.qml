import QtQuick
import QtQuick.Effects

// The focus timer in the Workshop theme: the case of a 1970s bedside LED clock in
// black plastic. Rounded corners, a gloss along the top edge, a brushed silver strip
// under the display and a shadow on the desk. Only the case: the display and the keys
// are ClockFront.qml's.
// Loaded by file only while the Workshop theme is chosen.
Item {
    id: clockCase

    Rectangle {
        objectName: "clockCase"
        anchors.fill: parent
        radius: 14
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#2c2d30" }
            GradientStop { position: 0.6; color: "#1b1c1e" }
            GradientStop { position: 1.0; color: "#111214" }
        }
        border.width: 1
        border.color: "#060607"
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: "#000000"
            shadowOpacity: 0.65
            shadowBlur: 0.6
            shadowHorizontalOffset: 3
            shadowVerticalOffset: 8
            autoPaddingEnabled: true
        }
    }
    Rectangle {                         // the gloss along the top
        x: 8; y: 2
        width: clockCase.width - 16; height: 10
        radius: 5
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, 0.22) }
            GradientStop { position: 1.0; color: Qt.rgba(1, 1, 1, 0) }
        }
    }
    Rectangle {                         // the edge catching the light
        anchors.fill: parent
        anchors.margins: 1
        radius: 13
        color: "transparent"
        border.width: 1
        border.color: Qt.rgba(1, 1, 1, 0.08)
    }
}

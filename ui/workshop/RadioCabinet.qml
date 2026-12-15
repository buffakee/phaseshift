import QtQuick
import QtQuick.Effects

// The now-playing tile in the Workshop theme: the cabinet of a 1950s tabletop
// valve radio in ivory bakelite. Rounded corners, a gloss along the top, a gold trim
// line inset from the edge, and a shadow on the desk. Only the cabinet: the dial
// window, grille and knobs are RadioFront.qml's.
// Loaded by file only while the Workshop theme is chosen.
Item {
    id: cabinet

    Rectangle {
        objectName: "radioCabinet"
        anchors.fill: parent
        radius: 18
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#f3e8cf" }
            GradientStop { position: 0.55; color: "#e4d3ae" }
            GradientStop { position: 1.0; color: "#c9b58b" }
        }
        border.width: 1
        border.color: "#8d7a55"
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: "#000000"
            shadowOpacity: 0.62
            shadowBlur: 0.6
            shadowHorizontalOffset: 3
            shadowVerticalOffset: 8
            autoPaddingEnabled: true
        }
    }
    // The gloss: a soft band of light across the top of the moulding.
    Rectangle {
        x: 10; y: 3
        width: cabinet.width - 20; height: Math.min(22, cabinet.height * 0.14)
        radius: height / 2
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, 0.65) }
            GradientStop { position: 1.0; color: Qt.rgba(1, 1, 1, 0) }
        }
    }
    // The gold trim.
    Rectangle {
        anchors.fill: parent
        anchors.margins: 5
        radius: 14
        color: "transparent"
        border.width: 1.2
        border.color: "#b8913f"
    }
    // Two small rubber feet.
    Repeater {
        model: [0.16, 0.84]
        Rectangle {
            required property var modelData
            x: cabinet.width * modelData - width / 2
            y: cabinet.height - 2
            width: 22; height: 5; radius: 2
            color: "#2a2420"
        }
    }
}

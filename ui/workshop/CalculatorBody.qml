import QtQuick
import QtQuick.Effects

// The calculator tile in the Workshop theme: the case of a desk calculator lying on
// the desk. Charcoal plastic with rounded corners, a lit top edge and a shadow, and a
// strip of solar cells along the top. Only the case: the display window and the keys
// are Calculator.qml's (they change with what is typed and pressed), drawn over it.
// Loaded by file only while the Workshop theme is chosen.
Item {
    id: body

    Rectangle {
        id: shell
        objectName: "calculatorCase"
        anchors.fill: parent
        radius: 16
        antialiasing: true
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#3a3d42" }
            GradientStop { position: 0.12; color: "#2e3035" }
            GradientStop { position: 1.0; color: "#202226" }
        }
        border.width: 1
        border.color: "#141518"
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
        // The case's moulded edge: lit along the top, darker below.
        Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: parent.radius - 1
            color: "transparent"
            border.width: 1.5
            border.color: Qt.rgba(1, 1, 1, 0.10)
        }
        // A faint sheen from the desk lamp, across the upper left.
        Rectangle {
            anchors.fill: parent
            anchors.margins: 2
            radius: parent.radius - 2
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, 0.05) }
                GradientStop { position: 0.5; color: Qt.rgba(1, 1, 1, 0.0) }
            }
        }
    }

    // Solar cells in a dark window, top right.
    Rectangle {
        objectName: "calculatorSolar"
        anchors.right: parent.right
        anchors.rightMargin: 14
        y: 10
        // Narrower on a small calculator, leaving the lettering its room.
        width: Math.max(36, Math.min(96, parent.width - 2 * 14 - brand.implicitWidth - 8))
        height: 14
        radius: 2
        color: "#141416"
        border.width: 1
        border.color: Qt.rgba(1, 1, 1, 0.08)
        Row {
            anchors.fill: parent
            anchors.margins: 2
            spacing: 1
            Repeater {
                model: 4
                Rectangle {
                    width: (parent.width - 3) / 4
                    height: parent.height
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: "#4a3a3e" }
                        GradientStop { position: 1.0; color: "#2b2226" }
                    }
                }
            }
        }
    }
    // A small embossed line of lettering, top left.
    Text {
        id: brand
        objectName: "calculatorBrand"
        anchors.left: parent.left
        anchors.leftMargin: 15
        y: 11
        // Shrinks if even a short solar window leaves too little room.
        width: Math.min(implicitWidth, parent.width - 15 - 14 - 36 - 6)
        fontSizeMode: Text.HorizontalFit
        minimumPixelSize: 6
        text: "ELECTRONIC"
        color: Qt.rgba(1, 1, 1, 0.32)
        font.pixelSize: 8
        font.letterSpacing: 1.5
        font.bold: true
    }
}

import QtQuick

// A strip of embossed label tape: black plastic tape with raised white capitals,
// stuck on slightly askew. Used for the system monitor's network speeds. Loaded by file
// only in the Workshop theme; whatever uses it sets `text`, and may set a fixed `width`:
// the lettering then shrinks to fit, so a changing number never changes the tape's size
// (and never pushes anything else about).
Rectangle {
    id: tape
    property string text: ""
    implicitWidth: label.contentWidth + 16
    implicitHeight: label.implicitHeight + 8
    radius: 2
    rotation: -0.8
    antialiasing: true
    gradient: Gradient {
        GradientStop { position: 0.0; color: "#26282b" }
        GradientStop { position: 0.5; color: "#151618" }
        GradientStop { position: 1.0; color: "#0d0e0f" }
    }
    border.width: 1
    border.color: "#050505"
    Text {
        id: label
        objectName: "labelTapeText"
        anchors.centerIn: parent
        width: Math.max(0, tape.width - 12)
        horizontalAlignment: Text.AlignHCenter
        fontSizeMode: Text.HorizontalFit
        minimumPixelSize: 7
        text: tape.text.toUpperCase()
        color: "#f1f1ee"
        font.family: "monospace"
        font.pixelSize: 11
        font.bold: true
        font.letterSpacing: 1.2
        style: Text.Raised
        styleColor: Qt.rgba(0, 0, 0, 0.8)
    }
}

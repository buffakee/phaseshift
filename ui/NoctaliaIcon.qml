import QtQuick
import QtQuick.Controls.impl

// One icon, drawn the way Noctalia draws it: a character of Noctalia's own icon font
// (see NoctaliaIcons.js). `name` is Noctalia's name for the icon ("wifi",
// "nightlight-on", "shutdown"...). If Noctalia's font or icon list is not there, the
// desktop's icon theme draws `fallbackName` instead (a freedesktop icon name).
Item {
    id: icon
    property Theme theme: Theme {}
    property string name: ""
    property string fallbackName: ""
    property color color: theme.text
    property real size: 24
    // The character in Noctalia's font, or "" when the desktop's icon is used.
    readonly property string glyph: theme.iconFont !== "" ? theme.iconGlyph(name) : ""
    readonly property bool fromNoctalia: glyph !== ""
    implicitWidth: size
    implicitHeight: size

    Text {
        objectName: "noctaliaGlyph"
        anchors.centerIn: parent
        visible: icon.fromNoctalia
        text: icon.glyph
        font.family: icon.theme.iconFont
        font.pixelSize: icon.size
        color: icon.color
        renderType: Text.QtRendering
    }
    IconImage {
        objectName: "fallbackIcon"
        anchors.fill: parent
        visible: !icon.fromNoctalia
        name: icon.fromNoctalia ? "" : icon.fallbackName
        color: icon.color
    }
}

import QtQuick
import QtQuick.Controls

// Every tooltip in PhaseShift, styled with the rest of the theme:
// the theme's raised surface colour with a light accent outline, its text colour and
// the desktop's font, instead of the toolkit's grey default box.
//
// Use it as a child of what it explains, instead of the `ToolTip.text` /
// `ToolTip.visible` attached properties:
//     ThemedToolTip { theme: area.theme; visible: button.hovered; text: "Pause" }
ToolTip {
    id: tip
    objectName: "themedToolTip"
    property Theme theme: Theme {}
    delay: 500
    padding: 8
    font.family: theme.fontFamily !== "" ? theme.fontFamily : Qt.application.font.family
    font.pointSize: Math.max(7, Qt.application.font.pointSize * theme.textScale * 0.95)
    contentItem: Text {
        text: tip.text
        font: tip.font
        color: tip.theme.text
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
    }
    background: Rectangle {
        objectName: "themedToolTipBackground"
        color: tip.theme.surfaceContainerHigh
        border.width: 1
        border.color: tip.theme.tileOutline
        radius: Math.min(6, tip.theme.controlRadius)
    }
}

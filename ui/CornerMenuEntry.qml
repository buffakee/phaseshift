import QtQuick
import QtQuick.Controls

// One line of a CornerMenu.qml: Noctalia's icon and a few words, in the theme's
// colours (the accent while pointed at). Clicking it also closes the menu.
ItemDelegate {
    id: entry
    property Theme theme: Theme {}
    property string iconName: ""
    property string fallbackIcon: ""
    property string tip: ""
    width: parent ? parent.width : implicitWidth
    implicitHeight: 30
    leftPadding: 8; rightPadding: 10
    hoverEnabled: true
    readonly property color ink: !enabled ? theme.mutedText
        : hovered || visualFocus ? theme.primary : theme.text
    background: Rectangle {
        radius: entry.theme.controlRadius - 2
        color: entry.down ? entry.theme.surfaceContainerHighest
             : entry.hovered || entry.visualFocus ? entry.theme.surfaceContainerHigh : "transparent"
    }
    contentItem: Row {
        spacing: 8
        NoctaliaIcon {
            anchors.verticalCenter: parent.verticalCenter
            visible: entry.iconName !== ""
            theme: entry.theme
            size: 16
            name: entry.iconName
            fallbackName: entry.fallbackIcon
            color: entry.ink
        }
        Label {
            anchors.verticalCenter: parent.verticalCenter
            text: entry.text
            font: entry.font
            color: entry.ink
        }
    }
    ThemedToolTip { theme: entry.theme; visible: entry.hovered && entry.tip !== ""; delay: 700; text: entry.tip }
}

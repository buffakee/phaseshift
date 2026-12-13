import QtQuick
import QtQuick.Controls

// One small icon button for a tile's top-right corner that does not
// affect the content behind it. It floats over the tile and takes no room, so nothing moves when it
// appears; it shows while the tile is pointed at (`shown`), while its menu is open
// (`held`) or while it has keyboard focus. Hidden, it is only faded out, so Tab can
// still reach it. Looks like the calendar's button: a faint backing, the theme's
// highlight while pointed at, the icon in Noctalia's icon font.
// Used alone (the clipboard's clear, the to-do's clear) or by CornerMenu.qml.
AbstractButton {
    id: button
    property Theme theme: Theme {}
    property string iconName: "dots-vertical"
    property string fallbackIcon: "view-more-symbolic"
    property string tip: ""
    property bool shown: false
    property bool held: false
    readonly property bool showing: shown || held || activeFocus
    width: 24
    height: 24
    z: 5
    opacity: showing ? (enabled ? 1 : 0.4) : 0
    Behavior on opacity { NumberAnimation { duration: 120 } }
    hoverEnabled: true
    focusPolicy: Qt.TabFocus
    Accessible.name: tip
    ThemedToolTip { theme: button.theme; visible: button.hovered && button.showing && button.tip !== ""; text: button.tip }
    background: Rectangle {
        radius: button.theme.controlRadius
        color: button.down ? button.theme.surfaceContainerHighest
             : button.hovered || button.visualFocus || button.held ? button.theme.surfaceContainerHigh
             : Qt.alpha(button.theme.cardFill, 0.8)
    }
    contentItem: Item {
        NoctaliaIcon {
            anchors.centerIn: parent
            theme: button.theme
            size: 16
            name: button.iconName
            fallbackName: button.fallbackIcon
            color: button.hovered || button.held ? button.theme.primary : button.theme.text
        }
    }
}

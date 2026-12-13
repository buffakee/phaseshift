import QtQuick
import QtQuick.Controls

// A tile's menu, kept in its top-right corner: one small button
// (CornerButton.qml, three dots) that shows while the tile is pointed at and covers
// nothing else; clicking it opens the menu's lines (CornerMenuEntry.qml) in a themed
// pop-up under it, like the calendar's list of calendars. A line's click closes it.
// Place it with anchors (top-right of the tile by default).
Item {
    id: menu
    property Theme theme: Theme {}
    property bool shown: false
    property string tip: "More"
    property string iconName: "dots-vertical"
    property string fallbackIcon: "view-more-symbolic"
    property real menuWidth: 180
    default property alias entries: column.data
    readonly property alias popup: popup
    readonly property alias button: button
    readonly property bool showing: button.showing
    anchors.top: parent ? parent.top : undefined
    anchors.right: parent ? parent.right : undefined
    anchors.margins: 4
    width: button.width
    height: button.height
    z: 5

    CornerButton {
        id: button
        objectName: menu.objectName !== "" ? menu.objectName + "Button" : ""
        theme: menu.theme
        shown: menu.shown
        held: popup.visible
        tip: menu.tip
        iconName: menu.iconName
        fallbackIcon: menu.fallbackIcon
        onClicked: popup.visible ? popup.close() : popup.open()
    }
    ThemedPopup {
        id: popup
        objectName: menu.objectName !== "" ? menu.objectName + "Popup" : ""
        theme: menu.theme
        padding: 4
        width: menu.menuWidth
        x: menu.width - width
        y: menu.height + 4
        Column {
            id: column
            width: parent.width
            spacing: 1
        }
    }
    // Every line's click closes the menu too.
    Component.onCompleted: {
        for (const item of column.children)
            if (item.clicked) item.clicked.connect(popup.close);
    }
}

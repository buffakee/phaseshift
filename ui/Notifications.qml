import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// The Desktop notifications widget, last in the bottom strip: the
// notifications apps have sent while Puck runs, newest first (app icon, title, text,
// how long ago). Noctalia keeps showing its own pop-ups; this is a list to look back
// at. This session only: nothing is saved.
//   - pointing at one shows ✕ to take it off this list (Noctalia is not told)
//   - "Clear" (while pointing at the widget) empties the list
//   - the bell switches Do Not Disturb, Noctalia's own (DoNotDisturb.qml)
// The list comes from the service (`--notifications on`, notifications.rs).
Item {
    id: widget
    required property var placement
    property var bridge: null
    property var dnd: null
    property Theme theme: Theme {}
    property bool editing: false
    // An icon name or file path → an image address (shell.qml gives the desktop's
    // icon theme; tests and the default use the plain form).
    property var iconResolver: null
    function iconSource(icon) {
        if (!icon) return "";
        if (iconResolver) return iconResolver(icon);
        return icon.startsWith("/") ? "file://" + icon : icon.startsWith("file://") ? icon : "image://icon/" + icon;
    }
    // The time now, in seconds; tests replace it.
    property var clock: function() { return Date.now() / 1000; }
    property real now: clock()
    signal dragBy(real dx, real dy)
    signal resizeBy(real dw, real dh)
    signal released()
    signal removeRequested()

    readonly property var status: bridge && bridge.notifications ? bridge.notifications : ({ enabled: false, items: [] })
    readonly property var items: status.items || []
    property string problem: ""

    function ago(time) {
        const seconds = Math.max(0, now - time);
        if (seconds < 60) return "now";
        if (seconds < 3600) return Math.floor(seconds / 60) + " min";
        if (seconds < 86400) return Math.floor(seconds / 3600) + " h";
        return new Date(time * 1000).toLocaleDateString(Qt.locale(), Locale.ShortFormat);
    }
    function send(method, parameters) {
        if (!bridge || !bridge.ready) return;
        bridge.request(method, parameters, reply => {
            if (reply.ok) { widget.bridge.notifications = reply.result; widget.problem = ""; }
            else widget.problem = reply.error;
        });
    }
    function dismiss(item) { send("notifications_dismiss", { item: item.id }); }
    function clear() { send("notifications_clear", {}); }

    Timer { interval: 30000; repeat: true; running: widget.visible; onTriggered: widget.now = widget.clock() }
    HoverHandler { id: hover }

    Tile { anchors.fill: parent; theme: widget.theme }
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Math.min(widget.theme.padding, widget.height / 8)
        spacing: 4
        RowLayout {
            Layout.fillWidth: true
            spacing: 6
            // No title; the row stays for the always-shown bell.
            Item { Layout.fillWidth: true }
            Label {
                objectName: "notificationsClear"
                text: "Clear"
                visible: hover.hovered && widget.items.length > 0
                color: clearArea.containsMouse ? widget.theme.primary : widget.theme.mutedText
                MouseArea {
                    id: clearArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: widget.clear()
                }
                Accessible.role: Accessible.Button
                Accessible.name: "Clear the notifications list"
            }
            // Do Not Disturb, Noctalia's own.
            AbstractButton {
                id: bell
                objectName: "notificationsDnd"
                visible: widget.dnd !== null
                enabled: widget.dnd !== null && widget.dnd.available
                implicitWidth: 26; implicitHeight: 26
                hoverEnabled: true
                readonly property bool quiet: widget.dnd !== null && widget.dnd.on
                Accessible.name: quiet ? "Do Not Disturb is on; turn it off" : "Turn on Do Not Disturb"
                ThemedToolTip {
                    theme: widget.theme
                    visible: parent.hovered
                    text: !parent.enabled ? "Do Not Disturb: unavailable (it is Noctalia's setting)"
                        : parent.quiet ? "Do Not Disturb: on (Noctalia shows no pop-ups)" : "Do Not Disturb: off"
                }
                onClicked: widget.dnd.set(!quiet)
                opacity: enabled ? 1 : 0.5
                background: Rectangle {
                    radius: widget.theme.controlRadius
                    color: bell.quiet ? widget.theme.primary : bell.hovered ? widget.theme.surfaceContainerHigh : "transparent"
                }
                contentItem: Item {
                    NoctaliaIcon {
                        anchors.centerIn: parent
                        theme: widget.theme
                        size: 16
                        name: bell.quiet ? "bell-off" : "bell"
                        fallbackName: bell.quiet ? "notifications-disabled" : "preferences-system-notifications"
                        color: bell.quiet ? widget.theme.primaryText : widget.theme.text
                    }
                }
            }
        }
        ListView {
            id: list
            objectName: "notificationsList"
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 2
            model: widget.items
            boundsBehavior: Flickable.StopAtBounds
            delegate: Item {
                id: row
                required property var modelData
                objectName: "notificationRow"
                width: ListView.view.width
                height: Math.max(34, texts.implicitHeight + 6)
                HoverHandler { id: rowHover }
                Rectangle {
                    anchors.fill: parent
                    radius: widget.theme.controlRadius
                    color: rowHover.hovered ? widget.theme.innerFill : "transparent"
                }
                Image {
                    id: icon
                    anchors.left: parent.left
                    anchors.leftMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    width: 22; height: 22
                    sourceSize: Qt.size(44, 44)
                    fillMode: Image.PreserveAspectFit
                    source: widget.iconSource(row.modelData.icon)
                    visible: status === Image.Ready
                    asynchronous: true
                }
                // No icon: the app's initial in a circle.
                Rectangle {
                    anchors.centerIn: icon
                    visible: !icon.visible
                    width: 22; height: 22; radius: 11
                    color: widget.theme.surfaceContainerHigh
                    Label {
                        anchors.centerIn: parent
                        text: (row.modelData.app || "?").charAt(0).toUpperCase()
                        color: widget.theme.text
                        font.bold: true
                    }
                }
                ColumnLayout {
                    id: texts
                    anchors.left: icon.right
                    anchors.leftMargin: 8
                    anchors.right: when.left
                    anchors.rightMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 0
                    Label {
                        objectName: "notificationSummary"
                        Layout.fillWidth: true
                        text: row.modelData.summary || row.modelData.app
                        font.bold: true
                        elide: Text.ElideRight
                        color: row.modelData.urgency === 2 ? widget.theme.error : widget.theme.text
                    }
                    Label {
                        objectName: "notificationBody"
                        Layout.fillWidth: true
                        visible: text !== ""
                        text: row.modelData.body
                        elide: Text.ElideRight
                        maximumLineCount: 1
                        color: widget.theme.mutedText
                    }
                }
                Label {
                    id: when
                    objectName: "notificationTime"
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    anchors.top: parent.top
                    anchors.topMargin: 3
                    text: rowHover.hovered ? "✕" : widget.ago(row.modelData.time)
                    color: rowHover.hovered && dismissArea.containsMouse ? widget.theme.error : widget.theme.mutedText
                    font.pointSize: widget.theme.detailScale > 0 ? Qt.application.font.pointSize * widget.theme.detailScale : Qt.application.font.pointSize
                    MouseArea {
                        id: dismissArea
                        anchors.fill: parent
                        anchors.margins: -4
                        hoverEnabled: true
                        enabled: rowHover.hovered
                        cursorShape: Qt.PointingHandCursor
                        onClicked: widget.dismiss(row.modelData)
                    }
                    Accessible.role: Accessible.Button
                    Accessible.name: "Remove from the list: " + row.modelData.summary
                }
                ThemedToolTip { theme: widget.theme; visible: rowHover.hovered && row.modelData.body.length > 40; delay: 700; text: row.modelData.app + "\n" + row.modelData.body }
            }
            Label {
                objectName: "notificationsEmpty"
                anchors.centerIn: parent
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                visible: list.count === 0
                text: !widget.status.enabled ? (widget.status.problem || "Notifications are off in this Puck service.")
                    : widget.status.problem ? widget.status.problem
                    : "No notifications yet."
                color: widget.theme.mutedText
            }
        }
        Label {
            Layout.fillWidth: true
            visible: text !== ""
            text: widget.problem
            wrapMode: Text.Wrap
            color: widget.theme.error
        }
    }
    WidgetChrome {
        editing: widget.editing
        theme: widget.theme
        name: "notifications"
        onDragBy: (dx, dy) => widget.dragBy(dx, dy)
        onResizeBy: (dw, dh) => widget.resizeBy(dw, dh)
        onReleased: widget.released()
        onRemoveRequested: widget.removeRequested()
    }
}

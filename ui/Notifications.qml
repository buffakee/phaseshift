import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "workshop/Metrics.js" as Metrics

// The Desktop notifications widget, last in the bottom strip: the
// notifications apps have sent while Puck runs, newest first (app icon, title, text,
// how long ago). Noctalia keeps showing its own pop-ups; this is a list to look back
// at. This session only: nothing is saved.
//   - pointing at one shows ✕ to take it off this list (Noctalia is not told)
//   - "Clear" (while pointing at the widget) empties the list
//   - the bell switches Do Not Disturb, Noctalia's own (DoNotDisturb.qml)
// The list comes from the service (`--notifications on`, notifications.rs).
//
// In the Workshop theme it is a wooden desk in-tray (ui/workshop/InTray.qml)
// with the notifications as letters in two columns (ui/workshop/LetterGrid.qml): each
// the front of an envelope, stamped and postmarked. Both load by file only in that
// theme. Same notifications, same actions.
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

    // The Workshop in-tray and the ink on its envelopes.
    readonly property bool onDesk: theme.workshop
    readonly property color ink: onDesk ? "#2b2418" : theme.text
    readonly property color mutedInk: onDesk ? "#6f6556" : theme.mutedText
    // Writing on the tray's wood, not on an envelope.
    readonly property color woodInk: onDesk ? "#fbecd2" : theme.mutedText
    // The same small tilt for a notification every time it is drawn.
    function tiltOf(id) {
        const text = String(id);
        let n = 7;
        for (let i = 0; i < text.length; i++) n = (n * 31 + text.charCodeAt(i)) % 9973;
        return ((n % 7) - 3) * 0.3;
    }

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

    Tile {
        anchors.fill: parent
        theme: widget.theme
        workshopFaceSource: Qt.resolvedUrl("workshop/InTray.qml")
    }
    ColumnLayout {
        id: column
        anchors.fill: parent
        anchors.margins: widget.onDesk ? Metrics.inTray.wall + 4 : Math.min(widget.theme.padding, widget.height / 8)
        anchors.topMargin: widget.onDesk ? Metrics.inTray.wall + 2 : anchors.margins
        anchors.bottomMargin: widget.onDesk ? Metrics.inTray.lip + 4 : anchors.margins
        spacing: 4
        // The room for the Clear-and-bell row (`header`, below). In Workshop it takes no room: the row lies over the letters' top right
        // corner and shows only while pointing at the tray, like the letters' ✕.
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: header.implicitHeight
            visible: !widget.onDesk
        }
        // Workshop: the letters, two columns of envelopes, instead of the list.
        Loader {
            id: letters
            objectName: "workshopLetters"
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: widget.onDesk
            active: widget.onDesk
            source: widget.onDesk ? Qt.resolvedUrl("workshop/LetterGrid.qml") : ""
            onLoaded: item.widget = widget
        }
        ListView {
            id: list
            objectName: "notificationsList"
            visible: !widget.onDesk
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: widget.onDesk ? 5 : 2
            model: widget.onDesk ? [] : widget.items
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
                    anchors.leftMargin: widget.onDesk ? 7 : 4
                    anchors.verticalCenter: parent.verticalCenter
                    width: widget.onDesk ? 18 : 22; height: width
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
                    color: widget.onDesk ? "#e4d6b4" : widget.theme.surfaceContainerHigh
                    Label {
                        anchors.centerIn: parent
                        text: (row.modelData.app || "?").charAt(0).toUpperCase()
                        color: widget.ink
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
                        color: row.modelData.urgency === 2 ? (widget.onDesk ? "#a8291d" : widget.theme.error) : widget.ink
                    }
                    Label {
                        objectName: "notificationBody"
                        Layout.fillWidth: true
                        visible: text !== ""
                        text: row.modelData.body
                        elide: Text.ElideRight
                        maximumLineCount: 1
                        color: widget.mutedInk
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
                    color: rowHover.hovered && dismissArea.containsMouse ? widget.theme.error : widget.mutedInk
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
                color: widget.woodInk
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
    RowLayout {
        id: header
        objectName: "notificationsHeader"
        anchors.top: column.top
        anchors.left: column.left
        anchors.right: column.right
        anchors.topMargin: widget.onDesk ? 2 : 0
        anchors.rightMargin: widget.onDesk ? 2 : 0
        z: 1
        spacing: 6
        opacity: !widget.onDesk || hover.hovered ? 1 : 0
        visible: opacity > 0
        Behavior on opacity { enabled: widget.onDesk; NumberAnimation { duration: 120 } }
        // No title; the row stays for the bell (always shown, except
        // in Workshop, where the control panel's lamp shows Do Not Disturb too).
        Item { Layout.fillWidth: true }
        Label {
            objectName: "notificationsClear"
            text: "Clear"
            visible: hover.hovered && widget.items.length > 0
            // Workshop: a dark tab, readable over the letters.
            leftPadding: widget.onDesk ? 6 : 0
            rightPadding: leftPadding
            topPadding: widget.onDesk ? 3 : 0
            bottomPadding: topPadding
            background: Rectangle {
                visible: widget.onDesk
                radius: 4
                color: "#4a3f30"
            }
            color: clearArea.containsMouse ? (widget.onDesk ? "#ffffff" : widget.theme.primary) : widget.woodInk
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
                color: bell.quiet ? widget.theme.primary
                    : widget.onDesk ? (bell.hovered ? "#5e5140" : "#4a3f30")
                    : bell.hovered ? widget.theme.surfaceContainerHigh : "transparent"
            }
            contentItem: Item {
                NoctaliaIcon {
                    anchors.centerIn: parent
                    theme: widget.theme
                    size: 16
                    name: bell.quiet ? "bell-off" : "bell"
                    fallbackName: bell.quiet ? "notifications-disabled" : "preferences-system-notifications"
                    color: bell.quiet ? widget.theme.primaryText : widget.onDesk ? widget.woodInk : widget.theme.text
                }
            }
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

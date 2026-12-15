import QtQuick
import QtQuick.Controls
import QtQuick.Shapes
import ".."

// The in-tray's letters in the Workshop theme: each notification the front of an
// envelope, in two columns, at an envelope's own proportions (about 3 : 2, as a C6 or DL
// envelope). On each envelope:
//   - the stamp, top right, perforated, with the app's icon on it (or its initial);
//   - a postmark cancelling it, the time ("5 min") in its ring, wavy lines to its left;
//   - the sender (the app's name) small, top left, as a return address;
//   - the summary written large where the address goes, and the body under it in
//     smaller hand, as many lines as fit; an urgent one comes by airmail (red and blue
//     edge, the summary in red).
// Pointing at a letter shows ✕ on its corner to take it out of the tray; the full text
// is in its tooltip. Notifications.qml loads this by file only in Workshop and
// sets `widget` (itself): the items, icons, times, tilts and dismiss come from it.
Item {
    id: grid
    property var widget: null
    readonly property var items: widget ? widget.items : []
    // Two columns where a letter can still be read (at least 70 wide); one otherwise.
    readonly property real gap: 8
    readonly property int columns: width >= 2 * 70 + gap ? 2 : 1
    readonly property real letterWidth: Math.floor((width - (columns - 1) * gap) / columns)
    readonly property real letterHeight: Math.round(Math.max(52, letterWidth / 1.48))
    readonly property color ink: "#2b2418"
    readonly property color muted: "#6f6556"

    GridView {
        id: view
        objectName: "letterGrid"
        anchors.fill: parent
        clip: true
        cellWidth: grid.letterWidth + grid.gap
        cellHeight: grid.letterHeight + grid.gap
        // A little room so the right column's letters keep their whole width.
        rightMargin: -grid.gap
        boundsBehavior: Flickable.StopAtBounds
        model: grid.items
        delegate: Item {
            id: cell
            required property var modelData
            width: view.cellWidth
            height: view.cellHeight
            Letter {
                note: cell.modelData
                width: grid.letterWidth
                height: grid.letterHeight
            }
        }
    }
    Label {
        objectName: "notificationsEmpty"
        anchors.centerIn: parent
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        visible: view.count === 0
        text: !grid.widget ? "" : !grid.widget.status.enabled ? (grid.widget.status.problem || "Notifications are off in this Puck service.")
            : grid.widget.status.problem ? grid.widget.status.problem
            : "No notifications yet."
        color: grid.widget ? grid.widget.woodInk : "#fbecd2"
    }

    component Letter: Item {
        id: letter
        property var note: ({})
        objectName: "notificationLetter"
        readonly property bool airmail: note.urgency === 2
        readonly property real w: width
        readonly property real h: height
        readonly property real stampW: Math.round(Math.max(16, Math.min(30, w * 0.2)))
        readonly property real stampH: Math.round(stampW * 1.18)
        readonly property real px: Math.max(8, Math.min(13, w * 0.095))     // the summary's size
        rotation: grid.widget ? grid.widget.tiltOf(note.id) : 0
        antialiasing: true
        HoverHandler { id: hover }
        ThemedToolTip {
            theme: grid.widget ? grid.widget.theme : null
            visible: hover.hovered && grid.widget !== null
            delay: 700
            text: (letter.note.app || "") + "\n" + (letter.note.summary || "") + (letter.note.body ? "\n" + letter.note.body : "")
        }
        Accessible.role: Accessible.StaticText
        Accessible.name: (note.app || "") + ": " + (note.summary || "") + (note.body ? ", " + note.body : "")

        // The envelope: its shadow, the paper, and the back flap's edge seen through it.
        Rectangle {
            x: 1.5; y: 2.5; width: parent.width; height: parent.height; radius: 2
            color: Qt.rgba(0, 0, 0, 0.35)
        }
        Rectangle {
            objectName: "envelopePaper"
            anchors.fill: parent
            radius: 2
            gradient: Gradient {
                GradientStop { position: 0.0; color: "#fcf9f0" }
                GradientStop { position: 1.0; color: "#efe7d4" }
            }
            border.width: 0.6
            border.color: Qt.rgba(0.35, 0.28, 0.18, 0.5)
        }
        Shape {                          // the flap inside, a faint shadow of a V
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: Qt.rgba(0.45, 0.36, 0.22, 0.1)
                strokeWidth: 1
                fillColor: "transparent"
                startX: 2; startY: 2
                PathLine { x: letter.w / 2; y: letter.h * 0.55 }
                PathLine { x: letter.w - 2; y: 2 }
            }
        }
        // Airmail: red and blue slashes all round the edge.
        Item {
            objectName: "letterAirmail"
            visible: letter.airmail
            anchors.fill: parent
            anchors.margins: 1
            clip: true
            Repeater {
                model: letter.airmail ? Math.ceil(letter.w / 8) + 1 : 0
                Item {
                    required property int index
                    x: index * 8 - 2; width: 5; height: parent.height
                    Rectangle { y: 0; width: 5; height: 3; color: index % 2 ? "#2f5ea8" : "#c8372b"; rotation: -30 }
                    Rectangle { y: parent.height - 3; width: 5; height: 3; color: index % 2 ? "#c8372b" : "#2f5ea8"; rotation: -30 }
                }
            }
            Repeater {
                model: letter.airmail ? Math.ceil(letter.h / 8) + 1 : 0
                Item {
                    required property int index
                    y: index * 8 - 2; height: 5; width: parent.width
                    Rectangle { x: 0; width: 3; height: 5; color: index % 2 ? "#c8372b" : "#2f5ea8"; rotation: -30 }
                    Rectangle { x: parent.width - 3; width: 3; height: 5; color: index % 2 ? "#2f5ea8" : "#c8372b"; rotation: -30 }
                }
            }
        }
        // The stamp: white paper with a perforated edge, the app's icon on it.
        Item {
            id: stamp
            objectName: "notificationStamp"
            x: letter.w - width - Math.max(4, letter.w * 0.05)
            y: Math.max(4, letter.h * 0.07)
            width: letter.stampW; height: letter.stampH
            rotation: 2
            Rectangle {
                anchors.fill: parent
                color: "#fffdf7"
                border.width: 0.6
                border.color: "#b9a98a"
            }
            // Perforations: bites out of the edge, in the envelope's colour.
            Repeater {
                model: Math.max(0, Math.floor(stamp.width / 4))
                Item {
                    required property int index
                    Rectangle { x: 2 + index * 4 - 1; y: -1; width: 2; height: 2; radius: 1; color: "#f6f0e2" }
                    Rectangle { x: 2 + index * 4 - 1; y: stamp.height - 1; width: 2; height: 2; radius: 1; color: "#f3ecdc" }
                }
            }
            Repeater {
                model: Math.max(0, Math.floor(stamp.height / 4))
                Item {
                    required property int index
                    Rectangle { x: -1; y: 2 + index * 4 - 1; width: 2; height: 2; radius: 1; color: "#f6f0e2" }
                    Rectangle { x: stamp.width - 1; y: 2 + index * 4 - 1; width: 2; height: 2; radius: 1; color: "#f3ecdc" }
                }
            }
            Rectangle {                  // the printed frame
                anchors.fill: parent
                anchors.margins: 2.5
                color: letter.airmail ? "#f6e4df" : "#e9f0f3"
                border.width: 0.6
                border.color: Qt.rgba(0.3, 0.25, 0.2, 0.35)
            }
            Image {
                id: stampIcon
                anchors.centerIn: parent
                width: Math.round(stamp.width * 0.62); height: width
                sourceSize: Qt.size(48, 48)
                fillMode: Image.PreserveAspectFit
                source: grid.widget ? grid.widget.iconSource(letter.note.icon) : ""
                visible: status === Image.Ready
                asynchronous: true
            }
            Text {
                anchors.centerIn: parent
                visible: !stampIcon.visible
                text: (letter.note.app || "?").charAt(0).toUpperCase()
                color: letter.airmail ? "#a8291d" : "#2f4f6a"
                font.pixelSize: Math.round(stamp.width * 0.5)
                font.bold: true
                font.family: "serif"
            }
        }
        // The postmark: a ring with the time in it over the stamp's corner, and wavy
        // cancellation lines running left from it.
        Item {
            id: postmark
            objectName: "letterPostmark"
            readonly property real d: Math.round(letter.stampW * 1.1)
            x: stamp.x - d * 0.55
            y: stamp.y + stamp.height * 0.35
            width: d; height: d
            rotation: -12
            opacity: 0.62
            Rectangle {
                anchors.fill: parent
                radius: width / 2
                color: "transparent"
                border.width: 1
                border.color: "#3a3550"
            }
            Rectangle {
                anchors.centerIn: parent
                width: parent.width * 0.72; height: width; radius: width / 2
                color: "transparent"
                border.width: 0.6
                border.color: "#3a3550"
            }
            Text {
                objectName: "notificationTime"
                anchors.centerIn: parent
                width: parent.width * 0.7
                horizontalAlignment: Text.AlignHCenter
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: 5
                text: grid.widget ? grid.widget.ago(letter.note.time) : ""
                color: "#2c2840"
                font.pixelSize: Math.max(6, postmark.d * 0.26)
                font.bold: true
            }
        }
        Shape {
            id: cancel
            objectName: "letterCancellation"
            x: postmark.x - width + 3
            y: postmark.y + postmark.height * 0.2
            width: Math.min(letter.w * 0.32, postmark.d * 1.4); height: postmark.d * 0.6
            opacity: 0.45
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: "#3a3550"; strokeWidth: 0.9; fillColor: "transparent"
                startX: 0; startY: 2
                PathCubic { x: cancel.width; y: 2; control1X: cancel.width * 0.33; control1Y: -2; control2X: cancel.width * 0.66; control2Y: 6 }
            }
            ShapePath {
                strokeColor: "#3a3550"; strokeWidth: 0.9; fillColor: "transparent"
                startX: 0; startY: 6
                PathCubic { x: cancel.width; y: 6; control1X: cancel.width * 0.33; control1Y: 2; control2X: cancel.width * 0.66; control2Y: 10 }
            }
            ShapePath {
                strokeColor: "#3a3550"; strokeWidth: 0.9; fillColor: "transparent"
                startX: 0; startY: 10
                PathCubic { x: cancel.width; y: 10; control1X: cancel.width * 0.33; control1Y: 6; control2X: cancel.width * 0.66; control2Y: 14 }
            }
        }
        // The return address: the app, small, top left.
        Text {
            objectName: "letterSender"
            x: Math.max(5, letter.w * 0.06)
            y: Math.max(4, letter.h * 0.07)
            width: stamp.x - x - letter.stampW * 0.7
            text: letter.note.app || ""
            color: grid.muted
            font.pixelSize: Math.max(7, letter.px * 0.72)
            font.letterSpacing: 0.4
            elide: Text.ElideRight
        }
        // The address: the summary, then the body, written in the middle, a little left.
        Column {
            id: address
            x: Math.max(6, letter.w * 0.12)
            y: Math.max(stamp.y + stamp.height + 2, letter.h * 0.42)
            width: letter.w - x - Math.max(5, letter.w * 0.06)
            spacing: 1
            Text {
                id: summary
                objectName: "notificationSummary"
                width: parent.width
                text: letter.note.summary || letter.note.app || ""
                color: letter.airmail ? "#a8291d" : grid.ink
                font.pixelSize: letter.px
                font.bold: true
                elide: Text.ElideRight
                wrapMode: Text.Wrap
                maximumLineCount: letter.h - address.y > letter.px * 3.2 ? 2 : 1
            }
            Text {
                objectName: "notificationBody"
                width: parent.width
                // Only the lines that fit on the envelope under the summary.
                readonly property real room: letter.h - address.y - summary.height - 4
                readonly property int fits: Math.floor(room / Math.ceil(font.pixelSize * 1.25))
                visible: text !== "" && fits >= 1
                text: letter.note.body || ""
                color: grid.muted
                font.pixelSize: Math.max(7, letter.px * 0.82)
                elide: Text.ElideRight
                wrapMode: Text.Wrap
                maximumLineCount: Math.max(1, fits)
            }
        }
        // Take it out of the tray: ✕ on its corner while pointed at.
        Rectangle {
            objectName: "letterDismiss"
            visible: hover.hovered
            x: -5; y: -5
            width: 16; height: 16; radius: 8
            color: dismissArea.containsMouse ? "#a8291d" : "#4a3f30"
            border.width: 1
            border.color: "#fbf8ef"
            Text { anchors.centerIn: parent; text: "✕"; color: "#fbf8ef"; font.pixelSize: 9; font.bold: true }
            MouseArea {
                id: dismissArea
                anchors.fill: parent
                anchors.margins: -3
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: if (grid.widget) grid.widget.dismiss(letter.note)
            }
            Accessible.role: Accessible.Button
            Accessible.name: "Remove from the list: " + (letter.note.summary || "")
        }
    }
}

import QtQuick
import QtQuick.Effects
import "Metrics.js" as Metrics

// The calendar in the Workshop theme: a page-a-day desk calendar pad. A stack of
// cream pages (their edges show along the bottom), a red band printed across the top,
// two wire binding rings through punched holes, a faint fold line under the band and a
// rule between the day and the events. Only the pad: the month, the big day number and
// the events are CalendarWidget.qml's, written on it.
// Loaded by file only while the Workshop theme is chosen.
Item {
    id: pad
    readonly property real band: Metrics.calendar.band

    // The pages underneath: a little lower and darker each.
    Repeater {
        model: 3
        Rectangle {
            required property int index
            x: 1 + index * 0.5; width: pad.width - 2 - index
            y: 2 + (3 - index) * 2; height: pad.height
            radius: 3
            color: Qt.darker("#efe8d6", 1.0 + (3 - index) * 0.05)
            border.width: 0.6
            border.color: Qt.rgba(0, 0, 0, 0.25)
        }
    }
    Rectangle {
        id: page
        objectName: "calendarPage"
        anchors.fill: parent
        radius: 3
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#fdfaf1" }
            GradientStop { position: 1.0; color: "#f1eadb" }
        }
        border.width: 0.6
        border.color: Qt.rgba(0, 0, 0, 0.25)
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: "#000000"
            shadowOpacity: 0.55
            shadowBlur: 0.55
            shadowHorizontalOffset: 2
            shadowVerticalOffset: 8
            autoPaddingEnabled: true
        }
    }
    // The red band, with a faint fold line under it.
    Rectangle {
        objectName: "calendarBand"
        x: 0; y: 0; width: pad.width; height: pad.band
        radius: 3
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#c9372c" }
            GradientStop { position: 1.0; color: "#a32519" }
        }
        Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 3; color: "#a32519" }
    }
    Rectangle { y: pad.band; width: pad.width; height: 1; color: Qt.rgba(0, 0, 0, 0.18) }
    Rectangle { y: pad.band + 1; width: pad.width; height: 1; color: Qt.rgba(1, 1, 1, 0.6) }
    // The rule between the day and the events.
    Rectangle {
        x: pad.width * Metrics.calendar.dayShare
        y: pad.band + 10
        width: 1
        height: pad.height - pad.band - 20
        color: Qt.rgba(0.69, 0.19, 0.16, 0.35)
    }
    // The binding: a punched hole in the band and a wire ring through it, twice.
    Repeater {
        model: [0.28, 0.72]
        Item {
            required property var modelData
            x: pad.width * modelData - width / 2
            y: -7
            width: 12; height: 20
            Rectangle {                     // the hole
                anchors.horizontalCenter: parent.horizontalCenter
                y: 12; width: 7; height: 5; radius: 2.5
                color: "#3b1410"
            }
            Rectangle {                     // the ring
                anchors.horizontalCenter: parent.horizontalCenter
                y: 0; width: 6; height: 16; radius: 3
                color: "transparent"
                border.width: 2
                border.color: "#2a2b2d"
                Rectangle {                 // its shine
                    x: 1; y: 2; width: 1.2; height: 6; radius: 0.6
                    color: Qt.rgba(1, 1, 1, 0.6)
                }
            }
        }
    }
}

import QtQuick
import QtQuick.Effects
import "Metrics.js" as Metrics

// The to-do list in the Workshop theme: a pad of cheap scratch paper. A gummed
// strip binds the top; under the top sheet, the edges of a few more show. The margin is
// ruled in red; the blue rules are drawn by PadRules.qml, spaced to the list's lines.
// Only the paper: the boxes, ticks and writing are TodoList.qml's (with PenMark.qml).
// Loaded by file only while the Workshop theme is chosen.
Item {
    id: pad

    // The sheets under the top one, a little askew.
    Repeater {
        model: [[3, 4, 0.9], [1.5, 2, -0.5]]
        Rectangle {
            required property var modelData
            x: modelData[0]; y: modelData[1] + 4
            width: pad.width - 2; height: pad.height - 4
            rotation: modelData[2]
            antialiasing: true
            color: "#e9e4d3"
            border.width: 1
            border.color: Qt.rgba(0.35, 0.3, 0.2, 0.25)
        }
    }
    // The top sheet, with its shadow on the desk.
    Rectangle {
        id: sheet
        objectName: "scratchPaper"
        anchors.fill: parent
        anchors.rightMargin: 2
        anchors.bottomMargin: 2
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#fbf8ee" }
            GradientStop { position: 1.0; color: "#f2edde" }
        }
        border.width: 1
        border.color: Qt.rgba(0.35, 0.3, 0.2, 0.22)
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: "#000000"
            shadowOpacity: 0.45
            shadowBlur: 0.5
            shadowHorizontalOffset: 2
            shadowVerticalOffset: 5
            autoPaddingEnabled: true
        }
    }
    // The red margin line.
    Rectangle {
        objectName: "scratchMargin"
        x: Metrics.scratchPad.margin
        y: Metrics.scratchPad.gum
        width: 1.2
        height: sheet.height - Metrics.scratchPad.gum
        color: Qt.rgba(0.85, 0.25, 0.25, 0.55)
    }
    // The gummed strip binding the pad, with the sheets' edges caught in it.
    Rectangle {
        objectName: "scratchGum"
        x: -1; y: -2
        width: sheet.width + 2
        height: Metrics.scratchPad.gum + 2
        radius: 1.5
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#8b2f26" }
            GradientStop { position: 0.6; color: "#6f231c" }
            GradientStop { position: 1.0; color: "#541a15" }
        }
        Rectangle {                      // its glossy top
            x: 2; y: 1; width: parent.width - 4; height: 3; radius: 1.5
            color: Qt.rgba(1, 1, 1, 0.18)
        }
        Rectangle {                      // the paper's edge just under it
            anchors.top: parent.bottom
            width: parent.width; height: 2
            color: Qt.rgba(0.3, 0.1, 0.05, 0.18)
        }
    }
}

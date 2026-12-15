import QtQuick
import QtQuick.Shapes
import QtQuick.Effects
import "Metrics.js" as Metrics

// The clipboard tile in the Workshop theme: a hardboard clipboard on the desk, a
// sheet of paper held by a steel clip at the top, a second sheet peeking out under it.
// Only the board, paper and clip: the history's rows are ClipboardHistory.qml's,
// written on the paper. Lit from the upper left, like the desk.
//
// Layers, bottom to top: the board's shadow on the desk, the board (rounded hardboard
// with a lit top edge), the sheet underneath, the top sheet, the clip's shadow on the
// paper, the clip (a pressed-steel plate with two rivets and a wire handle).
Item {
    id: board
    readonly property real e: Metrics.clipboard.edge
    readonly property real paperTop: Metrics.clipboard.paperTop
    readonly property real clipW: Math.min(180, width * 0.62)
    readonly property real clipX: (width - clipW) / 2

    // The board, with its shadow on the desk.
    Rectangle {
        id: hardboard
        objectName: "clipboardHardboard"
        anchors.fill: parent
        radius: 14
        antialiasing: true
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#c49a69" }
            GradientStop { position: 0.5; color: "#b58a59" }
            GradientStop { position: 1.0; color: "#9f764a" }
        }
        border.width: 1
        border.color: "#7a5733"
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: "#000000"
            shadowOpacity: 0.55
            shadowBlur: 0.6
            shadowHorizontalOffset: 3
            shadowVerticalOffset: 7
            autoPaddingEnabled: true
        }
        // The pressed board's fine speckle and a broad sheen from the lamp.
        Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: parent.radius - 1
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, 0.10) }
                GradientStop { position: 0.35; color: Qt.rgba(1, 1, 1, 0.0) }
                GradientStop { position: 1.0; color: Qt.rgba(0, 0, 0, 0.06) }
            }
        }
        // A lit top edge and a darker bottom edge: the board's thickness.
        Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: parent.radius - 1
            color: "transparent"
            border.width: 1.5
            border.color: Qt.rgba(1, 0.95, 0.85, 0.28)
        }
    }

    // The sheet underneath, slightly askew.
    Rectangle {
        x: board.e + 3
        y: board.paperTop + 4
        width: board.width - 2 * board.e - 4
        height: board.height - board.paperTop - board.e - 2
        rotation: 0.9
        antialiasing: true
        color: "#ece6d8"
        border.width: 1
        border.color: Qt.rgba(0, 0, 0, 0.08)
    }
    // The top sheet.
    Rectangle {
        objectName: "clipboardPaper"
        x: board.e
        y: board.paperTop
        width: board.width - 2 * board.e
        height: board.height - board.paperTop - board.e
        antialiasing: true
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#f6f3ea" }
            GradientStop { position: 1.0; color: "#fbf9f3" }
        }
        border.width: 1
        border.color: Qt.rgba(0, 0, 0, 0.10)
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: "#000000"
            shadowOpacity: 0.28
            shadowBlur: 0.25
            shadowVerticalOffset: 2
            autoPaddingEnabled: true
        }
    }

    // The clip: a pressed-steel plate, its shadow falling on the paper below it. (Not
    // called `clip`: every item has a `clip` property, which would hide the name.)
    Item {
        id: plate
        objectName: "clipboardClip"
        x: board.clipX
        y: 0
        width: board.clipW
        height: Metrics.clipboard.clipBottom
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: "#000000"
            shadowOpacity: 0.5
            shadowBlur: 0.45
            shadowHorizontalOffset: 2
            shadowVerticalOffset: 4
            autoPaddingEnabled: true
        }
        readonly property real w: width
        readonly property real plateTop: 14
        readonly property real plateBottom: height - 6
        // The wire handle above the plate.
        Shape {
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                fillColor: "transparent"
                strokeWidth: 4
                capStyle: ShapePath.RoundCap
                strokeColor: "#8d949c"
                startX: plate.w * 0.26; startY: plate.plateTop + 6
                PathCubic { x: plate.w * 0.74; y: plate.plateTop + 6
                            control1X: plate.w * 0.26; control1Y: -6; control2X: plate.w * 0.74; control2Y: -6 }
            }
            ShapePath {
                fillColor: "transparent"
                strokeWidth: 1.5
                capStyle: ShapePath.RoundCap
                strokeColor: Qt.rgba(1, 1, 1, 0.75)
                startX: plate.w * 0.28; startY: plate.plateTop + 3
                PathCubic { x: plate.w * 0.72; y: plate.plateTop + 3
                            control1X: plate.w * 0.28; control1Y: -7; control2X: plate.w * 0.72; control2Y: -7 }
            }
            // The plate: wider at the bottom, its lower edge rolled.
            ShapePath {
                strokeWidth: 1
                strokeColor: "#5d646c"
                fillGradient: LinearGradient {
                    x1: 0; y1: plate.plateTop; x2: 0; y2: plate.plateBottom
                    GradientStop { position: 0.0; color: "#e9edf1" }
                    GradientStop { position: 0.28; color: "#b7bec6" }
                    GradientStop { position: 0.55; color: "#d7dce1" }
                    GradientStop { position: 0.82; color: "#9aa2ab" }
                    GradientStop { position: 1.0; color: "#6f7780" }
                }
                startX: plate.w * 0.12; startY: plate.plateTop
                PathLine { x: plate.w * 0.88; y: plate.plateTop }
                PathQuad { x: plate.w * 0.94; y: plate.plateTop + 6; controlX: plate.w * 0.93; controlY: plate.plateTop }
                PathLine { x: plate.w; y: plate.plateBottom - 6 }
                PathQuad { x: plate.w - 6; y: plate.plateBottom; controlX: plate.w; controlY: plate.plateBottom }
                PathLine { x: 6; y: plate.plateBottom }
                PathQuad { x: 0; y: plate.plateBottom - 6; controlX: 0; controlY: plate.plateBottom }
                PathLine { x: plate.w * 0.06; y: plate.plateTop + 6 }
                PathQuad { x: plate.w * 0.12; y: plate.plateTop; controlX: plate.w * 0.07; controlY: plate.plateTop }
            }
            // A bright line along the top, where the steel is bent.
            ShapePath {
                fillColor: "transparent"
                strokeWidth: 1
                strokeColor: Qt.rgba(1, 1, 1, 0.8)
                startX: plate.w * 0.13; startY: plate.plateTop + 1.5
                PathLine { x: plate.w * 0.87; y: plate.plateTop + 1.5 }
            }
        }
        // Two rivets.
        Repeater {
            model: [0.2, 0.8]
            Rectangle {
                required property real modelData
                width: 9; height: 9; radius: 4.5
                x: plate.w * modelData - width / 2
                y: plate.plateBottom - 15
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "#f4f6f8" }
                    GradientStop { position: 1.0; color: "#6c737b" }
                }
                border.width: 0.8
                border.color: "#4c535a"
            }
        }
    }
}

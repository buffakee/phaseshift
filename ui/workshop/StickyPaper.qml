import QtQuick
import QtQuick.Shapes
import QtQuick.Effects

// A sticky note's paper in the Workshop theme: a square of coloured paper stuck to
// the desk along its top edge, its bottom-right corner curling up off the desk. Drawn,
// not a picture, so it is sharp at any size. Only the paper: the note's text and menu
// are NoteCard.qml's, laid over it. Lit from the upper left, like the desk.
//
// Layers, bottom to top: the shadow on the desk (none at the glued top, growing toward
// the bottom, biggest under the lifted corner), the paper, a faint glue strip at the
// top, light and shade where the paper bows off the desk, the curled corner showing the
// paper's underside, and tape when pinned.
Item {
    id: sticky
    // Which colour of pad (cycles through `pads`).
    property int index: 0
    // Pinned notes are held down with a strip of tape.
    property bool pinned: false
    // The pointer is over the note: it lifts a little off the desk.
    property bool lifted: false

    // Classic pad colours; the ink on them is NoteCard's `ink`.
    readonly property var pads: ["#fbe67a", "#f7b0c8", "#b3e7bd", "#a9d6f2", "#fcc685"]
    readonly property color paper: pads[((index % pads.length) + pads.length) % pads.length]
    // A slight, steady tilt per note, as if stuck on by hand (never changes on its own).
    readonly property real tilt: [-0.9, 0.6, -0.4, 1.0, -0.7][((index % 5) + 5) % 5]
    // How far the corner curls, as a part of the note's smaller side.
    readonly property real curl: Math.min(width, height) * 0.21

    Item {
        id: sheet
        anchors.fill: parent
        rotation: sticky.tilt
        antialiasing: true
        transform: Translate { y: sticky.lifted ? -2 : 0 }

        readonly property real w: width
        readonly property real h: height
        readonly property real c: sticky.curl
        // How far the bottom stands off the desk, in pixels of shadow.
        readonly property real lift: sticky.lifted ? 12 : 7

        // The shadow: a shape the size of the note at the top, falling further away toward
        // the bottom and furthest under the curled corner, then blurred.
        Shape {
            id: shadowShape
            anchors.fill: parent
            visible: false
            layer.enabled: true
            ShapePath {
                strokeWidth: 0
                strokeColor: "transparent"
                fillColor: "#000000"
                startX: 2; startY: 3
                PathLine { x: sheet.w - 2; y: 3 }
                PathLine { x: sheet.w + sheet.lift * 0.5; y: sheet.h - sheet.c * 0.6 }
                PathLine { x: sheet.w - sheet.c * 0.35 + sheet.lift; y: sheet.h + sheet.lift * 1.3 }
                PathQuad { x: 1; y: sheet.h + sheet.lift * 0.8; controlX: sheet.w * 0.5; controlY: sheet.h + sheet.lift * 1.4 }
                PathLine { x: 2; y: 3 }
            }
        }
        MultiEffect {
            objectName: "stickyShadow"
            source: shadowShape
            anchors.fill: shadowShape
            autoPaddingEnabled: true
            blurEnabled: true
            blurMax: 32
            blur: sticky.lifted ? 0.85 : 0.65
            opacity: sticky.lifted ? 0.55 : 0.5
        }

        // The paper, with its bottom-right corner folded away.
        Shape {
            id: paper
            objectName: "stickyPaper"
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeWidth: 0
                strokeColor: "transparent"
                fillGradient: LinearGradient {
                    x1: 0; y1: 0; x2: 0; y2: sheet.h
                    GradientStop { position: 0.0; color: Qt.darker(sticky.paper, 1.05) }
                    GradientStop { position: 0.13; color: Qt.darker(sticky.paper, 1.025) }
                    GradientStop { position: 0.16; color: sticky.paper }
                    GradientStop { position: 0.7; color: Qt.lighter(sticky.paper, 1.03) }
                    GradientStop { position: 1.0; color: Qt.darker(sticky.paper, 1.02) }
                }
                startX: 0; startY: 0
                PathLine { x: sheet.w; y: 0 }
                PathLine { x: sheet.w; y: sheet.h - sheet.c }
                PathQuad { x: sheet.w - sheet.c; y: sheet.h; controlX: sheet.w - sheet.c * 0.38; controlY: sheet.h - sheet.c * 0.38 }
                PathLine { x: 0; y: sheet.h }
                PathLine { x: 0; y: 0 }
            }
            // Where the paper bends up toward the corner it turns away from the light.
            ShapePath {
                strokeWidth: 0
                strokeColor: "transparent"
                fillGradient: LinearGradient {
                    x1: sheet.w * 0.45; y1: sheet.h * 0.45; x2: sheet.w; y2: sheet.h
                    GradientStop { position: 0.0; color: "transparent" }
                    GradientStop { position: 0.6; color: Qt.rgba(0.25, 0.15, 0, 0.05) }
                    GradientStop { position: 0.85; color: Qt.rgba(0.25, 0.15, 0, 0.13) }
                    GradientStop { position: 1.0; color: Qt.rgba(0.25, 0.15, 0, 0.22) }
                }
                startX: 0; startY: 0
                PathLine { x: sheet.w; y: 0 }
                PathLine { x: sheet.w; y: sheet.h - sheet.c }
                PathQuad { x: sheet.w - sheet.c; y: sheet.h; controlX: sheet.w - sheet.c * 0.38; controlY: sheet.h - sheet.c * 0.38 }
                PathLine { x: 0; y: sheet.h }
                PathLine { x: 0; y: 0 }
            }
            // The edge of the glue strip.
            ShapePath {
                strokeWidth: 1
                strokeColor: Qt.rgba(0.3, 0.2, 0, 0.05)
                fillColor: "transparent"
                startX: 1; startY: Math.round(sheet.h * 0.14) + 0.5
                PathLine { x: sheet.w - 1; y: Math.round(sheet.h * 0.14) + 0.5 }
            }
        }

        // The curled corner: the paper's underside, rolled back over the note. Darker
        // where it folds, lit along the roll, a fine shadow at its tip.
        Shape {
            id: flap
            objectName: "stickyCurl"
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer
            readonly property real tipX: sheet.w - sheet.c * 0.68
            readonly property real tipY: sheet.h - sheet.c * 0.68
            // The flap's own small shadow on the paper, just inside its edge.
            ShapePath {
                strokeWidth: 0
                strokeColor: "transparent"
                fillColor: Qt.rgba(0.2, 0.12, 0, 0.16)
                startX: sheet.w; startY: sheet.h - sheet.c * 1.08
                PathQuad { x: flap.tipX - 3; y: flap.tipY - 3; controlX: sheet.w - sheet.c * 0.22; controlY: sheet.h - sheet.c * 0.92 }
                PathQuad { x: sheet.w - sheet.c * 1.08; y: sheet.h; controlX: sheet.w - sheet.c * 0.92; controlY: sheet.h - sheet.c * 0.22 }
                PathLine { x: sheet.w; y: sheet.h - sheet.c * 1.08 }
            }
            ShapePath {
                strokeWidth: 0.8
                strokeColor: Qt.rgba(0.3, 0.2, 0.05, 0.22)
                fillGradient: LinearGradient {
                    x1: sheet.w - sheet.c * 0.5; y1: sheet.h - sheet.c * 0.5
                    x2: flap.tipX; y2: flap.tipY
                    GradientStop { position: 0.0; color: Qt.darker(sticky.paper, 1.42) }
                    GradientStop { position: 0.35; color: Qt.darker(sticky.paper, 1.12) }
                    GradientStop { position: 0.72; color: Qt.lighter(sticky.paper, 1.18) }
                    GradientStop { position: 0.9; color: Qt.lighter(sticky.paper, 1.08) }
                    GradientStop { position: 1.0; color: Qt.darker(sticky.paper, 1.05) }
                }
                startX: sheet.w; startY: sheet.h - sheet.c
                PathQuad { x: sheet.w - sheet.c; y: sheet.h; controlX: sheet.w - sheet.c * 0.38; controlY: sheet.h - sheet.c * 0.38 }
                PathQuad { x: flap.tipX; y: flap.tipY; controlX: sheet.w - sheet.c * 0.92; controlY: sheet.h - sheet.c * 0.22 }
                PathQuad { x: sheet.w; y: sheet.h - sheet.c; controlX: sheet.w - sheet.c * 0.22; controlY: sheet.h - sheet.c * 0.92 }
            }
        }
    }

    // Pinned: a strip of clear tape across the top, over the paper and onto the desk.
    Rectangle {
        objectName: "stickyTape"
        visible: sticky.pinned
        width: Math.max(48, sticky.width * 0.36)
        height: 22
        x: (sticky.width - width) / 2
        // Mostly on the paper: notes along the top of the screen have no desk above them.
        y: -4
        rotation: -sticky.tilt * 2.5 - 2
        antialiasing: true
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.rgba(1, 1, 0.98, 0.72) }
            GradientStop { position: 0.45; color: Qt.rgba(0.96, 0.95, 0.9, 0.55) }
            GradientStop { position: 1.0; color: Qt.rgba(1, 1, 0.98, 0.68) }
        }
        border.width: 1
        border.color: Qt.rgba(1, 1, 1, 0.45)
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: "#000000"
            shadowOpacity: 0.25
            shadowBlur: 0.2
            shadowVerticalOffset: 1
            autoPaddingEnabled: true
        }
    }
}

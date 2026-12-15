import QtQuick
import QtQuick.Shapes
import QtQuick.Effects
import "Metrics.js" as Metrics

// The terminal in the Workshop theme: an old CRT monitor in putty-beige plastic.
// The case is drawn round the screen and never over it: the docked terminal (a
// separate window) sits exactly on the screen, and whatever has focus is drawn
// on top, so anything painted over it would vanish while typing. A dark rim round the screen gives the glass its
// depth; under the screen are a badge, a power lamp (lit while the terminal shows) and
// two knobs. TerminalArea.qml loads it by file only in the Workshop theme and draws
// the dark glass itself while no terminal is there.
Item {
    id: monitor
    property bool on: false
    readonly property var screen: Metrics.crtScreen(width, height)
    readonly property real rim: Metrics.crt.rim

    // The case, with the screen cut out of it.
    Shape {
        id: body
        objectName: "crtCase"
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        layer.enabled: true
        layer.samples: 4
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: "#000000"
            shadowOpacity: 0.6
            shadowBlur: 0.6
            shadowHorizontalOffset: 3
            shadowVerticalOffset: 8
            autoPaddingEnabled: true
        }
        ShapePath {
            fillRule: ShapePath.OddEvenFill
            strokeColor: "#8e8670"
            strokeWidth: 1
            fillGradient: LinearGradient {
                x1: 0; y1: 0; x2: 0; y2: monitor.height
                GradientStop { position: 0.0; color: "#e4dcc4" }
                GradientStop { position: 0.6; color: "#d6ccb0" }
                GradientStop { position: 1.0; color: "#bfb393" }
            }
            PathRectangle { x: 0; y: 0; width: monitor.width; height: monitor.height; radius: 16 }
            PathRectangle {
                x: monitor.screen.x - monitor.rim; y: monitor.screen.y - monitor.rim
                width: monitor.screen.width + 2 * monitor.rim; height: monitor.screen.height + 2 * monitor.rim
                radius: 10
            }
        }
    }
    // The bezel's slope down to the glass: lighter on top, darker below.
    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        ShapePath {
            fillRule: ShapePath.OddEvenFill
            strokeColor: Qt.rgba(1, 1, 1, 0.5)
            strokeWidth: 1.5
            fillColor: "transparent"
            PathRectangle {
                x: monitor.screen.x - monitor.rim - 6; y: monitor.screen.y - monitor.rim - 6
                width: monitor.screen.width + 2 * monitor.rim + 12; height: monitor.screen.height + 2 * monitor.rim + 12
                radius: 14
            }
        }
    }
    // The dark rim of the tube, round the screen: never over it.
    Shape {
        objectName: "crtRim"
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        ShapePath {
            fillRule: ShapePath.OddEvenFill
            strokeColor: "#2b2a26"
            strokeWidth: 1
            fillColor: "#151613"
            PathRectangle {
                x: monitor.screen.x - monitor.rim; y: monitor.screen.y - monitor.rim
                width: monitor.screen.width + 2 * monitor.rim; height: monitor.screen.height + 2 * monitor.rim
                radius: 10
            }
            PathRectangle {
                x: monitor.screen.x; y: monitor.screen.y
                width: monitor.screen.width; height: monitor.screen.height
            }
        }
    }
    // Gloss on the top of the case.
    Rectangle {
        x: 12; y: 3; width: monitor.width - 24; height: 8; radius: 4
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, 0.5) }
            GradientStop { position: 1.0; color: Qt.rgba(1, 1, 1, 0) }
        }
    }

    // --- Under the screen ----------------------------------------------------------
    Item {
        id: chin
        x: 0; width: monitor.width
        y: monitor.screen.y + monitor.screen.height + monitor.rim
        height: monitor.height - y
        // The badge.
        Rectangle {
            objectName: "crtBadge"
            anchors.verticalCenter: parent.verticalCenter
            x: monitor.screen.x
            width: badgeText.implicitWidth + 14; height: 16
            radius: 2
            gradient: Gradient {
                GradientStop { position: 0.0; color: "#c9ccd0" }
                GradientStop { position: 1.0; color: "#83878d" }
            }
            border.width: 0.6
            border.color: "#55595e"
            Text {
                id: badgeText
                anchors.centerIn: parent
                text: "WORKSHOP · 12″ MONOCHROME"
                color: "#26292d"
                font.pixelSize: 8
                font.bold: true
                font.letterSpacing: 1.2
            }
        }
        // Ventilation slots.
        Row {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter
            spacing: 4
            visible: monitor.width > 360
            Repeater {
                model: 9
                Rectangle { width: 3; height: 14; radius: 1.5; color: "#9e9478"; border.width: 0.5; border.color: "#857b60" }
            }
        }
        // Two knobs and the power lamp, on the right.
        Row {
            anchors.verticalCenter: parent.verticalCenter
            anchors.right: parent.right
            anchors.rightMargin: monitor.screen.x
            spacing: 10
            Repeater {
                model: 2
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 18; height: 18; radius: 9
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: "#6d665a" }
                        GradientStop { position: 1.0; color: "#3c372f" }
                    }
                    border.width: 1
                    border.color: "#2a2620"
                    Rectangle { anchors.horizontalCenter: parent.horizontalCenter; y: 2; width: 2; height: 6; radius: 1; color: "#d8cfb6" }
                }
            }
            Rectangle {
                objectName: "crtPowerLamp"
                anchors.verticalCenter: parent.verticalCenter
                width: 8; height: 8; radius: 4
                color: monitor.on ? "#7dff9a" : "#3d4a3f"
                border.width: 0.8
                border.color: "#2a2620"
                Rectangle {
                    anchors.centerIn: parent
                    visible: monitor.on
                    width: 16; height: 16; radius: 8
                    color: Qt.rgba(0.49, 1, 0.6, 0.25)
                    z: -1
                }
            }
        }
    }
}

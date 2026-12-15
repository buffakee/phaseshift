import QtQuick
import QtQuick.Shapes

// One analogue panel meter: a black bezel with a chrome edge, a cream face with a
// scale from 0 to 100 (a red zone from 90), the reading's name and value printed on
// the face (the name above the hub, the value below), a black needle that swings to the reading, and a glint on the glass.
// SystemMonitor.qml loads it by file only in the Workshop theme and sets `gauge` (one of
// its gauges: `fraction`, `modelData.label`, `modelData.text`).
Item {
    id: dial
    property var gauge: null
    readonly property real fraction: gauge ? Math.max(0, Math.min(1, gauge.fraction)) : 0
    readonly property bool known: gauge !== null && gauge.modelData.value !== null && gauge.modelData.value !== undefined
    readonly property string name: gauge ? ({ Processor: "CPU", Temperature: "TEMP", Memory: "MEMORY", Disk: "DISK" })[gauge.modelData.label] || gauge.modelData.label.toUpperCase() : ""
    readonly property real size: Math.min(width, height)
    readonly property real r: size / 2
    // The scale's sweep: 240°, from lower left round to lower right.
    readonly property real start: 150
    readonly property real sweep: 240

    Item {
        id: face
        width: dial.size; height: dial.size
        anchors.centerIn: parent

        Rectangle {                  // the chrome edge
            anchors.fill: parent
            radius: width / 2
            gradient: Gradient {
                GradientStop { position: 0.0; color: "#eef1f4" }
                GradientStop { position: 1.0; color: "#5f656c" }
            }
        }
        Rectangle {                  // the black bezel
            anchors.fill: parent
            anchors.margins: 2
            radius: width / 2
            color: "#151617"
        }
        Rectangle {                  // the cream face
            objectName: "dialFace"
            anchors.fill: parent
            anchors.margins: Math.max(4, dial.size * 0.07)
            radius: width / 2
            gradient: Gradient {
                GradientStop { position: 0.0; color: "#f4eedc" }
                GradientStop { position: 1.0; color: "#e2d9bf" }
            }
        }
        Shape {
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer
            readonly property real arcR: dial.r * 0.70
            // The red zone, 90 to 100.
            ShapePath {
                strokeColor: "#c8382a"
                strokeWidth: Math.max(2, dial.size * 0.045)
                fillColor: "transparent"
                PathAngleArc {
                    centerX: dial.r; centerY: dial.r
                    radiusX: dial.r * 0.70; radiusY: radiusX
                    startAngle: dial.start + dial.sweep * 0.9; sweepAngle: dial.sweep * 0.1
                }
            }
            // The scale's line.
            ShapePath {
                strokeColor: "#2a2622"
                strokeWidth: 1
                fillColor: "transparent"
                PathAngleArc {
                    centerX: dial.r; centerY: dial.r
                    radiusX: dial.r * 0.70; radiusY: radiusX
                    startAngle: dial.start; sweepAngle: dial.sweep
                }
            }
        }
        // Ticks: long every 10, short every 5.
        Repeater {
            model: 21
            Rectangle {
                required property int index
                readonly property bool major: index % 2 === 0
                readonly property real a: (dial.start + dial.sweep * index / 20) * Math.PI / 180
                readonly property real inner: dial.r * (major ? 0.58 : 0.63)
                width: major ? 1.6 : 1
                height: dial.r * 0.70 - inner
                x: dial.r + Math.cos(a) * (inner + height / 2) - width / 2
                y: dial.r + Math.sin(a) * (inner + height / 2) - height / 2
                rotation: dial.start + dial.sweep * index / 20 + 90
                color: index >= 18 ? "#a82a1e" : "#2a2622"
                antialiasing: true
            }
        }
        // Figures at 0 and 100, low on either side.
        Repeater {
            model: [0, 100]
            Text {
                required property int modelData
                readonly property real a: (dial.start + dial.sweep * modelData / 100) * Math.PI / 180
                x: dial.r + Math.cos(a) * dial.r * 0.45 - width / 2
                y: dial.r + Math.sin(a) * dial.r * 0.45 - height / 2
                text: modelData
                color: "#2a2622"
                font.pixelSize: Math.max(7, dial.size * 0.075)
            }
        }
        // The name and the value, printed on the face.
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            y: dial.r * 0.60 - height / 2
            text: dial.name
            color: "#2a2622"
            font.pixelSize: Math.max(7, dial.size * 0.07)
            font.bold: true
            font.letterSpacing: 1.2
        }
        Text {
            objectName: "dialValue"
            anchors.horizontalCenter: parent.horizontalCenter
            y: dial.r * 1.30
            text: dial.gauge ? dial.gauge.modelData.text : ""
            color: "#4a443c"
            font.pixelSize: Math.max(8, dial.size * 0.085)
            font.family: "monospace"
        }
        // The needle, resting at zero when nothing is known. It moves straight to each
        // reading: the tile draws its gauges afresh every two seconds, so a swing would
        // never be seen.
        Item {
            id: needle
            objectName: "dialNeedle"
            width: dial.size; height: dial.size
            rotation: dial.start + dial.sweep * (dial.known ? dial.fraction : 0) + 90
            Rectangle {
                x: dial.r - width / 2
                y: dial.r - dial.r * 0.66
                width: Math.max(1.6, dial.size * 0.022)
                height: dial.r * 0.78
                radius: width / 2
                color: "#161616"
                antialiasing: true
            }
        }
        Rectangle {                  // the needle's hub
            width: dial.size * 0.12; height: width; radius: width / 2
            x: dial.r - width / 2; y: dial.r - height / 2
            gradient: Gradient {
                GradientStop { position: 0.0; color: "#5a5d62" }
                GradientStop { position: 1.0; color: "#111214" }
            }
        }
        Rectangle {                  // a glint on the glass, upper left
            x: dial.size * 0.2; y: dial.size * 0.14
            width: dial.size * 0.34; height: dial.size * 0.13
            radius: height / 2
            rotation: -30
            color: Qt.rgba(1, 1, 1, 0.22)
        }
    }
}

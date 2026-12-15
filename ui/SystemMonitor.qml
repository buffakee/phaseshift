import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes
import "SystemStats.js" as Stats

// The System monitor tile, under the system toggles: how busy the computer
// is, as rings like Noctalia's own system monitor, from top to bottom
//   Processor     share in use
//   Temperature   the processor's, in °C (the ring fills towards 100 °C)
//   Memory        share in use (what is not available to programs)
//   Disk          share of the main disk in use
// and the network's download and upload speed as text below them. Name, value and
// details appear as a tooltip while pointing at a ring. Everything comes from `stats`
// (SystemStats.qml in the real window, a pretend object in the tests), read every two
// seconds while PhaseShift shows. A value not known (yet, or no such sensor) shows "–".
//
// In the Workshop theme the tile is a bank of analogue panel meters instead: an
// enamelled steel case (ui/workshop/DialHousing.qml), one needle meter per gauge
// (ui/workshop/Dial.qml) and the network speeds on embossed label tape
// (ui/workshop/LabelTape.qml). All three load by file only in that theme.
Tile {
    id: area
    required property var stats
    required property var placement
    property bool editing: false
    signal sourceRequested()
    signal removeRequested()
    signal placementRequested(var placement)

    readonly property bool onDesk: theme.workshop
    workshopFaceSource: Qt.resolvedUrl("workshop/DialHousing.qml")
    padding: onDesk ? 16 : theme.padding

    function percent(v) { return v === null || v === undefined ? "–" : Math.round(v * 100) + " %"; }
    function sized(v) { return Stats.bytes(v); }

    // Its own settings: `gauges`, which to show and in what order; `network`.
    property var options: ({})
    readonly property bool showNetwork: options.network !== false
    readonly property var gauges: options.gauges
        ? options.gauges.map(name => allGauges.find(g => g.name === name)).filter(g => g)
        : allGauges
    readonly property var allGauges: [
        { name: "cpu", label: "Processor", icon: "cpu-usage", fallback: "cpu",
          value: area.stats.cpu, text: area.percent(area.stats.cpu), detail: "" },
        { name: "temperature", label: "Temperature", icon: "cpu-temperature", fallback: "temperature",
          value: area.stats.temperature === null ? null : Math.min(1, Math.max(0, area.stats.temperature / 100)),
          text: area.stats.temperature === null ? "–" : Math.round(area.stats.temperature) + " °C", detail: "" },
        { name: "memory", label: "Memory", icon: "memory", fallback: "memory",
          value: area.stats.memory ? area.stats.memory.fraction : null,
          text: area.percent(area.stats.memory ? area.stats.memory.fraction : null),
          detail: area.stats.memory ? area.sized(area.stats.memory.used) + " of " + area.sized(area.stats.memory.total) : "" },
        { name: "disk", label: "Disk", icon: "storage", fallback: "drive-harddisk",
          value: area.stats.disk ? area.stats.disk.fraction : null,
          text: area.percent(area.stats.disk ? area.stats.disk.fraction : null),
          detail: area.stats.disk ? area.sized(area.stats.disk.used) + " of " + area.sized(area.stats.disk.size) : "" }
    ]
    // The rings share the room left after the network lines, in 1, 2 or 4 columns:
    // whichever gives the biggest rings (a short monitor lays its gauges out
    // in two columns; a wide, short one in a row).
    function ringFor(columns) {
        if (columns > Math.max(1, gauges.length)) return -1;
        const rows = Math.ceil(gauges.length / columns);
        if (rows === 0) return 0;
        // A column narrower than its value ("63 °C") is no use.
        if ((width - 2 * padding - (columns - 1) * 4) / columns < 40) return -1;
        return Math.min((width - 2 * padding - 8 - (columns - 1) * 4) / columns,
                        (height - 2 * padding - (showNetwork ? (onDesk ? 30 : networkRow.implicitHeight) : 0) - rows * (onDesk ? 0 : 22) - 8 - (rows - 1) * 4) / rows);
    }
    readonly property int columns: [1, 2, 3, 4].reduce((best, c) => ringFor(c) > ringFor(best) + 2 ? c : best, 1)
    readonly property real ring: Math.max(24, ringFor(columns))

    ColumnLayout {
        anchors.fill: parent
        spacing: 4
        Item { visible: area.onDesk; Layout.fillHeight: true }      // centres the meters
        GridLayout {
            objectName: "gaugeGrid"
            Layout.fillWidth: true
            Layout.fillHeight: !area.onDesk
            columns: area.columns
            rowSpacing: 4
            columnSpacing: 4
        Repeater {
            model: area.gauges
            delegate: Item {
                id: gauge
                required property var modelData
                objectName: "gauge_" + modelData.name
                Layout.fillWidth: true
                // Workshop meters are round: as tall as wide, the bank centred.
                Layout.fillHeight: !area.onDesk
                // (The value is printed on a Workshop meter's face, so no line under it.)
                Layout.preferredHeight: area.onDesk ? Math.min(width, area.ring) : -1
                Layout.alignment: Qt.AlignVCenter
                Layout.minimumHeight: area.ring * 0.6
                Layout.preferredWidth: 1
                Layout.minimumWidth: 0
                readonly property real size: Math.min(width, height - valueLabel.implicitHeight - 2, area.ring)
                readonly property real fraction: modelData.value === null || modelData.value === undefined ? 0 : modelData.value
                Accessible.role: Accessible.StaticText
                Accessible.name: modelData.label + ", " + modelData.text
                HoverHandler { id: hover }
                ThemedToolTip {
                    theme: area.theme
                    visible: hover.hovered
                    readonly property var reading: parent.modelData
                    text: reading.label + ": " + reading.text + (reading.detail ? "\n" + reading.detail : "")
                }
                // The Workshop meter, in place of the ring, icon and value.
                Loader {
                    objectName: "workshopDial"
                    anchors.fill: parent
                    active: area.onDesk
                    source: area.onDesk ? Qt.resolvedUrl("workshop/Dial.qml") : ""
                    onLoaded: item.gauge = gauge
                }
                Shape {
                    id: ringShape
                    visible: !area.onDesk
                    width: gauge.size; height: gauge.size
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.top: parent.top
                    preferredRendererType: Shape.CurveRenderer
                    readonly property real stroke: Math.max(3, gauge.size / 12)
                    // The track.
                    ShapePath {
                        strokeColor: area.theme.outlineVariant
                        strokeWidth: ringShape.stroke
                        fillColor: "transparent"
                        capStyle: ShapePath.RoundCap
                        PathAngleArc {
                            centerX: gauge.size / 2; centerY: gauge.size / 2
                            radiusX: (gauge.size - ringShape.stroke) / 2; radiusY: radiusX
                            startAngle: 135; sweepAngle: 270
                        }
                    }
                    // The value, in the accent colour (the error colour above 90 %).
                    ShapePath {
                        objectName: "gaugeValue"
                        strokeColor: gauge.fraction >= 0.9 ? area.theme.error : area.theme.primary
                        strokeWidth: ringShape.stroke
                        fillColor: "transparent"
                        capStyle: ShapePath.RoundCap
                        PathAngleArc {
                            centerX: gauge.size / 2; centerY: gauge.size / 2
                            radiusX: (gauge.size - ringShape.stroke) / 2; radiusY: radiusX
                            startAngle: 135; sweepAngle: Math.max(0.5, 270 * gauge.fraction)
                        }
                    }
                }
                NoctaliaIcon {
                    visible: !area.onDesk
                    anchors.centerIn: ringShape
                    theme: area.theme
                    size: Math.max(14, gauge.size * 0.36)
                    name: gauge.modelData.icon
                    fallbackName: gauge.modelData.fallback
                    color: area.theme.text
                }
                Label {
                    id: valueLabel
                    objectName: "gaugeText"
                    visible: !area.onDesk
                    anchors.top: ringShape.bottom
                    anchors.topMargin: -Math.round(gauge.size * 0.12)
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: gauge.modelData.text
                    color: area.theme.text
                    font.bold: true
                }
            }
        }
        }
        Item { visible: area.onDesk; Layout.fillHeight: true }
        // Network: down and up, as text.
        GridLayout {
            id: networkRow
            objectName: "networkRow"
            visible: area.showNetwork && !area.onDesk
            Layout.fillWidth: true
            columns: 2
            columnSpacing: 4
            rowSpacing: 0
            Accessible.role: Accessible.StaticText
            Accessible.name: "Network: " + downText.text + " down, " + upText.text + " up"
            NoctaliaIcon { theme: area.theme; size: 14; name: "download-speed"; fallbackName: "go-down"; color: area.theme.mutedText }
            Label {
                id: downText
                objectName: "networkDown"
                Layout.fillWidth: true
                text: area.stats.network ? area.sized(area.stats.network.down) + "/s" : "–"
                color: area.theme.mutedText
                elide: Text.ElideRight
            }
            NoctaliaIcon { theme: area.theme; size: 14; name: "upload-speed"; fallbackName: "go-up"; color: area.theme.mutedText }
            Label {
                id: upText
                objectName: "networkUp"
                Layout.fillWidth: true
                text: area.stats.network ? area.sized(area.stats.network.up) + "/s" : "–"
                color: area.theme.mutedText
                elide: Text.ElideRight
            }
        }
        // Workshop: the speeds on two strips of label tape.
        // Each tape has a fixed width, half the row, so the speeds changing never
        // changes the row's size or moves the meters above.
        Row {
            id: tapes
            objectName: "networkTapes"
            visible: area.onDesk && area.showNetwork
            Layout.fillWidth: true
            Layout.preferredWidth: 0
            Layout.minimumWidth: 0
            Layout.maximumWidth: area.width - 2 * area.padding
            Layout.preferredHeight: 24
            Layout.topMargin: 2
            spacing: 8
            Repeater {
                model: area.onDesk && area.showNetwork ? [["▼ ", "down"], ["▲ ", "up"]] : []
                Loader {
                    id: tapeLoader
                    required property var modelData
                    width: (tapes.width - tapes.spacing) / 2
                    height: 22
                    source: Qt.resolvedUrl("workshop/LabelTape.qml")
                    Binding {
                        target: tapeLoader.item
                        when: tapeLoader.status === Loader.Ready
                        property: "text"
                        value: tapeLoader.modelData[0] + (area.stats.network
                            ? area.sized(area.stats.network[tapeLoader.modelData[1]]) + "/s" : "–")
                    }
                }
            }
        }
        Label {
            objectName: "monitorProblem"
            Layout.fillWidth: true
            visible: text !== ""
            text: area.stats.problem || ""
            wrapMode: Text.Wrap
            color: area.onDesk ? "#d9d4c4" : area.theme.mutedText
        }
        PlacementEditor {
            visible: area.editing
            placement: area.placement
            onPlacementRequested: placement => area.placementRequested(placement)
            onRemoveRequested: area.removeRequested()
            onSourceRequested: area.sourceRequested()
        }
    }
}

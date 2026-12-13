import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// Numeric position/size controls and Place/Remove/Source buttons shown under a
// tile while "Edit layout" is on. Shared by every module view. Drag handles
// would replace the numbers later.
ColumnLayout {
    id: editor
    required property var placement
    property bool removable: true       // the parked-windows area is permanent
    signal placementRequested(var placement)
    signal removeRequested()
    signal sourceRequested()
    GridLayout {
        columns: 4
        Label { text: "X" }
        SpinBox { id: px; from: 0; to: 16384; value: editor.placement.x; editable: true }
        Label { text: "Y" }
        SpinBox { id: py; from: 0; to: 16384; value: editor.placement.y; editable: true }
        Label { text: "Width" }
        SpinBox { id: pw; from: 240; to: 4096; value: editor.placement.width; editable: true }
        Label { text: "Height" }
        SpinBox { id: ph; from: 180; to: 4096; value: editor.placement.height; editable: true }
    }
    RowLayout {
        Button { text: "Place"; onClicked: editor.placementRequested({x:px.value, y:py.value, width:pw.value, height:ph.value}) }
        Button { text: "Remove"; visible: editor.removable; onClicked: editor.removeRequested() }
        Button { text: "Source"; onClicked: editor.sourceRequested() }
    }
}

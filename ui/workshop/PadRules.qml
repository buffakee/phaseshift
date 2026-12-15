import QtQuick

// The scratch pad's blue rules, spaced `pitch` apart, the first `firstLine` down from
// this item's top. TodoList.qml lays every item out on these lines, so the writing sits
// on them. Loaded by file only while the Workshop theme is chosen.
Item {
    id: rules
    property real pitch: 28
    property real firstLine: 0
    Repeater {
        objectName: "padRules"
        model: rules.pitch > 0 ? Math.max(0, Math.floor((rules.height - rules.firstLine) / rules.pitch)) : 0
        Rectangle {
            required property int index
            x: 0
            y: rules.firstLine + (index + 1) * rules.pitch - 1
            width: rules.width
            height: 1
            color: Qt.rgba(0.36, 0.55, 0.82, 0.42)
        }
    }
}

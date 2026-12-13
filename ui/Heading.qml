import QtQuick
import QtQuick.Controls

// A tile's heading: bold, larger, left-aligned (from the reference design).
Label {
    objectName: "tileHeading"
    property Theme theme: Theme {}
    font.bold: true
    font.pointSize: Math.round(Qt.application.font.pointSize * theme.textScale * theme.headingScale)
    color: theme.text
    elide: Text.ElideRight
}

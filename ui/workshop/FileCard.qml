import QtQuick
import QtQuick.Shapes

// One file lying in the file tray: a sheet of paper with its top-right corner
// folded over, or, for a folder, a manila folder with a tab. A soft shadow on the felt.
// FileShelf.qml puts one behind each file, only in the Workshop theme; the icon or
// thumbnail and the name are drawn on it there.
Item {
    id: card
    property bool folder: false
    readonly property real fold: folder ? 0 : Math.min(14, width * 0.2)
    readonly property real tab: folder ? 7 : 0
    readonly property real lip: tab
    readonly property real w: width
    readonly property real h: height

    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        // The shadow, the sheet's outline moved down and right.
        ShapePath {
            strokeColor: "transparent"
            fillColor: Qt.rgba(0, 0, 0, 0.4)
            startX: 2; startY: card.lip + 3
            PathLine { x: card.w + 2 - card.fold; y: card.lip + 3 }
            PathLine { x: card.w + 2; y: card.lip + 3 + card.fold }
            PathLine { x: card.w + 2; y: card.h + 3 }
            PathLine { x: 2; y: card.h + 3 }
            PathLine { x: 2; y: card.lip + 3 }
        }
        // A folder's tab.
        ShapePath {
            strokeColor: card.folder ? "#9c7a3a" : "transparent"
            strokeWidth: 0.8
            fillColor: card.folder ? "#d9b56f" : "transparent"
            startX: 4; startY: card.lip + 2
            PathLine { x: 7; y: 0 }
            PathLine { x: card.w * 0.42 - 3; y: 0 }
            PathLine { x: card.w * 0.42; y: card.lip + 2 }
        }
        // The sheet (or the folder's front), its top-right corner cut off.
        ShapePath {
            objectName: "fileCardPaper"
            strokeColor: card.folder ? "#9c7a3a" : Qt.rgba(0.35, 0.3, 0.2, 0.55)
            strokeWidth: 0.8
            fillGradient: LinearGradient {
                x1: 0; y1: 0; x2: 0; y2: card.h
                GradientStop { position: 0.0; color: card.folder ? "#e8c883" : "#fdfbf5" }
                GradientStop { position: 1.0; color: card.folder ? "#d4b06a" : "#ece6d6" }
            }
            startX: 0; startY: card.lip
            PathLine { x: card.w - card.fold; y: card.lip }
            PathLine { x: card.w; y: card.lip + card.fold }
            PathLine { x: card.w; y: card.h }
            PathLine { x: 0; y: card.h }
            PathLine { x: 0; y: card.lip }
        }
        // The folded-over corner, lying on the sheet.
        ShapePath {
            strokeColor: card.folder ? "transparent" : Qt.rgba(0.35, 0.3, 0.2, 0.55)
            strokeWidth: 0.8
            fillColor: card.folder ? "transparent" : "#d8d0bb"
            startX: card.w - card.fold; startY: card.lip
            PathLine { x: card.w - card.fold; y: card.lip + card.fold }
            PathLine { x: card.w; y: card.lip + card.fold }
            PathLine { x: card.w - card.fold; y: card.lip }
        }
    }
    // Something to find in tests and to say which it is.
    Item { objectName: card.folder ? "fileCardFolder" : "fileCardSheet" }
}

import QtQuick
import QtQuick.Controls

// The card every module sits on: a square-cornered, thinly outlined card in the
// theme's main background colour, the same as the docked terminal's, its fill
// 85 % opaque, its outline a light accent line. The highlight of the tile
// under the pointer is drawn by PhaseShift, around the tile (Dashboard.qml,
// `tileHighlight`). Tiles are Tile instead of Frame; `theme` comes from PhaseShift
// (tests that make a tile on its own get the defaults).
Frame {
    id: tile
    property Theme theme: Theme {}
    padding: theme.padding
    background: Rectangle {
        objectName: "tileCard"
        radius: tile.theme.cardRadius
        color: tile.theme.cardFill
        border.width: tile.theme.borderWidth
        border.color: tile.theme.tileOutline
    }
}

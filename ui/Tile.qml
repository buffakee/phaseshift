import QtQuick
import QtQuick.Controls
import QtQuick.Effects

// The card every module sits on: a square-cornered, thinly outlined card in the
// theme's main background colour, the same as the docked terminal's, its fill
// 85 % opaque, its outline a light accent line. The highlight of the tile
// under the pointer is drawn by PhaseShift, around the tile (Dashboard.qml,
// `tileHighlight`). Tiles are Tile instead of Frame; `theme` comes from PhaseShift
// (tests that make a tile on its own get the defaults).
//
// The Workshop theme draws each module as an object of its own (ui/workshop/):
// a module gives its drawing as `workshopFace` (a component) or `workshopFaceSource`
// (the file, loaded only once the theme is chosen, so the other themes never load it),
// shown instead of the card while that theme is on. A module without one keeps the
// card, with a shadow on the desk.
Frame {
    id: tile
    property Theme theme: Theme {}
    property Component workshopFace: null
    property url workshopFaceSource: ""
    readonly property bool faceShown: theme.workshop
        && (workshopFace !== null || workshopFaceSource.toString() !== "")
    padding: theme.padding
    background: Item {
        Rectangle {
            objectName: "tileCard"
            anchors.fill: parent
            visible: !tile.faceShown
            radius: tile.theme.cardRadius
            color: tile.theme.cardFill
            border.width: tile.theme.borderWidth
            border.color: tile.theme.tileOutline
            layer.enabled: tile.theme.workshop
            layer.effect: MultiEffect {
                shadowEnabled: true
                shadowColor: "#000000"
                shadowOpacity: 0.5
                shadowBlur: 0.5
                shadowVerticalOffset: 5
                shadowHorizontalOffset: 2
                autoPaddingEnabled: true
            }
        }
        Loader {
            objectName: "workshopFace"
            anchors.fill: parent
            active: tile.faceShown
            sourceComponent: tile.workshopFace
            source: tile.workshopFace === null ? tile.workshopFaceSource : ""
        }
    }
}

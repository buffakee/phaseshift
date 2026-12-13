import QtQuick
import QtQuick.Controls

// A pop-up panel styled like the tiles: the theme's surface with a light
// accent outline, and the theme's colours handed to every control inside it (buttons,
// text fields), which otherwise fall back to the toolkit's light grey defaults because
// a pop-up does not take PhaseShift's colours by itself.
Popup {
    id: popup
    objectName: "themedPopup"
    property Theme theme: Theme {}
    padding: 10
    font.family: theme.fontFamily !== "" ? theme.fontFamily : Qt.application.font.family
    background: Rectangle {
        objectName: "themedPopupBackground"
        color: popup.theme.surfaceContainerLow
        border.width: 1
        border.color: popup.theme.tileOutline
        radius: popup.theme.cardRadius
    }
    palette.window: theme.surfaceContainerLow
    palette.windowText: theme.text
    palette.base: theme.surfaceContainer
    palette.alternateBase: theme.surfaceContainerHigh
    palette.text: theme.text
    palette.button: theme.surfaceContainerHigh
    palette.buttonText: theme.text
    palette.highlight: theme.primary
    palette.highlightedText: theme.primaryText
    palette.light: theme.surfaceContainerHighest
    palette.midlight: theme.surfaceContainerHigh
    palette.mid: theme.outlineVariant
    palette.dark: theme.shadow
    palette.shadow: theme.shadow
    palette.placeholderText: theme.mutedText
    palette.toolTipBase: theme.surfaceContainerHigh
    palette.toolTipText: theme.text
    palette.link: theme.primary
    palette.brightText: theme.primaryText
}

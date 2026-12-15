import QtQuick

// The Workshop theme's handwriting: Caveat, by the Caveat Project Authors, under the
// SIL Open Font License 1.1 (fonts/Caveat-OFL.txt), bundled in fonts/Caveat.ttf from
// Google Fonts. The sticky notes and the scratch pad write in it. Loaded by file only
// while the Workshop theme is chosen: `family` is "" until the font is ready, and
// then the modules use it; if it cannot be read they keep the desktop's font.
Item {
    readonly property string family: loader.status === FontLoader.Ready ? loader.name : ""
    FontLoader {
        id: loader
        source: Qt.resolvedUrl("fonts/Caveat.ttf")
    }
}

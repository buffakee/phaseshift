import QtQuick

// The Workshop theme's desk: walnut planks under every object, drawn by
// wood.frag. The wood is drawn once into a texture (`texture`), and only again when the
// screen size changes; PhaseShift's backdrop shape is filled with it, so the docked
// terminal's and browser's spots stay see-through (Dashboard.qml, `backdrop`).
Item {
    id: desk
    // The texture to fill with (a ShaderEffectSource).
    readonly property alias texture: source
    property real seed: 7

    ShaderEffect {
        id: wood
        width: desk.width
        height: desk.height
        visible: width > 0 && height > 0
        property size size: Qt.size(width, height)
        property real seed: desk.seed
        fragmentShader: "wood.frag.qsb"
    }
    ShaderEffectSource {
        id: source
        objectName: "woodTexture"
        sourceItem: wood
        hideSource: true
        width: desk.width
        height: desk.height
        visible: false
        // The desk does not change by itself: no need to redraw it each frame.
        live: true
        smooth: true
    }
}

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// The now-playing widget, in the bottom strip. It follows the active
// player. Laid out big and bold, with no album art: the
// title and artist centred at the top, large previous / play-pause / next buttons in
// the middle (play-pause a solid accent circle), and the sound as a waveform of bars
// along the bottom, like the visualiser in Noctalia's bar.
// `media` is MediaControls.qml in the real window (any MPRIS player) and a pretend
// object with the same names in tests; without it the widget says so.
// `spectrum` is Spectrum.qml (band values from `puck-spectrum`, and Noctalia's
// settings); without it, or while nothing plays, the bars rest as a thin line.
//
// In the Workshop theme it is a 1950s tabletop radio: an ivory bakelite cabinet
// (ui/workshop/RadioCabinet.qml) with an amber dial window, a cloth grille and three
// knobs (ui/workshop/RadioFront.qml), both loaded by file only in that theme.
Item {
    id: widget
    required property var placement
    property var media: null
    property var spectrum: null
    property Theme theme: Theme {}
    property bool editing: false
    signal dragBy(real dx, real dy)
    signal resizeBy(real dw, real dh)
    signal released()
    signal removeRequested()

    readonly property bool hasPlayer: !!media && media.available
    readonly property bool onDesk: theme.workshop
    readonly property string title: hasPlayer ? (media.title || "Unknown title") : ""
    readonly property string artist: hasPlayer ? (media.artist || media.identity || "") : ""
    readonly property string fontFamily: theme.fontFamily !== "" ? theme.fontFamily : Qt.application.font.family
    readonly property var values: spectrum && spectrum.bars && hasPlayer && media.playing ? spectrum.bars : []
    // Noctalia's settings for its bar visualiser (its defaults without Spectrum.qml).
    readonly property int bandCount: spectrum && spectrum.count > 0 ? spectrum.count : 16
    readonly property bool mirrored: spectrum ? spectrum.mirrored !== false : true
    readonly property bool centered: spectrum ? spectrum.centered !== false : true
    readonly property bool reversed: spectrum ? spectrum.reversed === true : false
    readonly property int barCount: mirrored ? bandCount * 2 : bandCount
    // A colour setting as Noctalia reads it: a theme role ("primary", "tertiary"…) or
    // a fixed "#rrggbb".
    function roleColor(name) {
        if (/^#[0-9a-fA-F]{6,8}$/.test(name)) return name;
        const roles = { primary: theme.primary, secondary: theme.secondary, tertiary: theme.tertiary,
                        error: theme.error, on_surface: theme.text, surface: theme.surface };
        return roles[name] !== undefined ? roles[name] : theme.primary;
    }
    readonly property color color1: roleColor(spectrum ? spectrum.color1 : "primary")
    readonly property color color2: roleColor(spectrum ? spectrum.color2 : "primary")
    // Bar i's value, in Noctalia's order: mirrored, the lowest pitch in the middle.
    function valueAt(i) {
        const n = bandCount;
        const base = mirrored ? (i < n ? n - 1 - i : i - n) : i;
        const index = reversed ? n - 1 - base : base;
        return index >= 0 && index < values.length ? Math.max(0, Math.min(1, values[index])) : 0;
    }

    Accessible.role: Accessible.Grouping
    Accessible.name: hasPlayer ? "Now playing: " + title + (artist ? ", " + artist : "") : "Nothing playing"

    // One round media button; `main` is the solid accent play-pause.
    component MediaButton: AbstractButton {
        id: button
        property string iconName: ""
        property string fallback: ""
        property bool main: false
        property string tip: ""
        hoverEnabled: true
        focusPolicy: Qt.TabFocus
        readonly property real diameter: main ? Math.max(32, Math.min(52, widget.height * 0.34))
                                              : Math.max(26, Math.min(40, widget.height * 0.26))
        implicitWidth: diameter
        implicitHeight: diameter
        opacity: enabled ? 1 : 0.4
        background: Rectangle {
            radius: width / 2
            color: button.main ? (button.down ? Qt.darker(widget.theme.primary, 1.2)
                                 : button.hovered ? Qt.lighter(widget.theme.primary, 1.15) : widget.theme.primary)
                 : button.down ? widget.theme.surfaceContainerHighest
                 : button.hovered ? Qt.alpha(widget.theme.primary, 0.2) : "transparent"
            scale: button.down ? 0.94 : 1
            Behavior on scale { NumberAnimation { duration: 70 } }
        }
        contentItem: Item {
            NoctaliaIcon {
                anchors.centerIn: parent
                theme: widget.theme
                name: button.iconName
                fallbackName: button.fallback
                size: button.diameter * (button.main ? 0.5 : 0.55)
                color: button.main ? widget.theme.primaryText : widget.theme.text
            }
        }
        ThemedToolTip { theme: widget.theme; visible: button.hovered && button.tip !== ""; text: button.tip }
    }

    Tile {
        anchors.fill: parent
        theme: widget.theme
        padding: widget.onDesk ? 0 : Math.min(10, widget.height / 10)
        workshopFaceSource: Qt.resolvedUrl("workshop/RadioCabinet.qml")
        // The radio's front, loaded only in the Workshop theme.
        Loader {
            objectName: "workshopRadio"
            anchors.fill: parent
            active: widget.onDesk
            source: widget.onDesk ? Qt.resolvedUrl("workshop/RadioFront.qml") : ""
            onLoaded: item.widget = widget
        }
        ColumnLayout {
            visible: !widget.onDesk
            anchors.fill: parent
            spacing: 2
            // Title and artist, centred.
            Label {
                objectName: "mediaTitle"
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: widget.hasPlayer ? widget.title : "Nothing playing"
                color: widget.hasPlayer ? widget.theme.text : widget.theme.mutedText
                font.family: widget.fontFamily
                font.bold: true
                font.pointSize: Qt.application.font.pointSize * widget.theme.textScale * 1.15
                elide: Text.ElideRight
            }
            Label {
                objectName: "mediaArtist"
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                visible: text !== ""
                text: widget.artist
                color: widget.theme.primary
                font.family: widget.fontFamily
                font.pointSize: Qt.application.font.pointSize * widget.theme.textScale * widget.theme.detailScale
                elide: Text.ElideRight
            }
            // The buttons, large, in the middle.
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumHeight: buttons.implicitHeight
                Row {
                    id: buttons
                    anchors.centerIn: parent
                    spacing: 10
                    visible: widget.hasPlayer
                    MediaButton {
                        objectName: "mediaPrevious"
                        anchors.verticalCenter: parent.verticalCenter
                        iconName: "player-skip-back-filled"; fallback: "media-skip-backward"
                        tip: "Previous"
                        enabled: widget.hasPlayer && widget.media.canPrevious
                        Accessible.name: "Previous"
                        onClicked: widget.media.previous()
                    }
                    MediaButton {
                        objectName: "mediaPlayPause"
                        anchors.verticalCenter: parent.verticalCenter
                        main: true
                        readonly property bool playing: widget.hasPlayer && widget.media.playing
                        iconName: playing ? "player-pause-filled" : "player-play-filled"
                        fallback: playing ? "media-playback-pause" : "media-playback-start"
                        tip: playing ? "Pause" : "Play"
                        enabled: widget.hasPlayer && widget.media.canToggle
                        Accessible.name: playing ? "Pause" : "Play"
                        onClicked: widget.media.toggle()
                    }
                    MediaButton {
                        objectName: "mediaNext"
                        anchors.verticalCenter: parent.verticalCenter
                        iconName: "player-skip-forward-filled"; fallback: "media-skip-forward"
                        tip: "Next"
                        enabled: widget.hasPlayer && widget.media.canNext
                        Accessible.name: "Next"
                        onClicked: widget.media.next()
                    }
                }
            }
            // The waveform, drawn as Noctalia's bar visualiser.
            Item {
                id: wave
                objectName: "mediaWaveform"
                Layout.fillWidth: true
                Layout.preferredHeight: Math.max(10, Math.min(28, widget.height * 0.2))
                // Noctalia's geometry: bar and gap in a 2 : 1 ratio, whole pixels, the row
                // centred; with less than a pixel each, bars only, no gaps.
                readonly property int gaps: Math.max(0, widget.barCount - 1)
                readonly property bool compact: width < widget.barCount + gaps
                readonly property real bar: compact ? width / widget.barCount
                    : Math.max(1, Math.floor(width / Math.max(1, widget.barCount + gaps * 0.5)))
                readonly property real gap: compact || gaps === 0 ? 0 : Math.max(1, Math.floor(bar * 0.5))
                readonly property real used: bar * widget.barCount + gap * gaps
                readonly property real start: Math.floor(Math.max(0, (width - used) / 2))
                Repeater {
                    model: widget.barCount
                    delegate: Rectangle {
                        required property int index
                        objectName: "mediaBar"
                        readonly property real level: widget.valueAt(index)
                        // Whole pixels, at least one; even when centred, so it sits on the line.
                        readonly property real pixels: {
                            const p = Math.max(1, Math.floor(level * wave.height + 0.5));
                            return widget.centered && p > 1 ? Math.max(2, Math.round(p / 2) * 2) : p;
                        }
                        x: wave.start + index * (wave.bar + wave.gap)
                        width: wave.bar
                        height: Math.min(wave.height, pixels)
                        y: widget.centered ? Math.round((wave.height - height) / 2) : wave.height - height
                        radius: 0
                        antialiasing: false
                        color: {
                            const t = widget.barCount <= 1 ? 0 : index / (widget.barCount - 1);
                            const a = widget.color1, b = widget.color2;
                            return Qt.rgba(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t,
                                           a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t);
                        }
                    }
                }
            }
        }
    }
    WidgetChrome {
        editing: widget.editing
        theme: widget.theme
        name: "now playing"
        onDragBy: (dx, dy) => widget.dragBy(dx, dy)
        onResizeBy: (dw, dh) => widget.resizeBy(dw, dh)
        onReleased: widget.released()
        onRemoveRequested: widget.removeRequested()
    }
}

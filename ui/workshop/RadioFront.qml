import QtQuick
import QtQuick.Controls
import ".."

// The radio's front, mounted in RadioCabinet.qml. NowPlaying.qml loads it by file
// only in the Workshop theme and sets `widget` (that tile); everything here reads the
// player through it and does what its buttons do.
//   Dial window   amber glass, lit while something plays, a frequency scale, and the
//                 title and artist printed where the station names would be. The red
//                 needle stands at a place worked out from the title, so each track is
//                 "tuned" to its own station and stays there.
//   Grille        woven cloth behind gold slats; the sound's bars glow amber in it.
//   Knobs         previous, play/pause (the big one), next: brown bakelite knobs.
Item {
    id: front
    property var widget: null
    readonly property bool playing: !!widget && widget.hasPlayer && widget.media.playing
    readonly property real m: 12
    // Where the needle stands: 0.08–0.92 of the scale, from the title.
    readonly property real tuning: {
        if (!widget || !widget.hasPlayer) return 0.08;
        const text = widget.title + "|" + widget.artist;
        let n = 11;
        for (let i = 0; i < text.length; i++) n = (n * 31 + text.charCodeAt(i)) % 10007;
        return 0.08 + (n % 1000) / 1000 * 0.84;
    }

    // --- The dial window ------------------------------------------------------------
    Rectangle {
        id: dial
        objectName: "radioDial"
        x: front.m; y: front.m
        width: front.width - 2 * front.m
        height: Math.max(54, front.height * 0.40)
        radius: 8
        color: "#3b2a14"
        border.width: 2
        border.color: "#b8913f"
        // The backlit glass.
        Rectangle {
            anchors.fill: parent
            anchors.margins: 3
            radius: 6
            gradient: Gradient {
                GradientStop { position: 0.0; color: front.playing ? "#f7d58a" : "#cdb98d" }
                GradientStop { position: 1.0; color: front.playing ? "#e6a948" : "#a8926a" }
            }
            Behavior on opacity { NumberAnimation { duration: 400 } }
        }
        // The scale along the bottom.
        Item {
            id: ruler
            x: 14; width: dial.width - 28
            y: dial.height - 20; height: 14
            Repeater {
                model: 25
                Rectangle {
                    required property int index
                    x: ruler.width * index / 24 - width / 2
                    y: index % 4 === 0 ? 0 : 5
                    width: 1; height: ruler.height - y - 4
                    color: "#4a3214"
                }
            }
            Rectangle { y: ruler.height - 4; width: ruler.width; height: 1; color: "#4a3214" }
        }
        Repeater {
            model: [550, 700, 900, 1100, 1300, 1600]
            Text {
                required property int index
                required property int modelData
                x: ruler.x + ruler.width * (index * 4) / 24 - width / 2
                y: ruler.y - height + 1
                text: modelData
                color: "#4a3214"
                font.pixelSize: 8
                visible: dial.width > 180 || index % 2 === 0
            }
        }
        // The title and artist, where the station names would be.
        Text {
            objectName: "radioTitle"
            x: 10; width: dial.width - 20
            y: 5
            horizontalAlignment: Text.AlignHCenter
            text: front.widget && front.widget.hasPlayer ? front.widget.title : "Nothing playing"
            color: front.playing ? "#3a240c" : "#5a4a30"
            font.family: "serif"
            font.bold: true
            font.pixelSize: Math.max(11, Math.min(15, dial.height * 0.24))
            elide: Text.ElideRight
        }
        Text {
            objectName: "radioArtist"
            x: 10; width: dial.width - 20
            y: 5 + Math.max(11, Math.min(15, dial.height * 0.24)) + 4
            horizontalAlignment: Text.AlignHCenter
            visible: text !== "" && dial.height > 60
            text: front.widget ? front.widget.artist.toUpperCase() : ""
            color: "#6a4a20"
            font.pixelSize: 9
            font.letterSpacing: 1.4
            elide: Text.ElideRight
        }
        // The needle.
        Rectangle {
            objectName: "radioNeedle"
            x: ruler.x + ruler.width * front.tuning - 1
            y: 6
            width: 2; height: dial.height - 12
            color: "#c3261b"
            Behavior on x { NumberAnimation { duration: 900; easing.type: Easing.InOutCubic } }
        }
        // A sheen on the glass.
        Rectangle {
            x: 6; y: 4; width: dial.width * 0.45; height: 6; radius: 3
            color: Qt.rgba(1, 1, 1, 0.28)
        }
    }

    // --- The grille ---------------------------------------------------------------
    readonly property real lowerTop: dial.y + dial.height + 10
    readonly property real lowerHeight: front.height - lowerTop - front.m
    Rectangle {
        id: grille
        objectName: "radioGrille"
        x: front.m
        y: front.lowerTop
        width: Math.max(80, (front.width - 2 * front.m) * 0.50)
        height: front.lowerHeight
        radius: 8
        color: "#bfa16a"
        border.width: 2
        border.color: "#b8913f"
        clip: true
        // The woven cloth: fine cross threads.
        Repeater {
            model: Math.ceil(grille.width / 3)
            Rectangle { required property int index; x: index * 3; width: 1; height: grille.height; color: Qt.rgba(0.35, 0.25, 0.1, 0.16) }
        }
        // The sound, glowing through the cloth.
        Row {
            objectName: "radioBars"
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 3
            anchors.horizontalCenter: parent.horizontalCenter
            readonly property int count: front.widget ? front.widget.barCount : 0
            readonly property real bar: Math.max(1, (grille.width - 12) / Math.max(1, count))
            Repeater {
                model: parent.count
                Rectangle {
                    required property int index
                    width: parent.bar
                    height: Math.max(0, front.widget.valueAt(index)) * (grille.height - 6)
                    anchors.bottom: parent.bottom
                    color: Qt.rgba(1, 0.62, 0.18, 0.55)
                }
            }
        }
        // The slats.
        Repeater {
            model: Math.max(0, Math.floor((grille.height - 6) / 8))
            Rectangle {
                required property int index
                x: 4; width: grille.width - 8
                y: 6 + index * 8
                height: 3; radius: 1.5
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "#f2d98d" }
                    GradientStop { position: 1.0; color: "#9a7426" }
                }
            }
        }
    }

    // --- The knobs ----------------------------------------------------------------
    component Knob: AbstractButton {
        id: knob
        property string iconName: ""
        property string fallback: ""
        property string tip: ""
        property real diameter: 30
        width: diameter; height: diameter
        hoverEnabled: true
        focusPolicy: Qt.TabFocus
        opacity: enabled ? 1 : 0.5
        Accessible.name: tip
        background: Item {
            Rectangle {                 // its shadow on the cabinet
                x: 1.5; y: 3; width: parent.width; height: parent.height; radius: width / 2
                color: Qt.rgba(0.2, 0.12, 0.04, 0.35)
            }
            Rectangle {
                anchors.fill: parent
                radius: width / 2
                gradient: Gradient {
                    GradientStop { position: 0.0; color: knob.hovered ? "#8a5a32" : "#6f4626" }
                    GradientStop { position: 1.0; color: "#2f1a0c" }
                }
                border.width: knob.visualFocus ? 2 : 1
                border.color: knob.visualFocus ? "#2c4f8f" : "#21120a"
                scale: knob.down ? 0.95 : 1
                // A gold cap in the middle.
                Rectangle {
                    anchors.centerIn: parent
                    width: parent.width * 0.62; height: width; radius: width / 2
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: "#7c5230" }
                        GradientStop { position: 1.0; color: "#4a2c16" }
                    }
                }
            }
        }
        contentItem: Item {
            NoctaliaIcon {
                anchors.centerIn: parent
                theme: front.widget ? front.widget.theme : null
                name: knob.iconName
                fallbackName: knob.fallback
                size: knob.diameter * 0.36
                color: "#f3e3bf"
            }
        }
        ThemedToolTip { theme: front.widget ? front.widget.theme : null; visible: knob.hovered && knob.tip !== "" && front.widget !== null; text: knob.tip }
    }
    Item {
        id: knobs
        x: grille.x + grille.width + 8
        y: front.lowerTop
        width: front.width - front.m - x
        height: front.lowerHeight
        readonly property real big: Math.max(30, Math.min(48, height * 0.72, width * 0.36))
        Row {
            anchors.centerIn: parent
            spacing: Math.max(4, Math.min(10, (knobs.width - knobs.big * 1.0 - knobs.big * 0.72 * 2) / 2))
            Knob {
                objectName: "radioPrevious"
                anchors.verticalCenter: parent.verticalCenter
                diameter: knobs.big * 0.72
                iconName: "player-skip-back-filled"; fallback: "media-skip-backward"
                tip: "Previous"
                enabled: !!front.widget && front.widget.hasPlayer && front.widget.media.canPrevious
                onClicked: front.widget.media.previous()
            }
            Knob {
                objectName: "radioPlayPause"
                anchors.verticalCenter: parent.verticalCenter
                diameter: knobs.big
                iconName: front.playing ? "player-pause-filled" : "player-play-filled"
                fallback: front.playing ? "media-playback-pause" : "media-playback-start"
                tip: front.playing ? "Pause" : "Play"
                enabled: !!front.widget && front.widget.hasPlayer && front.widget.media.canToggle
                onClicked: front.widget.media.toggle()
            }
            Knob {
                objectName: "radioNext"
                anchors.verticalCenter: parent.verticalCenter
                diameter: knobs.big * 0.72
                iconName: "player-skip-forward-filled"; fallback: "media-skip-forward"
                tip: "Next"
                enabled: !!front.widget && front.widget.hasPlayer && front.widget.media.canNext
                onClicked: front.widget.media.next()
            }
        }
    }
}

import QtQuick
import QtQuick.Controls
import QtQuick.Shapes
import ".."

// The system toggles in the Workshop theme: the controls of an instrument panel,
// mounted on ControlPlate.qml. Loaded by SystemToggles.qml only while the Workshop theme
// is chosen; it sets `area` (that tile), and everything here reads and changes the
// desktop through it, exactly as the ordinary buttons do.
//   Toggle switches   Wi-Fi, Bluetooth, Sound (on when not muted), Night light, Do Not
//                     Disturb, Caffeine: a bat-handle switch, up for on, under a lamp lit
//                     when on with the function's symbol on its glass; click to switch.
//                     No lettering; each names itself in its tooltip and to screen readers.
//   Faders            Brightness and Volume: drag the cap, click along the slot, or scroll.
//   Rotary knob       Power profile: Saver, Balanced, Performance; click a name, click the
//                     knob for the next, or scroll.
//   Red push button   Power: Noctalia's power menu (Puck's own if that fails). Unlabelled.
// Hidden toggles (the tile's settings) are left off here too.
Item {
    id: deck
    property var area: null
    readonly property var system: area ? area.system : null
    readonly property var dnd: area ? area.dnd : null
    function shown(name) { return !!area && area.hiddenButtons.indexOf(name) < 0; }
    // The room for the switches: the plate's height above the faders and the knob.
    readonly property real lowerHeight: 80
    readonly property real stationHeight: Math.max(44, Math.min(96, height - lowerHeight - 6))
    readonly property real stationWidth: Math.max(34, Math.min(58, (width - 4) / 6 - 4))

    // Engraved lettering: dark, with a light edge below it.
    component Engraved: Text {
        color: "#2e3237"
        font.pixelSize: 9
        font.bold: true
        font.letterSpacing: 1.2
        style: Text.Raised
        styleColor: Qt.rgba(1, 1, 1, 0.55)
        horizontalAlignment: Text.AlignHCenter
    }

    // One switched function: a chrome bat-handle toggle switch
    // in a threaded bushing and hex nut, up for on and down for off, with an indicator lamp
    // above it that is lit in its colour when on and carries the function's symbol on its
    // glass. Click anywhere on it to switch. Its name is in its tooltip and for screen
    // readers. Sized by the room the plate gives it (deck.stationWidth/Height).
    component Station: AbstractButton {
        id: station
        property string label: ""
        property string stateText: ""
        property string symbol: ""          // Noctalia's icon name
        property string fallbackSymbol: ""  // the desktop theme's icon name
        property bool on: false
        property bool available: true
        property color glow: "#59d36a"
        width: deck.stationWidth
        height: deck.stationHeight
        enabled: available
        hoverEnabled: true
        focusPolicy: Qt.StrongFocus
        checked: on
        Accessible.role: Accessible.CheckBox
        Accessible.checked: on
        Accessible.name: label + ", " + stateText
        opacity: available ? 1 : 0.55
        ThemedToolTip { theme: deck.area ? deck.area.theme : null; visible: station.hovered && deck.area !== null; text: station.label + ": " + station.stateText }
        background: null
        // The lamp's bezel, and the room left below it for the switch.
        readonly property real bezelSize: Math.max(20, Math.min(30, height * 0.36, width * 0.62))
        readonly property real switchTop: bezelSize + 3
        readonly property real switchRoom: height - switchTop
        readonly property real s: Math.min(width, switchRoom)     // the switch's scale
        contentItem: Item {
            // --- The lamp ---
            Rectangle {                 // its glow on the plate when lit
                anchors.centerIn: lampBezel
                width: station.bezelSize + 14; height: width; radius: width / 2
                visible: station.on
                color: Qt.alpha(station.glow, 0.2)
                Rectangle { anchors.centerIn: parent; width: parent.width + 10; height: width; radius: width / 2; color: Qt.alpha(station.glow, 0.09); z: -1 }
            }
            Rectangle {
                id: lampBezel
                objectName: "stationLamp"
                anchors.horizontalCenter: parent.horizontalCenter
                y: 0
                width: station.bezelSize; height: width; radius: width / 2
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "#f1f3f5" }
                    GradientStop { position: 1.0; color: "#6e747b" }
                }
                border.width: station.visualFocus ? 2 : 0.8
                border.color: station.visualFocus ? "#2c4f8f" : "#4c5157"
                readonly property bool lit: station.on
                Rectangle {             // the lens
                    id: lens
                    anchors.centerIn: parent
                    width: parent.width * 0.76; height: width; radius: width / 2
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: station.on ? Qt.lighter(station.glow, 1.6) : Qt.darker(station.glow, 3.2) }
                        GradientStop { position: 0.6; color: station.on ? station.glow : Qt.darker(station.glow, 4.2) }
                        GradientStop { position: 1.0; color: station.on ? Qt.darker(station.glow, 1.3) : Qt.darker(station.glow, 5.5) }
                    }
                    border.width: 0.8
                    border.color: Qt.rgba(0, 0, 0, 0.55)
                    // The symbol, printed on the glass: dark on a lit lens, faint on a dark one.
                    Loader {
                        objectName: "stationSymbol"
                        anchors.centerIn: parent
                        active: deck.area !== null && station.symbol !== ""
                        sourceComponent: NoctaliaIcon {
                            theme: deck.area.theme
                            size: Math.round(lens.width * 0.62)
                            name: station.symbol
                            fallbackName: station.fallbackSymbol
                            color: station.on ? Qt.rgba(0.08, 0.06, 0.04, 0.72) : Qt.rgba(1, 1, 1, 0.34)
                        }
                    }
                    Rectangle {          // a glint on the glass
                        x: parent.width * 0.2; y: parent.height * 0.14
                        width: parent.width * 0.3; height: parent.height * 0.2; radius: height / 2
                        color: Qt.rgba(1, 1, 1, station.on ? 0.6 : 0.25)
                    }
                }
            }
            // --- The toggle switch, seen from the front ---
            Item {
                id: toggleSwitch
                objectName: "stationSwitch"
                x: (parent.width - width) / 2
                y: station.switchTop
                width: station.s; height: station.switchRoom
                readonly property real cx: width / 2
                readonly property real cy: height / 2
                // The hex nut.
                Shape {
                    anchors.fill: parent
                    preferredRendererType: Shape.CurveRenderer
                    ShapePath {
                        readonly property real r: station.s * 0.36
                        strokeColor: "#4d5258"
                        strokeWidth: 0.8
                        fillGradient: LinearGradient {
                            x1: toggleSwitch.cx - station.s * 0.36; y1: toggleSwitch.cy - station.s * 0.36
                            x2: toggleSwitch.cx + station.s * 0.36; y2: toggleSwitch.cy + station.s * 0.36
                            GradientStop { position: 0.0; color: "#f3f5f7" }
                            GradientStop { position: 0.55; color: "#a9afb6" }
                            GradientStop { position: 1.0; color: "#5c6268" }
                        }
                        startX: toggleSwitch.cx + r; startY: toggleSwitch.cy
                        PathLine { x: toggleSwitch.cx + station.s * 0.18; y: toggleSwitch.cy - station.s * 0.312 }
                        PathLine { x: toggleSwitch.cx - station.s * 0.18; y: toggleSwitch.cy - station.s * 0.312 }
                        PathLine { x: toggleSwitch.cx - station.s * 0.36; y: toggleSwitch.cy }
                        PathLine { x: toggleSwitch.cx - station.s * 0.18; y: toggleSwitch.cy + station.s * 0.312 }
                        PathLine { x: toggleSwitch.cx + station.s * 0.18; y: toggleSwitch.cy + station.s * 0.312 }
                        PathLine { x: toggleSwitch.cx + station.s * 0.36; y: toggleSwitch.cy }
                    }
                }
                // The threaded bushing: a chrome barrel with its threads as rings.
                Rectangle {
                    anchors.centerIn: parent
                    width: station.s * 0.5; height: width; radius: width / 2
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: "#e9ecef" }
                        GradientStop { position: 1.0; color: "#61676d" }
                    }
                    border.width: 0.8
                    border.color: "#3e4348"
                    Repeater {
                        model: 3
                        Rectangle {
                            required property int index
                            anchors.centerIn: parent
                            width: parent.width * (0.84 - index * 0.16); height: width; radius: width / 2
                            color: "transparent"
                            border.width: 0.7
                            border.color: Qt.rgba(0.2, 0.22, 0.25, 0.55)
                        }
                    }
                    Rectangle {         // the hole the lever comes out of
                        anchors.centerIn: parent
                        width: parent.width * 0.34; height: width; radius: width / 2
                        color: "#1b1d20"
                    }
                }
                // The lever: a tapered chrome bat, thrown up (on) or down (off). It is one
                // drawing flipped about the bushing, so it swings through the middle.
                Item {
                    id: lever
                    objectName: "stationLever"
                    readonly property real tip: Math.max(5, station.s * 0.2)
                    readonly property real base: Math.max(3, station.s * 0.12)
                    readonly property real length: Math.max(8, toggleSwitch.height / 2 - 1)
                    readonly property bool up: station.on
                    x: toggleSwitch.cx - tip / 2
                    y: toggleSwitch.cy - length
                    width: tip; height: length
                    transform: Scale {
                        origin.x: lever.tip / 2; origin.y: lever.length
                        yScale: lever.up ? 1 : -1
                        Behavior on yScale { NumberAnimation { duration: 140; easing.type: Easing.InOutQuad } }
                    }
                    Shape {                 // its shadow on the plate
                        x: 2.5; y: 2
                        width: lever.tip; height: lever.length
                        opacity: 0.35
                        preferredRendererType: Shape.CurveRenderer
                        ShapePath {
                            strokeColor: "transparent"
                            fillColor: "#000000"
                            startX: (lever.tip - lever.base) / 2; startY: lever.length
                            PathLine { x: 0; y: lever.tip / 2 }
                            PathArc { x: lever.tip; y: lever.tip / 2; radiusX: lever.tip / 2; radiusY: lever.tip / 2 }
                            PathLine { x: (lever.tip + lever.base) / 2; y: lever.length }
                        }
                    }
                    Shape {
                        anchors.fill: parent
                        preferredRendererType: Shape.CurveRenderer
                        ShapePath {
                            strokeColor: "#50555b"
                            strokeWidth: 0.7
                            fillGradient: LinearGradient {
                                x1: 0; y1: 0; x2: lever.tip; y2: 0
                                GradientStop { position: 0.0; color: "#7b8187" }
                                GradientStop { position: 0.35; color: "#f7f8f9" }
                                GradientStop { position: 0.6; color: "#c3c8cd" }
                                GradientStop { position: 1.0; color: "#5f656b" }
                            }
                            startX: (lever.tip - lever.base) / 2; startY: lever.length
                            PathLine { x: 0; y: lever.tip / 2 }
                            PathArc { x: lever.tip; y: lever.tip / 2; radiusX: lever.tip / 2; radiusY: lever.tip / 2 }
                            PathLine { x: (lever.tip + lever.base) / 2; y: lever.length }
                        }
                    }
                    Rectangle {             // the light on its rounded end
                        x: lever.tip * 0.22; y: lever.tip * 0.12
                        width: lever.tip * 0.32; height: lever.tip * 0.5; radius: width / 2
                        color: Qt.rgba(1, 1, 1, 0.75)
                    }
                }
            }
        }
    }

    // A fader: an engraved name above a slot with ticks, and a knurled cap.
    component Fader: Item {
        id: fader
        property string label: ""
        property real level: 0
        property bool available: true
        property string objectTag: ""
        signal moved(real value)
        height: 34
        opacity: available ? 1 : 0.55
        Accessible.role: Accessible.Slider
        Accessible.name: label + ", " + Math.round(level * 100) + " %"
        Engraved {
            id: faderName
            x: 2; y: 0
            horizontalAlignment: Text.AlignLeft
            text: fader.label.toUpperCase()
        }
        Item {
            id: track
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: faderName.bottom
            anchors.topMargin: 2
            anchors.bottom: parent.bottom
            readonly property real travel: width - cap.width
            // Ticks above and below the slot.
            Repeater {
                model: 11
                Rectangle {
                    required property int index
                    x: cap.width / 2 + track.travel * index / 10 - 0.5
                    y: index % 5 === 0 ? 2 : 5
                    width: 1
                    height: parent.height - 2 * y
                    color: Qt.rgba(0.15, 0.17, 0.2, index % 5 === 0 ? 0.55 : 0.3)
                }
            }
            // The slot.
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                x: cap.width / 2 - 3
                width: track.travel + 6
                height: 6
                radius: 3
                color: "#1d1f22"
                border.width: 1
                border.color: Qt.rgba(1, 1, 1, 0.35)
            }
            // The cap.
            Rectangle {
                id: cap
                objectName: "fader_" + fader.objectTag
                width: 16
                height: parent.height
                x: track.travel * Math.max(0, Math.min(1, fader.level))
                radius: 3
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "#3c4046" }
                    GradientStop { position: 0.5; color: "#26292d" }
                    GradientStop { position: 1.0; color: "#17191c" }
                }
                border.width: 1
                border.color: "#0f1012"
                Rectangle { anchors.horizontalCenter: parent.horizontalCenter; width: 2; height: parent.height - 8; anchors.verticalCenter: parent.verticalCenter; color: "#e9eef2"; opacity: 0.85 }
            }
            MouseArea {
                anchors.fill: parent
                enabled: fader.available
                cursorShape: Qt.PointingHandCursor
                function set(x) { fader.moved(Math.max(0, Math.min(1, (x - cap.width / 2) / track.travel))); }
                onPressed: mouse => set(mouse.x)
                onPositionChanged: mouse => { if (pressed) set(mouse.x); }
                onWheel: wheel => {
                    if (wheel.angleDelta.y === 0) return;
                    fader.moved(Math.max(0, Math.min(1, fader.level + (wheel.angleDelta.y > 0 ? 0.05 : -0.05))));
                }
            }
        }
    }

    readonly property var profiles: ["power-saver", "balanced", "performance"]
    readonly property var profileNames: ["SAVER", "BAL", "PERF"]
    readonly property string profile: system ? (system.powerProfile || "") : ""
    readonly property bool profileAvailable: !!(system && system.powerProfileAvailable)
    function chooseProfile(index) {
        if (!profileAvailable) return;
        const i = (index + profiles.length) % profiles.length;
        if (profiles[i] !== profile) system.setPowerProfile(profiles[i]);
    }

    // --- The lamps, across the top ----------------------------------------------------
    Row {
        id: lamps
        objectName: "deckLamps"
        anchors.horizontalCenter: parent.horizontalCenter
        // In the middle of the room above the faders and the knob.
        y: Math.max(0, (deck.height - deck.lowerHeight - 4 - height) / 2)
        // Spread evenly across the plate, whatever is hidden.
        readonly property int count: children.filter(c => c.visible).length
        spacing: count > 1 ? Math.max(2, Math.min(48, (deck.width - 4 - count * deck.stationWidth) / (count - 1))) : 0
        Station {
            objectName: "lampWifi"
            symbol: "wifi"
            fallbackSymbol: "network-wireless"
            visible: deck.shown("toggleWifi")
            label: "Wi-Fi"
            glow: "#59d36a"
            available: !!deck.system && deck.system.wifiAvailable
            on: !!deck.system && deck.system.wifiOn
            stateText: !available ? "Unavailable" : on ? "On" : "Off"
            onClicked: deck.system.setWifi(!on)
        }
        Station {
            objectName: "lampBluetooth"
            symbol: "bluetooth"
            fallbackSymbol: "bluetooth-active"
            visible: deck.shown("toggleBluetooth")
            label: "Bluetooth"
            glow: "#4f9bff"
            available: !!deck.system && deck.system.bluetoothAvailable
            on: !!deck.system && deck.system.bluetoothOn
            stateText: !available ? "Unavailable" : on ? "On" : "Off"
            onClicked: deck.system.setBluetooth(!on)
        }
        Station {
            objectName: "lampSound"
            symbol: "volume-high"
            fallbackSymbol: "audio-volume-high"
            visible: deck.shown("toggleAudio")
            label: "Sound"
            glow: "#59d36a"
            available: !!deck.system && deck.system.audioAvailable
            on: available && !deck.system.muted
            stateText: !available ? "Unavailable" : deck.system.muted ? "Muted" : "On"
            onClicked: deck.system.setMuted(!deck.system.muted)
        }
        Station {
            objectName: "lampNight"
            symbol: "nightlight-on"
            fallbackSymbol: "weather-clear-night"
            visible: deck.shown("toggleNightLight")
            label: "Night"
            glow: "#ffb23e"
            on: !!deck.system && deck.system.nightLightOn
            stateText: !deck.system || !deck.system.nightLightKnown ? "Not known yet" : on ? "On" : "Off"
            onClicked: deck.system.setNightLight(!on)
        }
        Station {
            objectName: "lampDnd"
            symbol: "bell-off"
            fallbackSymbol: "notifications-disabled"
            visible: deck.shown("toggleDnd") && deck.dnd !== null
            label: "Quiet"
            glow: "#ff5a4a"
            available: deck.dnd !== null && deck.dnd.available
            on: available && deck.dnd.on
            stateText: !available ? "Unavailable" : on ? "Do Not Disturb on" : "Do Not Disturb off"
            onClicked: deck.dnd.set(!on)
        }
        Station {
            objectName: "lampCaffeine"
            symbol: "coffee"
            fallbackSymbol: "caffeine-cup-full"
            visible: deck.shown("toggleCaffeine")
            label: "Awake"
            glow: "#ff8a3d"
            on: !!deck.system && !!deck.system.caffeineOn
            stateText: (on ? "Kept awake" : "Sleeps as usual") + (!deck.system || deck.system.caffeineKnown ? "" : " (not known yet)")
            onClicked: deck.system.setCaffeine(!on)
        }
    }

    // --- Faders, bottom left ----------------------------------------------------------
    // They end short of the knob, so nothing on the plate overlaps.
    Column {
        objectName: "deckFaders"
        anchors.left: parent.left
        anchors.leftMargin: 4
        anchors.right: knobArea.visible ? knobArea.left : power.visible ? power.left : parent.right
        anchors.rightMargin: 14
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 2
        spacing: 6
        Fader {
            visible: deck.shown("toggleBrightness")
            width: parent.width
            objectTag: "brightness"
            label: "Bright"
            available: !!deck.system && deck.system.brightnessAvailable
            level: deck.system ? deck.system.brightness : 0
            onMoved: value => deck.system.setBrightness(value)
        }
        Fader {
            visible: deck.shown("toggleAudio")
            width: parent.width
            objectTag: "volume"
            label: "Volume"
            available: !!deck.system && deck.system.audioAvailable
            level: deck.system ? deck.system.volume : 0
            onMoved: value => deck.system.setVolume(value)
        }
    }

    // --- The power-profile knob and the power button, bottom right -------------------------
    Item {
        id: knobArea
        objectName: "deckKnob"
        visible: deck.shown("togglePowerProfile")
        anchors.right: power.visible ? power.left : parent.right
        anchors.rightMargin: 6
        anchors.bottom: parent.bottom
        width: 104
        height: 80
        opacity: deck.profileAvailable ? 1 : 0.55
        Accessible.role: Accessible.Dial
        Accessible.name: "Power profile, " + (deck.area ? deck.area.profileName(deck.profile) : deck.profile)
        readonly property int index: Math.max(0, deck.profiles.indexOf(deck.profile))
        readonly property real angle: [-55, 0, 55][index]
        // The names around the top of the knob; click one to choose it.
        Repeater {
            model: 3
            Engraved {
                required property int index
                readonly property real a: ([-55, 0, 55][index] - 90) * Math.PI / 180
                x: knobArea.width / 2 + Math.cos(a) * 38 - width / 2
                y: 54 + Math.sin(a) * 38 - height / 2
                text: deck.profileNames[index]
                color: index === knobArea.index ? "#1d3f7a" : "#2e3237"
                MouseArea { anchors.fill: parent; anchors.margins: -4; onClicked: deck.chooseProfile(index) }
            }
        }
        // The knob: a knurled edge, a cap and a pointer line.
        Item {
            id: knob
            width: 46; height: 46
            x: (knobArea.width - width) / 2
            y: 54 - height / 2
            rotation: knobArea.angle
            Behavior on rotation { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
            Rectangle {
                anchors.fill: parent
                radius: width / 2
                color: "#1a1c1f"
                border.width: 1
                border.color: "#0b0c0d"
            }
            Repeater {                  // the grip
                model: 24
                Rectangle {
                    required property int index
                    x: knob.width / 2 - 1
                    y: 0
                    width: 2; height: 5
                    color: Qt.rgba(1, 1, 1, 0.18)
                    transform: Rotation { origin.x: 1; origin.y: knob.height / 2; angle: index * 15 }
                }
            }
            Rectangle {
                anchors.centerIn: parent
                width: 34; height: 34; radius: 17
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "#4a4e55" }
                    GradientStop { position: 1.0; color: "#1f2125" }
                }
            }
            Rectangle {                 // the pointer
                anchors.horizontalCenter: parent.horizontalCenter
                y: 7; width: 3; height: 13; radius: 1.5
                color: "#f2f4f6"
            }
        }
        MouseArea {
            x: knob.x; y: knob.y; width: knob.width; height: knob.height
            cursorShape: Qt.PointingHandCursor
            onClicked: deck.chooseProfile(knobArea.index + 1)
            onWheel: wheel => { if (wheel.angleDelta.y !== 0) deck.chooseProfile(knobArea.index + (wheel.angleDelta.y > 0 ? 1 : -1)); }
        }
        ThemedToolTip {
            theme: deck.area ? deck.area.theme : null
            visible: knobHover.hovered && deck.area !== null
            text: "Power profile: " + (deck.area ? deck.area.profileName(deck.profile) : "")
        }
        HoverHandler { id: knobHover }
    }
    AbstractButton {
        id: power
        objectName: "deckPower"
        visible: deck.shown("togglePower")
        anchors.right: parent.right
        anchors.rightMargin: 4
        anchors.bottom: parent.bottom
        width: 50
        height: 50
        hoverEnabled: true
        Accessible.name: "Power: lock, restart…"
        ThemedToolTip { theme: deck.area ? deck.area.theme : null; visible: power.hovered && deck.area !== null; text: "Power: lock, restart…" }
        background: null
        onClicked: {
            if (deck.system.openPowerMenu) deck.system.openPowerMenu(() => deck.area.powerMenu.open());
            else deck.area.powerMenu.open();
        }
        contentItem: Item {
            Rectangle {                 // the guard ring
                anchors.horizontalCenter: parent.horizontalCenter
                y: 4
                width: 42; height: 42; radius: 21
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "#dfe3e6" }
                    GradientStop { position: 1.0; color: "#5e646b" }
                }
                border.width: power.visualFocus ? 2 : 0.8
                border.color: power.visualFocus ? "#2c4f8f" : "#3f444a"
                Rectangle {             // the button
                    anchors.centerIn: parent
                    anchors.verticalCenterOffset: power.down ? 1.5 : 0
                    width: power.down ? 29 : 30; height: width; radius: width / 2
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: power.hovered ? "#ff7a66" : "#f2604c" }
                        GradientStop { position: 1.0; color: "#9e2416" }
                    }
                    border.width: 1
                    border.color: "#6b160c"
                    Rectangle { x: 7; y: 5; width: 10; height: 6; radius: 3; color: Qt.rgba(1, 1, 1, 0.45) }
                }
            }
        }
    }
}

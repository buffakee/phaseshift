import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// The system toggles tile: one button per toggle, each showing its state.
//   Wi-Fi, Bluetooth   click switches on or off
//   Brightness         scroll over it, or drag its slider (shown while pointed at)
//   Audio              click its icon to mute or unmute; scroll or drag for the volume
//   Night light        click switches on or off; its strength is set in Noctalia
//   Do Not Disturb     click switches Noctalia's own Do Not Disturb (`dnd` is
//                      DoNotDisturb.qml, the same one the notifications bell uses)
//   Power profile      click opens a menu: Power saver, Balanced, Performance
//   Caffeine           click keeps the screen awake, or lets it sleep again
//   Power              click opens Noctalia's own power menu. Only when that
//                      fails: Puck's menu, Lock / Suspend / Log out / Restart / Shut
//                      down, the last three needing a second click to confirm
// Everything it shows and does goes through `system` (SystemControls.qml in the
// real window; a pretend object in ui/tests/tst_system_toggles.qml).
// Look (from the reference design): each toggle is its icon in an outlined
// rounded square, filled with the theme's accent colour when on. No text: the name
// and state appear only as a tooltip while pointing at it (and to screen readers).
// Icons are Noctalia's own, chosen the way Noctalia 5.4.1 chooses them for the same
// state (NoctaliaIcon.qml). `fallbackIcon` is the desktop
// icon-theme name used when Noctalia's icons are not installed.
//
// In the Workshop theme the tile is an instrument panel instead: a brushed
// aluminium plate (ui/workshop/ControlPlate.qml) with indicator lamps, faders, a rotary
// knob for the power profile and a red power button (ui/workshop/ControlDeck.qml). Both
// load only in that theme; they do the same things through `system` and `dnd`.
Tile {
    id: area
    required property var system
    required property var placement
    property var dnd: null
    property bool editing: false
    readonly property alias powerMenu: powerMenu
    signal sourceRequested()
    signal removeRequested()
    signal placementRequested(var placement)

    readonly property bool onDesk: theme.workshop
    workshopFaceSource: Qt.resolvedUrl("workshop/ControlPlate.qml")
    padding: onDesk ? 22 : theme.padding
    // Workshop: less above and below, so the switches have room on a short plate.
    topPadding: onDesk ? 14 : padding
    bottomPadding: onDesk ? 14 : padding

    // Its own settings: `hidden`, the buttons left off this tile (by name, as in
    // crates/puck-core/src/layout.rs TOGGLE_NAMES).
    property var options: ({})
    readonly property var buttonNames: ({ wifi: "toggleWifi", bluetooth: "toggleBluetooth",
        brightness: "toggleBrightness", audio: "toggleAudio", night_light: "toggleNightLight", dnd: "toggleDnd",
        power_profile: "togglePowerProfile", caffeine: "toggleCaffeine", power: "togglePower" })
    readonly property var hiddenButtons: (options.hidden || []).map(name => buttonNames[name])
    readonly property int shownCount: Math.max(1, 9 - hiddenButtons.length)
    // 1, 2 or 3 columns: whichever gives the biggest buttons (a shorter
    // tile lays them out in more columns). A button is at most 48 px
    // high, and its icon square about 1.25 times as wide as high.
    function buttonFor(columns) {
        const across = (availableWidth - (columns - 1) * 6) / columns, rows = Math.ceil(shownCount / columns);
        if (availableHeight < rows * 26 + (rows - 1) * 2) return -1;    // not even the smallest buttons fit
        return Math.min(48, availableHeight / Math.ceil(shownCount / columns) - 2, (across - 2) / 1.25);
    }
    readonly property int columns: {
        const best = [1, 2, 3].reduce((best, c) => buttonFor(c) > buttonFor(best) + 1 ? c : best, 1);
        return buttonFor(best) < 0 ? 3 : best;      // nothing fits: the most compact
    }
    readonly property int rows: Math.ceil(shownCount / columns)
    // Room for each row (with its gap) decides the size: full size (48 px buttons)
    // from 56 px, smaller icon squares (34 px) from 42 px, smaller again (26 px) below.
    readonly property real rowRoom: availableHeight / rows
    readonly property bool compact: rowRoom < 56 || availableWidth / columns < 64
    readonly property bool tight: compact && rowRoom < 42
    function percent(v) { return Math.round(v * 100) + " %"; }
    function profileName(profile) {
        return profile === "power-saver" ? "Power saver" : profile === "performance" ? "Performance"
             : profile === "balanced" ? "Balanced" : profile;
    }

    // One toggle button. `on` colours it like a switched-on control.
    component Toggle: AbstractButton {
        visible: area.hiddenButtons.indexOf(objectName) < 0
        id: toggle
        property string iconName: ""
        property string fallbackIcon: ""
        property string label: ""
        property string stateText: ""
        property bool on: false
        property bool available: true
        property bool clickable: true
        property bool hasLevel: false
        property real level: 0
        signal levelMoved(real value)
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumHeight: area.tight ? 26 : area.compact ? 34 : 48
        enabled: available
        focusPolicy: clickable ? Qt.StrongFocus : Qt.NoFocus
        hoverEnabled: true
        Accessible.role: clickable ? Accessible.Button : Accessible.StaticText
        Accessible.name: label + ", " + stateText
        // The name and state, shown only while pointing at the toggle.
        property string tooltipExtra: ""
        readonly property string tooltipText: label + ": " + stateText + (tooltipExtra ? "\n" + tooltipExtra : "")
        ThemedToolTip { objectName: "toggleTip"; theme: area.theme; visible: parent.hovered; text: parent.tooltipText }
        opacity: enabled ? 1 : 0.5
        background: Rectangle {
            radius: area.theme.controlRadius
            color: "transparent"
            border.width: toggle.visualFocus ? 2 : 0
            border.color: area.theme.primary
        }
        // The level's slider shows only while the toggle is pointed at:
        // the icon square moves to the left and the slider takes the rest of the row,
        // so nothing else moves. Clicking the square still mutes (audio).
        HoverHandler { id: toggleHover }
        readonly property bool sliding: hasLevel && available
            && (toggleHover.hovered || levelSlider.pressed || levelSlider.activeFocus)
        contentItem: Item {
            implicitHeight: iconBox.height
            Rectangle {
                id: iconBox
                objectName: "toggleIconBox"
                anchors.verticalCenter: parent.verticalCenter
                readonly property real wide: Math.min(area.compact ? 44 : 56, toggle.width)
                width: toggle.sliding ? height : wide
                height: area.tight ? 24 : area.compact ? 30 : 44
                x: toggle.sliding ? 0 : (parent.width - width) / 2
                Behavior on x { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
                Behavior on width { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
                radius: area.theme.controlRadius
                // The outline: the theme's outline colour, the accent when on.
                border.width: Math.max(1, area.theme.borderWidth)
                border.color: toggle.on ? area.theme.primary : area.theme.outlineVariant
                color: toggle.on ? area.theme.primary
                     : toggle.clickable && toggle.hovered ? area.theme.surfaceContainerHigh : "transparent"
                NoctaliaIcon {
                    objectName: "toggleIcon"
                    anchors.centerIn: parent
                    theme: area.theme
                    size: area.tight ? 16 : area.compact ? 18 : 24
                    name: toggle.iconName
                    fallbackName: toggle.fallbackIcon
                    color: toggle.on ? area.theme.primaryText : area.theme.text
                }
            }
            Slider {
                id: levelSlider
                objectName: "toggleSlider"
                anchors.left: iconBox.right
                anchors.leftMargin: 6
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                visible: toggle.hasLevel && opacity > 0
                opacity: toggle.sliding ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: 120 } }
                from: 0; to: 1
                value: toggle.level
                enabled: toggle.available
                Accessible.name: toggle.label + " level"
                onMoved: toggle.levelMoved(value)
            }
        }
        // Scrolling over a toggle with a level changes it by 5 %.
        WheelHandler {
            enabled: toggle.hasLevel && toggle.available
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: event => {
                if (event.angleDelta.y === 0) return;
                toggle.levelMoved(Math.max(0, Math.min(1, toggle.level + (event.angleDelta.y > 0 ? 0.05 : -0.05))));
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        // The Workshop panel's controls, loaded only in that theme.
        Loader {
            objectName: "workshopDeck"
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: area.onDesk
            active: area.onDesk
            source: area.onDesk ? Qt.resolvedUrl("workshop/ControlDeck.qml") : ""
            onLoaded: item.area = area
        }
        GridLayout {
            visible: !area.onDesk
            Layout.fillWidth: true
            Layout.fillHeight: true
            columns: area.columns
            rowSpacing: area.tight ? 2 : 8
            columnSpacing: area.columns > 1 && area.compact ? 6 : 8
            Toggle {
                objectName: "toggleWifi"
                // As Noctalia's Wi-Fi shortcut: off, on, or no network service to ask.
                iconName: !available ? "wifi-question" : on ? "wifi" : "wifi-off"
                fallbackIcon: area.system.wifiOn ? "network-wireless" : "network-wireless-disabled"
                label: "Wi-Fi"
                available: area.system.wifiAvailable
                on: area.system.wifiOn
                stateText: !available ? "Unavailable" : on ? "On" : "Off"
                onClicked: area.system.setWifi(!on)
            }
            Toggle {
                objectName: "toggleBluetooth"
                iconName: on ? "bluetooth" : "bluetooth-off"
                fallbackIcon: area.system.bluetoothOn ? "bluetooth-active" : "bluetooth-disabled"
                label: "Bluetooth"
                available: area.system.bluetoothAvailable
                on: area.system.bluetoothOn
                stateText: !available ? "Unavailable" : on ? "On" : "Off"
                onClicked: area.system.setBluetooth(!on)
            }
            Toggle {
                objectName: "toggleBrightness"
                // As Noctalia's brightness display: the lower sun under 40 %.
                iconName: level < 0.4 ? "brightness-low" : "brightness-high"
                fallbackIcon: "display-brightness"
                label: "Brightness"
                clickable: false
                hasLevel: true
                available: area.system.brightnessAvailable
                level: area.system.brightness
                stateText: available ? area.percent(level) : "Unavailable"
                onLevelMoved: value => area.system.setBrightness(value)
            }
            Toggle {
                objectName: "toggleAudio"
                // As Noctalia's volume display: muted or 0 %, under 40 %, or louder.
                iconName: area.system.muted || Math.round(level * 100) === 0 ? "volume-mute"
                        : level < 0.4 ? "volume-low" : "volume-high"
                fallbackIcon: area.system.muted ? "audio-volume-muted" : "audio-volume-high"
                label: "Audio"
                hasLevel: true
                available: area.system.audioAvailable
                on: available && !area.system.muted
                level: area.system.volume
                stateText: !available ? "Unavailable" : area.system.muted ? "Muted" : area.percent(level)
                onClicked: area.system.setMuted(!area.system.muted)
                onLevelMoved: value => area.system.setVolume(value)
            }
            Toggle {
                objectName: "toggleNightLight"
                iconName: on ? "nightlight-on" : "nightlight-off"
                fallbackIcon: "weather-clear-night"
                label: "Night light"
                on: area.system.nightLightOn
                // Noctalia does not say whether night light is on.
                stateText: !area.system.nightLightKnown ? "Not known yet" : on ? "On" : "Off"
                tooltipExtra: area.system.nightLightKnown ? "" : "Shows what was last switched here. Its strength is set in Noctalia."
                onClicked: area.system.setNightLight(!on)
            }
            Toggle {
                objectName: "toggleDnd"
                visible: area.dnd !== null
                iconName: on ? "bell-off" : "bell"
                fallbackIcon: on ? "notifications-disabled" : "preferences-system-notifications"
                label: "Do Not Disturb"
                available: area.dnd !== null && area.dnd.available
                on: available && area.dnd.on
                stateText: !available ? "Unavailable" : on ? "On" : "Off"
                tooltipExtra: available ? "Noctalia's own: its pop-ups stop" : ""
                onClicked: area.dnd.set(!on)
            }
            Toggle {
                objectName: "togglePowerProfile"
                // Tabler icons (Noctalia's icon font) for each profile: a leaf, scales, a gauge.
                iconName: profile === "power-saver" ? "leaf" : profile === "performance" ? "gauge" : "scale"
                fallbackIcon: profile === "power-saver" ? "power-profile-power-saver-symbolic"
                            : profile === "performance" ? "power-profile-performance-symbolic"
                            : "power-profile-balanced-symbolic"
                readonly property string profile: area.system.powerProfile || ""
                label: "Power profile"
                available: !!area.system.powerProfileAvailable
                on: profile === "performance" || profile === "power-saver"
                stateText: !available ? "Unavailable" : area.profileName(profile)
                tooltipExtra: available ? "Click to choose" : ""
                onClicked: profileMenu.visible ? profileMenu.close() : profileMenu.open()
            }
            Toggle {
                objectName: "toggleCaffeine"
                iconName: on ? "coffee" : "coffee-off"
                fallbackIcon: on ? "caffeine-cup-full" : "caffeine-cup-empty"
                label: "Caffeine"
                on: !!area.system.caffeineOn
                // Noctalia does not say whether caffeine is on.
                stateText: !area.system.caffeineKnown ? "Not known yet" : on ? "On" : "Off"
                tooltipExtra: "Keeps the screen awake" + (area.system.caffeineKnown ? "" : "\nShows what was last switched here.")
                onClicked: area.system.setCaffeine(!on)
            }
            Toggle {
                objectName: "togglePower"
                iconName: "shutdown"
                fallbackIcon: "system-shutdown"
                label: "Power"
                stateText: "Lock, restart…"
                // Noctalia's own power menu; Puck's only if Noctalia cannot show it.
                onClicked: {
                    if (area.system.openPowerMenu) area.system.openPowerMenu(() => powerMenu.open());
                    else powerMenu.open();
                }
            }
        }
        // Not in Workshop, where it would break the panel's layout. (Default keeps it.)
        Label {
            objectName: "togglesProblem"
            Layout.fillWidth: true
            visible: !area.onDesk && text !== ""
            text: area.system.problem || ""
            wrapMode: Text.Wrap
            color: area.theme.mutedText
        }
        PlacementEditor {
            visible: area.editing
            placement: area.placement
            onPlacementRequested: placement => area.placementRequested(placement)
            onRemoveRequested: area.removeRequested()
            onSourceRequested: area.sourceRequested()
        }
    }

    // The power profiles: the three the desktop offers, the current one marked.
    ThemedPopup {
        id: profileMenu
        objectName: "profileMenu"
        theme: area.theme
        x: Math.max(0, (area.width - width) / 2)
        y: Math.max(0, area.height - height - 8)
        width: Math.max(180, Math.min(240, area.width - 24))
        padding: 4
        Column {
            width: parent.width
            spacing: 1
            Repeater {
                model: ["power-saver", "balanced", "performance"].filter(
                    p => !area.system.powerProfiles || area.system.powerProfiles.length === 0
                         || area.system.powerProfiles.indexOf(p) >= 0)
                delegate: CornerMenuEntry {
                    required property string modelData
                    objectName: "profile_" + modelData
                    theme: area.theme
                    text: area.profileName(modelData) + (area.system.powerProfile === modelData ? "  ✓" : "")
                    iconName: modelData === "power-saver" ? "leaf" : modelData === "performance" ? "gauge" : "scale"
                    highlighted: area.system.powerProfile === modelData
                    onClicked: { profileMenu.close(); area.system.setPowerProfile(modelData); }
                }
            }
        }
    }

    // Puck's own power menu, used only when Noctalia's cannot be opened.
    // Power: lock and suspend act at once; log out, restart and shut down ask for a
    // second click (the button says what it will do) and forget it after 4 seconds.
    ThemedPopup {
        id: powerMenu
        objectName: "powerMenu"
        theme: area.theme
        property string armed: ""
        x: Math.max(0, (area.width - width) / 2)
        y: Math.max(0, area.height - height - 8)
        width: Math.max(200, area.width - 24)
        padding: 6
        onClosed: armed = ""
        // Styled like the tiles (ThemedPopup); the entry asking to be
        // confirmed is in the error colour.
        Timer { id: disarm; interval: 4000; onTriggered: powerMenu.armed = "" }
        ColumnLayout {
            anchors.left: parent.left
            anchors.right: parent.right
            Repeater {
                model: [
                    // icon: Noctalia's session-menu icon; fallback: the desktop theme's.
                    { action: "lock", text: "Lock", icon: "lock", fallback: "system-lock-screen", confirm: false },
                    { action: "suspend", text: "Suspend", icon: "suspend", fallback: "system-suspend", confirm: false },
                    { action: "logout", text: "Log out", icon: "logout", fallback: "system-log-out", confirm: true },
                    { action: "reboot", text: "Restart", icon: "reboot", fallback: "system-reboot", confirm: true },
                    { action: "shutdown", text: "Shut down", icon: "shutdown", fallback: "system-shutdown", confirm: true }
                ]
                delegate: ItemDelegate {
                    required property var modelData
                    objectName: "power_" + modelData.action
                    Layout.fillWidth: true
                    id: entry
                    text: powerMenu.armed === modelData.action ? modelData.text + "? Click again" : modelData.text
                    highlighted: powerMenu.armed === modelData.action
                    hoverEnabled: true
                    readonly property color ink: highlighted ? area.theme.error
                        : hovered || visualFocus ? area.theme.primary : area.theme.text
                    background: Rectangle {
                        radius: area.theme.controlRadius - 2
                        color: entry.highlighted ? Qt.alpha(area.theme.error, 0.16)
                             : entry.down ? area.theme.surfaceContainerHighest
                             : entry.hovered || entry.visualFocus ? area.theme.surfaceContainerHigh : "transparent"
                    }
                    contentItem: Row {
                        spacing: 8
                        NoctaliaIcon {
                            objectName: "powerIcon"
                            anchors.verticalCenter: parent.verticalCenter
                            theme: area.theme
                            size: 18
                            name: entry.modelData.icon
                            fallbackName: entry.modelData.fallback
                            color: entry.ink
                        }
                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            text: entry.text
                            font: entry.font
                            color: entry.ink
                        }
                    }
                    onClicked: {
                        if (modelData.confirm && powerMenu.armed !== modelData.action) {
                            powerMenu.armed = modelData.action;
                            disarm.restart();
                            return;
                        }
                        powerMenu.close();
                        area.system.session(modelData.action);
                    }
                }
            }
        }
    }
}

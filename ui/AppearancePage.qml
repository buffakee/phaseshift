import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// The settings window's Appearance page.
// - Theme: where Puck's colours come from. Default: Noctalia's colours (the
//   colour file Noctalia writes for applications; its built-in palette when there is
//   none). System: the desktop's own application colours (the GTK theme), read again
//   each time PhaseShift or Puck Settings opens. Puck's appearance file, when there is
//   one, wins over both, and the page says so.
// - Text, tiles, spacing and the terminal: every setting of the style file
//   (appearance/README.md, "Style document").
// Everything is kept in the style file; `setStyles` (shell.qml) changes only the keys
// given and leaves the rest of the file as it is. A slider being dragged is saved a
// moment after it stops moving, so PhaseShift follows almost at once.
Pane {
    id: page
    property Theme theme: Theme {}
    // shell.qml's setStyles({key: value}) (null or the default removes a key); returns
    // whether the change was sent.
    property var setStyles: changes => false
    // Puck's appearance file is there and decides the colours.
    property bool appearanceFileUsed: false
    property string saveProblem: ""

    padding: 16
    background: Rectangle { color: page.theme.surface }
    palette.window: theme.surface
    palette.windowText: theme.text
    palette.base: theme.surfaceContainerLow
    palette.alternateBase: theme.surfaceContainer
    palette.text: theme.text
    palette.button: theme.surfaceContainerHigh
    palette.buttonText: theme.text
    palette.highlight: theme.primary
    palette.highlightedText: theme.primaryText
    palette.light: theme.surfaceContainerHighest
    palette.midlight: theme.surfaceContainerHigh
    palette.mid: theme.outlineVariant
    palette.dark: theme.shadow
    palette.placeholderText: theme.mutedText

    function setStyle(key, value) {
        const changes = {};
        changes[key] = value;
        return setStyles(changes);
    }
    function choose(choice) {
        if (choice === theme.themeChoice) return;
        setStyle("theme", choice);
    }

    // Changes from sliders wait a moment, then go together.
    property var pending: ({})
    function queue(key, value) {
        const next = Object.assign({}, pending);
        next[key] = value;
        pending = next;
        saveTimer.restart();
    }
    function flush() {
        saveTimer.stop();
        if (Object.keys(pending).length === 0) return;
        const changes = pending;
        pending = ({});
        setStyles(changes);
    }
    Timer { id: saveTimer; interval: 250; onTriggered: page.flush() }
    Component.onDestruction: flush()

    // Everything back to Puck's own values; the theme choice stays.
    readonly property var styleKeys: ["font_family", "text_scale", "control_radius_scale", "card_radius",
        "border_width", "background_opacity", "card_opacity", "terminal_font_size", "tile_gap", "outer_margin"]
    function resetStyle() {
        pending = ({});
        saveTimer.stop();
        const changes = {};
        for (const key of styleKeys) changes[key] = null;
        setStyles(changes);
    }

    // --- Pieces ---------------------------------------------------------------------
    component ThemeChoice: AbstractButton {
        id: option
        property string choice: ""
        property string detail: ""
        readonly property bool chosen: page.theme.themeChoice === choice
        objectName: "theme_" + choice
        Layout.fillWidth: true
        padding: 12
        implicitHeight: column.implicitHeight + topPadding + bottomPadding
        hoverEnabled: true
        Accessible.role: Accessible.RadioButton
        Accessible.name: text
        Accessible.checked: chosen
        onClicked: page.choose(choice)
        background: Rectangle {
            radius: page.theme.controlRadius
            color: option.chosen ? Qt.alpha(page.theme.primary, 0.16)
                 : option.hovered ? page.theme.surfaceContainerHigh : page.theme.surfaceContainer
            border.width: option.chosen || option.visualFocus ? 2 : 1
            border.color: option.chosen || option.visualFocus ? page.theme.primary : page.theme.outlineVariant
        }
        contentItem: ColumnLayout {
            id: column
            spacing: 4
            Label { text: option.text; font.bold: true; color: page.theme.text }
            Label {
                Layout.fillWidth: true
                text: option.detail
                wrapMode: Text.Wrap
                color: page.theme.mutedText
            }
        }
    }

    component Section: Label {
        Layout.topMargin: 8
        font.bold: true
    }

    // One numeric setting: name, slider, value. `current` is the value in use; `shown`
    // turns it into the text beside the slider.
    component StyleSlider: RowLayout {
        id: row
        property string key: ""
        property string label: ""
        property real current: 0
        property real from: 0
        property real to: 1
        property real step: 0.05
        property var shown: v => String(v)
        objectName: "style_" + key
        // Read by the checks.
        readonly property alias slider: control
        Layout.fillWidth: true
        spacing: 10
        Label {
            text: row.label
            Layout.preferredWidth: 170
            elide: Text.ElideRight
        }
        Slider {
            id: control
            objectName: "slider_" + row.key
            Layout.fillWidth: true
            from: row.from
            to: row.to
            stepSize: row.step
            snapMode: Slider.SnapAlways
            Accessible.name: row.label
            onMoved: page.queue(row.key, Math.round(value / row.step) * row.step)
            Binding on value { value: row.current; when: !control.pressed; restoreMode: Binding.RestoreNone }
        }
        Label {
            text: row.shown(control.pressed ? control.value : row.current)
            Layout.preferredWidth: 56
            horizontalAlignment: Text.AlignRight
            color: page.theme.mutedText
        }
    }

    function percent(v) { return Math.round(v * 100) + " %"; }
    function pixels(v) { return Math.round(v) + " px"; }

    // --- The page ---------------------------------------------------------------------
    contentItem: Flickable {
        id: flick
        clip: true
        contentWidth: width
        contentHeight: content.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { policy: flick.contentHeight > flick.height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }

        GridLayout {
            id: content
            width: flick.width - 12
            columns: width >= 700 ? 2 : 1
            columnSpacing: 32
            rowSpacing: 8

            // Left: colours and text.
            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignTop
                Layout.preferredWidth: 1
                spacing: 10
                Label {
                    text: "Appearance"
                    font.bold: true
                    font.pointSize: Qt.application.font.pointSize * page.theme.headingScale
                }
                Section { text: "Theme" }
                ThemeChoice {
                    choice: "default"
                    text: "Default"
                    detail: "Follows Noctalia's colours, and changes when Noctalia's do."
                }
                ThemeChoice {
                    choice: "system"
                    text: "System"
                    detail: "Follows the colours of your desktop's apps (the GTK theme). Checked each time PhaseShift opens."
                }
                ThemeChoice {
                    choice: "workshop"
                    text: "Workshop"
                    detail: "Hand-drawn objects on a wooden desk. It arranges the modules itself; your own layout is kept for the other themes."
                }
                Label {
                    objectName: "themeSource"
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    color: page.theme.mutedText
                    text: "In use: " + page.theme.source + "."
                }
                Label {
                    objectName: "themeNote"
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    visible: text !== ""
                    color: page.theme.error
                    text: page.appearanceFileUsed
                        ? "Puck's appearance file decides the colours just now; remove it to use this choice."
                        : page.saveProblem !== "" ? page.saveProblem
                        : page.theme.styleProblem !== "" ? page.theme.styleProblem
                        : page.theme.problem
                }

                Section { text: "Text" }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10
                    Label { text: "Font"; Layout.preferredWidth: 170 }
                    ComboBox {
                        id: fontBox
                        objectName: "style_font_family"
                        Layout.fillWidth: true
                        readonly property string desktopName: "The desktop's font (" + Qt.application.font.family + ")"
                        model: [desktopName].concat(Qt.fontFamilies())
                        currentIndex: page.theme.fontFamily === "" ? 0 : Math.max(0, model.indexOf(page.theme.fontFamily))
                        Accessible.name: "Font"
                        onActivated: index => page.setStyle("font_family", index === 0 ? null : model[index])
                    }
                }
                StyleSlider {
                    key: "text_scale"; label: "Text size"
                    current: page.theme.textScale; from: 0.5; to: 2; step: 0.05
                    shown: page.percent
                }
            }

            // Right: tiles, spacing, the terminal.
            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignTop
                Layout.preferredWidth: 1
                spacing: 10
                Section { text: "Tiles"; Layout.topMargin: content.columns > 1 ? 0 : 8 }
                StyleSlider {
                    key: "card_radius"; label: "Tile corners"
                    current: page.theme.cardRadius; from: 0; to: 32; step: 1
                    shown: page.pixels
                }
                StyleSlider {
                    key: "control_radius_scale"; label: "Button roundness"
                    current: page.theme.controlRadiusScale; from: 0; to: 3; step: 0.1
                    shown: page.percent
                }
                StyleSlider {
                    key: "border_width"; label: "Tile border"
                    current: page.theme.borderWidth; from: 0; to: 6; step: 1
                    shown: page.pixels
                }
                StyleSlider {
                    key: "card_opacity"; label: "Tile background"
                    current: page.theme.cardOpacity; from: 0; to: 1; step: 0.05
                    shown: page.percent
                }
                StyleSlider {
                    key: "background_opacity"; label: "PhaseShift background"
                    current: page.theme.backgroundOpacity; from: 0; to: 1; step: 0.05
                    shown: page.percent
                }

                Section { text: "Spacing" }
                Label {
                    objectName: "workshopSpacingNote"
                    Layout.fillWidth: true
                    visible: page.theme.workshop
                    wrapMode: Text.Wrap
                    color: page.theme.mutedText
                    text: "The Workshop theme sets its own spacing, so these apply to the other themes."
                }
                StyleSlider {
                    enabled: !page.theme.workshop
                    key: "tile_gap"; label: "Gap between tiles"
                    current: page.theme.styleTileGap; from: 0; to: 32; step: 1
                    shown: page.pixels
                }
                StyleSlider {
                    enabled: !page.theme.workshop
                    key: "outer_margin"; label: "Margin around PhaseShift"
                    current: page.theme.styleOuterMargin; from: 0; to: 64; step: 1
                    shown: page.pixels
                }

                Section { text: "Terminal" }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10
                    Label { text: "Text size"; Layout.preferredWidth: 170 }
                    CheckBox {
                        id: ownSize
                        objectName: "style_terminal_own"
                        text: "Alacritty's own"
                        checked: page.theme.terminalFontSize <= 0
                        onToggled: page.setStyle("terminal_font_size", checked ? null : 11)
                    }
                    SpinBox {
                        id: terminalSize
                        objectName: "style_terminal_font_size"
                        enabled: !ownSize.checked
                        from: 40; to: 720; stepSize: 5
                        editable: true
                        Accessible.name: "Terminal text size"
                        textFromValue: (v, locale) => Number(v / 10).toLocaleString(locale, "f", v % 10 === 0 ? 0 : 1) + " pt"
                        valueFromText: (text, locale) => Math.round(Number.fromLocaleString(locale, text.replace(/\s*pt$/, "")) * 10)
                        onValueModified: page.queue("terminal_font_size", value / 10)
                        Binding on value {
                            value: page.theme.terminalFontSize > 0 ? Math.round(page.theme.terminalFontSize * 10) : 110
                            when: !terminalSize.activeFocus
                            restoreMode: Binding.RestoreNone
                        }
                    }
                }
                Label {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    color: page.theme.mutedText
                    text: "Takes effect the next time the terminal starts."
                }

                ActionRow {
                    Layout.topMargin: 12
                }
            }
        }
    }

    component ActionRow: RowLayout {
        Layout.fillWidth: true
        Button {
            objectName: "style_reset"
            text: "Reset to Puck's defaults"
            Accessible.name: text
            onClicked: page.resetStyle()
        }
        Label {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            color: page.theme.mutedText
            text: "Keeps your theme choice."
        }
    }
}

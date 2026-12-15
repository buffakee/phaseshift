import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "CalcEngine.js" as Calc

// The Calculator tile, under the Mini browser: a small real
// calculator. Click its keys, or type into its display (the keyboard works as before:
// Enter keeps the sum, Escape clears it). The answer shows as you go, large, in the
// theme's accent colour; click it to copy it. Enter or = keeps the sum on the line
// above the display and starts a new one: start the next with + − × ÷ to carry on
// from the answer (or write `ans`). Clicking that line puts the sum back to edit.
// What it understands: CalcEngine.js. Kept sums stay while Puck runs.
//
// Look: full of accent colours, in the system font:
// digits on raised keys, operators tinted with the accent colour (`primary`), clearing
// in `tertiary`, backspace in `secondary`, = solid accent. Every colour is the theme's,
// the font is the desktop's (or the style file's), the key symbols Noctalia's icons.
//
// In the Workshop theme it is a desk calculator: a charcoal case
// (ui/workshop/CalculatorBody.qml, loaded only in that theme), a recessed grey-green
// LCD with dark figures, and raised plastic keys that go down when pressed: cream
// digits, dark grey operators, a red clear key and an orange equals key.
Tile {
    id: calc
    required property var placement
    property bool editing: false
    signal sourceRequested()
    signal removeRequested()
    signal placementRequested(var placement)
    padding: 8
    topPadding: onDesk ? 32 : padding
    leftPadding: onDesk ? 12 : padding
    rightPadding: onDesk ? 12 : padding
    bottomPadding: onDesk ? 14 : padding
    workshopFaceSource: Qt.resolvedUrl("workshop/CalculatorBody.qml")
    readonly property bool onDesk: theme.workshop
    // The LCD's figures (Workshop) or the theme's colours.
    readonly property color lcdInk: "#1c261b"
    readonly property color screenText: onDesk ? lcdInk : theme.text
    readonly property color screenMuted: onDesk ? Qt.rgba(0.11, 0.15, 0.1, 0.55) : theme.mutedText
    readonly property string screenFont: onDesk ? "monospace" : fontFamily

    // The desktop's decimal mark for showing answers (typing takes . or ,).
    readonly property string point: Qt.locale().decimalPoint
    property var history: []            // [{sum, answer}], newest first, at most 20
    property var lastAnswer: null
    property string copied: ""          // the answer just copied, shown for a moment
    readonly property string fontFamily: theme.fontFamily !== "" ? theme.fontFamily : Qt.application.font.family
    // Keys need some room; on a very small tile only the display is left.
    // Shown only when all five rows fit at their smallest (24 px each) under the display:
    // the user can make this tile any size, and keys must not spill out of it.
    // Counted without the kept sum's line, which is left out when there is no room for
    // both, so finishing a sum never makes the keys disappear.
    // (Workshop: a thicker display frame and wider gaps between keys. Its keys are part of
    // the object, so they stay down to a narrow tile — 110 px, small keys with narrower
    // gaps — as on a 1440-point-wide laptop screen.)
    readonly property real keypadNeeds: input.implicitHeight + answerMetrics.height
        + (onDesk ? 13 + 8 : 10) + (onDesk ? 10 : 6) + 5 * 24 + 4 * keyGap
    readonly property real keyGap: onDesk ? (availableWidth < 150 ? 5 : 7) : 4
    readonly property bool keypad: width >= (onDesk ? 110 : 150) && availableHeight >= keypadNeeds
    readonly property bool roomForHistory: !keypad || availableHeight >= keypadNeeds + lastLine.implicitHeight

    readonly property var live: {
        const text = input.text.trim();
        if (text === "") return { answer: "", problem: "" };
        try {
            return { answer: Calc.format(Calc.evaluate(text, lastAnswer), point), problem: "" };
        } catch (e) {
            return { answer: "", problem: e.message };
        }
    }
    function keep() {
        const text = input.text.trim();
        if (text === "") return;
        try {
            const value = Calc.evaluate(text, lastAnswer);
            history = [{ sum: text, answer: Calc.format(value, point) }].concat(history).slice(0, 20);
            lastAnswer = value;
            input.text = "";
        } catch (e) {
            // The problem is already shown in the display.
        }
    }
    // A sum typed after an answer that starts with an operator carries on from it.
    function startsWithOperator(text) { return /^[+*/^×÷x%]/.test(text) || /^[-−]\s/.test(text); }
    function copy(text) {
        if (!text) return;
        copier.text = text.replace(point, ".");
        copier.selectAll();
        copier.copy();
        copied = text;
        copiedTimer.restart();
    }
    // One bracket key, like a phone calculator: closes an open bracket after a number,
    // otherwise opens one.
    function bracket() {
        const before = input.text.slice(0, input.cursorPosition);
        const open = (before.match(/\(/g) || []).length - (before.match(/\)/g) || []).length;
        return open > 0 && /[0-9.,)%πe]$/.test(before) ? ")" : "(";
    }
    function press(key) {
        if (key === "C") { input.text = ""; input.forceActiveFocus(); return; }
        if (key === "⌫") {
            const at = input.cursorPosition;
            if (at > 0) input.remove(at - 1, at);
            input.forceActiveFocus();
            return;
        }
        if (key === "=") { keep(); input.forceActiveFocus(); return; }
        if (key === "( )") key = bracket();
        // An operator key on an empty display carries on from the last answer.
        if (lastAnswer !== null && input.text === "" && ["+", "−", "×", "÷", "%"].indexOf(key) >= 0) input.text = "ans";
        input.insert(input.cursorPosition, key);
        input.forceActiveFocus();
    }
    TextEdit { id: copier; visible: false }
    Timer { id: copiedTimer; interval: 1500; onTriggered: calc.copied = "" }

    // One key. `kind` picks its colours: digit, operator, clear, back, equals.
    component Key: AbstractButton {
        id: key
        required property string label
        property string kind: "digit"
        property string iconName: ""        // Noctalia's icon name; "" shows `label`
        objectName: "calcKey"
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumHeight: 24
        Layout.preferredWidth: 1
        focusPolicy: Qt.NoFocus
        hoverEnabled: true
        Accessible.name: label === "( )" ? "Bracket" : label
        readonly property color tint: kind === "operator" ? calc.theme.primary
            : kind === "clear" ? calc.theme.tertiary
            : kind === "back" ? calc.theme.secondary : calc.theme.primary
        readonly property color fill: kind === "equals" ? calc.theme.primary
            : kind === "digit" ? calc.theme.surfaceContainerHigh
            : Qt.alpha(tint, 0.3)
        readonly property color ink: calc.onDesk ? plastic.ink
            : kind === "equals" ? calc.theme.primaryText
            : kind === "digit" ? calc.theme.text : tint
        // Workshop keys: the top's two colours, the side's, and the lettering.
        readonly property var plastic: kind === "digit" ? { top: "#efede6", low: "#d6d3ca", side: "#a19e94", ink: "#26262a" }
            : kind === "clear" ? { top: "#e66c4c", low: "#c9502f", side: "#86331d", ink: "#fff6ee" }
            : kind === "equals" ? { top: "#f3ab42", low: "#dc8a20", side: "#93560e", ink: "#2b1a04" }
            : kind === "back" ? { top: "#5d6168", low: "#474a50", side: "#25272b", ink: "#f2c27a" }
            : { top: "#5d6168", low: "#474a50", side: "#25272b", ink: "#f4f4f4" }
        readonly property real travel: calc.onDesk ? 3 : 0     // how far a key goes down
        onClicked: calc.press(label)
        bottomPadding: travel
        background: calc.onDesk ? deskKey : flatKey
        // A raised plastic key in its hole in the case, its side showing below its top.
        Item {
            id: deskKey
            objectName: "calcDeskKey"
            visible: calc.onDesk
            Rectangle {                          // the hole in the case
                anchors.fill: parent
                anchors.margins: -1
                radius: 6
                color: Qt.rgba(0, 0, 0, 0.45)
            }
            Rectangle {                          // the side
                anchors.fill: parent
                radius: 5
                color: key.plastic.side
            }
            Rectangle {                          // the top
                width: parent.width
                height: parent.height - key.travel
                y: key.down ? key.travel - 1 : 0
                radius: 5
                antialiasing: true
                gradient: Gradient {
                    GradientStop { position: 0.0; color: key.hovered ? Qt.lighter(key.plastic.top, 1.06) : key.plastic.top }
                    GradientStop { position: 1.0; color: key.plastic.low }
                }
                border.width: 1
                border.color: Qt.rgba(1, 1, 1, key.kind === "digit" ? 0.5 : 0.14)
            }
        }
        Rectangle {
            id: flatKey
            visible: !calc.onDesk
            radius: Math.min(8, calc.theme.controlRadius)
            color: key.down ? Qt.darker(key.fill, 1.25)
                 : key.hovered ? Qt.lighter(key.fill, key.kind === "digit" ? 1.25 : 1.35) : key.fill
            border.width: key.hovered && key.kind !== "equals" ? 1 : 0
            border.color: Qt.alpha(key.tint, 0.6)
            scale: key.down ? 0.95 : 1
            Behavior on scale { NumberAnimation { duration: 70 } }
            Behavior on color { ColorAnimation { duration: 90 } }
        }
        contentItem: Item {
            transform: Translate { y: key.down ? key.travel - 1 : 0 }
            Text {
                anchors.centerIn: parent
                visible: key.iconName === "" || !glyph.fromNoctalia
                text: key.label
                color: key.ink
                font.family: calc.fontFamily
                font.pixelSize: Math.max(12, Math.min(key.height * 0.45, 20))
                font.weight: key.kind === "digit" ? Font.Medium : Font.Bold
            }
            NoctaliaIcon {
                id: glyph
                anchors.centerIn: parent
                visible: key.iconName !== "" && fromNoctalia
                theme: calc.theme
                name: key.iconName
                color: key.ink
                size: Math.max(12, Math.min(key.height * 0.5, 20))
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: calc.onDesk ? 10 : 6
        // The display: the kept sum above, what is typed, and the answer so far.
        Rectangle {
            objectName: "calcDisplay"
            Layout.fillWidth: true
            Layout.fillHeight: !calc.keypad
            Layout.preferredHeight: displayColumn.implicitHeight + 10
            // Workshop: a grey-green LCD sunk into a black bezel.
            radius: calc.onDesk ? 4 : Math.min(8, calc.theme.controlRadius)
            color: calc.onDesk ? "#a9b597" : calc.theme.surfaceContainerLow
            border.width: calc.onDesk ? 4 : input.activeFocus ? 1 : 0
            border.color: calc.onDesk ? "#121314" : calc.theme.primary
            Rectangle {
                objectName: "calcLcdShade"
                visible: calc.onDesk
                anchors.fill: parent
                anchors.margins: 4
                gradient: Gradient {
                    GradientStop { position: 0.0; color: Qt.rgba(0, 0, 0, 0.16) }
                    GradientStop { position: 0.25; color: Qt.rgba(0, 0, 0, 0.0) }
                    GradientStop { position: 1.0; color: Qt.rgba(1, 1, 1, 0.08) }
                }
            }
            ColumnLayout {
                id: displayColumn
                anchors.fill: parent
                anchors.leftMargin: calc.onDesk ? 10 : 8; anchors.rightMargin: calc.onDesk ? 10 : 8
                anchors.topMargin: calc.onDesk ? 7 : 4; anchors.bottomMargin: calc.onDesk ? 6 : 4
                spacing: 0
                // The last kept sum; click it to edit it again. More in the tooltip.
                Label {
                    id: lastLine
                    objectName: "calcHistory"
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignRight
                    visible: calc.history.length > 0 && calc.roomForHistory
                    text: calc.history.length > 0 ? calc.history[0].sum + " = " + calc.history[0].answer : ""
                    color: calc.screenMuted
                    font.family: calc.screenFont
                    font.pointSize: Math.max(7, calc.font.pointSize * calc.theme.detailScale)
                    elide: Text.ElideLeft
                    HoverHandler { id: lastHover }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: { input.text = calc.history[0].sum; input.forceActiveFocus(); }
                    }
                    ThemedToolTip {
                        theme: calc.theme
                        visible: lastHover.hovered && calc.history.length > 1
                        delay: 600
                        text: calc.history.slice(0, 8).map(h => h.sum + " = " + h.answer).join("\n")
                    }
                }
                TextField {
                    id: input
                    objectName: "calcInput"
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignRight
                    placeholderText: "0"
                    placeholderTextColor: calc.screenMuted
                    color: calc.screenText
                    selectionColor: calc.onDesk ? Qt.rgba(0.11, 0.15, 0.1, 0.3) : calc.palette.highlight
                    selectedTextColor: calc.onDesk ? calc.lcdInk : calc.palette.highlightedText
                    font.family: calc.screenFont
                    font.pointSize: calc.font.pointSize * 1.15
                    padding: 0
                    background: null
                    Accessible.name: "Sum"
                    selectByMouse: true
                    // After an answer, starting with an operator carries on from it.
                    onTextEdited: {
                        if (calc.lastAnswer !== null && text.length === 1 && calc.startsWithOperator(text))
                            text = "ans" + text;
                    }
                    onAccepted: calc.keep()
                    Keys.onEscapePressed: event => {
                        if (text !== "") { text = ""; event.accepted = true; }
                        else event.accepted = false;      // Escape on an empty sum hides PhaseShift
                    }
                }
                // The answer so far, large, in the accent colour; or what is wrong, small.
                Label {
                    id: answerLabel
                    objectName: "calcAnswer"
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignRight
                    text: calc.copied !== "" ? "Copied" : calc.live.answer !== "" ? "= " + calc.live.answer : calc.live.problem
                    color: calc.onDesk ? (calc.live.answer !== "" || calc.copied !== "" ? calc.lcdInk : calc.screenMuted)
                         : calc.copied !== "" ? calc.theme.tertiary
                         : calc.live.answer !== "" ? calc.theme.primary : calc.theme.mutedText
                    font.family: calc.screenFont
                    font.bold: calc.live.answer !== ""
                    font.pointSize: calc.live.answer !== "" ? calc.font.pointSize * 1.6 : calc.font.pointSize * calc.theme.detailScale
                    elide: Text.ElideLeft
                    wrapMode: calc.live.answer !== "" ? Text.NoWrap : Text.Wrap
                    maximumLineCount: 2
                    // Keeps its line even when empty, so the keys do not jump while typing.
                    Layout.minimumHeight: answerMetrics.height
                    Accessible.name: calc.live.answer !== "" ? "Answer " + calc.live.answer : calc.live.problem
                    FontMetrics { id: answerMetrics; font.family: calc.screenFont; font.pointSize: calc.font.pointSize * 1.6 }
                    MouseArea {
                        anchors.fill: parent
                        enabled: calc.live.answer !== ""
                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: calc.copy(calc.live.answer)
                    }
                    HoverHandler { id: answerHover }
                    ThemedToolTip { theme: calc.theme; visible: answerHover.hovered && calc.live.answer !== ""; text: "Click to copy" }
                }
            }
        }
        // The keypad.
        GridLayout {
            objectName: "calcKeypad"
            visible: calc.keypad
            Layout.fillWidth: true
            Layout.fillHeight: true
            columns: 4
            rowSpacing: calc.keyGap
            columnSpacing: calc.keyGap
            Key { label: "C"; kind: "clear" }
            Key { label: "( )"; kind: "operator" }
            Key { label: "%"; kind: "operator"; iconName: "percentage" }
            Key { label: "÷"; kind: "operator"; iconName: "divide" }
            Key { label: "7" }
            Key { label: "8" }
            Key { label: "9" }
            Key { label: "×"; kind: "operator"; iconName: "x" }
            Key { label: "4" }
            Key { label: "5" }
            Key { label: "6" }
            Key { label: "−"; kind: "operator"; iconName: "minus" }
            Key { label: "1" }
            Key { label: "2" }
            Key { label: "3" }
            Key { label: "+"; kind: "operator"; iconName: "plus" }
            Key { label: "⌫"; kind: "back"; iconName: "backspace" }
            Key { label: "0" }
            Key { label: calc.point }
            Key { label: "="; kind: "equals"; iconName: "equal" }
        }
        PlacementEditor {
            visible: calc.editing
            placement: calc.placement
            onPlacementRequested: placement => calc.placementRequested(placement)
            onRemoveRequested: calc.removeRequested()
            onSourceRequested: calc.sourceRequested()
        }
    }
}

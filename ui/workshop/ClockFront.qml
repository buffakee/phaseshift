import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import ".."

// The LED clock's front, mounted in ClockCase.qml. FocusTimer.qml loads it by file
// only in the Workshop theme and sets `timer` (that tile); it shows the timer's state
// and calls its own start, pause, reset and skip.
//   Display   red seven-segment digits behind smoked glass, the unlit segments faintly
//             visible; the colon blinks while running. Above the digits, lamps for
//             FOCUS, BREAK and LONG; below, the round's four dots and the phase's
//             progress as a row of LED dashes.
//   Keys      three grey plastic keys: START / PAUSE, RESET, SKIP.
Item {
    id: front
    property var timer: null
    readonly property real m: 12
    readonly property color led: "#ff3b2a"
    readonly property color ghost: Qt.rgba(1, 0.23, 0.16, 0.07)
    // The digits "MM:SS"; a blank leading digit under ten minutes.
    readonly property var digits: {
        if (!timer) return [-1, 0, 0, 0];
        const total = Math.ceil(timer.leftMs / 1000);
        const minutes = Math.min(99, Math.floor(total / 60)), seconds = total % 60;
        return [minutes >= 10 ? Math.floor(minutes / 10) : -1, minutes % 10, Math.floor(seconds / 10), seconds % 10];
    }
    property bool tick: true
    Timer {
        interval: 500; repeat: true
        running: !!front.timer && front.timer.running
        onTriggered: front.tick = !front.tick
        onRunningChanged: front.tick = true
    }

    // One bar of a digit, lit or faint.
    component Segment: Rectangle {
        property Item digit: null
        property string name: ""
        radius: Math.min(width, height) / 2
        antialiasing: true
        color: digit && digit.lit.indexOf(name) >= 0 ? front.led : front.ghost
    }
    // One seven-segment digit. -1 is blank (all segments faint).
    component Digit: Item {
        id: digit
        property int value: 8
        readonly property real t: Math.max(2, width * 0.17)
        // Segments a b c d e f g, lit for each figure.
        readonly property var lit: ({ "-1": "", 0: "abcdef", 1: "bc", 2: "abdeg", 3: "abcdg", 4: "bcfg",
            5: "acdfg", 6: "acdefg", 7: "abc", 8: "abcdefg", 9: "abcdfg" })[value] || ""
        objectName: "clockDigit"
        property string shown: value < 0 ? "" : String(value)
        transform: Shear { xFactor: -0.08 }
        Segment { digit: digit; name: "a"; x: digit.t * 0.6; y: 0; width: digit.width - digit.t * 1.2; height: digit.t }
        Segment { digit: digit; name: "b"; x: digit.width - digit.t; y: digit.t * 0.6; width: digit.t; height: digit.height / 2 - digit.t * 0.9 }
        Segment { digit: digit; name: "c"; x: digit.width - digit.t; y: digit.height / 2 + digit.t * 0.3; width: digit.t; height: digit.height / 2 - digit.t * 0.9 }
        Segment { digit: digit; name: "d"; x: digit.t * 0.6; y: digit.height - digit.t; width: digit.width - digit.t * 1.2; height: digit.t }
        Segment { digit: digit; name: "e"; x: 0; y: digit.height / 2 + digit.t * 0.3; width: digit.t; height: digit.height / 2 - digit.t * 0.9 }
        Segment { digit: digit; name: "f"; x: 0; y: digit.t * 0.6; width: digit.t; height: digit.height / 2 - digit.t * 0.9 }
        Segment { digit: digit; name: "g"; x: digit.t * 0.6; y: (digit.height - digit.t) / 2; width: digit.width - digit.t * 1.2; height: digit.t }
    }

    // A small lamp with its name, on the glass. Given a width, its name shrinks to fit it,
    // so the three always fit the glass whatever the desktop's font.
    component Lamp: Row {
        id: phaseLamp
        property string label: ""
        property bool on: false
        spacing: 3
        // The dot only where there is room for it beside the name (the name itself
        // lights up, so the phase still shows on a small clock).
        Rectangle {
            id: phaseDot
            visible: phaseLamp.width >= 42
            anchors.verticalCenter: parent.verticalCenter
            width: 5; height: 5; radius: 2.5
            color: parent.on ? front.led : front.ghost
        }
        Text {
            objectName: "clockLampName"
            width: Math.max(0, phaseLamp.width - (phaseDot.visible ? 8 : 0))
            horizontalAlignment: phaseDot.visible ? Text.AlignLeft : Text.AlignHCenter
            fontSizeMode: Text.HorizontalFit
            minimumPixelSize: 4
            text: parent.label
            color: parent.on ? front.led : Qt.rgba(1, 0.23, 0.16, 0.28)
            font.pixelSize: 8
            font.bold: true
            font.letterSpacing: phaseLamp.width >= 42 ? 1 : 0.3
        }
    }

    // --- The display ----------------------------------------------------------------
    Rectangle {
        id: display
        objectName: "clockDisplay"
        x: front.m; y: front.m
        width: front.width - 2 * front.m
        height: Math.max(70, front.height - 2 * front.m - keys.height - 10)
        radius: 6
        color: "#140404"
        border.width: 2
        border.color: "#050505"
        Rectangle {                      // the bevel round the glass
            anchors.fill: parent
            anchors.margins: 2
            radius: 4
            color: "transparent"
            border.width: 1
            border.color: Qt.rgba(1, 1, 1, 0.07)
        }
        Row {
            id: phaseLamps
            objectName: "clockLamps"
            x: 8; y: 6
            width: display.width - 16
            spacing: 4
            readonly property real each: (width - 2 * spacing) / 3
            Lamp { width: phaseLamps.each; label: "FOCUS"; on: !!front.timer && front.timer.phase === "focus" }
            Lamp { width: phaseLamps.each; label: "BREAK"; on: !!front.timer && front.timer.phase === "short_break" }
            Lamp { width: phaseLamps.each; label: "LONG"; on: !!front.timer && front.timer.phase === "long_break" }
        }
        // The digits, glowing.
        Item {
            id: face
            readonly property real padTop: 20
            readonly property real padBottom: 16
            readonly property real digitHeight: Math.max(16, Math.min(display.height - padTop - padBottom - 4, (display.width - 24) / 2.85))
            readonly property real digitWidth: digitHeight * 0.55
            readonly property real gap: digitHeight * 0.12
            readonly property real colon: digitHeight * 0.26
            width: 4 * digitWidth + 3 * gap + colon
            height: digitHeight
            anchors.horizontalCenter: parent.horizontalCenter
            y: padTop + (display.height - padTop - padBottom - height) / 2
            layer.enabled: true
            layer.effect: MultiEffect {
                shadowEnabled: true
                shadowColor: "#ff2a12"
                shadowOpacity: 0.75
                shadowBlur: 0.45
                shadowHorizontalOffset: 0
                shadowVerticalOffset: 0
                autoPaddingEnabled: true
            }
            Row {
                objectName: "clockDigits"
                spacing: face.gap
                Digit { width: face.digitWidth; height: face.digitHeight; value: front.digits[0] }
                Digit { width: face.digitWidth; height: face.digitHeight; value: front.digits[1] }
                Item {
                    width: face.colon - face.gap; height: face.digitHeight
                    Repeater {
                        model: [0.3, 0.66]
                        Rectangle {
                            required property var modelData
                            x: (parent.width - width) / 2
                            y: parent.height * modelData - height / 2
                            width: Math.max(3, face.digitWidth * 0.17); height: width; radius: width / 2
                            color: front.tick ? front.led : front.ghost
                        }
                    }
                }
                Digit { width: face.digitWidth; height: face.digitHeight; value: front.digits[2] }
                Digit { width: face.digitWidth; height: face.digitHeight; value: front.digits[3] }
            }
        }
        // The round's four dots, bottom left; the progress dashes, bottom right.
        Row {
            objectName: "clockRound"
            x: 10; y: display.height - 11
            spacing: 4
            Repeater {
                model: front.timer ? front.timer.roundLength : 0
                Rectangle {
                    required property int index
                    width: 5; height: 5; radius: 2.5
                    color: index < front.timer.focusDone % front.timer.roundLength ? front.led : front.ghost
                }
            }
        }
        Row {
            objectName: "clockProgress"
            anchors.right: parent.right
            anchors.rightMargin: 10
            y: display.height - 10
            spacing: 2
            readonly property int count: Math.max(4, Math.min(14, Math.floor((display.width - 70) / 7)))
            Repeater {
                model: parent.count
                Rectangle {
                    required property int index
                    width: 5; height: 3
                    color: front.timer && (index + 1) / parent.count <= front.timer.progress + 0.0001 ? front.led : front.ghost
                }
            }
        }
        Rectangle {                      // a reflection on the smoked glass
            x: 4; y: 3; width: display.width * 0.6; height: display.height * 0.3
            radius: 4
            gradient: Gradient {
                GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, 0.07) }
                GradientStop { position: 1.0; color: Qt.rgba(1, 1, 1, 0) }
            }
        }
    }

    // --- The keys -------------------------------------------------------------------
    component Key: AbstractButton {
        id: key
        property string tip: ""
        hoverEnabled: true
        focusPolicy: Qt.TabFocus
        height: 26
        opacity: enabled ? 1 : 0.45
        Accessible.name: tip
        background: Item {
            Rectangle {                  // the slot in the case
                anchors.fill: parent
                radius: 4
                color: "#070708"
            }
            Rectangle {
                x: 1; width: parent.width - 2
                y: key.down ? 3 : 1
                height: parent.height - 4
                radius: 3
                gradient: Gradient {
                    GradientStop { position: 0.0; color: key.hovered ? "#a9adb3" : "#9a9ea4" }
                    GradientStop { position: 1.0; color: "#5f6368" }
                }
                border.width: key.visualFocus ? 2 : 1
                border.color: key.visualFocus ? "#2c4f8f" : "#3a3d41"
            }
        }
        contentItem: Text {
            text: key.text
            topPadding: key.down ? 2 : 0
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            fontSizeMode: Text.HorizontalFit   // shrinks to fit the key
            minimumPixelSize: 6
            leftPadding: 3; rightPadding: 3
            color: "#1c1d1f"
            font.pixelSize: 9
            font.bold: true
            font.letterSpacing: 1
        }
        ThemedToolTip { theme: front.timer ? front.timer.theme : null; visible: key.hovered && key.tip !== "" && front.timer !== null; text: key.tip }
    }
    Row {
        id: keys
        objectName: "clockKeys"
        x: front.m; width: front.width - 2 * front.m
        y: front.height - front.m - height
        height: 26
        spacing: 6
        readonly property real keyWidth: (width - 2 * spacing) / 3
        Key {
            objectName: "clockStart"
            width: keys.keyWidth
            text: front.timer && front.timer.running ? "PAUSE" : "START"
            tip: front.timer && front.timer.running ? "Pause" : "Start"
            onClicked: front.timer.running ? front.timer.pause() : front.timer.start()
        }
        Key {
            objectName: "clockReset"
            width: keys.keyWidth
            text: "RESET"
            tip: front.timer ? "Start this " + front.timer.names[front.timer.phase].toLowerCase() + " again" : ""
            enabled: !!front.timer && !front.timer.fresh
            onClicked: front.timer.reset()
        }
        Key {
            objectName: "clockSkip"
            width: keys.keyWidth
            text: "SKIP"
            tip: front.timer && front.timer.phase === "focus" ? "Skip to the break" : "Skip to focus"
            onClicked: front.timer.skip()
        }
    }
}

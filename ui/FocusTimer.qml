import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// The focus timer widget: a Pomodoro timer. 25 minutes of focus, then a
// 5-minute break; every fourth break is 15 minutes. Start, pause, reset, skip.
// When a phase ends it says so (a desktop notification, through `finished`) and the
// next phase waits for Start.
//
// It keeps real time: the phase's end is a clock time, saved through the
// service (`save_widget_state`), so time passes during sleep and while Puck is not
// running; a phase that ended meanwhile is reported as soon as Puck sees it.
// Keeps ticking while PhaseShift is hidden, but only while it runs.
//
// In the Workshop theme it is a 1970s LED clock: a black plastic case
// (ui/workshop/ClockCase.qml) with red seven-segment digits, phase lamps and three keys
// (ui/workshop/ClockFront.qml), both loaded by file only in that theme.
Item {
    id: timer
    required property var placement
    property var bridge: null
    property string moduleId: ""
    property Theme theme: Theme {}
    property bool editing: false
    // The time now, in milliseconds; tests replace it.
    property var clock: function() { return Date.now(); }
    signal dragBy(real dx, real dy)
    signal resizeBy(real dw, real dh)
    signal released()
    signal removeRequested()
    // A phase ended: what to tell the user.
    signal finished(string title, string body)

    // --- Pomodoro lengths -----------------------------------------------------------
    // Its own settings: `focus_minutes`, `short_break_minutes`, `long_break_minutes`.
    property var options: ({})
    readonly property var lengths: ({ focus: (options.focus_minutes || 25) * 60000,
                                      short_break: (options.short_break_minutes || 5) * 60000,
                                      long_break: (options.long_break_minutes || 15) * 60000 })
    // New lengths: a phase not yet started takes the new length; a paused one keeps what
    // is left, but never more than the new length. A running one carries on.
    property var lastLengths: null
    onLengthsChanged: {
        const before = lastLengths;
        if (!before) return;                     // still being made
        if (JSON.stringify(before) === JSON.stringify(lengths)) return;
        lastLengths = lengths;
        if (!running)
            remaining = remaining === before[phase] ? lengths[phase] : Math.min(remaining, lengths[phase]);
    }
    readonly property var names: ({ focus: "Focus", short_break: "Short break", long_break: "Long break" })
    readonly property int roundLength: 4            // focus sessions before a long break

    // --- State (saved) --------------------------------------------------------------
    property string phase: "focus"
    property bool running: false
    property real endsAt: 0                         // clock time the phase ends, while running
    property real remaining: lengths.focus          // while stopped or paused
    property int focusDone: 0                       // focus sessions finished
    property bool loaded: false
    property real now: clock()

    readonly property real leftMs: running ? Math.max(0, endsAt - now) : remaining
    readonly property real progress: Math.max(0, 1 - leftMs / lengths[phase])
    readonly property bool fresh: !running && remaining === lengths[phase]
    function format(ms) {
        const total = Math.ceil(ms / 1000);
        const m = Math.floor(total / 60), s = total % 60;
        return m + ":" + (s < 10 ? "0" : "") + s;
    }
    readonly property string timeText: format(leftMs)
    readonly property bool onDesk: theme.workshop

    // --- Actions --------------------------------------------------------------------
    function start() {
        if (running) return;
        now = clock();
        endsAt = now + remaining;
        running = true;
        save();
    }
    function pause() {
        if (!running) return;
        now = clock();
        remaining = Math.max(0, endsAt - now);
        running = false;
        save();
    }
    function reset() {
        running = false;
        remaining = lengths[phase];
        save();
    }
    // Go to the next phase without waiting (a skipped focus session does not count).
    function skip() { advance(false); save(); }
    function advance(counted) {
        let next;
        if (phase === "focus") {
            if (counted) focusDone += 1;
            next = counted && focusDone % roundLength === 0 ? "long_break" : "short_break";
        } else {
            next = "focus";
        }
        phase = next;
        running = false;
        remaining = lengths[next];
    }
    // Called every second while running, and when the saved state is read.
    function check() {
        now = clock();
        if (!running || now < endsAt) return;
        const was = phase;
        advance(true);
        save();
        if (was === "focus")
            finished("Focus session done", "Time for a " + (phase === "long_break" ? "long" : "short") + " break.");
        else
            finished("Break over", "Ready for the next focus session.");
    }

    // --- Saving through the service ----------------------------------------------------
    function state() {
        return { version: 1, phase: phase, running: running, ends_at: endsAt,
                 remaining: remaining, focus_done: focusDone };
    }
    function save() {
        if (!loaded || !bridge || !bridge.ready || moduleId === "") return;
        bridge.request("save_widget_state", { module: moduleId, state: state() }, () => {});
    }
    function restore(s) {
        if (s && s.version === 1 && lengths[s.phase] !== undefined) {
            phase = s.phase;
            focusDone = Math.max(0, Math.floor(Number(s.focus_done) || 0));
            const r = Number(s.remaining);
            remaining = isFinite(r) && r >= 0 && r <= lengths[phase] ? r : lengths[phase];
            endsAt = Number(s.ends_at) || 0;
            running = !!s.running && endsAt > 0;
        }
        loaded = true;
        check();
    }
    function load() {
        if (loaded || !bridge || !bridge.ready || moduleId === "") return;
        bridge.request("widget_state", { module: moduleId }, reply => {
            if (!timer.loaded) timer.restore(reply.ok ? reply.result.state : null);
        });
    }
    // Later, so whoever listens to `finished` is connected before a phase that ended
    // meanwhile is reported.
    Component.onCompleted: { lastLengths = lengths; Qt.callLater(load); }
    Connections {
        target: timer.bridge
        ignoreUnknownSignals: true
        function onReadyChanged() { timer.load(); }
    }
    Timer {
        interval: 1000
        repeat: true
        running: timer.running
        onTriggered: timer.check()
    }

    Accessible.role: Accessible.Grouping
    Accessible.name: "Focus timer: " + names[phase] + ", " + timeText + (running ? ", running" : "")

    // --- Look -------------------------------------------------------------------------
    Tile {
        anchors.fill: parent
        theme: timer.theme
        padding: timer.onDesk ? 0 : Math.min(theme.padding, timer.height / 8)
        workshopFaceSource: Qt.resolvedUrl("workshop/ClockCase.qml")
        // The LED clock's front, loaded only in the Workshop theme.
        Loader {
            objectName: "workshopClock"
            anchors.fill: parent
            active: timer.onDesk
            source: timer.onDesk ? Qt.resolvedUrl("workshop/ClockFront.qml") : ""
            onLoaded: item.timer = timer
        }
        ColumnLayout {
            visible: !timer.onDesk
            anchors.fill: parent
            spacing: 2
            RowLayout {
                Layout.fillWidth: true
                Label {
                    objectName: "timerPhase"
                    text: timer.names[timer.phase]
                    color: timer.phase === "focus" ? timer.theme.primary : timer.theme.secondary
                    font.bold: true
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                }
                // Focus sessions done in this round of four.
                Row {
                    spacing: 4
                    Repeater {
                        model: timer.roundLength
                        Rectangle {
                            required property int index
                            width: 7; height: 7; radius: 3.5
                            color: index < timer.focusDone % timer.roundLength ? timer.theme.primary : "transparent"
                            border.width: 1
                            border.color: timer.theme.outlineVariant
                        }
                    }
                }
            }
            Label {
                objectName: "timerTime"
                text: timer.timeText
                color: timer.theme.text
                // The whole width; the buttons have their own line below, so the
                // digits never cover them and stay large on a narrow card.
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.minimumWidth: 0
                Layout.fillHeight: true
                verticalAlignment: Text.AlignVCenter
                fontSizeMode: Text.Fit
                font.pixelSize: 200
                minimumPixelSize: 10
                font.features: { "tnum": 1 }
            }
            // The progress bar, with the buttons beside it on their own line.
            RowLayout {
                Layout.fillWidth: true
                spacing: 4
                Rectangle {
                    objectName: "timerProgress"
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    height: 4
                    radius: 2
                    color: timer.theme.surfaceContainerHigh
                    Rectangle {
                        width: parent.width * Math.max(0, Math.min(1, timer.progress))
                        height: parent.height
                        radius: 2
                        color: timer.phase === "focus" ? timer.theme.primary : timer.theme.secondary
                    }
                }
                ToolButton {
                    objectName: "timerStart"
                    text: timer.running ? "⏸" : "▶"
                    font.pixelSize: 18
                    Accessible.name: timer.running ? "Pause" : "Start"
                    ThemedToolTip { theme: timer.theme; visible: parent.hovered; text: timer.running ? "Pause" : "Start" }
                    onClicked: timer.running ? timer.pause() : timer.start()
                }
                ToolButton {
                    objectName: "timerReset"
                    text: "↺"
                    font.pixelSize: 18
                    enabled: !timer.fresh
                    Accessible.name: "Reset"
                    ThemedToolTip { theme: timer.theme; visible: parent.hovered; text: "Start this " + timer.names[timer.phase].toLowerCase() + " again" }
                    onClicked: timer.reset()
                }
                ToolButton {
                    objectName: "timerSkip"
                    text: "⏭"
                    font.pixelSize: 18
                    Accessible.name: "Skip"
                    ThemedToolTip { theme: timer.theme; visible: parent.hovered; text: timer.phase === "focus" ? "Skip to the break" : "Skip to focus" }
                    onClicked: timer.skip()
                }
            }
        }
    }
    WidgetChrome {
        editing: timer.editing
        theme: timer.theme
        name: "focus timer"
        onDragBy: (dx, dy) => timer.dragBy(dx, dy)
        onResizeBy: (dw, dh) => timer.resizeBy(dw, dh)
        onReleased: timer.released()
        onRemoveRequested: timer.removeRequested()
    }
}

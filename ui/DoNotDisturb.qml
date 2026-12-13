import QtQuick
import Quickshell
import Quickshell.Io

// Do Not Disturb for the notifications widget: Noctalia's own setting, so
// switching it here is the same as switching it in Noctalia (its pop-ups stop; apps
// still send notifications, and Puck still lists them). Read with `noctalia msg
// notification-dnd-status` (prints "on" or "off") every 10 seconds while PhaseShift
// shows, set with `noctalia msg notification-dnd-set on|off`. Without Noctalia the
// switch says it is unavailable. The widget (Notifications.qml) only reads these
// properties, so its tests use a pretend object with the same names.
// PUCK_SYSTEM_DRY_RUN=1 (the automated host check) records switching in `ran`.
Item {
    id: dnd
    property bool active: true
    property bool on: false
    property bool available: false
    readonly property bool dryRun: Quickshell.env("PUCK_SYSTEM_DRY_RUN") === "1"
    property var ran: []

    Process {
        id: reader
        command: ["noctalia", "msg", "notification-dnd-status"]
        stdout: SplitParser {
            onRead: line => {
                const value = line.trim().toLowerCase();
                if (value === "on" || value === "true" || value === "1") { dnd.on = true; dnd.available = true; }
                else if (value === "off" || value === "false" || value === "0") { dnd.on = false; dnd.available = true; }
            }
        }
        onExited: code => { if (code !== 0) dnd.available = false; }
    }
    Timer {
        interval: 10000; repeat: true; triggeredOnStart: true
        running: dnd.active && !dnd.dryRun
        onTriggered: if (!reader.running) reader.running = true
    }
    function set(value) {
        on = value;
        if (dryRun) { ran = ran.concat(["dnd " + (value ? "on" : "off")]); return; }
        const process = runner.createObject(dnd, { command: ["noctalia", "msg", "notification-dnd-set", value ? "on" : "off"] });
        process.running = true;
    }
    Component {
        id: runner
        Process { onExited: { reader.running = true; destroy(); } }
    }
}

import QtQuick
import Quickshell
import Quickshell.Io

// Desktop notifications (the focus timer). Sent with `notify-send`, which shows
// them through whatever notification service the desktop runs (Noctalia here).
// Nothing happens, and nothing breaks, if `notify-send` is missing.
// PUCK_SYSTEM_DRY_RUN=1 (the automated host check) records them in `sent` instead.
Item {
    id: notifier
    readonly property bool dryRun: Quickshell.env("PUCK_SYSTEM_DRY_RUN") === "1"
    property var sent: []
    function send(title, body) {
        if (dryRun) { sent = sent.concat([title + ": " + body]); return; }
        const process = runner.createObject(notifier,
            { command: ["notify-send", "--app-name=Puck", "--icon=alarm-symbolic", title, body] });
        process.running = true;
    }
    Component {
        id: runner
        Process { onExited: destroy() }
    }
}

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// The settings window's General page: Puck-wide switches.
// - Clipboard history, notifications list, calendar: kept in ~/.config/puck/general.json
//   (shell.qml `setGeneral`), read by the launcher when Puck starts, so a change takes
//   effect at the next start; Restart Puck does that now (when the login service runs
//   Puck). What is running now comes from the service.
// - Start at login: the login service `puck` enabled or not (systemctl --user).
Pane {
    id: page
    property Theme theme: Theme {}
    required property var bridge
    // general.json as last read or written (null: none, or broken), and why it is broken.
    property var general: null
    property string problem: ""
    property var setGeneral: changes => false
    property var runCommand: (argv, done) => done(1, "")
    property bool canRestart: false

    // "enabled", "disabled", or "" while unknown / not a login service.
    property string loginState: ""
    property string message: ""

    readonly property var switches: [
        { key: "clipboard", title: "Clipboard history",
          detail: "Keeps what you copy, for the Clipboard tile. Saved encrypted, with its key in your keyring.",
          running: () => !!(bridge.clipboard && bridge.clipboard.enabled) },
        { key: "notifications", title: "Notifications list",
          detail: "Lists the notifications apps send while Puck runs, for the Notifications tile. Kept in memory only.",
          running: () => !!(bridge.notifications && bridge.notifications.enabled) },
        { key: "calendar", title: "Calendar",
          detail: "Reads the calendars you add on the Calendar tile.",
          running: () => !!(bridge.calendar && bridge.calendar.enabled) } ]
    function wanted(key) { return !general || general[key] !== false; }
    // Something chosen here is not what runs now: a restart applies it.
    readonly property bool restartNeeded: {
        const g = general;   // re-evaluated when the file or the service changes
        const c = bridge.clipboard, n = bridge.notifications, k = bridge.calendar;
        return switches.some(s => wanted(s.key) !== s.running());
    }

    function readLogin() {
        runCommand(["systemctl", "--user", "is-enabled", "puck.service"], (code, out) => {
            const state = out.trim();
            loginState = state === "enabled" || state === "disabled" ? state : "";
        });
    }
    function setLogin(on) {
        message = "";
        runCommand(["systemctl", "--user", on ? "enable" : "disable", "puck.service"], code => {
            if (code !== 0) message = "Could not change starting at login (systemctl said no).";
            readLogin();
        });
    }
    function restart() {
        message = "Restarting Puck…";
        // --no-block: this window is part of Puck and is stopped by the restart.
        runCommand(["systemctl", "--user", "--no-block", "restart", "puck.service"], code => {
            if (code !== 0) message = "Could not restart Puck (systemctl said no).";
        });
    }
    Component.onCompleted: readLogin()

    padding: 16
    background: Rectangle { color: page.theme.surface }
    palette.window: theme.surface
    palette.windowText: theme.text
    palette.base: theme.surfaceContainerLow
    palette.text: theme.text
    palette.button: theme.surfaceContainerHigh
    palette.buttonText: theme.text
    palette.highlight: theme.primary
    palette.highlightedText: theme.primaryText
    palette.mid: theme.outlineVariant
    palette.placeholderText: theme.mutedText

    component Choice: RowLayout {
        id: choice
        property string key: ""
        property string title: ""
        property string detail: ""
        property bool checked: false
        property string state: ""
        property bool available: true
        signal toggled(bool on)
        Layout.fillWidth: true
        spacing: 12
        Switch {
            objectName: "general_" + choice.key
            checked: choice.checked
            enabled: choice.available
            Accessible.name: choice.title
            onToggled: choice.toggled(checked)
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 2
            Label { text: choice.title; font.bold: true }
            Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: page.theme.mutedText
                text: choice.detail + (choice.state !== "" ? " " + choice.state : "")
            }
        }
    }

    contentItem: Flickable {
        id: flick
        clip: true
        contentWidth: width
        contentHeight: column.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { policy: flick.contentHeight > flick.height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }

        ColumnLayout {
            id: column
            width: Math.min(flick.width - 12, 760)
            spacing: 14
            Label {
                text: "General"
                font.bold: true
                font.pointSize: Qt.application.font.pointSize * page.theme.headingScale
            }
            Repeater {
                model: page.switches
                delegate: Choice {
                    required property var modelData
                    key: modelData.key
                    title: modelData.title
                    detail: modelData.detail
                    available: page.problem === ""
                    checked: page.wanted(modelData.key)
                    state: {
                        const g = page.general, c = page.bridge.clipboard, n = page.bridge.notifications,
                              k = page.bridge.calendar;
                        const now = modelData.running();
                        return now === page.wanted(modelData.key) ? (now ? "On now." : "Off now.")
                             : now ? "On until Puck restarts." : "Off until Puck restarts.";
                    }
                    onToggled: on => page.setGeneral({ [modelData.key]: on })
                }
            }
            Choice {
                key: "login"
                title: "Start Puck when you log in"
                detail: page.loginState === "" ? "Not available: Puck is not installed as a login service here."
                      : "Puck starts with your Umbriel session."
                available: page.loginState !== ""
                checked: page.loginState === "enabled"
                onToggled: on => page.setLogin(on)
            }
            RowLayout {
                Layout.topMargin: 6
                spacing: 10
                visible: page.restartNeeded
                Button {
                    objectName: "general_restart"
                    text: "Restart Puck now"
                    visible: page.canRestart
                    onClicked: page.restart()
                }
                Label {
                    objectName: "general_restart_note"
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    color: page.theme.mutedText
                    text: page.canRestart
                        ? "Changes take effect when Puck restarts. Your notes, layout and parked windows are kept."
                        : "Changes take effect the next time Puck starts."
                }
            }
            Label {
                objectName: "general_message"
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                visible: text !== ""
                color: page.problem !== "" ? page.theme.error : page.theme.mutedText
                text: page.problem !== "" ? page.problem + " Fix or remove it to change these here." : page.message
            }
        }
    }
}

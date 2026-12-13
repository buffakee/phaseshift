import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import Quickshell
import Quickshell.Io

// Windowed development host; full-display/focus integration remains a next task.
// The Rust service runs separately; this window is one of its clients.
ShellRoot {
    id: root
    // Quickshell reloads the whole interface whenever one of its files changes. Handy
    // while developing, harmful for the running Puck: a reload re-creates the window
    // and Umbriel drops its stretched-to-the-edges state, so PhaseShift's layout broke
    // (reproduced in headless Umbriel). Off unless
    // PUCK_WATCH_FILES=1 (scripts/dev-shell.sh sets it).
    settings.watchFiles: Quickshell.env("PUCK_WATCH_FILES") === "1"
    Bridge { id: backend }

    // --- Colours and style ------------------------------------------------------
    // The theme (Theme.qml) follows, in this order: Puck's appearance file, the colour
    // file Noctalia writes for applications, Noctalia's built-in colours. The style
    // file is separate. Each file is watched and read again when it changes; one that
    // is there but broken is refused and the last good colours stay.
    readonly property string stateHome: Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state"
    readonly property string configHome: Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config"
    // Handed to the dashboard and the settings pages by this name: inside a page that a
    // Loader makes, `theme: theme` meant the page's own built-in Theme, not this one
    // (found with the Appearance page), so Puck Settings ignored the colours.
    readonly property Theme puckTheme: theme
    Theme {
        id: theme
        iconFont: noctaliaIconFont.status === FontLoader.Ready ? noctaliaIconFont.name : ""
    }
    // Noctalia's own icons (NoctaliaIcons.js): its copy of the Tabler icon font and the
    // list of icon names beside it, read from where Noctalia installs them. Missing
    // files only mean the desktop's icon theme is used. PUCK_NOCTALIA_ASSETS points
    // somewhere else (tests).
    readonly property string noctaliaAssets: Quickshell.env("PUCK_NOCTALIA_ASSETS") || "/usr/share/noctalia/assets"
    FontLoader { id: noctaliaIconFont; source: "file://" + root.noctaliaAssets + "/fonts/noctalia-tabler.ttf" }
    FileView {
        path: root.noctaliaAssets + "/fonts/tabler.json"
        printErrors: false
        onLoaded: theme.applyIconNames(text())
        onLoadFailed: theme.applyIconNames(null)
    }
    component WatchedFile: FileView {
        // Whether the file was there (and readable) at the last attempt.
        property bool present: false
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: { present = true; root.applyColours(); }
        // Only a file going away changes anything (looking again for a missing one does not).
        onLoadFailed: { const was = present; present = false; if (was) root.applyColours(); }
    }
    WatchedFile { id: appearanceFile; path: root.stateHome + "/puck/appearance.json" }
    WatchedFile { id: noctaliaColours; path: root.stateHome + "/noctalia/application-themes/palette.json" }
    FileView {
        id: styleFile
        property bool present: false
        path: root.configHome + "/puck/style.json"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        atomicWrites: true
        onLoaded: {
            present = true;
            const t = text();
            if (theme.applyStyle(t)) { try { root.styleData = JSON.parse(t); } catch (e) {} }
        }
        onLoadFailed: { const was = present; present = false; if (was) { root.styleData = null; theme.applyStyle(null); } }
        onSaveFailed: error => { root.styleSaveProblem = "Could not save the style file (" + error + ")."; }
        // Puck's own change is applied as soon as it is saved: the file watcher does not
        // always report a write made through this same view (seen in the host check).
        onSaved: { root.styleSaveProblem = ""; present = true; theme.applyStyle(root.styleWritten); }
    }
    property string styleWritten: ""
    // Puck's appearance file, when there is one, wins; else the theme chosen on the
    // Appearance page: "default", Noctalia's colours, or "system", the desktop's.
    function applyColours() {
        if (appearanceFile.present) theme.applyAppearance(appearanceFile.text(), "Puck's appearance file");
        else if (theme.themeChoice === "system" && systemColours.text !== "" && theme.applySystem(systemColours.text)) {}
        else if (noctaliaColours.present) theme.applyLegacy(noctaliaColours.text(), "Noctalia's colour file");
        else { theme.problem = ""; theme.useDefaults(theme.mode); }
        // `problem` says why the desktop's colours could not be used, if they could not.
        if (!appearanceFile.present && theme.themeChoice === "system" && systemColours.text === "")
            theme.problem = systemColours.problem;
    }
    Connections {
        target: theme
        function onThemeChoiceChanged() {
            if (theme.themeChoice === "system") systemColours.read();
            else { systemColours.stop(); root.applyColours(); }
        }
    }
    // The desktop's colours for the "System" theme: a second, short-lived Quickshell
    // (ui/system-colours/shell.qml) with Qt's GTK platform theme prints them; it is
    // stopped once it has. Read again whenever PhaseShift or Puck Settings opens, so a
    // changed desktop theme is followed; never while the theme is "default".
    QtObject {
        id: systemColours
        property string text: ""          // the last colours read, as JSON; "" = none yet
        property string problem: ""
        // A real path: Quickshell's own URLs for its files (qs:@/…) mean nothing to
        // another process.
        readonly property string helper: Quickshell.shellPath("system-colours/shell.qml")
        function read() {
            if (theme.themeChoice !== "system" || colourReader.running) return;
            colourReader.found = false;
            colourReader.running = true;
            colourTimeout.restart();
        }
        function stop() { colourTimeout.stop(); colourReader.running = false; }
        function done(json, why) {
            colourTimeout.stop();
            colourReader.found = true;
            colourReader.running = false;
            if (json !== "") { text = json; problem = ""; }
            else if (text === "") problem = why;
            root.applyColours();
        }
    }
    Process {
        id: colourReader
        property bool found: false
        // A platform theme the session chose is kept; otherwise GTK's.
        command: ["quickshell", "--no-duplicate", "-p", systemColours.helper]
        environment: ({ QT_QPA_PLATFORMTHEME: Quickshell.env("QT_QPA_PLATFORMTHEME") || "gtk3",
                        QS_NO_RELOAD_POPUP: "1" })
        // Quickshell writes its messages to standard error (and a log line may carry
        // colour codes before the text): the line is looked for in both streams.
        function look(line) {
            const at = line.indexOf("PUCK-SYSTEM-COLOURS ");
            if (at >= 0 && !found) systemColours.done(line.slice(at + 20).trim(), "");
        }
        stdout: SplitParser { onRead: line => colourReader.look(line) }
        stderr: SplitParser { onRead: line => colourReader.look(line) }
        onExited: if (!found) systemColours.done("", "The desktop's colours could not be read; Puck's default colours are shown.")
    }
    Timer {
        id: colourTimeout
        interval: 5000
        onTriggered: systemColours.done("", "The desktop's colours did not arrive in time; Puck's default colours are shown.")
    }
    // --- Running a program for the settings pages ------------------------
    // `done(exitCode, standardOutput)` runs once the program has ended and its output
    // is all read.
    Component {
        id: commandRunner
        Process {
            id: proc
            property var done: null
            property int code: -1
            property bool outDone: false
            property bool exitDone: false
            function finish() {
                if (!outDone || !exitDone || !done) return;
                const f = done;
                done = null;
                f(code, collected.text);
                proc.destroy();
            }
            stdout: StdioCollector { id: collected; onStreamFinished: { proc.outDone = true; proc.finish(); } }
            onExited: exitCode => { proc.code = exitCode; proc.exitDone = true; proc.finish(); }
        }
    }
    function runCommand(argv, done) {
        const p = commandRunner.createObject(root, { command: argv, done: done });
        p.running = true;
    }
    // The shortcuts' tool beside ui/ (deploy/umbriel/puck-config.py; install.py copies it).
    readonly property string keysTool: Quickshell.shellPath("../deploy/umbriel/puck-config.py")
    // Started by the login service (the launcher checked its own control group and says
    // so): Puck can restart itself. Not from any inherited systemd variable.
    readonly property bool underSystemd: Quickshell.env("PUCK_LOGIN_SERVICE") === "1"

    // --- Puck-wide switches (General tab): ~/.config/puck/general.json ----------
    // Read by the launcher at start (scripts/puck-live.py); the page only writes it.
    FileView {
        id: generalFile
        property bool present: false
        path: root.configHome + "/puck/general.json"
        watchChanges: true
        printErrors: false
        atomicWrites: true
        onFileChanged: reload()
        onLoaded: {
            present = true;
            try {
                const d = JSON.parse(text());
                root.generalData = d && typeof d === "object" && !Array.isArray(d) ? d : null;
                root.generalProblem = root.generalData ? "" : "general.json is not a JSON object";
            } catch (e) { root.generalData = null; root.generalProblem = "general.json could not be read: " + e.message; }
        }
        onLoadFailed: { present = false; root.generalData = null; root.generalProblem = ""; }
        onSaveFailed: error => { root.generalProblem = "Could not save general.json (" + error + ")."; }
    }
    property var generalData: null
    property string generalProblem: ""
    function setGeneral(changes) {
        if (generalFile.present && generalData === null) return false;   // broken: not overwritten
        const data = Object.assign({ version: 1 }, generalData || {});
        for (const key in changes) {
            if (changes[key] === null || changes[key] === true) delete data[key];   // on is the default
            else data[key] = changes[key];
        }
        generalData = data;
        const text = JSON.stringify(data, null, 2) + "\n";
        if (generalFile.present) { generalFile.setText(text); return true; }
        runCommand(["mkdir", "-p", root.configHome + "/puck"], code => {
            if (code === 0) { generalFile.setText(text); generalFile.present = true; }
            else root.generalProblem = "Could not make the folder " + root.configHome + "/puck.";
        });
        return true;
    }

    property string styleSaveProblem: ""
    // The style file's settings as last read or written: Puck's own writes are built on
    // this, so two quick changes never lose one another (the file watcher can be late).
    property var styleData: null
    // Change settings in the style file (the Appearance page), keeping the others.
    // `changes`: {key: value}; null or the default value removes the key. A broken file
    // is not overwritten: the user may be editing it by hand.
    function setStyles(changes) {
        if (theme.styleProblem !== "") {
            styleSaveProblem = "The style file has a problem, so it was not changed: " + theme.styleProblem;
            return false;
        }
        const data = Object.assign({ version: 1 }, styleData || {});
        for (const key in changes) {
            const value = changes[key];
            if (value === null || value === theme.styleDefaults[key]) delete data[key];
            else data[key] = value;
        }
        const text = JSON.stringify(data, null, 2) + "\n";
        styleData = data;
        styleWritten = text;
        theme.applyStyle(text);              // shown at once; the file follows
        if (styleFile.present) { styleFile.setText(text); return true; }
        // No file yet: its folder may be missing too.
        styleDirMaker.pending = text;
        styleDirMaker.running = true;
        return true;
    }
    function setStyle(key, value) {
        const changes = {};
        changes[key] = value;
        return setStyles(changes);
    }
    Process {
        id: styleDirMaker
        property string pending: ""
        command: ["mkdir", "-p", root.configHome + "/puck"]
        onExited: (code) => {
            if (code === 0) styleFile.setText(pending);
            else root.styleSaveProblem = "Could not make the folder " + root.configHome + "/puck.";
        }
    }
    // A file that was missing is not watched (there is nothing to watch), so while
    // PhaseShift shows, missing files are looked for again every few seconds.
    Timer {
        interval: 3000
        repeat: true
        running: dashboard.shown && (!appearanceFile.present || !noctaliaColours.present || !styleFile.present)
        onTriggered: {
            if (!appearanceFile.present) appearanceFile.reload();
            if (!noctaliaColours.present) noctaliaColours.reload();
            if (!styleFile.present) styleFile.reload();
        }
    }
    SystemControls { id: systemControls; active: dashboard.shown }
    MediaControls { id: mediaControls }
    // The waveform under Now playing: only while PhaseShift shows and music plays.
    SiteIcons { id: siteIcons }
    Spectrum { id: spectrum; active: dashboard.shown && mediaControls.playing }
    Notifier { id: notifier }
    // The System monitor's numbers and Noctalia's Do Not Disturb, read
    // only while PhaseShift shows.
    SystemStats { id: systemStats; active: dashboard.shown }
    DoNotDisturb { id: doNotDisturb; active: dashboard.shown }
    FloatingWindow {
        id: window
        // Umbriel's window rule matches this exact title as well as the app id
        // (org.quickshell), so no other Quickshell window joins Puck's scratchpad.
        title: "Puck"
        implicitWidth: 1100
        implicitHeight: 760
        // See-through where the docked terminal is: PhaseShift paints its own
        // background around it (Dashboard.qml), and clicks there go to the terminal.
        color: "transparent"
        // The same for the Mini browser's page, below Puck's URL bar while that
        // is open over it.
        mask: Region {
            item: dashboard
            Region {
                intersection: Intersection.Subtract
                x: dashboard.hole.x
                y: dashboard.hole.y
                width: dashboard.hole.width
                height: dashboard.hole.height
            }
            Region {
                intersection: Intersection.Subtract
                x: dashboard.browserHole.x
                y: dashboard.browserHole.y
                width: dashboard.browserHole.width
                height: dashboard.browserHole.height
            }
            // Puck Settings over PhaseShift: clicks there reach it.
            Region {
                intersection: Intersection.Subtract
                x: dashboard.settingsHole.x
                y: dashboard.settingsHole.y
                width: dashboard.settingsHole.width
                height: dashboard.settingsHole.height
            }
            // A parked window in use over PhaseShift: clicks there reach it.
            Region {
                intersection: Intersection.Subtract
                x: dashboard.borrowHole.x
                y: dashboard.borrowHole.y
                width: dashboard.borrowHole.width
                height: dashboard.borrowHole.height
            }
        }
        // The spot left out of PhaseShift's painting while a parked window is in use over
        // it (see the Dashboard's `layer` below): opaque where the window is.
        Item {
            id: borrowMask
            anchors.fill: dashboard
            visible: false
            layer.enabled: true
            Rectangle {
                x: dashboard.borrowHole.x
                y: dashboard.borrowHole.y
                width: dashboard.borrowHole.width
                height: dashboard.borrowHole.height
                color: "white"
            }
            Rectangle {
                x: dashboard.settingsHole.x
                y: dashboard.settingsHole.y
                width: dashboard.settingsHole.width
                height: dashboard.settingsHole.height
                color: "white"
            }
        }
        Dashboard {
            id: dashboard
            anchors.fill: parent
            // Has the keyboard when nothing inside does, so it hears Alt.
            focus: true
            bridge: backend
            system: systemControls
            media: mediaControls
            spectrum: spectrum
            siteIcons: siteIcons
            notifier: notifier
            stats: systemStats
            dnd: doNotDisturb
            // Notification icons: a file, or a name from the desktop's icon theme.
            iconSource: icon => icon.startsWith("/") ? "file://" + icon
                              : icon.startsWith("file://") ? icon : Quickshell.iconPath(icon, true)
            // While a parked window is in use over PhaseShift, or Puck
            // Settings is open over it, nothing of PhaseShift is painted where it
            // is: the desktop draws the focused window on top, and PhaseShift has the
            // focus whenever the pointer is beside it.
            layer.enabled: dashboard.borrowActive || dashboard.settingsActive
            settingsOpen: settingsWindow.visible
            onSettingsCloseRequested: settingsWindow.visible = false
            layer.effect: MultiEffect {
                maskEnabled: true
                maskInverted: true
                maskSource: borrowMask
            }
            onDismissRequested: root.dismiss()
            onSummonRequested: root.summon()
            theme: root.puckTheme
            // On screen: in Umbriel, whether the dashboard scratchpad is showing (the
            // window stays mapped while hidden there); otherwise the window itself.
            shown: backend.desktop && backend.desktop.connected ? !!backend.desktop.dashboard_visible : window.visible
            // The desktop's own name and icon for an app id, via its .desktop file.
            appInfo: appId => {
                if (!appId) return { name: "", icon: "" };
                const entry = DesktopEntries.heuristicLookup(appId);
                return { name: entry && entry.name ? entry.name : "",
                         icon: Quickshell.iconPath(entry && entry.icon ? entry.icon : appId, true) };
            }
            onSourceRequested: relativePath => {
                if (sourceOpener.running) return;
                sourceOpener.command = ["zed", Quickshell.env("PUCK_SOURCE_ROOT") + "/" + relativePath];
                sourceOpener.running = true;
            }
        }
        Shortcut { sequence: "Escape"; onActivated: root.dismiss() }
        Shortcut { sequence: "Ctrl+,"; onActivated: root.openSettings() }
        // Where the pointer is over the window, for the host check's pointer calibration.
        // The hover instrument sits behind the dashboard: on top it kept hover from the
        // dashboard's own handlers (the Mini browser's URL bar folded while pointed at).
        Item {
            anchors.fill: parent
            z: -1
            HoverHandler { id: devHover; enabled: Quickshell.env("PUCK_DEV_IPC") === "1" }
        }
        Item {
            anchors.fill: parent
            PointHandler {
                id: devPress
                property int presses: 0
                enabled: Quickshell.env("PUCK_DEV_IPC") === "1"
                acceptedButtons: Qt.AllButtons
                onActiveChanged: if (active) presses += 1
            }
        }
        // A close request from the window manager (Umbriel's window-close, e.g. Alt+Q)
        // means "hide Puck". Quickshell cannot refuse a close, so the
        // window is opened again at once; Umbriel's rule puts it back, hidden, in the
        // dashboard scratchpad. Without this the window vanished while Puck kept
        // running, and the summon key showed nothing. When the docked terminal is
        // in that scratchpad, the scratchpad stays shown, so the window would come back
        // visible: then Puck puts the scratchpad away (`closeHider`).
        onClosed: Qt.callLater(() => { window.visible = true; closeHider.checks = 0; closeHider.start(); })
    }
    // After a close request: as soon as the reopened window is reported as showing
    // (within about two seconds), hide it the usual way.
    Timer {
        id: closeHider
        property int checks: 0
        interval: 250
        repeat: true
        onTriggered: {
            checks += 1;
            if (checks >= 2 && backend.desktop && backend.desktop.dashboard_visible) { stop(); root.dismiss(); }
            else if (checks >= 8) stop();
        }
    }
    // Hide/Escape. On its own this host hides its window. A launcher that hosts the
    // dashboard inside the window manager (scripts/try-dashboard.py puts it in an
    // Umbriel scratchpad) sets PUCK_DISMISS_COMMAND to a JSON list of program and
    // arguments that puts it away there instead, because hiding the window would take
    // it out of the scratchpad. Provisional: a later protocol request should do this.
    readonly property var dismissCommand: {
        try { return JSON.parse(Quickshell.env("PUCK_DISMISS_COMMAND") || "null"); }
        catch (failure) { return null; }
    }
    function dismiss() {
        if (Array.isArray(dismissCommand) && dismissCommand.length > 0) {
            if (!dismisser.running) { dismisser.command = dismissCommand; dismisser.running = true; }
        } else window.visible = false;
    }
    Process { id: dismisser }
    // Show PhaseShift again (a file drag from the shelf was cancelled). With a
    // dismiss command, that command toggles the scratchpad, so it is run only while
    // PhaseShift is away.
    function summon() {
        if (Array.isArray(dismissCommand) && dismissCommand.length > 0) {
            if (!dashboard.shown && !dismisser.running) { dismisser.command = dismissCommand; dismisser.running = true; }
        } else window.visible = true;
    }
    IpcHandler {
        target: "puck"
        function toggle(): void { window.visible = !window.visible; }
        // What the "Puck Settings" entry in the app launcher runs (scripts/install.py).
        function settings(): void { root.openSettings(); }
    }
    // --- The settings window ---------------------------------------------
    // It opens over PhaseShift, floating in the middle, so PhaseShift changes behind it as
    // you arrange. Umbriel's rule for the title "Puck Settings"
    // (deploy/umbriel/puck.toml) puts it in PhaseShift's scratchpad. From the app launcher
    // while PhaseShift is away, PhaseShift is shown first. A click on PhaseShift beside it
    // closes it (Dashboard.qml `settingsCatcher`); hiding PhaseShift closes it too.
    property bool settingsWanted: false
    function openSettings() {
        systemColours.read();
        if (!dashboard.shown) { settingsWanted = true; summon(); return; }
        settingsWanted = false;
        if (settingsWindow.visible) return;
        Qt.callLater(() => { settingsWindow.visible = true; });
    }
    Connections {
        target: dashboard
        function onShownChanged() {
            if (dashboard.shown) systemColours.read();
            if (dashboard.shown && root.settingsWanted) root.openSettings();
            else if (!dashboard.shown) settingsWindow.visible = false;
        }
    }
    FloatingWindow {
        id: settingsWindow
        title: "Puck Settings"
        visible: false
        implicitWidth: 960
        implicitHeight: 700
        color: theme.surface
        Shortcut { sequences: ["Escape", "Ctrl+W"]; onActivated: settingsWindow.visible = false }
        // Pages: Layout (Arrange), Appearance, Keys, General.
        property int tab: 0
        Row {
            id: settingsTabs
            x: 16
            y: 12
            spacing: 6
            Repeater {
                model: ["Layout", "Appearance", "Keys", "General"]
                AbstractButton {
                    id: tabButton
                    required property string modelData
                    required property int index
                    objectName: "settingsTab_" + modelData
                    readonly property bool current: settingsWindow.tab === index
                    text: modelData
                    hoverEnabled: true
                    implicitWidth: tabLabel.implicitWidth + 28
                    implicitHeight: tabLabel.implicitHeight + 14
                    Accessible.role: Accessible.PageTab
                    Accessible.name: text
                    onClicked: settingsWindow.tab = index
                    background: Rectangle {
                        radius: Math.min(height / 2, theme.controlRadius)
                        color: tabButton.current ? Qt.alpha(theme.primary, 0.18)
                             : tabButton.hovered ? theme.surfaceContainerHigh : "transparent"
                        border.width: tabButton.current || tabButton.visualFocus ? 1 : 0
                        border.color: theme.primary
                    }
                    contentItem: Text {
                        id: tabLabel
                        text: tabButton.text
                        color: tabButton.current ? theme.text : theme.mutedText
                        font.bold: tabButton.current
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                    }
                }
            }
        }
        Loader {
            id: appearancePage
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom; top: settingsTabs.bottom }
            active: settingsWindow.visible && settingsWindow.tab === 1
            visible: settingsWindow.tab === 1
            sourceComponent: AppearancePage {
                theme: root.puckTheme
                setStyles: changes => root.setStyles(changes)
                appearanceFileUsed: appearanceFile.present
                saveProblem: root.styleSaveProblem
            }
        }
        Loader {
            id: keysPage
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom; top: settingsTabs.bottom }
            active: settingsWindow.visible && settingsWindow.tab === 2
            visible: settingsWindow.tab === 2
            sourceComponent: KeysPage {
                theme: root.puckTheme
                tool: root.keysTool
                runCommand: (argv, done) => root.runCommand(argv, done)
            }
        }
        Loader {
            id: generalPage
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom; top: settingsTabs.bottom }
            active: settingsWindow.visible && settingsWindow.tab === 3
            visible: settingsWindow.tab === 3
            sourceComponent: GeneralPage {
                theme: root.puckTheme
                bridge: backend
                general: root.generalData
                problem: root.generalProblem
                setGeneral: changes => root.setGeneral(changes)
                runCommand: (argv, done) => root.runCommand(argv, done)
                canRestart: root.underSystemd
            }
        }
        // Only there while the window is open.
        Loader {
            id: settingsPage
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom; top: settingsTabs.bottom }
            visible: settingsWindow.tab === 0
            active: settingsWindow.visible
            sourceComponent: ArrangePage {
                theme: root.puckTheme
                bridge: backend
                info: dashboard.layoutInfo
                onRemoveRequested: moduleId => dashboard.removeTile(moduleId)
            }
        }
    }
    Process {
        id: sourceOpener
        stderr: SplitParser { onRead: data => backend.error = "Zed: " + data }
        onExited: (exitCode, exitStatus) => { if (exitCode !== 0) backend.error = "Could not open Zed; see the README source map."; }
    }

    // Helpers for the inspection handler below (kept out of it so they are not IPC calls).
    QtObject {
        id: inspect
        // An item's children, and the contents of pop-ups declared in it (a corner
        // menu's lines), which are not among its visual children.
        function kids(item) {
            const out = Array.from(item.children || []);
            for (const d of (item.data || []))
                if (d && d.opened !== undefined && d.contentItem) out.push(d.contentItem);
            return out;
        }
        function find(item, test) {
            if (!item) return null;
            if (test(item)) return item;
            const children = inspect.kids(item);
            for (let i = 0; i < children.length; ++i) {
                const found = inspect.find(children[i], test);
                if (found) return found;
            }
            return null;
        }
        function findAll(item, test, out) {
            if (!item) return out;
            if (test(item)) out.push(item);
            const children = inspect.kids(item);
            for (let i = 0; i < children.length; ++i) inspect.findAll(children[i], test, out);
            return out;
        }
        function noteCard(note) {
            return inspect.find(dashboard, item => item.activeName === note && item.dirty !== undefined);
        }
        function clipboardArea() {
            return inspect.find(dashboard, item => item.kindNames !== undefined && item.items !== undefined);
        }
        function parkedArea() {
            return inspect.find(dashboard, item => item.pendingId !== undefined && item.windows !== undefined);
        }
    }

    // Inspection for the automated host check (ui/tests/host_check.py). Off unless
    // PUCK_DEV_IPC=1; scripts/dev-shell.sh does not set it. It reads what the window
    // shows and presses its buttons the way a click would (the same handlers run),
    // so the check does not depend on a virtual pointer. Not a product interface.
    IpcHandler {
        target: "puck-dev"
        enabled: Quickshell.env("PUCK_DEV_IPC") === "1"

        function status(): string {
            const notes = inspect.findAll(dashboard, item => item.noteName !== undefined && item.dirty !== undefined, [])
                .map(card => ({ note: card.activeName, slot: card.recentCard ? card.slot : -1, loaded: card.loaded,
                                dirty: card.dirty, saving: card.saving, status: card.status, pinned: card.pinned,
                                title: inspect.find(card, i => i.objectName === "noteTitle").text,
                                edited: card.editedText,
                                text: inspect.find(card, i => i.objectName === "noteEditor").text }));
            const area = inspect.parkedArea();
            const tiles = area ? inspect.findAll(area, item => item.objectName === "parkedTile", []).map(tile => ({
                id: tile.modelData.id, title: tile.modelData.title, enabled: tile.enabled, pending: tile.pending,
                x: tile.x, y: tile.y, width: tile.width, height: tile.height,
                window_width: tile.modelData.width, window_height: tile.modelData.height,
                label: tile.Accessible.name, icon: tile.app.icon, app_name: tile.app.name,
                shows_image: tile.showsImage, preview: tile.modelData.preview || null,
                text: area.tileText(tile.modelData, tile.pending), borrowed: !!tile.modelData.borrowed })) : null;
            const clip = inspect.clipboardArea();
            const rows = clip ? inspect.findAll(clip, item => item.objectName === "clipboardItem", []).map(row => ({
                id: row.modelData.id, kind: row.modelData.kind, headline: clip.headline(row.modelData),
                subline: clip.subline(row.modelData), pinned: row.modelData.pinned, enabled: row.enabled,
                details: row.Accessible.description, image_shown: !!inspect.find(row, i =>
                    i.objectName === "clipboardImage" && i.visible && i.status === Image.Ready) })) : null;
            return JSON.stringify({
                clipboard: clip ? { status: inspect.find(clip, i => i.objectName === "clipboardStatus").text,
                                    rows: rows } : null,
                visible: window.visible, ready: backend.ready, busy: backend.busy, error: backend.error,
                revision: backend.dashboard.revision, backend: backend.capabilities.backend,
                desktop: backend.desktop, notes: notes,
                parked_area: area ? { status: inspect.find(area, i => i.objectName === "parkedStatus").text,
                                      pending: area.pendingId, tiles: tiles } : null
            });
        }
        // Whether Quickshell reloads the interface when its files change (off when live).
        function watching(): string { return JSON.stringify(root.settings.watchFiles); }
        function show(): void { window.visible = true; }
        function hide(): void { window.visible = false; }
        function press(objectName: string): string {
            // The first one showing (several note cards have a corner menu).
            const all = inspect.findAll(dashboard, item => item.objectName === objectName, []);
            const button = all.find(item => item.visible && item.enabled) || all[0];
            if (!button) return "missing";
            if (!button.enabled || !button.visible) return "disabled";
            button.clicked();
            return "pressed";
        }
        function setNoteText(note: string, text: string): string {
            const card = inspect.noteCard(note);
            if (!card) return "missing";
            inspect.find(card, item => item.objectName === "noteEditor").text = text;
            return "set";
        }
        // Widgets: kind, place, what a clock shows, whether its edit chrome shows.
        function widgets(): string {
            return JSON.stringify(inspect.findAll(dashboard, item => item.dateText !== undefined && item.placement !== undefined, [])
                .map(w => ({ x: w.parent.x, y: w.parent.y, width: w.width, height: w.height, time: w.timeText,
                             date: w.dateText, date_shown: inspect.find(w, i => i.objectName === "clockDate").visible,
                             chrome: inspect.find(w, i => i.objectName === "widgetMove").visible })));
        }
        // The bottom strip's widgets: where each is and what it shows, and the
        // notifications and media actions recorded in the dry run.
        function strip(): string {
            const of = name => inspect.find(dashboard, i => i.objectName === "tile_" + name);
            const place = t => t ? { x: t.x, y: t.y, width: t.width, height: t.height } : null;
            const timer = of("focus_timer"), media = of("now_playing"), clock = of("clock");
            const calendar = of("calendar"), notices = of("notifications");
            const timerItem = timer && timer.item;
            return JSON.stringify({
                timer: timer ? Object.assign(place(timer), timerItem ? {
                    phase: timerItem.phase, running: timerItem.running, time: timerItem.timeText,
                    focus_done: timerItem.focusDone, loaded: timerItem.loaded } : {}) : null,
                media: media ? Object.assign(place(media), media.item ? {
                    title: inspect.find(media.item, i => i.objectName === "mediaTitle").text } : {}) : null,
                clock: clock ? place(clock) : null,
                calendar: calendar ? Object.assign(place(calendar), calendar.item ? {
                    asks_for_address: inspect.find(calendar.item, i => i.objectName === "calendarAddress").visible,
                    date: inspect.find(calendar.item, i => i.objectName === "calendarDate").text,
                    today: inspect.find(calendar.item, i => i.objectName === "calendarToday").text } : {}) : null,
                notifications_widget: notices ? Object.assign(place(notices), notices.item ? {
                    empty: inspect.find(notices.item, i => i.objectName === "notificationsEmpty").text } : {}) : null,
                zones: inspect.findAll(dashboard, i => i.objectName === "reservedZone", []).map(z => z.zone),
                notifications: notifier.sent, media_actions: mediaControls.ran
            });
        }
        // Drag the first clock by (dx, dy) and let go, as dragging it while editing would.
        function dragClock(dx: string, dy: string): string {
            const w = inspect.find(dashboard, item => item.dateText !== undefined && item.placement !== undefined);
            if (!w) return "missing";
            if (!dashboard.editing) return "disabled";
            dashboard.dragWidget(w.parent, Number(dx), Number(dy), false);
            dashboard.dropWidget(w.parent);
            return "pressed";
        }
        // The settings window's Arrange page.
        function settingsState(): string {
            const p = settingsPage.item;
            return JSON.stringify({ open: settingsWindow.visible, own: dashboard.layoutInfo.own,
                tiles: dashboard.layoutInfo.tiles, message: p ? p.message : null, saving: p ? p.saving : null,
                addable: p ? p.addable.map(a => a.kind) : null, undo: p ? p.history.length : null });
        }
        // Drag a tile by (dx, dy) PhaseShift pixels and let go; `sides` ("right",
        // "left,top"…) drags those edges instead, "" moves it.
        function settingsDrag(kind: string, sides: string, dx: string, dy: string): string {
            const p = settingsPage.item;
            const t = p && p.info.tiles.find(t => t.kind === kind);
            if (!t) return "missing";
            p.selected = t.id;
            // "shift:right" drags as with Shift held (the neighbours follow).
            const together = sides.startsWith("shift:");
            if (together) sides = sides.slice(6);
            if (sides !== "") { p.resizeTo(t.id, sides.split(","), Number(dx), Number(dy), together); p.resizeDone(); }
            else {
                p.dragTo(t.id, Number(dx), Number(dy), t.x + t.width / 2 + Number(dx), t.y + t.height / 2 + Number(dy));
                p.dropNow();
            }
            return "done";
        }
        function settingsPress(objectName: string): string {
            const button = settingsPage.item && inspect.find(settingsPage.item, i => i.objectName === objectName);
            if (!button) return "missing";
            if (!button.enabled) return "disabled";
            button.clicked();
            return "pressed";
        }
        function openSettingsFromPhaseShift(): void { root.openSettings(); }
        function settingsClose(): void { settingsWindow.visible = false; }
        // The Appearance page.
        function settingsTab(index: int): void { settingsWindow.tab = index; }
        function chooseTheme(choice: string): string {
            settingsWindow.tab = 1;
            const page = appearancePage.item;
            const option = page ? inspect.find(page, i => i.objectName === "theme_" + choice) : null;
            if (!option) return "no option";
            option.clicked();
            return "clicked; theme " + theme.themeChoice;
        }
        function themeStatus(): string {
            return JSON.stringify({ choice: theme.themeChoice, source: theme.source, problem: theme.problem,
                                    surface: String(theme.surface), primary: String(theme.primary),
                                    text: String(theme.text), mode: theme.mode,
                                    system_read: systemColours.text !== "", reader_running: colourReader.running,
                                    save_problem: root.styleSaveProblem,
                                    // The colours the settings pages draw with (they must be these).
                                    appearance_page_surface: appearancePage.item ? String(appearancePage.item.theme.surface) : null,
                                    layout_page_surface: settingsPage.item ? String(settingsPage.item.theme.surface) : null });
        }
        // A setting changed as its slider would: queued, then saved together.
        function appearanceSet(key: string, value: real): string {
            settingsWindow.tab = 1;
            const page = appearancePage.item;
            if (!page) return "hidden";
            page.queue(key, value);
            page.flush();
            return "set";
        }
        // The Keys and General pages.
        function keysStatus(): string {
            settingsWindow.tab = 2;
            const page = keysPage.item;
            if (!page) return JSON.stringify({ shown: false });
            return JSON.stringify({ shown: true, busy: page.busy, info: page.info, message: page.message,
                                    tool: root.keysTool });
        }
        function generalToggle(key: string): string {
            settingsWindow.tab = 3;
            const page = generalPage.item;
            const sw = page ? inspect.find(page, i => i.objectName === "general_" + key) : null;
            if (!sw) return "missing";
            sw.toggle();
            sw.toggled();
            return "toggled";
        }
        function generalStatus(): string {
            settingsWindow.tab = 3;
            const page = generalPage.item;
            if (!page) return JSON.stringify({ shown: false });
            const restart = inspect.find(page, i => i.objectName === "general_restart");
            return JSON.stringify({ shown: true, general: root.generalData, problem: root.generalProblem,
                                    restart_needed: page.restartNeeded, restart_offered: !!restart && restart.visible,
                                    login: page.loginState });
        }
        function captureSettingsTab(path: string): string {
            const page = [settingsPage, appearancePage, keysPage, generalPage][settingsWindow.tab].item;
            if (!page) return "hidden";
            page.grabToImage(result => result.saveToFile(path));
            return "requested";
        }
        function captureAppearance(path: string): string {
            if (!appearancePage.item) return "hidden";
            appearancePage.item.grabToImage(result => result.saveToFile(path));
            return "requested";
        }
        function captureSettings(path: string): string {
            if (!settingsPage.item) return "hidden";
            settingsPage.item.grabToImage(result => result.saveToFile(path));
            return "requested";
        }
        function setEditing(on: bool): void { dashboard.editing = on; }
        function editing(): bool { return dashboard.editing; }
        function pointer(): string {
            return JSON.stringify({ hovered: devHover.hovered, x: devHover.point.position.x, y: devHover.point.position.y,
                                    presses: devPress.presses });
        }
        // Where an item is in the window: {x, y, width, height}.
        function itemRect(objectName: string): string {
            const item = inspect.find(dashboard, i => i.objectName === objectName);
            return item ? JSON.stringify(item.mapToItem(dashboard, 0, 0, item.width, item.height)) : "null";
        }
        // What the removed Hide/Close buttons did, for the automated check only.
        function dismiss(): void { root.dismiss(); }
        function addWidget(kind: string): void { dashboard.addWidget(kind); }
        // The layout: whether it matches the reference, and the reserved zones.
        function layout(): string {
            const current = {};
            for (const m of backend.dashboard.modules || []) current[m.id] = m.placement;
            const wanted = dashboard.reference.placements;
            return JSON.stringify({
                arranged: wanted.every(p => { const c = current[p.module];
                    return c && ["x", "y", "width", "height"].every(k => c[k] === p.placement[k]); }),
                width: dashboard.viewRect().width, height: dashboard.viewRect().height,
                reserved: inspect.findAll(dashboard, i => i.objectName === "reservedZone", [])
                    .map(z => ({ name: z.zone, x: z.x, y: z.y, width: z.width, height: z.height })),
                problem_shown: inspect.find(dashboard, i => i.objectName === "problemMessage").visible });
        }
        // System toggles: what each shows, and the actions recorded in dry run.
        function toggles(): string {
            const names = ["toggleWifi", "toggleBluetooth", "toggleBrightness", "toggleAudio", "toggleNightLight", "toggleDnd", "togglePower"];
            const shown = {};
            for (const name of names) {
                const t = inspect.find(dashboard, i => i.objectName === name);
                if (t) {
                    const icon = inspect.find(t, i => i.objectName === "toggleIcon");
                    shown[name] = { state: t.stateText, visible: t.visible,
                                    on: t.on, enabled: t.enabled, width: t.width, height: t.height,
                                    icon: icon ? icon.name : null,
                                    icon_from_noctalia: icon ? icon.fromNoctalia : null,
                                    icon_codepoint: icon && icon.glyph ? icon.glyph.codePointAt(0) : null };
                }
            }
            return JSON.stringify({ shown: shown, dry_run: systemControls.dryRun, ran: systemControls.ran,
                                    problem: systemControls.problem, icon_font: theme.iconFont });
        }
        function captureToggles(path: string): string {
            const area = inspect.find(dashboard, i => i.powerMenu !== undefined && i.system !== undefined);
            if (!area) return "missing";
            area.grabToImage(result => result.saveToFile(path));
            return "requested";
        }
        // The docked terminal: the hole PhaseShift leaves and what the tile says.
        function terminal(): string {
            const tile = dashboard.terminalTile();
            return JSON.stringify({ hole: dashboard.holeRect, hole_active: dashboard.holeActive,
                                    mask_hole: { x: dashboard.hole.x, y: dashboard.hole.y,
                                                 width: dashboard.hole.width, height: dashboard.hole.height },
                                    message: tile && tile.item ? inspect.find(tile.item, i => i.objectName === "terminalMessage").text : null,
                                    placeholder: tile && tile.item ? inspect.find(tile.item, i => i.objectName === "terminalPlaceholder").visible : null,
                                    window: dashboard.terminalWindow,
                                    tile: tile ? tile.mapToItem(dashboard, 0, 0, tile.width, tile.height) : null,
                                    view: dashboard.viewRect() });
        }
        // The Mini browser: its spot, the bar and what the tile says.
        function browser(): string {
            const tile = dashboard.browserTile();
            const item = tile && tile.item ? tile.item : null;
            const find = name => item ? inspect.find(item, i => i.objectName === name) : null;
            return JSON.stringify({ rect: dashboard.browserRect, active: dashboard.browserActive,
                                    mask_hole: { x: dashboard.browserHole.x, y: dashboard.browserHole.y,
                                                 width: dashboard.browserHole.width, height: dashboard.browserHole.height },
                                    bar_open: item ? item.barOpen : null,
                                    bar_hovered: item ? item.barHovered : null,
                                    bar_asked: item ? item.asked : null,
                                    pointer_on_phaseshift: dashboard.pointerOnPhaseShift,
                                    address_field: find("browserAddress") ? find("browserAddress").text : null,
                                    message: find("browserMessage") ? find("browserMessage").text : null,
                                    placeholder: find("browserPlaceholder") ? find("browserPlaceholder").visible : null,
                                    status: backend.browser, window: dashboard.browserWindow,
                                    tile: tile ? tile.mapToItem(dashboard, 0, 0, tile.width, tile.height) : null });
        }
        // Type into the Mini browser's bar and press Enter, as a person would.
        function browserGo(address: string): string {
            const tile = dashboard.browserTile();
            if (!tile || !tile.item) return "missing";
            tile.item.go(address);
            return "sent";
        }
        // Press a toggle, or an entry of the Power menu ("power_shutdown").
        function pressToggle(objectName: string): string {
            const area = inspect.find(dashboard, i => i.powerMenu !== undefined && i.system !== undefined);
            const button = inspect.find(dashboard, i => i.objectName === objectName)
                || (area && inspect.find(area.powerMenu.contentItem, i => i.objectName === objectName));
            if (!button) return "missing";
            if (!button.enabled) return "disabled";
            button.clicked();
            return "pressed";
        }
        // Picture of the area around the first clock.
        function captureClock(path: string): string {
            const w = inspect.find(dashboard, item => item.dateText !== undefined && item.placement !== undefined);
            if (!w) return "missing";
            w.grabToImage(result => result.saveToFile(path));
            return "saved";
        }
        // Type into the note card at a place number, as clicking it and typing would.
        function typeInCard(slot: string, text: string): string {
            const card = inspect.find(dashboard, item => item.recentCard === true && item.slot === Number(slot));
            if (!card) return "missing";
            const editor = inspect.find(card, item => item.objectName === "noteEditor");
            if (!editor.enabled) return "disabled";
            editor.forceActiveFocus();
            editor.text = text;
            return "set";
        }
        // Save a note card now instead of waiting for the automatic save.
        function saveNote(note: string): string {
            const card = inspect.noteCard(note);
            if (!card) return "missing";
            if (!card.dirty) return "disabled";
            card.flush();
            return "pressed";
        }
        // Which note each recent-note card shows, and which notes are older.
        function noteCards(): string {
            return JSON.stringify({ arrangement: dashboard.arrangement, older: dashboard.notesOffDashboard,
                                    pinned: backend.pinnedNotes, shown: dashboard.shown });
        }
        function pinNote(note: string, pinned: bool): string {
            const card = inspect.noteCard(note);
            if (!card) return "missing";
            card.pinRequested(pinned);
            return "pressed";
        }
        function openOlder(note: string): string {
            if (dashboard.notesOffDashboard.indexOf(note) < 0) return "missing";
            dashboard.openOlder(note);
            return "pressed";
        }
        function clickParked(windowId: string): string {
            const area = inspect.parkedArea();
            const tile = area && inspect.find(area, item => item.objectName === "parkedTile" && item.modelData.id === windowId);
            if (!tile) return "missing";
            if (!tile.enabled) return "disabled";
            tile.clicked();
            return "pressed";
        }
        // Press a clipboard row ("copy"), or its "pin" or "delete" button.
        function clipboardAction(itemId: string, action: string): string {
            const clip = inspect.clipboardArea();
            const row = clip && inspect.find(clip, i => i.objectName === "clipboardItem" && i.modelData.id === itemId);
            if (!row) return "missing";
            const target = action === "copy" ? row
                         : inspect.find(row, i => i.objectName === (action === "pin" ? "clipboardPin" : "clipboardDelete"));
            if (!target || !target.enabled) return "disabled";
            target.clicked();
            return "pressed";
        }
        // Picture of the clipboard tile alone (it may sit below the visible area).
        function captureClipboard(path: string): string {
            const clip = inspect.clipboardArea();
            if (!clip) return "missing";
            clip.grabToImage(result => result.saveToFile(path));
            return "requested";
        }
        // Picture of the whole PhaseShift window (the docked terminal is a separate
        // window and is not in it).
        function captureWindow(path: string): string {
            dashboard.grabToImage(result => result.saveToFile(path));
            return "requested";
        }
        // The colours and style in use.
        function look(): string {
            const card = inspect.find(dashboard, i => i.objectName === "tileCard");
            return JSON.stringify({ source: theme.source, problem: theme.problem, mode: theme.mode,
                                    style_problem: theme.styleProblem, surface: String(theme.surface),
                                    card: String(theme.cardFill), primary: String(theme.primary),
                                    background_opacity: theme.backgroundOpacity, card_radius: theme.cardRadius,
                                    drawn_card: card ? String(card.color) : null,
                                    drawn_radius: card ? card.radius : null,
                                    outline: String(theme.tileOutline), highlight: String(theme.highlight),
                                    highlighted: dashboard.hoveredTile ? dashboard.hoveredTile.objectName : null });
        }
        function capture(path: string): string {
            if (!window.visible) return "hidden";
            dashboard.grabToImage(result => result.saveToFile(path));
            return "requested";
        }
    }
}

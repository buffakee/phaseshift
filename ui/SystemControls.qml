import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Networking
import Quickshell.Bluetooth
import Quickshell.Services.Pipewire

// The live state and actions behind the system toggles tile. The tile
// (SystemToggles.qml) only reads these properties and calls these functions, so
// its tests use a pretend object with the same names.
//
// Where each one comes from:
//   Wi-Fi       NetworkManager, through Quickshell.Networking (state and switch)
//   Bluetooth   BlueZ, through Quickshell.Bluetooth (state and switch)
//   Audio       PipeWire's default output, through Quickshell.Services.Pipewire
//   Brightness  read from /sys/class/backlight; set with `noctalia msg brightness-set`
//   Night light `noctalia msg nightlight-enable/-disable`; Noctalia does not report
//               whether it is on, so the state is the one last set from here
//   Power       `noctalia msg session <action>` (lock, suspend, logout, reboot,
//               shutdown); the tile asks first. The power button itself opens
//               Noctalia's own power menu, `noctalia msg panel-toggle session`
//              ; Puck's menu is only the fallback when that fails
//   Do Not Disturb  DoNotDisturb.qml (shared with the notifications widget)
//   Power profile   read from the desktop's power-profiles service (UPower's
//               org.freedesktop.UPower.PowerProfiles, here tuned-ppd) with `busctl
//               get-property` (read only); set with `noctalia msg power-set`
//   Caffeine    `noctalia msg caffeine-enable/-disable` (keeps the screen from going
//               idle); Noctalia does not report it, so, as for night light, the state
//               is the one last set from here
// Noctalia is the desktop shell Puck works with; these are its supported commands.
//
// PUCK_SYSTEM_DRY_RUN=1 (the automated host check) records every action in `ran`
// instead of doing it, so a test never switches anything on the real computer.
Item {
    id: controls
    // Read the brightness regularly only while PhaseShift is on screen.
    property bool active: true
    readonly property bool dryRun: Quickshell.env("PUCK_SYSTEM_DRY_RUN") === "1"
    property var ran: []
    property string problem: ""

    // --- Wi-Fi ------------------------------------------------------------------
    readonly property bool wifiAvailable: Networking.backend === NetworkBackendType.NetworkManager
        && (Networking.devices.values || []).some(d => d.type === DeviceType.Wifi)
    readonly property bool wifiOn: wifiAvailable && Networking.wifiEnabled && Networking.wifiHardwareEnabled
    function setWifi(on) {
        if (record("wifi " + (on ? "on" : "off"))) return;
        Networking.wifiEnabled = on;
    }

    // --- Bluetooth --------------------------------------------------------------
    readonly property var adapter: Bluetooth.defaultAdapter
    readonly property bool bluetoothAvailable: adapter !== null && adapter !== undefined
    readonly property bool bluetoothOn: bluetoothAvailable && adapter.enabled
    function setBluetooth(on) {
        if (record("bluetooth " + (on ? "on" : "off"))) return;
        if (bluetoothAvailable) adapter.enabled = on;
    }

    // --- Audio ------------------------------------------------------------------
    readonly property var sink: Pipewire.ready ? Pipewire.defaultAudioSink : null
    PwObjectTracker { objects: controls.sink ? [controls.sink] : [] }
    readonly property bool audioAvailable: !!sink && !!sink.audio
    readonly property bool muted: audioAvailable && sink.audio.muted
    readonly property real volume: audioAvailable ? sink.audio.volume : 0
    function setMuted(on) {
        if (record("mute " + (on ? "on" : "off"))) return;
        if (audioAvailable) sink.audio.muted = on;
    }
    function setVolume(value) {
        const v = Math.max(0, Math.min(1, value));
        if (record("volume " + Math.round(v * 100))) return;
        if (audioAvailable) sink.audio.volume = v;
    }

    // --- Brightness -------------------------------------------------------------
    property bool brightnessAvailable: false
    property real brightness: 0
    Process {
        id: brightnessReader
        command: ["/bin/sh", "-c", "for d in /sys/class/backlight/*; do "
                  + "[ -r \"$d/brightness\" ] && echo \"$(cat \"$d/brightness\") $(cat \"$d/max_brightness\")\" && exit 0; "
                  + "done; exit 1"]
        stdout: SplitParser {
            onRead: line => {
                const parts = line.trim().split(/\s+/).map(Number);
                if (parts.length === 2 && parts[1] > 0 && !brightnessSender.pending) {
                    controls.brightness = parts[0] / parts[1];
                    controls.brightnessAvailable = true;
                }
            }
        }
        onExited: code => { if (code !== 0) controls.brightnessAvailable = false; }
    }
    Timer {
        interval: 3000; repeat: true; triggeredOnStart: true
        running: controls.active
        onTriggered: if (!brightnessReader.running) brightnessReader.running = true
    }
    // A slider sends many values; only the latest is sent, at most every 150 ms.
    Timer {
        id: brightnessSender
        property bool pending: false
        property int percent: 0
        interval: 150
        onTriggered: {
            controls.runCommand(["noctalia", "msg", "brightness-set", percent + "%"]);
            pending = false;
        }
    }
    function setBrightness(value) {
        const v = Math.max(0.01, Math.min(1, value));
        brightness = v;
        brightnessSender.percent = Math.round(v * 100);
        brightnessSender.pending = true;
        brightnessSender.restart();
    }

    // --- Night light ------------------------------------------------------
    property bool nightLightOn: false
    property bool nightLightKnown: false
    function setNightLight(on) {
        nightLightOn = on;
        nightLightKnown = true;
        runCommand(["noctalia", "msg", on ? "nightlight-enable" : "nightlight-disable"]);
    }

    // --- Power profile ---------------------------------------------------
    // "power-saver", "balanced" or "performance"; "" when there is no profiles service.
    property string powerProfile: ""
    property var powerProfiles: []
    readonly property bool powerProfileAvailable: powerProfile !== ""
    // Pure: reads `busctl get-property … ActiveProfile Profiles` output.
    function readProfiles(text) {
        const lines = String(text).trim().split("\n");
        const active = /^s "([^"]+)"/.exec(lines[0] || "");
        if (!active) return null;
        const offered = [];
        const re = /"Profile" s "([^"]+)"/g;
        let m;
        while ((m = re.exec(lines[1] || "")) !== null) offered.push(m[1]);
        return { active: active[1], offered: offered };
    }
    Process {
        id: profileReader
        command: ["busctl", "get-property", "org.freedesktop.UPower.PowerProfiles",
                  "/org/freedesktop/UPower/PowerProfiles", "org.freedesktop.UPower.PowerProfiles",
                  "ActiveProfile", "Profiles"]
        property string text: ""
        stdout: SplitParser { splitMarker: ""; onRead: data => profileReader.text += data }
        onStarted: text = ""
        onExited: code => {
            if (profileSettle.running) return;           // just set from here
            const found = code === 0 ? controls.readProfiles(text) : null;
            controls.powerProfile = found ? found.active : "";
            controls.powerProfiles = found ? found.offered : [];
        }
    }
    Timer {
        interval: 3000; repeat: true; triggeredOnStart: true
        running: controls.active
        onTriggered: if (!profileReader.running) profileReader.running = true
    }
    // Shows the chosen profile straight away; reads again once it has been set.
    Timer { id: profileSettle; interval: 1500 }
    function setPowerProfile(profile) {
        if (["power-saver", "balanced", "performance"].indexOf(profile) < 0) return;
        powerProfile = profile;
        profileSettle.restart();
        runCommand(["noctalia", "msg", "power-set", profile]);
    }

    // --- Caffeine --------------------------------------------------------
    property bool caffeineOn: false
    property bool caffeineKnown: false
    function setCaffeine(on) {
        caffeineOn = on;
        caffeineKnown = true;
        runCommand(["noctalia", "msg", on ? "caffeine-enable" : "caffeine-disable"]);
    }

    // --- Power ------------------------------------------------------------------
    function session(action) {
        if (["lock", "suspend", "logout", "reboot", "shutdown"].indexOf(action) < 0) return;
        runCommand(["noctalia", "msg", "session", action]);
    }

    // Noctalia's own session (power) menu, the one its bar opens. `failed` is
    // called when Noctalia is not there or refuses, so the tile can show its own.
    function openPowerMenu(failed) {
        runCommand(["noctalia", "msg", "panel-toggle", "session"], failed);
    }

    // --- Running commands -------------------------------------------------------
    // True when the action was only recorded (dry run).
    function record(what) {
        if (!dryRun) return false;
        ran = ran.concat([what]);
        return true;
    }
    // `failed` (optional) is called instead of reporting a problem when it fails.
    function runCommand(command, failed) {
        if (record(command.join(" "))) return;
        const process = runner.createObject(controls, { command: command, failed: failed || null });
        process.running = true;
    }
    Component {
        id: runner
        Process {
            property var failed: null
            property string said: ""
            stderr: SplitParser { onRead: data => said = data }
            onExited: code => {
                if (code === 0) controls.problem = "";
                else if (failed) failed();
                else controls.problem = said || "“" + command.slice(0, 3).join(" ") + "” did not work";
                destroy();
            }
        }
    }
}

import QtQuick
import Quickshell
import Quickshell.Io
import "VisualizerSettings.js" as Visualizer

// The waveform's numbers: runs `puck-spectrum` (crates/puck-spectrum), a
// port of how Noctalia's bar visualiser turns the desktop's sound into bands, and keeps
// the latest line as `bars` (numbers 0–0.9, lowest pitch first). It runs only while
// `active` (PhaseShift shows and something is playing); nothing is recorded or saved.
// The program: PUCK_SPECTRUM_COMMAND, else the development build in this checkout.
//
// So the drawing matches Noctalia's bar, it also reads the settings of the bar's
// audio_visualizer widget once, from `noctalia msg config-get widget` (read only):
// `bands`, `mirrored`, `centered`, `reversed`, `color_1`, `color_2`. Without Noctalia,
// or where a setting is not given, Noctalia's own defaults apply (16 bands, mirrored,
// centred, both colours "primary").
Item {
    id: spectrum
    property bool active: false
    property var bars: []
    // Noctalia's audio_visualizer settings (its defaults until read).
    property int count: 16
    property bool mirrored: true
    property bool centered: true
    property bool reversed: false
    property string color1: "primary"
    property string color2: "primary"
    readonly property string program: Quickshell.env("PUCK_SPECTRUM_COMMAND")
        || (Quickshell.env("PUCK_SOURCE_ROOT") ? Quickshell.env("PUCK_SOURCE_ROOT") + "/target/debug/puck-spectrum" : "")
    onActiveChanged: if (!active) bars = []

    // The settings, from `noctalia msg config-get widget` (VisualizerSettings.js).
    function readSettings(text) {
        const found = Visualizer.parse(text);
        if (!found) return false;
        count = found.bands; mirrored = found.mirrored; centered = found.centered;
        reversed = found.reversed; color1 = found.color1; color2 = found.color2;
        return true;
    }
    Process {
        id: settingsReader
        running: true
        command: ["noctalia", "msg", "config-get", "widget"]
        property string text: ""
        stdout: SplitParser { splitMarker: ""; onRead: data => settingsReader.text += data }
        onExited: code => { if (code === 0) spectrum.readSettings(text); }
    }

    Process {
        id: reader
        running: spectrum.active && spectrum.program !== "" && !settingsReader.running
        command: [spectrum.program, String(spectrum.count)]
        stdout: SplitParser {
            onRead: data => spectrum.bars = data.trim().split(" ").map(Number)
        }
    }
}

import QtQuick
import Quickshell
import Quickshell.Io
import "SystemStats.js" as Stats

// The live numbers behind the System monitor tile: read from the kernel every
// two seconds while PhaseShift shows, never while it is hidden. The tile
// (SystemMonitor.qml) only reads these properties, so its tests use a pretend object
// with the same names. Nothing is changed on the computer; only files under /proc and
// /sys are read, and `df` is run for the disk.
Item {
    id: stats
    property bool active: true
    readonly property int interval: 2000

    // null while not known (the first reading, or a computer without that sensor).
    property var cpu: null              // share in use, 0–1
    property var temperature: null      // °C
    property var memory: null           // {total, used, fraction}
    property var disk: null             // {size, used, fraction}
    property var network: null          // {down, up} bytes per second
    property string problem: ""

    property var lastCpu: null
    property var lastNet: null
    property real lastAt: 0
    property string buffer: ""

    Process {
        id: reader
        command: ["/bin/sh", "-c",
            "echo @stat; head -n 1 /proc/stat; echo @mem; cat /proc/meminfo; "
            + "echo @net; cat /proc/net/dev; echo @temp; "
            + "for h in /sys/class/hwmon/hwmon*; do n=$(cat \"$h/name\" 2>/dev/null); "
            + "for t in \"$h\"/temp*_input; do [ -r \"$t\" ] && echo \"$n $(cat \"$t\")\"; done; done 2>/dev/null; "
            + "echo @disk; df -P -B1 / 2>/dev/null | tail -n 1"]
        stdout: SplitParser { onRead: line => stats.buffer += line + "\n" }
        onExited: code => {
            stats.read(stats.buffer, Date.now());
            stats.buffer = "";
        }
    }
    // One reading's text (also used by the component tests).
    function read(text, now) {
        const s = Stats.sections(text);
        const cpuNow = Stats.cpuTimes(s.stat[0]);
        cpu = Stats.cpuUse(lastCpu, cpuNow);
        lastCpu = cpuNow;
        memory = Stats.memory(s.mem);
        temperature = Stats.cpuTemperature(s.temp);
        disk = Stats.disk(s.disk);
        const netNow = Stats.networkBytes(s.net);
        network = Stats.networkRate(lastNet, netNow, (now - lastAt) / 1000);
        lastNet = netNow;
        lastAt = now;
        problem = cpuNow || memory ? "" : "The system's numbers could not be read.";
    }
    Timer {
        interval: stats.interval
        repeat: true
        triggeredOnStart: true
        running: stats.active
        onTriggered: if (!reader.running) { stats.buffer = ""; reader.running = true; }
    }
    // Coming back after a while: the old reading would give a long average.
    onActiveChanged: if (active) { lastCpu = null; lastNet = null; }
}

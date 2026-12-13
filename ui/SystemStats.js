// Reading the kernel's numbers for the System monitor. Pure functions, so
// the component tests can feed them made-up text; SystemStats.qml runs the reading.
//
// One reading is the output of a small shell script (SystemStats.qml), in sections:
//   @stat   the first line of /proc/stat (processor time since boot)
//   @mem    /proc/meminfo
//   @net    /proc/net/dev (bytes through each network interface since boot)
//   @temp   "<sensor name> <millidegrees>" for each hwmon temperature input
//   @disk   `df -P -B1 /` (the root file system), last line
.pragma library

function sections(text) {
    var out = { stat: [], mem: [], net: [], temp: [], disk: [] };
    var current = null;
    var lines = String(text || "").split("\n");
    for (var i = 0; i < lines.length; i++) {
        var line = lines[i];
        var m = /^@(\w+)\s*$/.exec(line);
        if (m) { current = out.hasOwnProperty(m[1]) ? m[1] : null; continue; }
        if (current && line.trim() !== "") out[current].push(line);
    }
    return out;
}

// {total, idle} from "cpu  user nice system idle iowait irq softirq steal ...".
function cpuTimes(line) {
    var parts = String(line || "").trim().split(/\s+/);
    if (parts[0] !== "cpu" || parts.length < 5) return null;
    var total = 0;
    for (var i = 1; i < parts.length && i <= 8; i++) total += Number(parts[i]) || 0;
    var idle = (Number(parts[4]) || 0) + (Number(parts[5]) || 0);   // idle + iowait
    return { total: total, idle: idle };
}

// Share of processor time in use between two readings (0–1), or null.
function cpuUse(previous, current) {
    if (!previous || !current) return null;
    var total = current.total - previous.total;
    if (total <= 0) return null;
    return Math.max(0, Math.min(1, 1 - (current.idle - previous.idle) / total));
}

// {total, used, fraction} in bytes; "used" is what is not available (as `free` shows).
function memory(lines) {
    var values = {};
    for (var i = 0; i < lines.length; i++) {
        var m = /^(\w+):\s+(\d+)\s*kB/.exec(lines[i]);
        if (m) values[m[1]] = Number(m[2]) * 1024;
    }
    if (!values.MemTotal) return null;
    var available = values.MemAvailable !== undefined ? values.MemAvailable
        : (values.MemFree || 0) + (values.Buffers || 0) + (values.Cached || 0);
    var used = Math.max(0, values.MemTotal - available);
    return { total: values.MemTotal, used: used, fraction: used / values.MemTotal };
}

// Interfaces that are not a way out of the computer.
function virtualInterface(name) {
    return name === "lo" || /^(veth|docker|br-|virbr|vnet|tun|tap|wg|lxc|podman)/.test(name);
}

// {rx, tx}: bytes received and sent since boot through real interfaces.
function networkBytes(lines) {
    var rx = 0, tx = 0, found = false;
    for (var i = 0; i < lines.length; i++) {
        var m = /^\s*([^:\s]+):\s*(.*)$/.exec(lines[i]);
        if (!m || virtualInterface(m[1])) continue;
        var fields = m[2].trim().split(/\s+/).map(Number);
        if (fields.length < 9) continue;
        rx += fields[0];
        tx += fields[8];
        found = true;
    }
    return found ? { rx: rx, tx: tx } : null;
}

// Bytes per second between two readings `seconds` apart: {down, up}, or null.
function networkRate(previous, current, seconds) {
    if (!previous || !current || !(seconds > 0)) return null;
    return { down: Math.max(0, (current.rx - previous.rx) / seconds),
             up: Math.max(0, (current.tx - previous.tx) / seconds) };
}

// The processor's temperature in °C: the processor's own sensor if there is one
// (k10temp, coretemp, zenpower, cpu_thermal), else the ACPI zone, else the hottest.
function cpuTemperature(lines) {
    var bySensor = {};
    var hottest = null;
    for (var i = 0; i < lines.length; i++) {
        var parts = String(lines[i]).trim().split(/\s+/);
        if (parts.length < 2) continue;
        var degrees = Number(parts[parts.length - 1]) / 1000;
        if (!(degrees > -40 && degrees < 150)) continue;
        var name = parts[0];
        // The first input of a sensor is its main one (Tctl, Package id 0).
        if (bySensor[name] === undefined) bySensor[name] = degrees;
        if (hottest === null || degrees > hottest) hottest = degrees;
    }
    var preferred = ["k10temp", "coretemp", "zenpower", "cpu_thermal", "acpitz"];
    for (var j = 0; j < preferred.length; j++)
        if (bySensor[preferred[j]] !== undefined) return bySensor[preferred[j]];
    return hottest;
}

// {size, used, fraction} from df's line: "Filesystem 1-blocks Used Available Capacity Mounted".
function disk(lines) {
    if (!lines.length) return null;
    var parts = String(lines[lines.length - 1]).trim().split(/\s+/);
    if (parts.length < 6) return null;
    var size = Number(parts[1]), used = Number(parts[2]), free = Number(parts[3]);
    if (!(size > 0)) return null;
    // As df's own percentage: used out of what the user can use.
    return { size: size, used: used, fraction: used / Math.max(1, used + free) };
}

// "1.2 GB", "340 kB"… (decimal units, as Noctalia and file managers show sizes).
function bytes(n) {
    if (n === null || n === undefined || isNaN(n)) return "–";
    var units = ["B", "kB", "MB", "GB", "TB"];
    var i = 0;
    while (n >= 1000 && i < units.length - 1) { n /= 1000; i++; }
    return (i === 0 || n >= 10 ? Math.round(n) : n.toFixed(1)) + " " + units[i];
}

.pragma library

// Noctalia's bar visualiser settings, read from the text `noctalia msg
// config-get widget` prints (TOML): the first top-level table whose type is
// "audio_visualizer". Returns its settings, with Noctalia 5.4.1's documented defaults
// for any not given, or null when there is no such widget. Used by Spectrum.qml (the
// numbers) and so by Now playing's waveform (the drawing).
function parse(text) {
    var tables = [];
    var current = null;
    var lines = String(text || "").split("\n");
    for (var i = 0; i < lines.length; ++i) {
        var raw = lines[i];
        var line = raw.trim();
        if (/^\s/.test(raw) && line.charAt(0) === "[") { current = null; continue; }   // a sub-table
        var header = /^\[([^\].]+)\]$/.exec(line);
        if (header) { current = {}; tables.push(current); continue; }
        var pair = /^([a-z_0-9]+)\s*=\s*(.+)$/.exec(line);
        if (current && pair) current[pair[1]] = pair[2].trim().replace(/^['"]|['"]$/g, "");
    }
    var found = null;
    for (var t = 0; t < tables.length && !found; ++t)
        if (tables[t].type === "audio_visualizer") found = tables[t];
    if (!found) return null;
    var bands = Number(found.bands);
    return {
        bands: bands > 0 ? Math.min(128, Math.round(bands)) : 16,
        mirrored: found.mirrored !== undefined ? found.mirrored === "true" : true,
        centered: found.centered !== undefined ? found.centered === "true" : true,
        reversed: found.reversed === "true",
        color1: found.color_1 || "primary",
        color2: found.color_2 || "primary"
    };
}

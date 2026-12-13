// Noctalia's icon names (the toggles use Noctalia's own icons).
//
// Noctalia draws its icons from its own copy of the Tabler icon font, installed at
// /usr/share/noctalia/assets/fonts/noctalia-tabler.ttf, with a list of every icon's
// name and character in tabler.json beside it. Puck reads both of those at run time
// (shell.qml), so the pictures are exactly Noctalia's and follow its updates.
//
// Noctalia also gives some icons its own names ("nightlight-on" is Tabler's "moon").
// That table is built into the Noctalia program, so it cannot be read; the entries Puck
// uses are copied here from Noctalia 5.4.1, src/render/text/glyph_registry.cpp
// (kAliases). A name that is not in this table is a plain Tabler name.
.pragma library

var aliases = {
    "volume-high": "volume",
    "volume-low": "volume-2",
    "volume-mute": "volume-off",
    "shutdown": "power",
    "reboot": "refresh",
    "suspend": "player-pause",
    "nightlight-on": "moon",
    "nightlight-off": "moon-off",
    "nightlight-forced": "moon-stars",
    "brightness-low": "brightness-down-filled",
    "brightness-high": "brightness-up-filled",
    // The System monitor's icons. Noctalia 5.4.1 uses these names for its own
    // system monitor; their Tabler pictures are our reading of the alias
    // table's order in the installed program (`strings`) and of Noctalia's earlier icon
    // list, not copied from its source like the ones above: to confirm on screen.
    "cpu-usage": "brand-speedtest",
    "cpu-temperature": "flame",
    "memory": "cpu",
    "storage": "database",
    "download-speed": "download",
    "upload-speed": "upload"
};

// The Tabler name behind one of Noctalia's names.
function tablerName(name) {
    return aliases.hasOwnProperty(name) ? aliases[name] : name;
}

// The character that draws `name` in Noctalia's icon font, or "" if the list does
// not have it. `codepoints` maps Tabler names to numbers (Theme.applyIconNames).
function glyph(name, codepoints) {
    if (!name || !codepoints) return "";
    var code = codepoints[tablerName(name)];
    return typeof code === "number" ? String.fromCodePoint(code) : "";
}

// Reads Noctalia's tabler.json ({"wifi": {"codepoint": "U+EB52", ...}, ...}) into
// { "wifi": 0xEB52, ... }. Returns null for text that is not such a list.
function parseNames(text) {
    var data;
    try { data = JSON.parse(text); } catch (e) { return null; }
    if (!data || typeof data !== "object" || Array.isArray(data)) return null;
    var out = {};
    var count = 0;
    for (var name in data) {
        var entry = data[name];
        var literal = entry && typeof entry.codepoint === "string" ? entry.codepoint : "";
        var match = /^U\+([0-9A-Fa-f]{4,6})$/.exec(literal);
        if (!match) continue;
        out[name] = parseInt(match[1], 16);
        count++;
    }
    return count > 0 ? out : null;
}

import QtQuick
import "NoctaliaDefaults.js" as Defaults
import "NoctaliaIcons.js" as Icons

// PhaseShift's colours and style. Every tile takes its colours and shapes from here; nothing else in the UI
// names a colour.
//
// Colours come, in this order, from:
//   1. Puck's own appearance file (appearance/README.md, version 1, all 28 roles),
//   2. an older 21-colour palette, $XDG_STATE_HOME/noctalia/application-themes/palette.json,
//      if a Noctalia template writes one (the roles it lacks are mixed from those),
//   3. Noctalia's built-in palette (NoctaliaDefaults.js), dark unless told otherwise.
// shell.qml watches the files and hands their text to the apply… functions; a file
// that is broken, incomplete or too large is refused and the last good colours stay.
// The style file (font, text size, roundness, borders, see-through amounts) is
// separate, so a theme change never undoes what the user set.
QtObject {
    id: theme

    // --- Colours: Noctalia's role names --------------------------------------------
    property var colors: Defaults.dark
    property string mode: "dark"
    // Where the colours in use came from, in plain words (for inspection and tests).
    property string source: "Noctalia's built-in colours (dark)"
    // Why the last file was refused, or "".
    property string problem: ""

    readonly property color surface: colors.surface
    readonly property color surfaceContainerLow: colors.surface_container_low
    readonly property color surfaceContainer: colors.surface_container
    readonly property color surfaceContainerHigh: colors.surface_container_high
    readonly property color surfaceContainerHighest: colors.surface_container_highest
    readonly property color text: colors.on_surface
    readonly property color mutedText: colors.on_surface_variant
    readonly property color primary: colors.primary
    readonly property color primaryText: colors.on_primary
    readonly property color secondary: colors.secondary
    readonly property color tertiary: colors.tertiary
    readonly property color outlineVariant: colors.outline_variant
    readonly property color hover: colors.hover
    readonly property color hoverText: colors.on_hover
    readonly property color error: colors.error
    readonly property color shadow: colors.shadow

    // --- Style (appearance/README.md "Style document") -----------------------------
    readonly property var styleDefaults: ({
        font_family: "", text_scale: 1, control_radius_scale: 1,
        // Square module cards, like Umbriel windows with corner_radius = 0.
        card_radius: 0,
        border_width: 1,
        // PhaseShift's own background: see-through by default, so the workspace shows
        // around the tiles. The style file's own default is 1.
        background_opacity: 0,
        // Module backgrounds at 85 %; text and icons stay solid.
        card_opacity: 0.85,
        // The docked terminal's text size in points; 0: Alacritty's own.
        terminal_font_size: 0,
        // Space between tiles and around them, in pixels (both 6 before).
        tile_gap: 6,
        outer_margin: 6,
        // Where colours come from: "default" follows Noctalia's colours (its
        // colour file, else its built-in palette); "system" the desktop's own app colours.
        // "workshop" is the hand-drawn desk: its own materials and fixed layout;
        // menus and pop-ups keep Noctalia's colours, as with "default".
        theme: "default"
    })
    property string fontFamily: ""          // "" = the desktop's font
    property real textScale: 1
    property real controlRadiusScale: 1
    property real cardRadius: 0
    property real borderWidth: 1
    property real backgroundOpacity: 0
    property real cardOpacity: 0.85
    property real terminalFontSize: 0
    // The spacing the style file asks for; `tileGap` and `outerMargin` are what is used.
    property int styleTileGap: 6
    property int styleOuterMargin: 6
    property string themeChoice: "default"
    // The Workshop theme: objects on a wooden desk, with more air around them.
    // Its spacing and layout are part of the look, so the style file's do not apply.
    readonly property bool workshop: themeChoice === "workshop"
    readonly property int workshopGap: 24
    readonly property int workshopMargin: 40
    readonly property int tileGap: workshop ? workshopGap : styleTileGap
    readonly property int outerMargin: workshop ? workshopMargin : styleOuterMargin
    property string styleProblem: ""

    // Shapes and sizes the tiles share, from the reference design.
    readonly property real controlRadius: 10 * controlRadiusScale
    readonly property int padding: 16
    readonly property real headingScale: 1.3     // tile headings, bold, left
    readonly property real detailScale: 0.85     // muted detail text

    // Cards are the main background colour, the same as a themed terminal's (the
    // tiles match the docked terminal); rows inside them are one step lighter.
    readonly property color cardFill: Qt.alpha(surface, cardOpacity)
    readonly property color innerFill: surfaceContainer
    // Tile outlines: a thin, light accent line on every tile. The tile under the
    // pointer also gets an Umbriel-style focus highlight: a 3 px border in the
    // tertiary colour (what Noctalia's umbriel-niri-focus template gives Umbriel),
    // drawn in the gap around the tile as Umbriel draws it around a window.
    readonly property color tileOutline: Qt.alpha(primary, 0.55)
    readonly property color highlight: tertiary
    readonly property int highlightWidth: 3
    readonly property color backgroundFill: Qt.alpha(surface, backgroundOpacity)

    // --- Icons: Noctalia's own (NoctaliaIcons.js, NoctaliaIcon.qml) ---------------------
    // shell.qml loads Noctalia's icon font and hands over its list of icon names; until
    // both are there (or if Noctalia is not installed) icons come from the desktop's
    // icon theme instead.
    property string iconFont: ""           // the font's family name once loaded
    property var iconCodepoints: null      // Tabler name -> character number
    function applyIconNames(text) {
        iconCodepoints = text === null || text === undefined ? null : Icons.parseNames(text);
    }
    function iconGlyph(name) { return Icons.glyph(name, iconCodepoints); }

    // --- Reading files ----------------------------------------------------------------
    readonly property var roles: ["error", "error_container", "hover", "on_error", "on_error_container",
        "on_hover", "on_primary", "on_primary_container", "on_secondary", "on_secondary_container",
        "on_surface", "on_surface_variant", "on_tertiary", "on_tertiary_container", "outline_variant",
        "primary", "primary_container", "scrim", "secondary", "secondary_container", "shadow", "surface",
        "surface_container", "surface_container_high", "surface_container_highest",
        "surface_container_low", "tertiary", "tertiary_container"]
    readonly property var legacyFields: ["background", "foreground", "accent", "on_accent", "secondary",
        "tertiary", "selection_background", "selection_foreground", "soft_selection", "on_soft_selection",
        "hover", "on_hover", "outline", "outline_variant", "shadow", "muted", "lighter_background",
        "dark_background", "error", "success", "warning"]
    readonly property int largestFile: 64 * 1024

    function isColour(value) { return typeof value === "string" && /^#[0-9a-fA-F]{6}$/.test(value); }
    function parse(text) {
        if (typeof text !== "string" || text.length === 0) throw new Error("the file is empty");
        if (text.length > largestFile) throw new Error("the file is larger than 64 KiB");
        const data = JSON.parse(text);
        if (data === null || typeof data !== "object" || Array.isArray(data)) throw new Error("not a JSON object");
        return data;
    }
    function refuse(why) { problem = why; return false; }

    // Noctalia's built-in palette.
    function useDefaults(wantedMode, why) {
        const m = wantedMode === "light" ? "light" : "dark";
        colors = m === "light" ? Defaults.light : Defaults.dark;
        mode = m;
        source = why || ("Noctalia's built-in colours (" + m + ")");
        return true;
    }

    // Puck's appearance file (version 1). Returns true when its colours are in use.
    function applyAppearance(text, label) {
        let data;
        try { data = parse(text); } catch (e) { return refuse((label || "appearance file") + ": " + e.message); }
        if (data.version !== 1) return refuse((label || "appearance file") + ": version " + data.version + " is not understood");
        if (data.mode !== "dark" && data.mode !== "light") return refuse((label || "appearance file") + ": mode must be dark or light");
        if (typeof data.enabled !== "boolean") return refuse((label || "appearance file") + ": enabled must be true or false");
        if (!data.enabled) {
            problem = "";
            return useDefaults(data.mode, "Noctalia's built-in colours (" + data.mode + "), as the appearance file asks");
        }
        const given = data.colors || {};
        const next = {};
        for (const role of roles) {
            if (!isColour(given[role])) return refuse((label || "appearance file") + ": " + role + " is missing or not #RRGGBB");
            next[role] = given[role];
        }
        const status = data.status || {};
        const fallback = data.mode === "light" ? Defaults.light : Defaults.dark;
        next.success = isColour(status.success) ? status.success : fallback.success;
        next.warning = isColour(status.warning) ? status.warning : fallback.warning;
        colors = next;
        mode = data.mode;
        source = (label || "appearance file") + " (" + data.mode + ")";
        problem = "";
        return true;
    }

    // Noctalia's application colour file (the 21 colours every themed app gets).
    // Mapping as in
    function mix(a, b, t) {
        const x = Qt.color(a), y = Qt.color(b);
        return hex(Qt.rgba(x.r + (y.r - x.r) * t, x.g + (y.g - x.g) * t, x.b + (y.b - x.b) * t, 1));
    }
    function hex(c) {
        const part = v => ("0" + Math.round(v * 255).toString(16)).slice(-2);
        return "#" + part(c.r) + part(c.g) + part(c.b);
    }
    function luminance(c) {
        const lin = v => v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
        const x = Qt.color(c);
        return 0.2126 * lin(x.r) + 0.7152 * lin(x.g) + 0.0722 * lin(x.b);
    }
    function ink(c) { return luminance(c) > 0.179 ? "#111111" : "#ffffff"; }
    function applyLegacy(text, label) {
        let d;
        try { d = parse(text); } catch (e) { return refuse((label || "colour file") + ": " + e.message); }
        for (const field of legacyFields)
            if (!isColour(d[field])) return refuse((label || "colour file") + ": " + field + " is missing or not #RRGGBB");
        const p = fromLegacy(d);
        colors = p;
        mode = luminance(p.surface) > 0.179 ? "light" : "dark";
        source = (label || "colour file") + " (" + mode + ", from its background)";
        problem = "";
        return true;
    }
    // The 21 application colours as Noctalia's 28 roles (plus success and warning).
    function fromLegacy(d) {
        const p = {
            surface: d.background, on_surface: d.foreground, on_surface_variant: d.muted,
            primary: d.accent, on_primary: d.on_accent,
            primary_container: d.soft_selection, on_primary_container: d.on_soft_selection,
            secondary: d.secondary, on_secondary: ink(d.secondary),
            tertiary: d.tertiary, on_tertiary: ink(d.tertiary),
            error: d.error, on_error: ink(d.error),
            surface_container: d.lighter_background,
            outline_variant: d.outline_variant, shadow: d.shadow, scrim: d.shadow,
            hover: d.hover, on_hover: d.on_hover, success: d.success, warning: d.warning
        };
        p.secondary_container = mix(p.surface, p.secondary, 0.18); p.on_secondary_container = p.on_surface;
        p.tertiary_container = mix(p.surface, p.tertiary, 0.18); p.on_tertiary_container = p.on_surface;
        p.error_container = mix(p.surface, p.error, 0.18); p.on_error_container = p.on_surface;
        p.surface_container_low = mix(p.surface, p.surface_container, 0.5);
        p.surface_container_high = mix(p.surface_container, p.on_surface, 0.05);
        p.surface_container_highest = mix(p.surface_container, p.on_surface, 0.10);
        // These colours do not say light or dark: a light background means light.
        return p;
    }

    // --- The "System" theme ----------------------------------------------------
    // The desktop's own application colours, as Qt reads them from the GTK theme
    // (ui/system-colours/shell.qml prints them). GTK names fewer colours than Noctalia:
    // the rest are mixed from these, the accent standing in for Noctalia's secondary
    // and tertiary colours, and errors, success and warning keep Noctalia's.
    readonly property var systemFields: ["window", "windowText", "base", "text", "highlight",
        "highlightedText", "placeholderText"]
    function applySystem(text) {
        const label = "the desktop's colours";
        let s;
        try { s = parse(text); } catch (e) { return refuse(label + ": " + e.message); }
        for (const field of systemFields)
            if (!isColour(s[field])) return refuse(label + ": " + field + " is missing or not #RRGGBB");
        const bg = s.window, fg = s.windowText, accent = s.highlight;
        const m = luminance(bg) > 0.179 ? "light" : "dark";
        const base = m === "light" ? Defaults.light : Defaults.dark;
        const d = {
            background: bg, foreground: fg, muted: mix(fg, bg, 0.3),
            accent: accent, on_accent: s.highlightedText,
            secondary: mix(accent, fg, 0.35), tertiary: accent,
            selection_background: accent, selection_foreground: s.highlightedText,
            soft_selection: mix(bg, accent, 0.25), on_soft_selection: fg,
            hover: mix(bg, fg, 0.1), on_hover: fg,
            outline: mix(bg, fg, 0.35), outline_variant: mix(bg, fg, 0.18),
            shadow: "#000000", lighter_background: s.base !== bg ? s.base : mix(bg, fg, 0.06),
            dark_background: mix(bg, "#000000", 0.2),
            error: base.error, success: base.success, warning: base.warning
        };
        colors = fromLegacy(d);
        mode = m;
        source = label + " (" + m + ")";
        problem = "";
        return true;
    }

    // The style file. A complete set of choices over the defaults; null or "" (no
    // file) means the defaults. A broken file or a wrong value changes nothing.
    function applyStyle(text) {
        let data = {};
        if (text !== null && text !== undefined && text !== "") {
            try { data = parse(text); } catch (e) { styleProblem = "style file: " + e.message; return false; }
            if (data.version !== 1) { styleProblem = "style file: version " + data.version + " is not understood"; return false; }
        }
        const limits = { text_scale: [0.5, 2], control_radius_scale: [0, 3], card_radius: [0, 64],
                         border_width: [0, 6], background_opacity: [0, 1], card_opacity: [0, 1],
                         terminal_font_size: [4, 72], tile_gap: [0, 32], outer_margin: [0, 64] };
        const next = Object.assign({}, styleDefaults);
        for (const key in data) {
            if (key === "version") continue;
            const value = data[key];
            if (key === "theme") {
                if (value !== "default" && value !== "system" && value !== "workshop") {
                    styleProblem = "style file: theme must be default, system or workshop"; return false;
                }
            } else if (key === "font_family") {
                if (typeof value !== "string" || value.length === 0 || value.length > 256 || /[\r\n]/.test(value)) {
                    styleProblem = "style file: font_family must be a font name"; return false;
                }
            } else if (limits[key]) {
                if (typeof value !== "number" || !isFinite(value) || value < limits[key][0] || value > limits[key][1]) {
                    styleProblem = "style file: " + key + " must be between " + limits[key][0] + " and " + limits[key][1];
                    return false;
                }
            } else { styleProblem = "style file: unknown setting " + key; return false; }
            next[key] = value;
        }
        fontFamily = next.font_family; textScale = next.text_scale;
        controlRadiusScale = next.control_radius_scale; cardRadius = next.card_radius;
        borderWidth = next.border_width; backgroundOpacity = next.background_opacity;
        cardOpacity = next.card_opacity;
        terminalFontSize = next.terminal_font_size;
        themeChoice = next.theme;
        styleTileGap = Math.round(next.tile_gap);
        styleOuterMargin = Math.round(next.outer_margin);
        styleProblem = "";
        return true;
    }
}

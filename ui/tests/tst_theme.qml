import QtQuick
import QtTest
import ".."
import "../NoctaliaDefaults.js" as Defaults

// PhaseShift's colours and style: which file wins, what is refused, and that
// the tiles and controls take the theme. Synthetic colours only.
TestCase {
    id: test
    name: "Theme"
    width: 900; height: 700
    visible: true
    when: windowShown

    Component { id: themeFactory; Theme {} }
    Component { id: tileFactory; Tile { x: 50; y: 50; width: 200; height: 120 } }

    function fullDocument(mode, overrides) {
        const colours = {};
        for (const role in Defaults.dark) colours[role] = "#102030";
        delete colours.success; delete colours.warning;
        Object.assign(colours, overrides || {});
        return JSON.stringify({ version: 1, enabled: true, mode: mode, colors: colours });
    }
    // The 21 colours Noctalia writes for applications.
    function legacyDocument(background) {
        const d = {};
        for (const field of ["background", "foreground", "accent", "on_accent", "secondary", "tertiary",
                             "selection_background", "selection_foreground", "soft_selection",
                             "on_soft_selection", "hover", "on_hover", "outline", "outline_variant", "shadow",
                             "muted", "lighter_background", "dark_background", "error", "success", "warning"])
            d[field] = "#445566";
        d.background = background;
        d.accent = "#aa0000";
        d.lighter_background = "#334455";
        return JSON.stringify(d);
    }

    function test_starts_with_noctalia_dark() {
        const t = createTemporaryObject(themeFactory, test);
        compare(t.mode, "dark");
        compare(String(t.surface), Defaults.dark.surface);
        compare(String(t.primary), Defaults.dark.primary);
        // Every colour the tiles use is set (a name starting with "on" + a capital
        // letter once came through as nothing, drawing text black).
        compare(String(t.text), Defaults.dark.on_surface);
        compare(String(t.mutedText), Defaults.dark.on_surface_variant);
        compare(String(t.primaryText), Defaults.dark.on_primary);
        compare(String(t.hoverText), Defaults.dark.on_hover);
        for (const name of ["surface", "surfaceContainerLow", "surfaceContainer", "surfaceContainerHigh",
                            "surfaceContainerHighest", "secondary", "outlineVariant", "hover", "error", "shadow"])
            verify(t[name] !== undefined && t[name].valid, name);
        compare(t.backgroundOpacity, 0);              // see-through around the tiles
        compare(t.cardOpacity, 0.85);                // module backgrounds at 85 %
    }

    function test_appearance_file_with_all_roles_is_used() {
        const t = createTemporaryObject(themeFactory, test);
        verify(t.applyAppearance(fullDocument("light", { primary: "#abcdef" })));
        compare(t.mode, "light");
        compare(String(t.primary), "#abcdef");
        compare(String(t.surface), "#102030");
        compare(t.problem, "");
    }

    function test_disabled_appearance_means_noctalia_defaults_in_that_mode() {
        const t = createTemporaryObject(themeFactory, test);
        verify(t.applyAppearance(JSON.stringify({ version: 1, enabled: false, mode: "light" })));
        compare(String(t.surface), Defaults.light.surface);
        compare(t.mode, "light");
    }

    function test_broken_files_change_nothing() {
        const t = createTemporaryObject(themeFactory, test);
        verify(t.applyAppearance(fullDocument("dark", { primary: "#abcdef" })));
        const bad = [
            "{ not json",
            JSON.stringify({ version: 2, enabled: true, mode: "dark", colors: {} }),
            fullDocument("dark", { primary: "red" }),
            JSON.stringify({ version: 1, enabled: true, mode: "dark", colors: { primary: "#000000" } }),
            fullDocument("dusk"),
            fullDocument("dark") + " ".repeat(70000),
        ];
        for (const text of bad) {
            compare(t.applyAppearance(text), false, text.slice(0, 40));
            compare(String(t.primary), "#abcdef");
            verify(t.problem !== "");
        }
        compare(t.applyLegacy(JSON.stringify({ background: "#000000" })), false);
        compare(String(t.primary), "#abcdef");
    }

    function test_noctalia_colour_file_is_mapped_and_light_or_dark_is_read_from_it() {
        const t = createTemporaryObject(themeFactory, test);
        verify(t.applyLegacy(legacyDocument("#101010")));
        compare(t.mode, "dark");
        compare(String(t.surface), "#101010");
        compare(String(t.primary), "#aa0000");
        compare(String(t.surfaceContainer), "#334455");
        compare(String(t.surfaceContainerLow), t.mix("#101010", "#334455", 0.5));
        verify(t.applyLegacy(legacyDocument("#f0f0f0")));
        compare(t.mode, "light");
    }

    // The "System" theme: the desktop's application colours, as the helper prints them.
    function systemDocument(window, text, accent) {
        return JSON.stringify({ window: window, windowText: text, base: window, alternateBase: window, text: text,
                                button: window, buttonText: text, highlight: accent, highlightedText: window,
                                mid: window, placeholderText: text });
    }
    function test_desktop_colours_are_mapped() {
        const t = createTemporaryObject(themeFactory, test);
        verify(t.applySystem(systemDocument("#202724", "#ede0b7", "#91ad85")));
        compare(t.mode, "dark");
        compare(String(t.surface), "#202724");
        compare(String(t.text), "#ede0b7");
        compare(String(t.primary), "#91ad85");
        compare(String(t.highlight), "#91ad85", "the focus highlight is the accent");
        verify(t.source.indexOf("desktop") >= 0);
        compare(String(t.surfaceContainer), t.mix("#202724", "#ede0b7", 0.06), "a step lighter than the window");
        for (const role of t.roles) verify(t.isColour(t.colors[role]), role);
        verify(t.applySystem(systemDocument("#fafafa", "#242424", "#3584e4")));
        compare(t.mode, "light");
        // Incomplete or broken: refused, the colours stay.
        compare(t.applySystem(JSON.stringify({ window: "#000000" })), false);
        compare(t.applySystem("not json"), false);
        compare(String(t.surface), "#fafafa");
        verify(t.problem.indexOf("desktop") >= 0);
    }

    function test_gap_and_margin_in_the_style_file() {
        const t = createTemporaryObject(themeFactory, test);
        compare(t.tileGap, 6);
        compare(t.outerMargin, 6);
        verify(t.applyStyle(JSON.stringify({ version: 1, tile_gap: 12, outer_margin: 0 })));
        compare(t.tileGap, 12);
        compare(t.outerMargin, 0);
        compare(t.applyStyle(JSON.stringify({ version: 1, tile_gap: 40 })), false, "at most 32");
        compare(t.applyStyle(JSON.stringify({ version: 1, outer_margin: -1 })), false);
        compare(t.tileGap, 12);
        verify(t.applyStyle(null));
        compare(t.tileGap, 6);
    }

    function test_theme_choice_in_the_style_file() {
        const t = createTemporaryObject(themeFactory, test);
        compare(t.themeChoice, "default");
        verify(t.applyStyle(JSON.stringify({ version: 1, theme: "system", terminal_font_size: 9 })));
        compare(t.themeChoice, "system");
        compare(t.terminalFontSize, 9);
        compare(t.applyStyle(JSON.stringify({ version: 1, theme: "purple" })), false);
        compare(t.themeChoice, "system");
        verify(t.applyStyle(JSON.stringify({ version: 1 })));
        compare(t.themeChoice, "default", "left out: the default");
    }

    function test_style_file() {
        const t = createTemporaryObject(themeFactory, test);
        verify(t.applyStyle(JSON.stringify({ version: 1, card_radius: 4, background_opacity: 0.5, font_family: "Serif" })));
        compare(t.cardRadius, 4);
        compare(t.backgroundOpacity, 0.5);
        compare(t.fontFamily, "Serif");
        // Refused: an unknown setting, a value out of range; nothing changes.
        compare(t.applyStyle(JSON.stringify({ version: 1, card_radus: 4 })), false);
        compare(t.applyStyle(JSON.stringify({ version: 1, card_opacity: 3 })), false);
        compare(t.cardRadius, 4);
        verify(t.styleProblem.indexOf("card_opacity") >= 0);
        // The terminal's text size: 4–72 points.
        compare(t.applyStyle(JSON.stringify({ version: 1, card_radius: 4, terminal_font_size: 100 })), false);
        verify(t.applyStyle(JSON.stringify({ version: 1, card_radius: 4, terminal_font_size: 12 })));
        compare(t.terminalFontSize, 12);
        // Each file is a complete set: what it leaves out goes back to the default.
        verify(t.applyStyle(JSON.stringify({ version: 1, border_width: 2 })));
        compare(t.cardRadius, 0);
        compare(t.backgroundOpacity, 0);
        // No file: the defaults.
        verify(t.applyStyle(null));
        compare(t.borderWidth, 1);
    }

    // On PhaseShift: tiles and controls take the theme, and change with it.
    QtObject {
        id: backend
        property bool ready: true
        property bool busy: false
        property string error: ""
        property var notes: []
        property var pinnedNotes: []
        property var cards: ({})
        property var dashboard: ({ revision: 1, schema_version: 1, modules: [
            { id: "c", kind: "clipboard", settings: {}, placement: { x: 0, y: 0, width: 300, height: 400 } }] })
        property var capabilities: ({ backend: "none", retrieve: false })
        property var desktop: ({ connected: false, parked: [] })
        property var clipboard: ({ enabled: false, items: [] })
        function refreshNotes(done) { if (done) done(true); }
        function request(method, p, callback) { callback({ ok: false, error: "unexpected " + method }); }
        function change(method, p, done) { if (done) done(false); }
    }
    Component { id: dashboardFactory; Dashboard { autoArrange: false; width: 800; height: 600; bridge: backend; shown: true } }

    function test_phaseshift_follows_the_theme() {
        const d = createTemporaryObject(dashboardFactory, test);
        const t = d.theme;
        const card = findChild(d, "tileCard");
        verify(card);
        compare(String(card.color), String(t.cardFill));
        compare(card.radius, 0);
        compare(String(d.palette.window), Defaults.dark.surface);
        compare(String(d.palette.windowText), Defaults.dark.on_surface);
        // No tile headings any more; the clipboard's icon is in the accent colour.
        compare(findChild(d, "tileHeading"), null);
        const icon = findChild(d, "clipboardIcon");
        if (icon) compare(String(icon.color), Defaults.dark.primary);
        // PhaseShift's own background is see-through.
        compare(d.theme.backgroundFill.a, 0);
        verify(t.applyAppearance(fullDocument("light", { surface: "#123456" })));
        compare(String(card.color), "#d9123456");          // 85 %
        verify(t.applyStyle(JSON.stringify({ version: 1, card_radius: 6 })));
        compare(card.radius, 6);
    }

    // A light accent outline on every tile; the tile under the pointer gets the
    // desktop's focus highlight (3 px, tertiary) around it, in the gap.
    function test_tile_outline_and_pointer_highlight() {
        const tile = createTemporaryObject(tileFactory, test);
        const t = tile.theme;
        compare(String(findChild(tile, "tileCard").border.color), String(Qt.alpha(t.primary, 0.55)));
        compare(String(t.highlight), String(t.tertiary));

        const d = createTemporaryObject(dashboardFactory, test);
        const ring = findChild(d, "tileHighlight");
        const card = findChild(d, "tile_clipboard");
        verify(ring && card);
        mouseMove(test, 799, 599);
        tryCompare(ring, "visible", false);
        const c = card.mapToItem(test, card.width / 2, card.height / 2);
        mouseMove(test, c.x, c.y);
        tryCompare(ring, "visible", true);
        compare(ring.border.width, 3);
        compare(String(ring.border.color), String(t.tertiary));
        // Around the card, not over it.
        const r = ring.mapToItem(test, 0, 0), k = card.mapToItem(test, 0, 0);
        compare(r.x, k.x - 3); compare(r.y, k.y - 3);
        compare(ring.width, card.width + 6); compare(ring.height, card.height + 6);
        // Still highlighted near the top, over the heading.
        mouseMove(test, k.x + 30, k.y + 20);
        wait(50);
        compare(ring.visible, true);
        mouseMove(test, 799, 599);
        tryCompare(ring, "visible", false);
    }
}

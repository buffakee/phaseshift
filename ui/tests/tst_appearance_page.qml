import QtQuick
import QtTest
import ".."

// The Appearance page: choosing Default or System writes only the style file's
// `theme` key (through shell.qml's setStyle), and the page shows what is in use.
TestCase {
    id: test
    name: "AppearancePage"
    width: 1000; height: 900
    visible: true
    when: windowShown

    property var asked: []
    property var written: ({})
    Theme { id: shared }
    Component {
        id: factory
        AppearancePage {
            width: 960; height: 860
            theme: shared
            setStyles: changes => {
                for (const key in changes) test.asked.push([key, changes[key]]);
                // As shell.qml does: shown at once.
                const data = Object.assign({ version: 1 }, test.written);
                for (const key in changes) { if (changes[key] === null) delete data[key]; else data[key] = changes[key]; }
                test.written = data;
                shared.applyStyle(JSON.stringify(data));
                return true;
            }
        }
    }
    function init() {
        asked = [];
        written = ({});
        shared.applyStyle(null);
        shared.problem = "";
    }

    function test_choosing_writes_the_theme_key_only() {
        const page = createTemporaryObject(factory, test);
        const def = findChild(page, "theme_default"), sys = findChild(page, "theme_system");
        verify(def.chosen && !sys.chosen);
        mouseClick(def);
        compare(asked.length, 0, "already chosen: nothing written");
        mouseClick(sys);
        compare(asked, [["theme", "system"]]);
        verify(sys.chosen && !def.chosen);
        mouseClick(def);
        compare(asked[1], ["theme", "default"]);
    }

    function test_says_what_is_in_use_and_why_not() {
        const page = createTemporaryObject(factory, test);
        verify(findChild(page, "themeSource").text.indexOf(shared.source) >= 0);
        const note = findChild(page, "themeNote");
        verify(!note.visible);
        shared.problem = "The desktop's colours could not be read; Puck's default colours are shown.";
        verify(note.visible);
        page.appearanceFileUsed = true;
        verify(note.text.indexOf("appearance file") >= 0);
    }

    // Every style setting has a control; a dragged slider is saved once it stops,
    // and only its own key; the reset puts every key back but the theme.
    function test_sliders_save_their_own_key_after_a_moment() {
        const page = createTemporaryObject(factory, test);
        const row = findChild(page, "style_tile_gap");
        verify(row);
        compare(row.slider.value, 6);
        const s = row.slider;
        mousePress(s, s.leftPadding + 2, s.height / 2);
        mouseMove(s, s.leftPadding + s.availableWidth * 0.5, s.height / 2);
        mouseRelease(s, s.leftPadding + s.availableWidth * 0.5, s.height / 2);
        compare(asked.length, 0, "not at once");
        tryVerify(() => asked.length === 1, 1000);
        compare(asked[0][0], "tile_gap");
        compare(asked[0][1], 16);
        compare(shared.tileGap, 16);
        compare(row.slider.value, 16);
    }

    function test_every_style_setting_has_a_control() {
        const page = createTemporaryObject(factory, test);
        for (const key of ["text_scale", "card_radius", "control_radius_scale", "border_width", "card_opacity",
                           "background_opacity", "tile_gap", "outer_margin"])
            verify(findChild(page, "style_" + key), key);
        verify(findChild(page, "style_font_family"));
        verify(findChild(page, "style_terminal_font_size"));
        verify(findChild(page, "style_reset"));
    }

    function test_reset_keeps_the_theme_choice() {
        const page = createTemporaryObject(factory, test);
        page.setStyles({ theme: "system", tile_gap: 12, card_opacity: 0.5, font_family: "Serif" });
        compare(shared.tileGap, 12);
        mouseClick(findChild(page, "style_reset"));
        compare(JSON.stringify(written), JSON.stringify({ version: 1, theme: "system" }));
        compare(shared.tileGap, 6);
        compare(shared.cardOpacity, 0.85);
        compare(shared.themeChoice, "system");
        compare(findChild(page, "style_tile_gap").slider.value, 6, "the slider follows");
    }

    function test_terminal_text_size() {
        const page = createTemporaryObject(factory, test);
        const own = findChild(page, "style_terminal_own");
        verify(own.checked, "Alacritty's own size by default");
        mouseClick(own);
        compare(written.terminal_font_size, 11);
        verify(!own.checked);
        page.setStyles({ terminal_font_size: 7.7 });
        compare(findChild(page, "style_terminal_font_size").value, 77);
        mouseClick(own);
        compare(written.terminal_font_size, undefined);
    }
}

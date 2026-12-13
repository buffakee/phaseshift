import QtQuick
import QtTest
import "../VisualizerSettings.js" as Visualizer

// Reading Noctalia's bar visualiser settings from `noctalia msg config-get
// widget` output. Synthetic text in the same shape as Noctalia 5.4.1 prints.
TestCase {
    name: "VisualizerSettings"

    function test_finds_the_visualizer_widget_and_its_settings() {
        const text = "[clock]\ntype = 'clock'\n\n[my_vis]\ncolor_2 = 'tertiary'\ninteractive = true\n"
            + "show_when_idle = true\ntype = 'audio_visualizer'\nbands = 20\nmirrored = false\n\n"
            + "    [my_vis.actions]\n    left = 'exec something'\n    type = 'not this'\n\n[ram]\ntype = 'ram'\n";
        const s = Visualizer.parse(text);
        compare(s.bands, 20);
        compare(s.mirrored, false);
        compare(s.centered, true);
        compare(s.reversed, false);
        compare(s.color1, "primary");
        compare(s.color2, "tertiary");
    }

    function test_defaults_and_no_widget() {
        const s = Visualizer.parse("[v]\ntype = \"audio_visualizer\"\n");
        compare(s.bands, 16);
        compare(s.mirrored, true);
        compare(s.color2, "primary");
        compare(Visualizer.parse("[clock]\ntype = 'clock'\n"), null);
        compare(Visualizer.parse(""), null);
    }
}

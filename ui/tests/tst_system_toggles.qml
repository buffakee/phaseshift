import QtQuick
import QtTest
import ".."

// The system toggles tile against a pretend system: nothing here touches
// the real Wi-Fi, Bluetooth, audio, brightness, night light or power.
TestCase {
    id: test
    name: "SystemToggles"
    width: 700; height: 760
    visible: true
    when: windowShown

    QtObject {
        id: fake
        property var calls: []
        property bool wifiAvailable: true
        property bool wifiOn: true
        property bool bluetoothAvailable: true
        property bool bluetoothOn: false
        property bool audioAvailable: true
        property bool muted: false
        property real volume: 0.4
        property bool brightnessAvailable: true
        property real brightness: 0.7
        property bool nightLightOn: false
        property bool nightLightKnown: false
        property string problem: ""
        property string powerProfile: "balanced"
        property var powerProfiles: ["power-saver", "balanced", "performance"]
        property bool powerProfileAvailable: powerProfile !== ""
        property bool caffeineOn: false
        property bool caffeineKnown: false
        function setPowerProfile(p) { calls.push("profile " + p); powerProfile = p; }
        function setCaffeine(on) { calls.push("caffeine " + on); caffeineOn = on; caffeineKnown = true; }
        function setWifi(on) { calls.push("wifi " + on); wifiOn = on; }
        function setBluetooth(on) { calls.push("bluetooth " + on); bluetoothOn = on; }
        function setMuted(on) { calls.push("mute " + on); muted = on; }
        function setVolume(v) { calls.push("volume " + Math.round(v * 100)); volume = v; }
        function setBrightness(v) { calls.push("brightness " + Math.round(v * 100)); brightness = v; }
        function setNightLight(on) { calls.push("night " + on); nightLightOn = on; nightLightKnown = true; }
        function session(action) { calls.push("session " + action); }
        // Noctalia's own power menu; `noctaliaFails` makes it fail.
        property bool noctaliaFails: false
        function openPowerMenu(failed) { calls.push("power menu"); if (noctaliaFails) failed(); }
    }
    QtObject {
        id: fakeDnd
        property bool available: true
        property bool on: false
        function set(value) { fake.calls.push("dnd " + value); on = value; }
    }
    Component {
        id: factory
        SystemToggles { width: 240; height: 600; system: fake; dnd: fakeDnd; placement: ({ x: 0, y: 0, width: 240, height: 600 }) }
    }
    function init() {
        fake.calls = [];
        fake.wifiAvailable = true; fake.wifiOn = true; fake.bluetoothAvailable = true; fake.bluetoothOn = false;
        fake.audioAvailable = true; fake.muted = false; fake.volume = 0.4;
        fake.brightnessAvailable = true; fake.brightness = 0.7;
        fake.nightLightOn = false; fake.nightLightKnown = false; fake.problem = "";
        fake.powerProfile = "balanced"; fake.powerProfiles = ["power-saver", "balanced", "performance"];
        fake.caffeineOn = false; fake.caffeineKnown = false;
        fake.noctaliaFails = false; fakeDnd.available = true; fakeDnd.on = false;
    }
    function stateOf(t, name) { return findChild(t, name).stateText; }

    function test_each_toggle_shows_its_state() {
        const t = createTemporaryObject(factory, test);
        compare(stateOf(t, "toggleWifi"), "On");
        verify(findChild(t, "toggleWifi").on);
        compare(stateOf(t, "toggleBluetooth"), "Off");
        compare(findChild(t, "toggleBluetooth").on, false);
        compare(stateOf(t, "toggleBrightness"), "70 %");
        compare(stateOf(t, "toggleAudio"), "40 %");
        compare(stateOf(t, "toggleNightLight"), "Not known yet");
        compare(findChild(t, "toggleWifi").Accessible.name, "Wi-Fi, On");
        compare(findChild(t, "togglesProblem").visible, false);
        fake.muted = true;
        compare(stateOf(t, "toggleAudio"), "Muted");
        compare(findChild(t, "toggleAudio").on, false);
    }

    function test_what_is_missing_says_unavailable_and_cannot_be_pressed() {
        fake.wifiAvailable = false; fake.bluetoothAvailable = false;
        fake.audioAvailable = false; fake.brightnessAvailable = false;
        const t = createTemporaryObject(factory, test);
        for (const name of ["toggleWifi", "toggleBluetooth", "toggleBrightness", "toggleAudio"]) {
            compare(stateOf(t, name), "Unavailable", name);
            compare(findChild(t, name).enabled, false, name);
        }
        mouseClick(findChild(t, "toggleWifi"));
        compare(fake.calls, []);
    }

    function test_clicking_switches() {
        const t = createTemporaryObject(factory, test);
        mouseClick(findChild(t, "toggleWifi"));
        mouseClick(findChild(t, "toggleBluetooth"));
        mouseClick(findChild(t, "toggleAudio"));
        mouseClick(findChild(t, "toggleNightLight"));
        mouseClick(findChild(t, "toggleBrightness"));   // not a switch: nothing happens
        compare(fake.calls, ["wifi false", "bluetooth true", "mute true", "night true"]);
        compare(stateOf(t, "toggleWifi"), "Off");
        compare(stateOf(t, "toggleNightLight"), "On");
        mouseClick(findChild(t, "toggleNightLight"));
        compare(stateOf(t, "toggleNightLight"), "Off");
    }

    function test_scrolling_and_sliders_change_brightness_and_volume() {
        const t = createTemporaryObject(factory, test);
        const b = findChild(t, "toggleBrightness");
        mouseWheel(b, b.width / 2, 12, 0, 120);
        compare(fake.calls, ["brightness 75"]);
        const a = findChild(t, "toggleAudio");
        mouseWheel(a, a.width / 2, 12, 0, -120);
        compare(fake.calls[1], "volume 35");
        const slider = findChild(a, "toggleSlider");
        // Hidden until pointed at; then beside the icon, which moves left.
        mouseMove(t, t.width - 2, t.height - 2);
        tryCompare(slider, "visible", false);
        const box = findChild(a, "toggleIconBox");
        tryVerify(() => Math.abs(box.x - (a.contentItem.width - box.width) / 2) < 0.5);
        mouseMove(a, a.width / 2, a.height / 2);
        tryCompare(slider, "opacity", 1);
        tryCompare(box, "x", 0);
        mouseClick(slider, slider.width * 0.9, slider.height / 2);
        verify(fake.volume > 0.8, String(fake.volume));
        compare(fake.calls.filter(c => c.startsWith("mute")).length, 0);   // the slider does not mute
        compare(findChild(findChild(t, "toggleWifi"), "toggleSlider").visible, false);
        // The icon square still mutes while the slider shows.
        mouseClick(box, box.width / 2, box.height / 2);
        compare(fake.muted, true);
        // Pointing away hides it again; the other toggles never moved.
        mouseMove(t, t.width - 2, t.height - 2);
        tryCompare(slider, "visible", false);
    }

    // Power profiles from a small menu, and caffeine.
    function test_power_profiles_and_caffeine() {
        const t = createTemporaryObject(factory, test);
        compare(stateOf(t, "togglePowerProfile"), "Balanced");
        compare(findChild(t, "togglePowerProfile").on, false);
        const menu = findChild(t, "profileMenu");
        mouseClick(findChild(t, "togglePowerProfile"));
        tryVerify(() => menu.opened);
        wait(150);                                       // the menu grows to full height
        for (const p of ["power-saver", "balanced", "performance"]) verify(findChild(menu.contentItem, "profile_" + p), p);
        verify(findChild(menu.contentItem, "profile_balanced").highlighted);
        mouseClick(findChild(menu.contentItem, "profile_performance"));
        compare(fake.calls, ["profile performance"]);
        tryVerify(() => !menu.visible);
        compare(stateOf(t, "togglePowerProfile"), "Performance");
        verify(findChild(t, "togglePowerProfile").on);
        // Only what the desktop offers.
        fake.powerProfiles = ["power-saver", "balanced"];
        mouseClick(findChild(t, "togglePowerProfile"));
        tryVerify(() => menu.opened);
        verify(!findChild(menu.contentItem, "profile_performance"));
        menu.close();
        // No profiles service: unavailable.
        fake.powerProfile = "";
        compare(stateOf(t, "togglePowerProfile"), "Unavailable");
        verify(!findChild(t, "togglePowerProfile").enabled);
        // Caffeine: not known until switched here, then on and off.
        compare(stateOf(t, "toggleCaffeine"), "Not known yet");
        fake.calls = [];
        mouseClick(findChild(t, "toggleCaffeine"));
        compare(fake.calls, ["caffeine true"]);
        compare(stateOf(t, "toggleCaffeine"), "On");
        verify(findChild(t, "toggleCaffeine").on);
        mouseClick(findChild(t, "toggleCaffeine"));
        compare(fake.calls, ["caffeine true", "caffeine false"]);
    }

    // The power button opens Noctalia's own power menu, not Puck's.
    function test_power_opens_noctalias_own_menu() {
        const t = createTemporaryObject(factory, test);
        mouseClick(findChild(t, "togglePower"));
        compare(fake.calls, ["power menu"]);
        wait(100);
        compare(findChild(t, "powerMenu").visible, false);
    }

    // Only when Noctalia's cannot open: Puck's menu, which asks before the drastic ones.
    function test_power_asks_before_logging_out_restarting_or_shutting_down() {
        fake.noctaliaFails = true;
        const t = createTemporaryObject(factory, test);
        const menu = findChild(t, "powerMenu");
        mouseClick(findChild(t, "togglePower"));
        tryVerify(() => menu.opened);
        fake.calls = [];
        const shutdown = findChild(menu.contentItem, "power_shutdown");
        mouseClick(shutdown);
        compare(fake.calls, []);
        compare(shutdown.text, "Shut down? Click again");
        mouseClick(shutdown);
        compare(fake.calls, ["session shutdown"]);
        tryVerify(() => !menu.visible);
        // Lock acts at once.
        mouseClick(findChild(t, "togglePower"));
        tryVerify(() => menu.opened);
        mouseClick(findChild(menu.contentItem, "power_lock"));
        compare(fake.calls, ["session shutdown", "power menu", "session lock"]);
    }

    // Do Not Disturb is Noctalia's own, shared with the notifications bell.
    function test_do_not_disturb_switches_noctalias_setting() {
        const t = createTemporaryObject(factory, test);
        const b = findChild(t, "toggleDnd");
        verify(b.visible);
        compare(b.stateText, "Off");
        compare(iconOf(t, "toggleDnd").name, "bell");
        mouseClick(b);
        compare(fake.calls, ["dnd true"]);
        compare(b.stateText, "On");
        verify(b.on);
        compare(iconOf(t, "toggleDnd").name, "bell-off");
        fakeDnd.available = false;
        compare(b.stateText, "Unavailable");
        compare(b.enabled, false);
    }

    // The columns follow the shape: one when tall and narrow, more when short.
    function test_more_columns_when_short_and_problems_are_shown() {
        const t = createTemporaryObject(factory, test, { width: 120, height: 560 });
        compare(t.columns, 1);
        t.height = 200;
        compare(t.columns, 2);
        t.height = 130;
        compare(t.columns, 3);
        t.width = 320; t.height = 300;
        verify(t.columns >= 2);
        fake.problem = "noctalia: not running";
        verify(findChild(t, "togglesProblem").visible);
    }

    // Buttons left off this tile are not shown; the rest get the room.
    function test_hidden_buttons_are_left_out_and_the_rest_grow() {
        const t = createTemporaryObject(factory, test, { width: 120, height: 300,
            placement: { x: 0, y: 0, width: 120, height: 300 } });
        const all = findChild(t, "toggleWifi").height;
        t.options = { hidden: ["wifi", "bluetooth", "night_light", "caffeine", "power_profile"] };
        compare(findChild(t, "toggleWifi").visible, false);
        compare(findChild(t, "togglePowerProfile").visible, false);
        verify(findChild(t, "togglePower").visible);
        compare(t.shownCount, 4);
        tryVerify(() => findChild(t, "toggleAudio").height > all, 1000, "four buttons get more room than nine");
    }

    // All nine fit without overlapping, in any number of columns:
    // full size when there is room, smaller squares when not, down to 120 × 120.
    function test_all_nine_fit_at_any_shape() {
        for (const size of [[120, 560], [120, 470], [120, 360], [120, 300], [120, 200], [120, 120], [170, 110],
                            [330, 120], [300, 300], [150, 420]]) {
            const t = createTemporaryObject(factory, test, { width: size[0], height: size[1],
                placement: { x: 0, y: 0, width: size[0], height: size[1] } });
            const at = size.join("x");
            if (size[0] === 120 && size[1] === 560) compare(t.compact, false, "full size with room");
            const seen = [];
            for (const name of ["toggleWifi", "toggleBluetooth", "toggleBrightness", "toggleAudio", "toggleNightLight", "toggleDnd",
                                "togglePowerProfile", "toggleCaffeine", "togglePower"]) {
                const b = findChild(t, name);
                const r = b.mapToItem(t, 0, 0, b.width, b.height);
                verify(r.x >= -0.5 && r.y >= -0.5 && r.x + r.width <= t.width + 0.5 && r.y + r.height <= t.height + 0.5,
                       name + " sticks out at " + at);
                for (const o of seen)
                    verify(r.x + r.width <= o.x + 0.5 || o.x + o.width <= r.x + 0.5 || r.y + r.height <= o.y + 0.5
                           || o.y + o.height <= r.y + 0.5, name + " overlaps another at " + at);
                const least = t.tight ? 26 : t.compact ? 34 : 48;
                verify(b.height >= least - 0.5, name + " squeezed at " + at + ": " + b.height);
                seen.push(r);
            }
        }
    }

    // Icons only: outlined squares, no text on the tile; name and state in a tooltip.
    function test_outlined_icons_without_text() {
        const t = createTemporaryObject(factory, test);
        for (const name of ["toggleWifi", "toggleBluetooth", "toggleBrightness", "toggleAudio", "toggleNightLight", "togglePower"]) {
            const box = findChild(findChild(t, name), "toggleIconBox");
            verify(box.border.width >= 1, name);
        }
        compare(String(findChild(findChild(t, "toggleBluetooth"), "toggleIconBox").border.color), String(t.theme.outlineVariant));
        compare(String(findChild(findChild(t, "toggleWifi"), "toggleIconBox").border.color), String(t.theme.primary));
        const texts = [];
        (function walk(item) {
            for (const c of item.children) {
                if (c.text !== undefined && typeof c.text === "string" && c.visible && c.text !== ""
                    && c.objectName !== "noctaliaGlyph" && c.toString().indexOf("Text") >= 0) texts.push(c.text);
                walk(c);
            }
        })(t);
        compare(texts, []);
        compare(findChild(t, "toggleWifi").tooltipText, "Wi-Fi: On");
        verify(findChild(t, "toggleNightLight").tooltipText.indexOf("Night light: Not known yet\n") === 0);
    }

    // Noctalia's own icons. The list below is a small copy of
    // Noctalia's tabler.json format; the font is Noctalia's installed one when it is
    // there (the glyph test is skipped without it).
    readonly property string tablerList: JSON.stringify({
        "wifi": { category: "Devices", codepoint: "U+EB52" }, "wifi-off": { category: "Devices", codepoint: "U+ECFA" },
        "wifi-question": { category: "Devices", codepoint: "U+EBFE" }, "bluetooth": { category: "Devices", codepoint: "U+EA37" },
        "bluetooth-off": { category: "Devices", codepoint: "U+ECEB" },
        "brightness-down-filled": { category: "", codepoint: "U+FB23" }, "brightness-up-filled": { category: "", codepoint: "U+FB24" },
        "volume": { category: "Media", codepoint: "U+EB51" }, "volume-2": { category: "Media", codepoint: "U+EB4F" },
        "volume-off": { category: "Media", codepoint: "U+F1C3" }, "moon": { category: "Weather", codepoint: "U+EAF8" },
        "moon-off": { category: "Weather", codepoint: "U+F162" }, "power": { category: "Devices", codepoint: "U+EB0D" },
        "lock": { category: "System", codepoint: "U+EAE2" }, "logout": { category: "System", codepoint: "U+EBA8" },
        "refresh": { category: "Arrows", codepoint: "U+EB13" }, "player-pause": { category: "Media", codepoint: "U+ED45" },
        "broken": { codepoint: "nonsense" } })
    FontLoader { id: realFont; source: "file:///usr/share/noctalia/assets/fonts/noctalia-tabler.ttf" }
    // Themes outlive the tiles made in a test (a temporary theme would go first).
    Theme { id: fakeFontTheme; iconFont: "Noctalia test font" }
    Theme { id: noFontTheme }
    Theme { id: realFontTheme; iconFont: realFont.status === FontLoader.Ready ? realFont.name : "" }
    function iconTheme() {
        fakeFontTheme.applyIconNames(tablerList);
        return fakeFontTheme;
    }
    function iconOf(t, name) { return findChild(findChild(t, name), "toggleIcon"); }
    function glyphOf(t, name) { return iconOf(t, name).glyph.codePointAt(0).toString(16).toUpperCase(); }

    function test_icon_names_list_is_read() {
        const th = iconTheme();
        compare(th.iconCodepoints["wifi"], 0xEB52);
        verify(th.iconCodepoints["broken"] === undefined);
        compare(th.iconGlyph("nightlight-on"), String.fromCodePoint(0xEAF8));   // Noctalia's name for "moon"
        compare(th.iconGlyph("no-such-icon"), "");
        th.applyIconNames("not json");
        compare(th.iconCodepoints, null);
        compare(th.iconGlyph("wifi"), "");
    }

    function test_toggles_use_noctalias_icons_for_each_state() {
        const t = createTemporaryObject(factory, test, { theme: iconTheme() });
        // Wi-Fi on, Bluetooth off, brightness 70 %, volume 40 %, night light off.
        compare(iconOf(t, "toggleWifi").name, "wifi");
        compare(glyphOf(t, "toggleWifi"), "EB52");
        verify(iconOf(t, "toggleWifi").fromNoctalia);
        compare(iconOf(t, "toggleBluetooth").name, "bluetooth-off");
        compare(glyphOf(t, "toggleBluetooth"), "ECEB");
        compare(iconOf(t, "toggleBrightness").name, "brightness-high");
        compare(glyphOf(t, "toggleBrightness"), "FB24");
        compare(iconOf(t, "toggleAudio").name, "volume-high");
        compare(glyphOf(t, "toggleAudio"), "EB51");
        compare(iconOf(t, "toggleNightLight").name, "nightlight-off");
        compare(glyphOf(t, "toggleNightLight"), "F162");
        compare(iconOf(t, "togglePower").name, "shutdown");
        compare(glyphOf(t, "togglePower"), "EB0D");
        // The icons change with the state, as Noctalia's do.
        fake.wifiOn = false; fake.bluetoothOn = true; fake.brightness = 0.2; fake.volume = 0.2;
        fake.nightLightOn = true;
        compare(iconOf(t, "toggleWifi").name, "wifi-off");
        compare(iconOf(t, "toggleBluetooth").name, "bluetooth");
        compare(iconOf(t, "toggleBrightness").name, "brightness-low");
        compare(glyphOf(t, "toggleBrightness"), "FB23");
        compare(iconOf(t, "toggleAudio").name, "volume-low");
        compare(glyphOf(t, "toggleAudio"), "EB4F");
        compare(iconOf(t, "toggleNightLight").name, "nightlight-on");
        compare(glyphOf(t, "toggleNightLight"), "EAF8");
        fake.muted = true;
        compare(iconOf(t, "toggleAudio").name, "volume-mute");
        compare(glyphOf(t, "toggleAudio"), "F1C3");
        fake.muted = false; fake.volume = 0;
        compare(iconOf(t, "toggleAudio").name, "volume-mute");
        fake.wifiAvailable = false;
        compare(iconOf(t, "toggleWifi").name, "wifi-question");
        compare(glyphOf(t, "toggleWifi"), "EBFE");
    }

    function test_power_menu_uses_noctalias_session_icons() {
        const t = createTemporaryObject(factory, test, { theme: iconTheme() });
        t.powerMenu.open();
        tryCompare(t.powerMenu, "opened", true);
        const expected = { lock: "EAE2", suspend: "ED45", logout: "EBA8", reboot: "EB13", shutdown: "EB0D" };
        for (const action in expected) {
            const icon = findChild(findChild(t.powerMenu.contentItem, "power_" + action), "powerIcon");
            verify(icon, action);
            compare(icon.glyph.codePointAt(0).toString(16).toUpperCase(), expected[action], action);
        }
        t.powerMenu.close();
    }

    function test_without_noctalia_the_desktop_icons_are_used() {
        const t = createTemporaryObject(factory, test);   // no icon font, no names list
        const icon = iconOf(t, "toggleWifi");
        compare(icon.fromNoctalia, false);
        compare(findChild(icon, "fallbackIcon").name, "network-wireless");
        compare(findChild(icon, "fallbackIcon").visible, true);
        compare(findChild(icon, "noctaliaGlyph").visible, false);
        // A names list without the font is not enough either.
        noFontTheme.applyIconNames(tablerList);
        const t2 = createTemporaryObject(factory, test, { theme: noFontTheme });
        compare(iconOf(t2, "toggleWifi").fromNoctalia, false);
    }

    function test_noctalias_installed_font_draws_the_icon() {
        if (realFont.status !== FontLoader.Ready) skip("Noctalia's icon font is not installed here");
        realFontTheme.applyIconNames(tablerList);
        const t = createTemporaryObject(factory, test, { theme: realFontTheme });
        const glyph = findChild(iconOf(t, "toggleWifi"), "noctaliaGlyph");
        verify(glyph.visible);
        compare(glyph.font.family, realFont.name);
        verify(glyph.contentWidth > 4 && glyph.contentHeight > 4, glyph.contentWidth + "x" + glyph.contentHeight);
    }

    // On PhaseShift: the tile appears for its kind, and says so without a system.
    QtObject {
        id: backend
        property bool ready: true
        property bool busy: false
        property string error: ""
        property var notes: []
        property var pinnedNotes: []
        property var cards: ({})
        property var dashboard: ({ revision: 1, schema_version: 1, modules: [
            { id: "t", kind: "system_toggles", settings: {}, placement: { x: 0, y: 0, width: 240, height: 600 } }] })
        property var capabilities: ({ backend: "none", retrieve: false })
        property var desktop: ({ connected: false, parked: [] })
        property var clipboard: ({ enabled: false, items: [] })
        function refreshNotes(done) { if (done) done(true); }
        function request(method, p, callback) { callback({ ok: false, error: "unexpected " + method }); }
        function change(method, p, done) { if (done) done(false); }
    }
    Component { id: dashboardFactory; Dashboard { autoArrange: false; width: 700; height: 700; bridge: backend; shown: true } }

    function test_phaseshift_shows_the_tile() {
        const d = createTemporaryObject(dashboardFactory, test, { system: fake });
        verify(findChild(d, "toggleWifi"));
        const bare = createTemporaryObject(dashboardFactory, test);
        verify(!findChild(bare, "toggleWifi"));
    }
}

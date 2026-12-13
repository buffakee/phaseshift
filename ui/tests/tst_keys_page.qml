import QtQuick
import QtTest
import ".."

// The Keys page against a pretend shortcuts' tool: it shows Puck's keys, sends
// only changed keys, shows the tool's reasons per key, records a pressed key.
TestCase {
    id: test
    name: "KeysPage"
    width: 1000; height: 800
    visible: true
    when: windowShown

    property var calls: []
    property var reply: ({})
    property var info: ({ keys: { summon: "Alt+E", park: "Alt+Shift+E", recover: "Mod+Ctrl+E", settings: "Ctrl+Comma" },
                          defaults: { summon: "Alt+E", park: "Alt+Shift+E", recover: "Mod+Ctrl+E", settings: "Ctrl+Comma" },
                          installed: true, editable: true, yours: { "Alt+P": "spawn foot" } })
    function fakeTool(argv, done) {
        calls.push(argv.slice(2));
        if (argv[2] === "keys") done(0, JSON.stringify(info));
        else done(reply.ok ? 0 : 1, JSON.stringify(reply));
    }
    Component {
        id: factory
        KeysPage { width: 960; height: 760; tool: "/fake/puck-config.py"; runCommand: (a, d) => test.fakeTool(a, d) }
    }
    function init() {
        calls = [];
        reply = ({ ok: true, reloaded: true });
        info.keys = Object.assign({}, info.defaults);
        info.installed = true;
        info.editable = true;
    }

    function test_shows_the_keys_and_saves_only_changes() {
        const page = createTemporaryObject(factory, test);
        compare(calls[0], ["keys"]);
        compare(findChild(page, "key_summon").text, "Alt+E");
        verify(!findChild(page, "keys_save").enabled, "nothing changed yet");
        const field = findChild(page, "key_park");
        field.forceActiveFocus();
        field.selectAll();
        keyClick(Qt.Key_Backspace);
        for (const c of "Super+P") keyClick(c);
        compare(page.edited.park, "Super+P");
        verify(findChild(page, "keys_save").enabled);
        info.keys.park = "Super+P";
        mouseClick(findChild(page, "keys_save"));
        compare(calls[1][0], "set-keys");
        compare(JSON.parse(calls[1][1]), { park: "Super+P" });
        compare(calls[2], ["keys"], "read again after saving");
        verify(findChild(page, "keys_message").text.indexOf("Saved") >= 0);
        compare(JSON.stringify(page.edited), "{}");
    }

    function test_reasons_are_shown_by_the_key() {
        const page = createTemporaryObject(factory, test);
        page.edit("summon", "Alt+P");
        reply = { ok: false, problems: { summon: "Alt+P is already your key for \"spawn foot\"" } };
        mouseClick(findChild(page, "keys_save"));
        const why = findChild(page, "problem_summon");
        verify(why.visible);
        verify(why.text.indexOf("spawn foot") >= 0);
        compare(page.edited.summon, "Alt+P", "kept for another try");
        page.edit("summon", "Alt+O");
        verify(!findChild(page, "problem_summon").visible, "typing again clears the reason");
    }

    function test_record_a_key() {
        const page = createTemporaryObject(factory, test);
        mouseClick(findChild(page, "record_recover"));
        compare(page.recording, "recover");
        keyPress(Qt.Key_Control);                       // a modifier alone: still waiting
        compare(page.recording, "recover");
        keyClick(Qt.Key_K, Qt.ControlModifier | Qt.AltModifier);
        compare(page.recording, "");
        compare(page.edited.recover, "Ctrl+Alt+K");
        compare(findChild(page, "key_recover").text, "Ctrl+Alt+K");
        keyRelease(Qt.Key_Control);
    }

    function test_put_back_and_not_installed() {
        const page = createTemporaryObject(factory, test);
        mouseClick(findChild(page, "keys_put_back"));
        compare(JSON.parse(calls[1][1]), { summon: null, park: null, recover: null, settings: null });
        info.editable = false;
        page.load();
        verify(!findChild(page, "key_summon").enabled);
        verify(findChild(page, "keys_message").text.indexOf("changed by hand") >= 0);
    }
}

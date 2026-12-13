import QtQuick
import QtTest
import ".."

// The General page: switches written to general.json (through setGeneral), what
// runs now from the service, Start at login through systemctl, Restart only as a service.
TestCase {
    id: test
    name: "GeneralPage"
    width: 900; height: 700
    visible: true
    when: windowShown

    QtObject {
        id: service
        property var clipboard: ({ enabled: true })
        property var notifications: ({ enabled: true })
        property var calendar: ({ enabled: true })
    }
    property var general: null
    property var commands: []
    property string loginState: "enabled"
    function run(argv, done) {
        commands.push(argv.join(" "));
        if (argv.indexOf("is-enabled") >= 0) done(loginState === "enabled" ? 0 : 1, loginState + "\n");
        else { if (argv.indexOf("enable") >= 0) loginState = "enabled"; if (argv.indexOf("disable") >= 0) loginState = "disabled"; done(0, ""); }
    }
    Component {
        id: factory
        GeneralPage {
            width: 860; height: 660
            bridge: service
            general: test.general
            runCommand: (a, d) => test.run(a, d)
            setGeneral: changes => {
                const d = Object.assign({ version: 1 }, test.general || {});
                for (const k in changes) { if (changes[k] === true) delete d[k]; else d[k] = changes[k]; }
                test.general = d;
                return true;
            }
        }
    }
    function init() {
        general = null;
        commands = [];
        loginState = "enabled";
        service.clipboard = { enabled: true };
        service.calendar = { enabled: true };
    }

    function test_switch_off_until_restart() {
        const page = createTemporaryObject(factory, test);
        const clip = findChild(page, "general_clipboard");
        verify(clip.checked);
        verify(!page.restartNeeded);
        mouseClick(clip);
        compare(JSON.stringify(general), JSON.stringify({ version: 1, clipboard: false }));
        verify(!clip.checked);
        verify(page.restartNeeded, "the service still keeps the history");
        verify(!findChild(page, "general_restart").visible, "not a login service here: no restart button");
        verify(findChild(page, "general_restart_note").text.indexOf("next time") >= 0);
        // Restarted without it: nothing pending.
        service.clipboard = { enabled: false };
        verify(!page.restartNeeded);
        mouseClick(clip);
        compare(JSON.stringify(general), JSON.stringify({ version: 1 }), "on is the default: the key goes");
    }

    function test_restart_as_a_login_service() {
        const page = createTemporaryObject(factory, test, { canRestart: true });
        mouseClick(findChild(page, "general_calendar"));
        const restart = findChild(page, "general_restart");
        verify(restart.visible);
        mouseClick(restart);
        verify(commands.indexOf("systemctl --user --no-block restart puck.service") >= 0);
    }

    function test_start_at_login() {
        const page = createTemporaryObject(factory, test);
        const login = findChild(page, "general_login");
        verify(login.enabled && login.checked);
        mouseClick(login);
        verify(commands.indexOf("systemctl --user disable puck.service") >= 0);
        tryCompare(page, "loginState", "disabled");
        loginState = "unknown";
        page.readLogin();
        verify(!findChild(page, "general_login").enabled, "not a login service here");
    }

    function test_broken_file_is_not_overwritten() {
        const page = createTemporaryObject(factory, test, { problem: "general.json could not be read" });
        verify(!findChild(page, "general_clipboard").enabled);
        verify(findChild(page, "general_message").text.indexOf("could not be read") >= 0);
    }
}

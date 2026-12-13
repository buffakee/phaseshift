import QtQuick
import QtTest
import ".."

// The clock's own settings: 12- or 24-hour time, seconds, the date.
TestCase {
    id: test
    name: "ClockOptions"
    width: 300; height: 200
    visible: true
    when: windowShown

    Component {
        id: factory
        ClockWidget { width: 240; height: 96; placement: ({ x: 0, y: 0, width: 240, height: 96 }) }
    }
    function test_formats_seconds_and_date() {
        const c = createTemporaryObject(factory, test, { now: new Date(2026, 11, 12, 17, 5, 9) });
        compare(c.timeText, new Date(2026, 11, 12, 17, 5, 9).toLocaleTimeString(Qt.locale(), Qt.locale().timeFormat(Locale.ShortFormat)));
        verify(c.showDate);
        c.options = { format: "24h", seconds: true };
        compare(c.timeText, "17:05:09");
        c.options = { format: "12h" };
        verify(/^5:05\s?(PM|pm)$/.test(c.timeText), c.timeText);
        c.options = { date: false };
        compare(c.showDate, false);
        compare(findChild(c, "clockDate").visible, false);
    }
}

import QtQuick
import QtTest
import ".."

// The notifications widget, the Calendar widget and File drag transit
//, each against a pretend service.
TestCase {
    id: test
    name: "LastZones"
    width: 700; height: 500
    visible: true
    when: windowShown

    readonly property real nowSeconds: 1796680000      // a fixed "now"

    QtObject {
        id: service
        property bool ready: true
        property var notifications: ({ enabled: true, running: true, problem: "", items: [] })
        property var calendar: ({ enabled: true, calendars: [], events: [], fetching: false, updated: null, problem: "" })
        property var shelf: ({ items: [] })
        property var clipboard: ({ items: [] })
        property var sent: []
        function request(method, p, callback) {
            sent = sent.concat([{ method: method, params: p }]);
            if (method === "notifications_dismiss") {
                const next = Object.assign({}, notifications);
                next.items = notifications.items.filter(i => i.id !== p.item);
                callback({ ok: true, result: next });
            } else if (method === "notifications_clear") {
                callback({ ok: true, result: Object.assign({}, notifications, { items: [] }) });
            } else if (method === "calendar_add") {
                if (!/^(https?|webcal):\/\//.test(p.address)) { callback({ ok: false, error: "invalid data: a calendar address starts with https://" }); return; }
                callback({ ok: true, result: Object.assign({}, calendar, { calendars: [{ name: p.name || "Calendar 1", site: "calendar.example" }], fetching: true }) });
            } else if (method === "shelf_add") {
                const items = shelf.items.concat(p.files.map((f, i) => ({ id: "s" + (shelf.items.length + i), name: f.split("/").pop(),
                    path: f.replace("file://", ""), uri: f, exists: true, is_dir: false, size: 1200, kind: "text", added: 0 })));
                callback({ ok: true, result: { added: p.files.length, items: items } });
            } else if (method === "shelf_remove") {
                callback({ ok: true, result: { items: shelf.items.filter(i => i.id !== p.item) } });
            } else callback({ ok: false, error: "unexpected " + method });
        }
    }
    QtObject {
        id: quiet
        property bool on: false
        property bool available: true
        function set(value) { on = value; }
    }

    Component {
        id: notificationsFactory
        Notifications {
            width: 320; height: 160
            placement: ({ x: 0, y: 0, width: 320, height: 160 })
            bridge: service
            dnd: quiet
            clock: function() { return test.nowSeconds; }
        }
    }
    Component {
        id: calendarFactory
        CalendarWidget {
            width: 340; height: 160
            placement: ({ x: 0, y: 0, width: 340, height: 160 })
            bridge: service
            clock: function() { return test.nowSeconds * 1000; }
        }
    }
    Component {
        id: shelfFactory
        FileShelf {
            width: 280; height: 160
            placement: ({ x: 0, y: 0, width: 280, height: 160 })
            bridge: service
        }
    }
    function init() {
        service.sent = [];
        service.notifications = { enabled: true, running: true, problem: "", items: [] };
        service.calendar = { enabled: true, calendars: [], events: [], fetching: false, updated: null, problem: "" };
        service.shelf = { items: [] };
        service.clipboard = { items: [] };
        quiet.on = false;
    }
    function listItems(list) {
        const out = [];
        for (let i = 0; i < list.count; ++i) { list.currentIndex = i; out.push(list.currentItem); }
        return out;
    }

    function test_notifications_listed_newest_first_and_dismissed() {
        service.notifications = { enabled: true, running: true, problem: "", items: [
            { id: "2", app: "Mail", icon: "", summary: "New message", body: "From Sam", urgency: 1, time: nowSeconds - 30, closed: false },
            { id: "1", app: "Chat", icon: "", summary: "Hello", body: "", urgency: 2, time: nowSeconds - 7200, closed: true }] };
        const w = createTemporaryObject(notificationsFactory, test);
        waitForRendering(w);
        const rows = listItems(findChild(w, "notificationsList"));
        compare(rows.length, 2);
        compare(findChild(rows[0], "notificationSummary").text, "New message");
        compare(findChild(rows[0], "notificationBody").text, "From Sam");
        compare(findChild(rows[0], "notificationTime").text, "now");
        compare(findChild(rows[1], "notificationTime").text, "2 h");
        verify(!findChild(rows[1], "notificationBody").visible);
        w.dismiss(service.notifications.items[0]);
        compare(service.sent[0].method, "notifications_dismiss");
        compare(service.notifications.items.length, 1);
        w.clear();
        compare(findChild(w, "notificationsList").count, 0);
        compare(findChild(w, "notificationsEmpty").text, "No notifications yet.");
    }

    function test_do_not_disturb_and_off_states() {
        const w = createTemporaryObject(notificationsFactory, test);
        const bell = findChild(w, "notificationsDnd");
        verify(bell.visible && bell.enabled);
        mouseClick(bell);
        compare(quiet.on, true);
        quiet.available = false;
        verify(!bell.enabled);
        quiet.available = true;
        service.notifications = { enabled: false, running: false, problem: "desktop notifications are off in this Puck service", items: [] };
        compare(findChild(w, "notificationsEmpty").text, "desktop notifications are off in this Puck service");
    }

    function test_calendar_without_a_calendar_asks_for_its_address() {
        const w = createTemporaryObject(calendarFactory, test);
        waitForRendering(w);
        // No big clock: "Today" and the compact date share the top line.
        compare(findChild(w, "calendarTime"), null);
        compare(findChild(w, "calendarToday").text, "Today");
        verify(findChild(w, "calendarDate").text !== "");
        const field = findChild(w, "calendarAddress");
        verify(field.visible);
        field.text = "ftp://nope";
        field.accepted();
        verify(findChild(w, "calendarProblem").text.indexOf("https://") >= 0);
        field.text = "https://calendar.example/private/basic.ics";
        field.accepted();
        compare(service.sent[1].params.address, "https://calendar.example/private/basic.ics");
        compare(field.text, "");
        verify(!findChild(w, "calendarAddress").visible || !w.hasCalendars === false);
    }

    // The calendar's menu is the three-dot corner button; it appears without
    // moving the date, and opens the Calendars panel.
    function test_calendar_corner_button_does_not_move_the_date() {
        const w = createTemporaryObject(calendarFactory, test);
        waitForRendering(w);
        const date = findChild(w, "calendarDate");
        const button = findChild(w, "calendarSettings");
        mouseMove(w, w.width + 50, w.height + 50);
        wait(50);
        const before = date.mapToItem(w, date.width - date.rightPadding, 0).x;
        mouseMove(w, w.width / 2, w.height / 2);
        tryCompare(button, "opacity", 1);
        compare(button.iconName, "dots-vertical");
        compare(date.mapToItem(w, date.width - date.rightPadding, 0).x, before, "the date stays put");
        const r = button.mapToItem(w, 0, 0);
        verify(r.x >= before - 1, "the button sits right of the date, not over it");
        mouseClick(button);
        const popup = findChild(w, "calendarPopup");
        tryVerify(() => popup.opened);
        popup.close();
        mouseMove(w, w.width + 50, w.height + 50);     // leave nothing pointed at
    }

    function test_calendar_lists_upcoming_events_by_day() {
        const today = new Date(nowSeconds * 1000);
        const at = (days, hours, minutes) => new Date(today.getFullYear(), today.getMonth(), today.getDate() + days, hours, minutes).getTime() / 1000;
        service.calendar = { enabled: true, calendars: [{ name: "Work", site: "calendar.example" }], fetching: false, updated: nowSeconds, problem: "",
            events: [
                { calendar: "Work", title: "Already over", location: "", start: nowSeconds - 7200, end: nowSeconds - 3600, all_day: false },
                { calendar: "Work", title: "In progress", location: "", start: nowSeconds - 600, end: nowSeconds + 600, all_day: false },
                { calendar: "Work", title: "Dentist", location: "High St", start: at(1, 9, 30), end: at(1, 10, 0), all_day: false },
                { calendar: "Home", title: "Day off", location: "", start: at(3, 0, 0), end: at(4, 0, 0), all_day: true }] };
        const w = createTemporaryObject(calendarFactory, test);
        waitForRendering(w);
        const rows = listItems(findChild(w, "calendarEvents"));
        compare(rows.map(r => findChild(r, "calendarEventTitle").text), ["In progress", "Dentist", "Day off"]);
        // Today's events sit under the top line's "Today"; later days get their heading.
        verify(!findChild(rows[0], "calendarDay").visible);
        compare(findChild(rows[1], "calendarDay").text, "Tomorrow");
        verify(findChild(rows[1], "calendarDay").visible);
        compare(findChild(rows[2], "calendarEventTime").text, "All day");
        verify(findChild(rows[2], "calendarDay").visible);
        verify(!findChild(w, "calendarAddress").visible);
    }

    function test_calendar_problem_is_a_sign_and_plain_words_per_calendar() {
        service.calendar = { enabled: true, fetching: false, updated: nowSeconds,
            calendars: [{ name: "Calendar 1", site: "calendar.google.com" }, { name: "Home", site: "calendar.google.com" }],
            problem: "Calendar 1: could not fetch the calendar from calendar.google.com: curl: (22) The requested URL returned error: 404",
            events: [] };
        const w = createTemporaryObject(calendarFactory, test);
        waitForRendering(w);
        verify(findChild(w, "calendarProblemSign").visible);
        compare(findChild(w, "calendarProblem").visible, false, "no red line over the events");
        compare(w.problemOf("Home"), "");
        verify(w.problemOf("Calendar 1").indexOf("doesn't exist") >= 0);
        verify(w.problemOf("Calendar 1").indexOf("secret iCal address") >= 0);
    }

    function test_shelf_adds_dropped_and_pasted_files_and_removes_after_a_drop() {
        const s = createTemporaryObject(shelfFactory, test);
        waitForRendering(s);
        s.add(["file:///home/u/report%20final.pdf"]);
        compare(service.sent[0].method, "shelf_add");
        service.shelf = { items: [{ id: "a", name: "report final.pdf", path: "/home/u/report final.pdf", uri: "file:///home/u/report%20final.pdf",
                                    exists: true, is_dir: false, size: 1200, kind: "pdf", added: 0 },
                                  { id: "b", name: "gone.txt", path: "/tmp/gone.txt", uri: "file:///tmp/gone.txt",
                                    exists: false, is_dir: false, size: 0, kind: "text", added: 0 }] };
        const chips = listItems(findChild(s, "shelfList"));
        compare(findChild(chips[0], "shelfName").text, "report final.pdf");
        compare(findChild(chips[1], "shelfName").text, "Missing: gone.txt");
        verify(findChild(chips[0], "shelfDragger").enabled);
        verify(!findChild(chips[1], "shelfDragger").enabled, "a missing file cannot be dragged");
        compare(chips[0].Drag.mimeData["text/uri-list"], "file:///home/u/report%20final.pdf\r\n");
        compare(chips[0].Drag.proposedAction, Qt.CopyAction);
        // "Paste": the newest copied files on the clipboard.
        service.clipboard = { items: [{ kind: "text", text: "hi" }, { kind: "files", text: "file:///a/b.txt\r\nfile:///a/c.txt\r\n" }] };
        compare(s.copiedFiles, ["file:///a/b.txt", "file:///a/c.txt"]);
        // A drag that ends with the file taken: off the shelf, and PhaseShift is told.
        const outs = [];
        s.dragOut.connect((active, dropped) => outs.push([active, dropped]));
        chips[0].Drag.dragStarted();
        chips[0].Drag.dragFinished(Qt.CopyAction);
        compare(outs, [[true, false], [false, true]]);
        compare(service.sent[service.sent.length - 1].method, "shelf_remove");
        // Cancelled: stays.
        const before = service.sent.length;
        chips[1].Drag.dragFinished(Qt.IgnoreAction);
        compare(service.sent.length, before);
    }
}

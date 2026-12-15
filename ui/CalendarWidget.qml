import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "workshop/Metrics.js" as Metrics

// The Calendar widget, in the bottom strip's Calendar place: the next
// two weeks' events from the user's calendars (read-only), under a line with "Today"
// on the left and the date on the right (no big clock).
//   - no calendar yet: paste your calendar's private iCal address (Google: Settings →
//     your calendar → "Secret address in iCal format") and press Enter
//   - the calendar button (while pointing at the widget) lists the calendars, adds
//     another, removes one, or fetches them again
//   - events: "Today", "Tomorrow", then the day; the time, or "All day"; pointing at
//     one shows its calendar and place
// The date uses the desktop's language and formats. A calendar that cannot be fetched
// shows a small warning sign on that line; the Calendars list says which and why.
// The calendars are fetched by the service (`--calendar on`, calendar.rs) every 15
// minutes; their addresses stay in ~/.config/puck/calendars.json, never shown here.
//
// In the Workshop theme it is a page-a-day desk calendar (ui/workshop/
// DeskCalendar.qml, loaded by file only in that theme): the month printed on a red band,
// today's day number big on the left with the weekday over it, and the events written
// in ink on ruled lines to the right. The same events, menu and messages as ever.
Item {
    id: widget
    required property var placement
    property var bridge: null
    property Theme theme: Theme {}
    property bool editing: false
    // The time now, in milliseconds; tests replace it.
    property var clock: function() { return Date.now(); }
    property date now: new Date(clock())
    signal dragBy(real dx, real dy)
    signal resizeBy(real dw, real dh)
    signal released()
    signal removeRequested()

    // The Workshop desk calendar and its ink.
    readonly property bool onPaper: theme.workshop
    readonly property color ink: onPaper ? "#2b2418" : theme.text
    readonly property color mutedInk: onPaper ? "#6f6556" : theme.mutedText
    readonly property color dayInk: onPaper ? "#a8291d" : theme.primary
    readonly property real band: Metrics.calendar.band
    readonly property real dayWidth: Math.round(width * Metrics.calendar.dayShare)

    readonly property var status: bridge && bridge.calendar ? bridge.calendar : ({ enabled: false, calendars: [], events: [] })
    readonly property bool hasCalendars: (status.calendars || []).length > 0
    // Events not yet over, with the day heading they fall under.
    readonly property var upcoming: {
        const nowSeconds = now.getTime() / 1000;
        return (status.events || []).filter(e => e.end > nowSeconds || (e.end === e.start && e.start >= nowSeconds - 60));
    }
    property string problem: ""

    // Compact: "Tue 8 Dec" in the desktop's language.
    readonly property string dateText: now.toLocaleDateString(Qt.locale(), "ddd d MMM")
    // The service's problems, one line per calendar ("Name: what went wrong").
    readonly property var problems: (status.problem || "").split("\n").filter(l => l.trim() !== "")
    function problemOf(name) {
        const line = problems.find(l => l.indexOf(name + ": ") === 0);
        return line ? plainProblem(line.slice(name.length + 2)) : "";
    }
    // What went wrong, in plain words.
    function plainProblem(text) {
        const code = (text.match(/error: (\d{3})/) || [])[1];
        if (code === "404") return "This address doesn't exist (the calendar's site says 404). If it is the public address, use the secret iCal address instead.";
        if (code === "401" || code === "403") return "The calendar's site refused this address (" + code + "). It may have been reset: copy the secret iCal address again.";
        if (/resolve|connect|timed out|network/i.test(text)) return "Could not reach the calendar's site. Puck tries again every 15 minutes.";
        return text.replace(/^could not fetch the calendar from /, "Could not fetch from ");
    }

    function dayKey(d) { return d.getFullYear() * 10000 + d.getMonth() * 100 + d.getDate(); }
    function dayName(seconds) {
        const d = new Date(seconds * 1000);
        const today = new Date(now.getTime());
        const tomorrow = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1);
        if (dayKey(d) <= dayKey(today)) return "Today";
        if (dayKey(d) === dayKey(tomorrow)) return "Tomorrow";
        return d.toLocaleDateString(Qt.locale(), "dddd d MMMM");
    }
    function timeOf(e) {
        if (e.all_day) return "All day";
        return new Date(e.start * 1000).toLocaleTimeString(Qt.locale(), Locale.ShortFormat);
    }
    function send(method, parameters, done) {
        if (!bridge || !bridge.ready) { problem = "The Puck service is not connected."; return; }
        bridge.request(method, parameters, reply => {
            if (reply.ok) { widget.bridge.calendar = reply.result; widget.problem = ""; }
            else widget.problem = reply.error.replace(/^invalid data: /, "");
            if (done) done(reply.ok);
        });
    }
    function addCalendar(address, name) {
        if (address.trim() === "") return;
        send("calendar_add", { address: address.trim(), name: name || null }, ok => { if (ok) addressField.text = ""; });
    }

    Timer {
        interval: 1000 - (Date.now() % 1000) + 5
        running: true
        repeat: true
        onTriggered: { widget.now = new Date(widget.clock()); interval = 1000 - (Date.now() % 1000) + 5; }
    }
    HoverHandler { id: hover }

    Tile {
        anchors.fill: parent
        theme: widget.theme
        workshopFaceSource: Qt.resolvedUrl("workshop/DeskCalendar.qml")
    }
    // Workshop: the month and year on the red band; today's weekday and big day
    // number on the left of the page.
    Text {
        objectName: "calendarMonth"
        visible: widget.onPaper
        x: 12
        height: widget.band
        verticalAlignment: Text.AlignVCenter
        text: widget.now.toLocaleDateString(Qt.locale(), "MMMM yyyy").toUpperCase()
        color: "#fff6ee"
        font.bold: true
        font.letterSpacing: 1.6
        font.pixelSize: 12
    }
    Column {
        objectName: "calendarDayBlock"
        visible: widget.onPaper
        x: 0
        y: widget.band + 8
        width: widget.dayWidth
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: widget.now.toLocaleDateString(Qt.locale(), "dddd").toUpperCase()
            color: widget.dayInk
            font.bold: true
            font.letterSpacing: 1
            font.pixelSize: 10
            fontSizeMode: Text.HorizontalFit
            minimumPixelSize: 7
        }
        Text {
            objectName: "calendarDayNumber"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: widget.now.getDate()
            color: widget.ink
            font.family: "serif"
            font.bold: true
            font.pixelSize: Math.max(24, Math.min(widget.dayWidth * 0.62, (widget.height - widget.band) * 0.5))
        }
    }
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: widget.onPaper ? 8 : Math.min(widget.theme.padding, widget.height / 8)
        anchors.topMargin: widget.onPaper ? widget.band + 6 : anchors.margins
        anchors.leftMargin: widget.onPaper ? widget.dayWidth + 8 : anchors.margins
        spacing: 2
        // "Today" on the left, the date on the right, one line.
        RowLayout {
            Layout.fillWidth: true
            spacing: 6
            Label {
                objectName: "calendarToday"
                visible: !widget.onPaper
                text: "Today"
                color: widget.theme.primary
                font.bold: true
                font.pointSize: Math.max(7, Qt.application.font.pointSize * widget.theme.detailScale)
            }
            // A calendar could not be fetched: a warning sign; pointing at it says which,
            // clicking it opens the Calendars list, where each calendar's problem shows.
            AbstractButton {
                id: problemSign
                objectName: "calendarProblemSign"
                visible: widget.hasCalendars && widget.problems.length > 0
                implicitWidth: 18; implicitHeight: 18
                hoverEnabled: true
                Accessible.name: "Calendar problem: open the Calendars list"
                onClicked: settings.open()
                contentItem: NoctaliaIcon {
                    theme: widget.theme; size: 14; name: "alert-triangle"; fallbackName: "dialog-warning"
                    color: widget.theme.error
                }
                ThemedToolTip {
                    theme: widget.theme
                    visible: problemSign.hovered
                    text: widget.problems.map(l => l.split(": ")[0]).join(", ")
                        + " could not be fetched."
                        + "\nClick for details."
                }
            }
            Item { Layout.fillWidth: true }
            Label {
                objectName: "calendarDate"
                visible: !widget.onPaper
                text: widget.dateText
                color: widget.theme.mutedText
                font.pointSize: Math.max(7, Qt.application.font.pointSize * widget.theme.detailScale)
                // Room on the right for the corner button, kept whether or not it shows,
                // so the date never moves when it appears.
                rightPadding: widget.status.enabled ? settingsButton.width + 2 : 0
            }
        }
        // The events, or how to add a calendar.
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            ListView {
                id: events
                objectName: "calendarEvents"
                anchors.fill: parent
                visible: widget.hasCalendars
                clip: true
                model: widget.upcoming
                boundsBehavior: Flickable.StopAtBounds
                delegate: Item {
                    id: row
                    required property var modelData
                    required property int index
                    objectName: "calendarEvent"
                    width: ListView.view.width
                    readonly property string day: widget.dayName(modelData.start)
                    readonly property bool firstOfDay: index === 0 || widget.dayName(widget.upcoming[index - 1].start) !== day
                    // Today's heading is the line above the list.
                    readonly property bool showDay: firstOfDay && day !== "Today"
                    height: line.implicitHeight + (showDay ? dayLabel.implicitHeight + 2 : 0) + (widget.onPaper ? 4 : 2)
                    HoverHandler { id: rowHover }
                    // Workshop: a ruled line under each event.
                    Rectangle {
                        visible: widget.onPaper
                        anchors.bottom: parent.bottom
                        width: parent.width
                        height: 1
                        color: Qt.rgba(0.36, 0.52, 0.74, 0.35)
                    }
                    ThemedToolTip {
                        theme: widget.theme
                        visible: rowHover.hovered
                        readonly property var event: parent.modelData
                        text: event.title + "\n" + widget.timeOf(event)
                            + (event.all_day ? "" : " – " + new Date(event.end * 1000).toLocaleTimeString(Qt.locale(), Locale.ShortFormat))
                            + (event.location ? "\n" + event.location : "") + "\n" + event.calendar
                    }
                    Label {
                        id: dayLabel
                        objectName: "calendarDay"
                        visible: row.showDay
                        text: row.day
                        color: widget.dayInk
                        font.bold: true
                        font.pointSize: Math.max(7, Qt.application.font.pointSize * widget.theme.detailScale)
                    }
                    RowLayout {
                        id: line
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        spacing: 8
                        Label {
                            objectName: "calendarEventTime"
                            text: widget.timeOf(row.modelData)
                            color: widget.mutedInk
                            Layout.preferredWidth: Math.max(implicitWidth, 44)
                        }
                        Label {
                            objectName: "calendarEventTitle"
                            Layout.fillWidth: true
                            text: row.modelData.title
                            color: widget.ink
                            elide: Text.ElideRight
                        }
                    }
                }
                Label {
                    anchors.centerIn: parent
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    visible: events.count === 0
                    text: widget.status.fetching ? "Fetching your calendar…" : "Nothing in the next two weeks."
                    color: widget.mutedInk
                }
            }
            // No calendar yet: one field to paste the address into.
            ColumnLayout {
                anchors.fill: parent
                visible: !widget.hasCalendars
                spacing: 4
                Label {
                    Layout.fillWidth: true
                    text: !widget.status.enabled ? (widget.status.problem || "The calendar is off.")
                        : "Paste your calendar's private iCal address to see what's coming up."
                    wrapMode: Text.Wrap
                    color: widget.mutedInk
                    maximumLineCount: 3
                    elide: Text.ElideRight
                }
                TextField {
                    id: addressField
                    objectName: "calendarAddress"
                    Layout.fillWidth: true
                    visible: widget.status.enabled
                    placeholderText: "https://…/basic.ics"
                    Accessible.name: "Calendar address"
                    echoMode: activeFocus ? TextInput.Normal : TextInput.Password
                    onAccepted: widget.addCalendar(text, "")
                }
                Item { Layout.fillHeight: true }
            }
        }
    }
    // The calendar's menu, a three-dot menu like the stickies':
    // the corner button (CornerButton.qml) opens the Calendars panel: the list of
    // calendars, adding, removing, fetching again.
    CornerButton {
        id: settingsButton
        objectName: "calendarSettings"
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: 4
        visible: widget.status.enabled
        theme: widget.theme
        shown: hover.hovered
        held: settings.opened
        tip: "Calendars"
        onClicked: settings.opened ? settings.close() : settings.open()
    }
    ThemedPopup {
        id: settings
        objectName: "calendarPopup"
        theme: widget.theme
        x: Math.max(0, widget.width - width)
        y: -height - 8
        width: Math.max(300, Math.min(420, widget.width))
        padding: 10
        ColumnLayout {
            anchors.left: parent.left
            anchors.right: parent.right
            spacing: 6
            Heading { theme: widget.theme; text: "Calendars" }
            Repeater {
                model: widget.status.calendars || []
                delegate: ColumnLayout {
                    id: calendarRow
                    required property var modelData
                    required property int index
                    Layout.fillWidth: true
                    spacing: 0
                    readonly property string trouble: widget.problemOf(modelData.name)
                    RowLayout {
                        Layout.fillWidth: true
                        NoctaliaIcon {
                            theme: widget.theme; size: 14
                            name: calendarRow.trouble !== "" ? "alert-triangle" : "calendar"
                            fallbackName: calendarRow.trouble !== "" ? "dialog-warning" : "x-office-calendar"
                            color: calendarRow.trouble !== "" ? widget.theme.error : widget.theme.primary
                        }
                        Label {
                            Layout.fillWidth: true
                            text: calendarRow.modelData.name + "  ·  " + calendarRow.modelData.site
                            elide: Text.ElideRight
                        }
                        Button {
                            objectName: "calendarRemove"
                            text: "Remove"
                            flat: true
                            onClicked: widget.send("calendar_remove", { index: calendarRow.index })
                        }
                    }
                    // What went wrong with this calendar, in plain words.
                    Label {
                        objectName: "calendarRowProblem"
                        Layout.fillWidth: true
                        visible: text !== ""
                        text: calendarRow.trouble
                        wrapMode: Text.Wrap
                        color: widget.theme.error
                        font.pointSize: Math.max(7, Qt.application.font.pointSize * widget.theme.detailScale)
                    }
                }
            }
            Label {
                visible: !widget.hasCalendars
                text: "None yet."
                color: widget.theme.mutedText
            }
            TextField {
                id: nameField
                Layout.fillWidth: true
                placeholderText: "Name (optional), e.g. Work"
            }
            TextField {
                id: popupAddress
                objectName: "calendarPopupAddress"
                Layout.fillWidth: true
                placeholderText: "Private iCal address (https://… or webcal://…)"
                echoMode: activeFocus ? TextInput.Normal : TextInput.Password
                onAccepted: addButton.clicked()
            }
            RowLayout {
                Layout.fillWidth: true
                Button {
                    id: addButton
                    text: "Add"
                    enabled: popupAddress.text.trim() !== ""
                    onClicked: widget.send("calendar_add", { address: popupAddress.text.trim(), name: nameField.text.trim() || null },
                                           ok => { if (ok) { popupAddress.text = ""; nameField.text = ""; } })
                }
                Button {
                    text: widget.status.fetching ? "Fetching…" : "Fetch again"
                    enabled: widget.hasCalendars && !widget.status.fetching
                    onClicked: widget.send("calendar_refresh", {})
                }
                Item { Layout.fillWidth: true }
                Label {
                    text: widget.status.updated ? "Updated " + new Date(widget.status.updated * 1000).toLocaleTimeString(Qt.locale(), Locale.ShortFormat) : ""
                    color: widget.theme.mutedText
                }
            }
            // Problems that belong to no one calendar (for example the list file itself).
            Label {
                Layout.fillWidth: true
                visible: text !== ""
                text: widget.problems.filter(l => !(widget.status.calendars || []).some(c => l.indexOf(c.name + ": ") === 0)).join("\n")
                wrapMode: Text.Wrap
                color: widget.theme.error
            }
            Label {
                Layout.fillWidth: true
                text: "Addresses are kept private in ~/.config/puck/calendars.json."
                wrapMode: Text.Wrap
                color: widget.theme.mutedText
                font.pointSize: Math.max(7, Qt.application.font.pointSize * widget.theme.detailScale)
            }
        }
    }
    // A problem from the last change, under everything.
    Label {
        objectName: "calendarProblem"
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 6
        visible: text !== ""
        // Only what went wrong with the last thing done here (adding a calendar...).
        // Fetch problems are the warning sign on the top line.
        text: widget.problem
        elide: Text.ElideRight
        color: widget.theme.error
        background: Rectangle { color: widget.theme.cardFill }
    }
    WidgetChrome {
        editing: widget.editing
        theme: widget.theme
        name: "calendar"
        onDragBy: (dx, dy) => widget.dragBy(dx, dy)
        onResizeBy: (dw, dh) => widget.resizeBy(dw, dh)
        onReleased: widget.released()
        onRemoveRequested: widget.removeRequested()
    }
}

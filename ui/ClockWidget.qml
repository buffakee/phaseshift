import QtQuick
import QtQuick.Controls

// The clock widget: the time, and the date below it, in the desktop's
// language and formats (Qt's locale, which follows the system settings), in the
// desktop's font and the theme's text colour, on a card like the other tiles
// (readable over the see-through background). The text grows and shrinks with the
// widget. Updates on the second.
Item {
    id: clock
    required property var placement
    property bool editing: false
    property Theme theme: Theme {}
    property date now: new Date()
    // Its own settings: `format` "system" (the desktop's), "12h" or "24h";
    // `seconds`; `date` (shown when there is room; off hides it).
    property var options: ({})
    readonly property string format: options.format || "system"
    readonly property bool seconds: options.seconds === true
    function timePattern() {
        if (format === "24h") return seconds ? "HH:mm:ss" : "HH:mm";
        if (format === "12h") return seconds ? "h:mm:ss AP" : "h:mm AP";
        const base = Qt.locale().timeFormat(Locale.ShortFormat);
        return seconds && base.indexOf("ss") < 0 ? base.replace(/mm/, "mm:ss") : base;
    }
    signal dragBy(real dx, real dy)
    signal resizeBy(real dw, real dh)
    signal released()
    signal removeRequested()

    readonly property string timeText: now.toLocaleTimeString(Qt.locale(), timePattern())
    readonly property string dateText: now.toLocaleDateString(Qt.locale(), Locale.LongFormat)
    // Too short for two lines: only the time.
    readonly property bool showDate: height >= 56 && options.date !== false

    Accessible.role: Accessible.StaticText
    Accessible.name: timeText + ", " + dateText

    Timer {
        // Fires just after each new second, so the minute changes on time.
        interval: 1000 - (Date.now() % 1000) + 5
        running: true
        repeat: true
        onTriggered: { clock.now = new Date(); interval = 1000 - (Date.now() % 1000) + 5; }
    }
    Tile { anchors.fill: parent; theme: clock.theme }
    Label {
        objectName: "clockTime"
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Math.min(clock.theme.padding, clock.height / 8)
        height: (clock.showDate ? clock.height * 0.62 : clock.height) - anchors.margins
        color: clock.theme.text
        text: clock.timeText
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        fontSizeMode: Text.Fit
        font.pixelSize: 400
        minimumPixelSize: 8
    }
    Label {
        objectName: "clockDate"
        visible: clock.showDate
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Math.min(clock.theme.padding, clock.height / 8)
        height: clock.height * 0.3 - anchors.margins
        text: clock.dateText
        color: clock.theme.mutedText
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        fontSizeMode: Text.Fit
        font.pixelSize: 200
        minimumPixelSize: 8
    }
    WidgetChrome {
        editing: clock.editing
        theme: clock.theme
        name: "clock"
        onDragBy: (dx, dy) => clock.dragBy(dx, dy)
        onResizeBy: (dw, dh) => clock.resizeBy(dw, dh)
        onReleased: clock.released()
        onRemoveRequested: clock.removeRequested()
    }
}

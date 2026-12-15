import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "workshop/Metrics.js" as Metrics

// The clipboard history tile: what was copied, newest first, pinned
// items above. The list and every change come from the service (`clipboard` in the
// snapshot and `clipboard` events). Clicking a row (or Enter) copies it again; the pin
// keeps it beyond the history limit (100); ✕ deletes it; the bin in the corner
// clears the rest.
// Each row shows only this: on the left an icon for what it is (text, file, password) or a picture (an
// image's thumbnail, a link's site icon, SiteIcons.qml); on top what it is (the text,
// the address, "Screenshot" or "Image", the file names, dots for a password); below,
// the app it came from. Where it came from is a guess (the window that had focus when
// it was copied; Wayland does not say). Passwords stay a minute and cannot be pinned.
// Look: rows have no fill, only an outline; a pinned row's outline is bolder
// and in the accent colour; pointing at a row fills it.
// In the Workshop theme the tile is a clipboard (ui/workshop/ClipboardBoard.qml):
// the rows are written on its paper in ink, a pencil line under each, a pinned row
// marked with a highlighter.
Tile {
    id: area
    required property var bridge
    required property var placement
    property bool editing: false
    // The desktop's name for an app id (shell.qml's `appInfo`; null in tests).
    property var appInfo: null
    // Site icons for links (SiteIcons.qml; null: the plain link icon).
    property var siteIcons: null
    property string message: ""        // the last action's result, until the next one
    property double now: Date.now()
    signal sourceRequested()
    signal removeRequested()
    signal placementRequested(var placement)

    // Narrow side margins, the same on both sides: the rows get the width. On
    // the clipboard the writing stays on the paper, below the clip.
    leftPadding: onPaper ? Metrics.clipboard.edge + 5 : 7
    rightPadding: onPaper ? Metrics.clipboard.edge + 5 : 7
    topPadding: onPaper ? Metrics.clipboard.clipBottom + 6 : padding
    bottomPadding: onPaper ? Metrics.clipboard.edge + 5 : padding
    // Loaded by file only in the Workshop theme, so the other themes never load it.
    workshopFaceSource: Qt.resolvedUrl("workshop/ClipboardBoard.qml")
    // The Workshop theme's paper and ink; the theme's colours otherwise.
    readonly property bool onPaper: theme.workshop
    readonly property color ink: onPaper ? "#23262d" : theme.text
    readonly property color mutedInk: onPaper ? Qt.rgba(0.14, 0.15, 0.18, 0.55) : theme.mutedText
    readonly property color iconInk: onPaper ? "#2c4f8f" : theme.primary
    readonly property color paperColour: "#f8f6ef"
    readonly property var clipboard: bridge.clipboard || ({ enabled: false, items: [] })
    readonly property var items: clipboard.items || []
    readonly property bool usable: bridge.ready && !!clipboard.running

    FontMetrics { id: fontMetrics }
    // What the last action did shows for a few seconds, then goes.
    onMessageChanged: if (message !== "") messageTimer.restart()
    Timer { id: messageTimer; interval: 4000; onTriggered: area.message = "" }
    HoverHandler { id: tileHover; parent: area }
    // A row button's look: no box, only its text; a faint highlight while pointed at.
    component RowAction: Rectangle {
        required property var button
        radius: area.theme.controlRadius - 2
        color: button.down || button.hovered || button.visualFocus ? Qt.alpha(area.ink, 0.12) : "transparent"
    }
    Timer { interval: 30000; repeat: true; running: area.visible; onTriggered: area.now = Date.now() }

    // What the tile says above the list.
    readonly property string statusText: !bridge.ready
        ? "Waiting for the Puck service…"
        : !clipboard.enabled
            ? "Clipboard history is off in this Puck service."
            : !clipboard.running
                ? (clipboard.problem || "Starting…")
                : !clipboard.saving
                    ? "Kept until you log out, not saved: " + (clipboard.problem || "no keyring")
                    : items.length === 0 ? "Nothing copied yet. What you copy appears here." : ""

    function ago(ms) {
        const s = Math.max(0, Math.round((area.now - ms) / 1000));
        if (s < 60) return "just now";
        if (s < 3600) return Math.round(s / 60) + " min ago";
        if (s < 86400) return Math.round(s / 3600) + " h ago";
        return new Date(ms).toLocaleDateString(Qt.locale(), Locale.ShortFormat);
    }
    function fileNames(item) {
        return item.excerpt.split(/\r?\n/).filter(l => l.startsWith("file://"))
            .map(l => decodeURIComponent(l.replace(/\/+$/, "").split("/").pop()));
    }
    // An image is called a screenshot when it came on its own, as a screenshot tool
    // puts it (only image formats; an image copied from a page or a document comes with
    // others). A guess, like the source.
    function isScreenshot(item) {
        return item.kind === "image" && (item.formats || []).every(f => f.startsWith("image/"));
    }
    // The address without its scheme, for a link row.
    function shortAddress(text) {
        return text.trim().split(/\r?\n/)[0].replace(/^https?:\/\//i, "").replace(/\/$/, "");
    }
    function headline(item) {
        switch (item.kind) {
        case "image": return isScreenshot(item) ? "Screenshot" : "Image";
        case "files": {
            const names = fileNames(item);
            return names.length <= 1 ? (names[0] || "File") : names.length + " files: " + names.join(", ");
        }
        case "link": return shortAddress(item.excerpt) || "Link";
        case "secret": return "••••••••";
        default: return item.excerpt.trim().replace(/\s+/g, " ") || "(empty text)";
        }
    }
    readonly property var kindNames: ({ text: "Text", link: "Link", files: "Files", rich: "Formatted text",
                                        image: "Image", secret: "Password" })
    // The app it came from: the desktop's name for it, else its id, else the window's title.
    function sourceName(item) {
        const s = item.source;
        if (!s) return "";
        const info = appInfo && s.app_id ? appInfo(s.app_id) : null;
        return (info && info.name) || s.app_id || s.title || "";
    }
    // The second line: only where it came from.
    function subline(item) {
        return sourceName(item);
    }
    // The icon on the left for kinds without a picture.
    function iconName(item) {
        switch (item.kind) {
        case "link": return "link";
        case "files": return fileNames(item).length > 1 ? "files" : "file";
        case "secret": return "key";
        case "image": return "photo";
        default: return "align-left";
        }
    }
    function sizeText(bytes) {
        return bytes < 1024 ? bytes + " bytes" : bytes < 1048576 ? Math.round(bytes / 1024) + " KB"
             : (bytes / 1048576).toFixed(1) + " MB";
    }
    // Everything else known about an item: for screen readers only (not shown).
    function details(item) {
        const lines = [];
        const s = item.source;
        lines.push(s ? "Probably copied from: " + (s.title || "untitled window") + (s.app_id ? " (" + s.app_id + ")" : "")
                       + "\n  A guess: this window had focus when it was copied."
                     : "Copied from: unknown");
        lines.push("First copied: " + new Date(item.first_copied_ms).toLocaleString(Qt.locale(), Locale.ShortFormat));
        if (item.times > 1) lines.push("Copied " + item.times + " times, last " + ago(item.last_copied_ms));
        lines.push("Size: " + sizeText(item.bytes) + (item.truncated ? " (too large; only the start was kept)" : ""));
        lines.push("Formats: " + item.formats.join(", "));
        if (item.pinned) lines.push("Pinned: kept beyond the history limit");
        return lines.join("\n");
    }

    function act(method, parameters, done) {
        if (!usable) return;
        message = "";
        bridge.request(method, parameters, function(reply) {
            if (!reply.ok) area.message = reply.error;
            else if (done) area.message = done;
        });
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 4
        ListView {
            id: list
            objectName: "clipboardList"
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 4
            model: area.items
            boundsBehavior: Flickable.StopAtBounds
            // The first row starts below the corner's bin, so the bin never sits on a
            // row's own buttons; the last ends above the status line when there is one.
            topMargin: area.items.length > 0 && !area.onPaper ? clearButton.height + 2 : 0
            bottomMargin: statusBox.visible ? statusBox.height + 4 : 0
            // The scroll bar sits in the tile's right margin, outside the list,
            // so the rows keep the whole width, centred, and it never covers their buttons.
            ScrollBar.vertical: scrollBar
            delegate: AbstractButton {
                id: row
                required property var modelData
                required property int index
                objectName: "clipboardItem"
                width: ListView.view.width
                height: Math.max(44, layout.implicitHeight + 12)
                enabled: area.usable
                hoverEnabled: true
                focusPolicy: Qt.StrongFocus
                leftPadding: 6
                rightPadding: 6
                readonly property bool secret: modelData.kind === "secret"
                readonly property string siteIcon: modelData.kind === "link" && area.siteIcons
                    ? area.siteIcons.iconFor(modelData.excerpt) : ""
                Accessible.name: "Copy again: " + (secret ? "password" : area.headline(modelData))
                    + (area.sourceName(modelData) ? ", from " + area.sourceName(modelData) : "")
                Accessible.description: area.details(modelData)
                onClicked: area.act("clipboard_copy", { item: modelData.id }, "Copied. Paste it anywhere.")
                Keys.onDeletePressed: area.act("clipboard_delete", { item: modelData.id }, "")
                // Pin and ✕ only while pointed at or focused.
                readonly property bool showActions: hovered || visualFocus
                    || pinButton.activeFocus || deleteButton.activeFocus
                // No fill, only an outline; pinned: bolder, in the accent colour;
                // pointed at: filled.
                // On the clipboard's paper: a pencil line under each row, a highlighter
                // stroke behind a pinned one, a faint shade while pointed at.
                background: Rectangle {
                    objectName: "clipboardRowBackground"
                    radius: area.onPaper ? 3 : area.theme.controlRadius
                    color: area.onPaper
                        ? (row.down ? Qt.rgba(0.15, 0.2, 0.35, 0.13)
                           : row.hovered || row.visualFocus ? Qt.rgba(0.15, 0.2, 0.35, 0.07)
                           : row.modelData.pinned ? Qt.rgba(1, 0.9, 0.15, 0.42) : "transparent")
                        : row.down ? area.theme.surfaceContainerHighest
                        : row.hovered || row.visualFocus ? area.theme.surfaceContainerHigh : "transparent"
                    border.width: area.onPaper ? (row.visualFocus ? 1 : 0)
                        : row.visualFocus || row.modelData.pinned ? 2 : 1
                    border.color: area.onPaper ? area.iconInk
                        : row.visualFocus || row.modelData.pinned ? area.theme.primary : area.theme.outlineVariant
                    Rectangle {
                        objectName: "clipboardRule"
                        visible: area.onPaper
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: -2
                        height: 1
                        color: Qt.rgba(0.2, 0.3, 0.55, 0.22)
                    }
                }
                contentItem: RowLayout {
                    id: layout
                    spacing: 8
                    // On the left: the picture (an image's thumbnail, a link's site icon)
                    // or an icon for what it is.
                    Item {
                        Layout.preferredWidth: row.modelData.kind === "image" ? 40 : 22
                        Layout.preferredHeight: row.modelData.kind === "image" ? 32 : 22
                        Layout.alignment: Qt.AlignVCenter
                        Image {
                            objectName: "clipboardImage"
                            anchors.fill: parent
                            visible: row.modelData.kind === "image" && !!row.modelData.image
                            source: visible ? "file://" + row.modelData.image : ""
                            sourceSize.width: 96
                            sourceSize.height: 72
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            cache: false
                        }
                        Image {
                            id: siteImage
                            objectName: "clipboardSiteIcon"
                            anchors.centerIn: parent
                            width: 18; height: 18
                            visible: row.siteIcon !== "" && status === Image.Ready
                            source: row.siteIcon
                            sourceSize.width: 36
                            sourceSize.height: 36
                            fillMode: Image.PreserveAspectFit
                            asynchronous: true
                        }
                        NoctaliaIcon {
                            objectName: "clipboardKindIcon"
                            anchors.centerIn: parent
                            visible: !(row.modelData.kind === "image" && !!row.modelData.image) && !siteImage.visible
                            theme: area.theme
                            size: 18
                            name: area.iconName(row.modelData)
                            fallbackName: "text-x-generic"
                            color: row.secret ? (area.onPaper ? "#8a3b2a" : area.theme.tertiary) : area.iconInk
                        }
                    }
                    ColumnLayout {
                        // Only the room the picture leaves (the text elides), so a long
                        // line never pushes the row past a narrow column.
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        Layout.minimumWidth: 0
                        spacing: 1
                        Label {
                            objectName: "clipboardHeadline"
                            Layout.fillWidth: true
                            text: area.headline(row.modelData)
                            maximumLineCount: row.modelData.kind === "text" || row.modelData.kind === "rich" ? 2 : 1
                            wrapMode: Text.Wrap
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                            color: area.ink
                            font.letterSpacing: row.secret ? 2 : 0
                        }
                        Label {
                            objectName: "clipboardSource"
                            Layout.fillWidth: true
                            visible: text !== ""
                            text: area.subline(row.modelData)
                            elide: Text.ElideRight
                            font.pointSize: Math.max(7, area.font.pointSize * area.theme.detailScale)
                            color: area.mutedInk
                        }
                    }
                }
                // Pin and ✕ float over the end of the row while it is pointed at,
                // so the text keeps the row's whole width the rest of the time.
                Rectangle {
                    objectName: "clipboardActions"
                    visible: row.showActions
                    parent: row
                    anchors.right: parent.right
                    anchors.rightMargin: 2
                    anchors.verticalCenter: parent.verticalCenter
                    width: actionRow.implicitWidth + 4
                    height: actionRow.implicitHeight
                    radius: area.theme.controlRadius
                    color: area.onPaper ? area.paperColour
                         : row.down ? area.theme.surfaceContainerHighest : area.theme.surfaceContainerHigh
                    border.width: area.onPaper ? 1 : 0
                    border.color: Qt.rgba(0.2, 0.3, 0.55, 0.25)
                    Row {
                        id: actionRow
                        anchors.centerIn: parent
                        ToolButton {
                            id: pinButton
                            objectName: "clipboardPin"
                            // A password cannot be pinned (it leaves within a minute).
                            visible: !row.secret
                            background: RowAction { button: pinButton }
                            padding: 4
                            contentItem: NoctaliaIcon {
                                theme: area.theme; size: 16
                                name: row.modelData.pinned ? "pinned-off" : "pin"
                                fallbackName: "pin"
                                color: row.modelData.pinned ? area.iconInk : area.ink
                            }
                            Accessible.name: (row.modelData.pinned ? "Unpin " : "Pin ") + area.headline(row.modelData)
                            ThemedToolTip {
                                theme: area.theme; visible: pinButton.hovered
                                text: row.modelData.pinned ? "Unpin" : "Pin to the top"
                            }
                            enabled: area.usable
                            onClicked: area.act("clipboard_pin", { item: row.modelData.id, pinned: !row.modelData.pinned }, "")
                        }
                        ToolButton {
                            id: deleteButton
                            objectName: "clipboardDelete"
                            background: RowAction { button: deleteButton }
                            padding: 4
                            contentItem: NoctaliaIcon {
                                theme: area.theme; size: 16; name: "x"; fallbackName: "window-close"
                                color: area.ink
                            }
                            Accessible.name: "Delete " + (row.secret ? "password" : area.headline(row.modelData))
                            ThemedToolTip { theme: area.theme; visible: deleteButton.hovered; text: "Delete from the history" }
                            enabled: area.usable
                            onClicked: area.act("clipboard_delete", { item: row.modelData.id }, "")
                        }
                    }
                }
            }
        }
        PlacementEditor {
            visible: area.editing
            placement: area.placement
            onPlacementRequested: placement => area.placementRequested(placement)
            onRemoveRequested: area.removeRequested()
            onSourceRequested: area.sourceRequested()
        }
    }
    // The status: what the last action did, or why the history is not working or not
    // saved. It floats at the bottom of the tile, so it never moves the rows (the
    // list leaves room under its last row while it shows). No header line any more
    // (no icon, no count).
    Rectangle {
        id: statusBox
        objectName: "clipboardStatusBox"
        visible: status.text !== ""
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: status.implicitHeight + 8
        radius: area.theme.controlRadius
        color: area.items.length === 0 ? "transparent" : area.onPaper ? area.paperColour : area.theme.surfaceContainer
        z: 4
        Label {
            id: status
            objectName: "clipboardStatus"
            anchors.fill: parent
            anchors.margins: 4
            wrapMode: Text.Wrap
            verticalAlignment: Text.AlignVCenter
            color: area.mutedInk
            font.pointSize: Math.max(7, area.font.pointSize * area.theme.detailScale)
            text: area.message || area.statusText
        }
    }
    // Clearing: one small bin icon in the tile's top-right corner, shown
    // while the tile is pointed at; it floats, so nothing moves when it appears. It asks
    // first, in a small themed pop-up under it; pinned items are kept.
    CornerButton {
        id: clearButton
        objectName: "clipboardClear"
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.topMargin: -area.topPadding + 4
        anchors.rightMargin: -area.rightPadding + 4
        visible: area.items.length > 0
        enabled: area.usable
        theme: area.theme
        shown: tileHover.hovered
        held: clearConfirm.visible
        iconName: "trash"; fallbackIcon: "edit-clear-all"
        tip: "Clear the history (pinned items stay)"
        onClicked: clearConfirm.visible ? clearConfirm.close() : clearConfirm.open()
        ThemedPopup {
            id: clearConfirm
            objectName: "clipboardClearPopup"
            theme: area.theme
            width: 200
            x: clearButton.width - width
            y: clearButton.height + 4
            Column {
                width: parent.width
                spacing: 6
                Label {
                    width: parent.width
                    wrapMode: Text.Wrap
                    text: "Remove everything not pinned?"
                    color: area.theme.text
                }
                Row {
                    spacing: 6
                    Button {
                        objectName: "clipboardClearConfirm"
                        text: "Clear"
                        onClicked: { clearConfirm.close(); area.act("clipboard_clear", { keep_pinned: true }, ""); }
                    }
                    Button { text: "Cancel"; onClicked: clearConfirm.close() }
                }
            }
        }
    }
    ScrollBar {
        id: scrollBar
        objectName: "clipboardScrollBar"
        parent: area
        orientation: Qt.Vertical
        policy: list.contentHeight > list.height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
        width: Math.max(4, area.rightPadding - 2)
        padding: 1
        x: area.width - width - 1
        y: area.topPadding + list.y
        height: list.height
    }
}

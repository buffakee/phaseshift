import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "ParkedLayout.js" as ParkedLayout

// The parked-windows area: one tile per parked window, each keeping that window's
// proportions. A tile shows a real image of the window once the service has
// captured one (`preview`), with the title along the bottom; until then, or where
// capturing is impossible, it shows the app's icon and name. Clicking a tile brings
// the window back (protocol `retrieve`). The list comes from the service's desktop
// status and changes when windows are parked, retrieved or closed.
// Alt+click (or Alt+Enter on a focused tile) shows the real window over PhaseShift for
// a quick edit instead, without bringing it back; the Dashboard asks for
// that (`borrowRequested`) and puts it back when PhaseShift is clicked beside it. Its
// tile stays in place meanwhile, marked as in use.
// Look: window tiles are lighter rounded panels inside the card.
Tile {
    id: area
    required property var bridge
    required property var placement
    property bool editing: false
    // Optional: app id → {name, icon URL} ("" when unknown). shell.qml supplies the
    // desktop's own application names and icons; the component tests leave it unset.
    property var appInfo: null
    property string pendingId: ""     // the window being brought back right now
    property string message: ""       // the last retrieval failure, until the next try
    property bool borrowBusy: false   // the Dashboard is moving a window there or back
    signal sourceRequested()
    signal placementRequested(var placement)
    // Alt+click: show `window` (an id) over PhaseShift; `then(reply)` when done.
    signal borrowRequested(string window, var then)

    readonly property var desktop: bridge.desktop || ({ connected: false, parked: [] })
    readonly property bool supported: !!(bridge.capabilities && bridge.capabilities.retrieve)
    readonly property var windows: desktop.connected ? (desktop.parked || []) : []
    // Tiles take the proportions of the captured image when there is one (exactly
    // what is drawn), otherwise of the window's size as the desktop reports it.
    readonly property var shapes: windows.map(w => w.preview && w.preview.width > 0
        ? { width: w.preview.width, height: w.preview.height } : w)

    // One tile per window id, kept across status updates, so a tile (and the image it
    // shows) is updated in place rather than rebuilt every time the service reports.
    ListModel { id: tileModel }
    onWindowsChanged: syncTiles()
    Component.onCompleted: syncTiles()
    function syncTiles() {
        const ids = windows.map(w => w.id);
        for (let i = tileModel.count - 1; i >= 0; --i)
            if (ids.indexOf(tileModel.get(i).wid) < 0) tileModel.remove(i);
        for (let i = 0; i < ids.length; ++i) {
            if (i < tileModel.count && tileModel.get(i).wid === ids[i]) continue;
            let found = -1;
            for (let k = i + 1; k < tileModel.count; ++k) if (tileModel.get(k).wid === ids[i]) { found = k; break; }
            if (found >= 0) tileModel.move(found, i, 1);
            else tileModel.insert(i, { wid: ids[i] });
        }
    }

    function titleOf(window) { return window.title || window.app_id || "Untitled window"; }
    function parentTitle(window) {
        for (const other of windows) if (other.id === window.parent) return titleOf(other);
        return "";
    }
    // What the area says when something is wrong, or "". No words when all is well
    //: neither "Nothing parked" nor where windows go back to.
    readonly property string emptyText: !bridge.ready
        ? "Waiting for the Puck service…"
        : !supported
        ? "Puck is not connected to a window manager in this session, so it cannot see parked windows."
        : !desktop.connected
            ? "Lost contact with the window manager; trying again. Parked windows will show here when it answers."
            : ""
    // Where a window goes back to: no longer written on the area; for screen
    // readers on each window, and kept for inspection.
    readonly property string destinationText: desktop.origin
        ? "Click a window to bring it back to workspace " + desktop.origin.name
          + (desktop.origin.output ? " on " + desktop.origin.output : "") + "."
        : "Click a window to bring it back to the workspace you are on."

    function retrieve(window) {
        if (pendingId !== "" || !bridge.ready) return;
        pendingId = window.id;
        message = "";
        bridge.request("retrieve", { window: window.id }, function(reply) {
            area.pendingId = "";
            if (!reply.ok) area.message = "Could not bring back “" + area.titleOf(window) + "”: " + reply.error;
        });
    }

    function borrow(window) {
        if (pendingId !== "" || borrowBusy || !bridge.ready || window.borrowed) return;
        pendingId = window.id;
        message = "";
        borrowRequested(window.id, function(reply) {
            area.pendingId = "";
            if (!reply.ok) area.message = "Could not open “" + area.titleOf(window) + "” over PhaseShift: " + reply.error;
        });
    }
    function tileText(window, pending) {
        if (window.borrowed) return "In use over PhaseShift";
        return pending ? (area.borrowBusy ? "Opening…" : "Bringing back…") : area.titleOf(window);
    }

    ColumnLayout {
        anchors.fill: parent
        Label {
            objectName: "parkedStatus"
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            color: area.message ? area.theme.error : area.theme.mutedText
            font.pointSize: Math.max(7, area.font.pointSize * area.theme.detailScale)
            visible: text !== ""
            text: area.message || area.emptyText
        }
        Flickable {
            id: field
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: width
            contentHeight: arrangement.contentHeight
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar { policy: field.contentHeight > field.height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }
            readonly property var arrangement: ParkedLayout.arrange(area.shapes, width, height, 12, 320)
            Repeater {
                id: tiles
                model: tileModel
                AbstractButton {
                    id: tile
                    required property string wid
                    required property int index
                    // The window's current details (the model keeps the order of `windows`).
                    readonly property var modelData: area.windows[index] && area.windows[index].id === wid
                        ? area.windows[index] : (area.windows.find(w => w.id === wid) || ({ id: wid }))
                    readonly property var rect: field.arrangement.rects[index] || { x: 0, y: 0, width: 0, height: 0 }
                    readonly property bool pending: area.pendingId === modelData.id
                    readonly property var app: area.appInfo ? area.appInfo(modelData.app_id || "") : { name: "", icon: "" }
                    readonly property bool showsImage: preview.ready
                    objectName: "parkedTile"
                    x: rect.x; y: rect.y; width: rect.width; height: rect.height
                    enabled: area.pendingId === "" && !area.borrowBusy && area.bridge.ready
                             && !modelData.borrowed
                    hoverEnabled: true
                    focusPolicy: Qt.StrongFocus
                    Accessible.name: "Bring back " + area.titleOf(modelData)
                    Accessible.description: area.destinationText + " Alt+click to use it over PhaseShift."
                    ThemedToolTip { theme: area.theme; visible: parent.hovered && labelText.truncated; text: area.titleOf(parent.modelData) }
                    onClicked: area.retrieve(modelData)
                    // Alt+click: use it over PhaseShift. On a layer above the
                    // button, so an Alt press is taken here and never reaches the button
                    // (which would bring the window back); a plain press passes through.
                    Item {
                        anchors.fill: parent
                        z: 10
                        TapHandler {
                            objectName: "altTap"
                            acceptedButtons: Qt.LeftButton
                            acceptedModifiers: Qt.AltModifier
                            gesturePolicy: TapHandler.ReleaseWithinBounds
                            onTapped: area.borrow(tile.modelData)
                        }
                    }
                    Keys.onPressed: event => {
                        if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                                && (event.modifiers & Qt.AltModifier)) {
                            area.borrow(tile.modelData);
                            event.accepted = true;
                        }
                    }
                    background: Rectangle {
                        radius: area.theme.controlRadius
                        color: tile.down ? area.theme.surfaceContainerHighest
                             : tile.hovered || tile.visualFocus ? area.theme.surfaceContainerHigh
                             : area.theme.innerFill
                        border.width: tile.visualFocus || tile.modelData.urgent ? 2 : 0
                        border.color: area.theme.primary
                        opacity: tile.enabled || tile.pending ? 1 : 0.6
                    }
                    PreviewImage {
                        id: preview
                        anchors.fill: parent
                        anchors.margins: 2
                        preview: tile.modelData.preview || null
                        opacity: tile.enabled || tile.pending ? 1 : 0.6
                    }
                    // Title strip over the bottom of a real image.
                    Rectangle {
                        visible: tile.showsImage && tile.height >= 48
                        anchors { left: parent.left; right: parent.right; bottom: parent.bottom; margins: 2 }
                        height: stripText.implicitHeight + 6
                        radius: area.theme.controlRadius / 2
                        color: area.theme.surface
                        opacity: 0.85
                        Label {
                            id: stripText
                            anchors { fill: parent; leftMargin: 6; rightMargin: 6 }
                            verticalAlignment: Text.AlignVCenter
                            horizontalAlignment: Text.AlignHCenter
                            elide: Text.ElideRight
                            color: area.theme.text
                            text: area.tileText(tile.modelData, tile.pending)
                        }
                    }
                    contentItem: ColumnLayout {
                        visible: !tile.showsImage
                        spacing: 2
                        Item { Layout.fillHeight: true }
                        Image {
                            Layout.alignment: Qt.AlignHCenter
                            visible: tile.app.icon !== "" && tile.height >= 96
                            source: tile.app.icon
                            sourceSize.width: 48; sourceSize.height: 48
                            Layout.preferredWidth: Math.min(48, tile.width / 3)
                            Layout.preferredHeight: Layout.preferredWidth
                            fillMode: Image.PreserveAspectFit
                            asynchronous: true
                        }
                        Label {
                            id: labelText
                            Layout.fillWidth: true
                            Layout.leftMargin: 6; Layout.rightMargin: 6
                            horizontalAlignment: Text.AlignHCenter
                            elide: Text.ElideRight
                            text: area.tileText(tile.modelData, tile.pending)
                            color: area.theme.text
                        }
                        Label {
                            Layout.fillWidth: true
                            Layout.leftMargin: 6; Layout.rightMargin: 6
                            horizontalAlignment: Text.AlignHCenter
                            elide: Text.ElideRight
                            visible: text !== "" && tile.height >= 72
                            font.pointSize: Math.max(7, labelText.font.pointSize - 1)
                            color: area.theme.mutedText
                            text: tile.modelData.parent ? "Dialog of " + (area.parentTitle(tile.modelData) || "another window")
                                : tile.modelData.urgent ? "Wants attention"
                                : (tile.app.name || tile.modelData.app_id || "")
                        }
                        Item { Layout.fillHeight: true }
                    }
                }
            }
        }
        PlacementEditor {
            visible: area.editing
            placement: area.placement
            removable: false        // always on the dashboard; move or resize it instead
            onPlacementRequested: placement => area.placementRequested(placement)
            onSourceRequested: area.sourceRequested()
        }
    }
}

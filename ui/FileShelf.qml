import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "workshop/Metrics.js" as Metrics

// File drag transit, below the toggles and clipboard columns: a shelf
// for files on their way somewhere else. Shelving keeps a reference to the file where
// it is; nothing is copied or moved.
//   Put files on it:  drag them from a file manager onto the shelf; or copy them in the
//                     file manager (Ctrl+C) and click "Paste" (shown while pointing at
//                     the shelf); or `puckctl shelf_add '{"files": ["/path"]}'`
//   Take one off:     drag it to where it should go: the destination decides whether it
//                     copies, moves or attaches it. Once a destination takes the drop,
//                     the file leaves the shelf. ✕ takes it off without a
//                     drop. Puck itself never deletes, moves or copies a file.
// As soon as a file is dragged out, PhaseShift really hides, as the Puck key does:
// the workspace comes back, undimmed, and the file can be dropped on any window
// there. Dropped: PhaseShift stays away and the file leaves the shelf. Cancelled (let go
// where nothing takes it, or Escape): PhaseShift comes back with the file still shelved
// (`shelfDrag`, Dashboard.qml). Whether Umbriel keeps the drag going while its source
// window hides was checked in a private headless Umbriel.
//
// In the Workshop theme it is a walnut desk tray lined with green felt
// (ui/workshop/FileTray.qml), each file a sheet of paper with a folded corner or a
// manila folder (ui/workshop/FileCard.qml), lying a little askew; both load by file only
// in that theme. Dropping, dragging out, ✕ and the corner buttons are unchanged.
Tile {
    id: shelf
    required property var bridge
    required property var placement
    property bool editing: false
    signal sourceRequested()
    signal removeRequested()
    signal placementRequested(var placement)
    // A file is being dragged out (true) or the drag ended (false; `dropped`: taken).
    signal dragOut(bool active, bool dropped)

    readonly property bool onDesk: theme.workshop
    workshopFaceSource: Qt.resolvedUrl("workshop/FileTray.qml")
    padding: onDesk ? Metrics.fileTray.rim + 6 : theme.padding
    readonly property color ink: onDesk ? "#2b2418" : theme.text
    // The same small tilt for a file every time it is drawn.
    function tiltOf(id) {
        const text = String(id);
        let n = 5;
        for (let i = 0; i < text.length; i++) n = (n * 31 + text.charCodeAt(i)) % 9973;
        return ((n % 9) - 4) * 0.7;
    }

    property string problem: ""
    readonly property var items: bridge.shelf && bridge.shelf.items ? bridge.shelf.items : []
    // The newest copied files on the clipboard, for "Paste".
    readonly property var copiedFiles: {
        const clip = bridge.clipboard && bridge.clipboard.items ? bridge.clipboard.items : [];
        const item = clip.find(i => i.kind === "files");
        if (!item) return [];
        return String(item.text || "").split(/\r?\n/).map(l => l.trim()).filter(l => l.startsWith("file://"));
    }
    readonly property var kindIcons: ({
        image: ["photo", "image-x-generic"], video: ["video", "video-x-generic"],
        audio: ["music", "audio-x-generic"], pdf: ["file-type-pdf", "application-pdf"],
        archive: ["file-zip", "package-x-generic"], text: ["file-text", "text-x-generic"],
        code: ["file-code", "text-x-script"], document: ["file-text", "x-office-document"],
        folder: ["folder", "folder"], file: ["file", "text-x-generic"] })

    function send(method, parameters) {
        if (!bridge.ready) { problem = "The Puck service is not connected."; return; }
        bridge.request(method, parameters, reply => {
            if (reply.ok) { shelf.bridge.shelf = { items: reply.result.items }; shelf.problem = ""; }
            else shelf.problem = reply.error.replace(/^invalid data: /, "");
        });
    }
    function add(urls) {
        const files = [];
        for (let i = 0; i < urls.length; ++i) files.push(String(urls[i]));
        if (files.length > 0) send("shelf_add", { files: files });
    }
    function remove(item) { send("shelf_remove", { item: item.id }); }
    function size(n) {
        const units = ["B", "kB", "MB", "GB", "TB"];
        let i = 0;
        while (n >= 1000 && i < units.length - 1) { n /= 1000; i++; }
        return (i === 0 || n >= 10 ? Math.round(n) : n.toFixed(1)) + " " + units[i];
    }

    HoverHandler { id: tileHover }

    ColumnLayout {
        anchors.fill: parent
        spacing: 4
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            // Files arriving from a file manager.
            DropArea {
                id: drop
                objectName: "shelfDrop"
                anchors.fill: parent
                keys: ["text/uri-list"]
                onEntered: drag => {
                    // Only files (not text or links) are taken.
                    if (!drag.hasUrls || !drag.urls.some(u => String(u).startsWith("file://"))) drag.accepted = false;
                }
                onDropped: drop => {
                    shelf.add(drop.urls.filter(u => String(u).startsWith("file://")));
                    // A copy, so the source never removes its file because of this drop.
                    drop.accept(Qt.CopyAction);
                }
            }
            Rectangle {
                anchors.fill: parent
                visible: drop.containsDrag
                radius: shelf.theme.controlRadius
                color: Qt.alpha(shelf.theme.primary, 0.12)
                border.width: 2
                border.color: shelf.theme.primary
            }
            ListView {
                id: list
                objectName: "shelfList"
                anchors.fill: parent
                orientation: ListView.Horizontal
                spacing: shelf.onDesk ? 10 : 6
                clip: true
                model: shelf.items
                boundsBehavior: Flickable.StopAtBounds
                // Dragging a file must start a drag, not scroll the shelf.
                interactive: false
                WheelHandler {
                    onWheel: event => list.flick((event.angleDelta.y || event.angleDelta.x) * 8, 0)
                }
                delegate: Item {
                    id: chip
                    required property var modelData
                    objectName: "shelfItem"
                    width: Math.min(96, Math.max(64, list.height * 0.9))
                    height: list.height
                    // Workshop: the sheet is shaped like paper, in the middle of the felt.
                    readonly property real faceHeight: shelf.onDesk ? Math.min(height, width * 1.3) : height
                    readonly property real faceTop: (height - faceHeight) / 2
                    opacity: modelData.exists ? 1 : 0.5
                    rotation: shelf.onDesk ? shelf.tiltOf(modelData.id) : 0
                    HoverHandler { id: chipHover }
                    // Workshop: the sheet or folder it lies on.
                    Loader {
                        objectName: "shelfCard"
                        x: 3; y: chip.faceTop + 3
                        width: chip.width - 6; height: chip.faceHeight - 6
                        active: shelf.onDesk
                        source: shelf.onDesk ? Qt.resolvedUrl("workshop/FileCard.qml") : ""
                        onLoaded: item.folder = Qt.binding(() => !!chip.modelData.is_dir || chip.modelData.kind === "folder")
                    }
                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: shelf.onDesk ? 3 : 0
                        anchors.topMargin: shelf.onDesk ? chip.faceTop + 3 : 0
                        anchors.bottomMargin: shelf.onDesk ? chip.faceTop + 3 : 0
                        radius: shelf.theme.controlRadius
                        color: !(chipHover.hovered || dragger.active) ? "transparent"
                             : shelf.onDesk ? Qt.rgba(1, 0.92, 0.55, 0.25) : shelf.theme.innerFill
                    }
                    // The picture: a thumbnail for images, else the kind's icon.
                    Item {
                        id: picture
                        anchors.top: parent.top
                        anchors.topMargin: shelf.onDesk ? chip.faceTop + 16 : 4
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: Math.min(chip.width - (shelf.onDesk ? 24 : 12), chip.faceHeight - nameLabel.implicitHeight - (shelf.onDesk ? 30 : 10))
                        height: width
                        Image {
                            id: thumb
                            anchors.fill: parent
                            visible: status === Image.Ready
                            source: chip.modelData.kind === "image" && chip.modelData.exists ? chip.modelData.uri : ""
                            sourceSize: Qt.size(128, 128)
                            fillMode: Image.PreserveAspectFit
                            asynchronous: true
                        }
                        NoctaliaIcon {
                            anchors.centerIn: parent
                            visible: !thumb.visible
                            theme: shelf.theme
                            size: Math.max(18, parent.width * 0.6)
                            name: (shelf.kindIcons[chip.modelData.kind] || shelf.kindIcons.file)[0]
                            fallbackName: (shelf.kindIcons[chip.modelData.kind] || shelf.kindIcons.file)[1]
                            color: shelf.onDesk ? "#4a3d2a" : shelf.theme.text
                        }
                    }
                    Label {
                        id: nameLabel
                        objectName: "shelfName"
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: shelf.onDesk ? chip.faceTop + 8 : 2
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.margins: shelf.onDesk ? 7 : 2
                        horizontalAlignment: Text.AlignHCenter
                        text: chip.modelData.exists ? chip.modelData.name : "Missing: " + chip.modelData.name
                        elide: Text.ElideMiddle
                        color: shelf.ink
                        font.pointSize: Math.max(7, Qt.application.font.pointSize * shelf.theme.detailScale)
                    }
                    Label {
                        objectName: "shelfRemove"
                        anchors.top: parent.top
                        anchors.right: parent.right
                        anchors.margins: shelf.onDesk ? 5 : 2
                        anchors.topMargin: shelf.onDesk ? chip.faceTop + 16 : 2
                        text: "✕"
                        visible: chipHover.hovered && !dragger.active
                        color: removeArea.containsMouse ? shelf.theme.error : shelf.onDesk ? "#6f6556" : shelf.theme.mutedText
                        MouseArea {
                            id: removeArea
                            anchors.fill: parent
                            anchors.margins: -4
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: shelf.remove(chip.modelData)
                        }
                        Accessible.role: Accessible.Button
                        Accessible.name: "Take " + chip.modelData.name + " off the shelf"
                    }
                    ThemedToolTip {
                        theme: shelf.theme
                        visible: chipHover.hovered && !dragger.active
                        delay: 600
                        text: chip.modelData.path
                            + (chip.modelData.exists ? (chip.modelData.is_dir ? "\nFolder" : "\n" + shelf.size(chip.modelData.size))
                                                     : "\nNo longer there: it was moved, renamed or deleted.")
                            + "\nDrag it to where it should go."
                    }
                    Accessible.role: Accessible.Button
                    Accessible.name: chip.modelData.name + ", drag to move or copy it somewhere"

                    // Dragging out: a real drag carrying the file's address, as a file
                    // manager does. A picture of the chip follows the pointer.
                    DragHandler {
                        id: dragger
                        objectName: "shelfDragger"
                        target: null
                        enabled: chip.modelData.exists
                        onActiveChanged: if (active) chip.grabToImage(result => chip.Drag.imageSource = result.url)
                    }
                    Drag.active: dragger.active
                    Drag.dragType: Drag.Automatic
                    Drag.supportedActions: Qt.CopyAction | Qt.MoveAction | Qt.LinkAction
                    Drag.proposedAction: Qt.CopyAction
                    Drag.mimeData: ({ "text/uri-list": chip.modelData.uri + "\r\n", "text/plain": chip.modelData.path })
                    Drag.onDragStarted: shelf.dragOut(true, false)
                    Drag.onDragFinished: dropAction => {
                        const taken = dropAction !== Qt.IgnoreAction;
                        // Kept before anything changes: taking the file off the shelf
                        // removes this chip, and with it these names.
                        const owner = shelf, item = chip.modelData;
                        owner.dragOut(false, taken);
                        // Taken by a destination: off the shelf. The file itself is
                        // the destination's business now; Puck does nothing to it.
                        if (taken) owner.remove(item);
                    }
                }
            }
            Label {
                anchors.centerIn: parent
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                visible: list.count === 0 && !drop.containsDrag
                objectName: "shelfEmpty"
                text: "Leave a file here handy!"
                color: shelf.onDesk ? "#cfe0cf" : shelf.theme.mutedText
                maximumLineCount: 3
                elide: Text.ElideRight
            }
        }
        Label {
            objectName: "shelfProblem"
            Layout.fillWidth: true
            visible: text !== ""
            text: shelf.problem
            wrapMode: Text.Wrap
            color: shelf.theme.error
            maximumLineCount: 2
            elide: Text.ElideRight
        }
        PlacementEditor {
            visible: shelf.editing
            placement: shelf.placement
            onPlacementRequested: placement => shelf.placementRequested(placement)
            onRemoveRequested: shelf.removeRequested()
            onSourceRequested: shelf.sourceRequested()
        }
    }
    // No title. Its actions are small icons in the top-right corner
    //, shown while the tile is pointed at; they float, so nothing moves.
    Row {
        objectName: "shelfActions"
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.topMargin: -shelf.topPadding + 4
        anchors.rightMargin: -shelf.rightPadding + 4
        z: 5
        spacing: 2
        CornerButton {
            objectName: "shelfPaste"
            visible: shelf.copiedFiles.length > 0
            theme: shelf.theme
            shown: tileHover.hovered
            iconName: "clipboard"; fallbackIcon: "edit-paste"
            tip: "Shelve the copied files"
            onClicked: shelf.add(shelf.copiedFiles)
        }
        CornerButton {
            objectName: "shelfClear"
            visible: shelf.items.length > 0
            theme: shelf.theme
            shown: tileHover.hovered
            iconName: "trash"; fallbackIcon: "edit-clear-all"
            tip: "Take every file off the shelf"
            onClicked: shelf.send("shelf_clear", {})
        }
    }
}

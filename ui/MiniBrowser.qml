import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// The Mini browser tile. The page itself is Chromium's app window (no tabs,
// no toolbar), a separate window that Puck places exactly over this tile, like the
// terminal; while it is there PhaseShift paints nothing here and lets clicks through
// (Dashboard.qml: browserHole; shell.qml: the window's input mask).
//
// Puck's own URL bar is folded away, so only the page shows. It opens
// over the top of the page when Alt is held with the pointer on the page (reported
// by the helper Puck adds to every page, `status.bar_requests`, or seen by PhaseShift
// itself when it has the keyboard, `altHeld`). Once open it stays while the pointer
// is on it or an address is being typed, and folds when the pointer leaves. An empty
// page or one that could not load shows the bar by itself, so the address can always
// be changed.
Item {
    id: area
    required property var placement
    property bool editing: false
    // The page is showing over this tile (so the placeholder is not drawn).
    property bool docked: false
    // The service's browser status (Bridge.qml `browser`).
    property var status: ({ address: null, failed: false, pointer_on_page: false, bar_requests: 0 })
    // Why the page is not showing, in plain words.
    property string message: ""
    // The "Open the browser" button applies (the browser was closed).
    property bool canOpen: false
    // Alt held while PhaseShift has the keyboard (Dashboard.qml).
    property bool altHeld: false
    // PhaseShift feels the pointer, so it is not on the page (Dashboard.qml). The page's
    // own "pointer on me" report can be left behind when the pointer leaves it quickly;
    // this one cannot, so Alt elsewhere on PhaseShift never opens the bar.
    property bool pointerOnPhaseShift: false
    readonly property bool pointerOnPage: !!status && status.pointer_on_page === true && !pointerOnPhaseShift
    property Theme theme: Theme {}
    readonly property int barHeight: 40

    signal go(string address)
    signal back()
    signal forward()
    signal reload()
    signal openRequested()
    signal sourceRequested()
    signal removeRequested()
    signal placementRequested(var placement)

    // --- When the bar is open ------------------------------------------------------
    // Asked for by Alt; held while Alt is, then for a moment so the pointer can reach it.
    property bool asked: false
    readonly property bool needsBar: docked && !editing && (!status.address || status.failed === true)
    readonly property bool barOpen: docked && !editing
        && (asked || needsBar || barHover.hovered || field.activeFocus)
    // Whether the pointer is on the bar (reported to the host check).
    readonly property bool barHovered: barHover.hovered
    function openBar() {
        asked = true;
        foldTimer.restart();
    }
    Timer {
        id: foldTimer
        objectName: "browserFoldTimer"
        interval: 1500
        onTriggered: { if (area.altHeld && area.pointerOnPage) restart(); else area.asked = false; }
    }
    // Each Alt reported from the page counts up `bar_requests`; the first value seen
    // is only remembered.
    property real seenRequests: -1
    onStatusChanged: {
        const requests = Number(status.bar_requests || 0);
        if (seenRequests >= 0 && requests > seenRequests && !pointerOnPhaseShift) openBar();
        seenRequests = requests;
    }
    onAltHeldChanged: if (altHeld && docked && pointerOnPage) openBar()
    onBarOpenChanged: if (!barOpen) field.focus = false

    // --- Shown when the page is not there ------------------------------------------
    Tile {
        theme: area.theme
        objectName: "browserPlaceholder"
        anchors.fill: parent
        visible: !area.docked
        ColumnLayout {
            anchors.fill: parent
            Label {
                objectName: "browserMessage"
                Layout.fillWidth: true
                text: area.message
                wrapMode: Text.Wrap
                color: area.theme.mutedText
            }
            Button {
                objectName: "browserOpen"
                visible: area.canOpen && !area.editing
                text: "Open the browser"
                onClicked: area.openRequested()
            }
            Item { Layout.fillHeight: true }
            PlacementEditor {
                visible: area.editing
                placement: area.placement
                onPlacementRequested: placement => area.placementRequested(placement)
                onRemoveRequested: area.removeRequested()
                onSourceRequested: area.sourceRequested()
            }
        }
    }

    // --- Puck's URL bar, over the top of the page ---------------------------------
    Rectangle {
        id: bar
        objectName: "browserBar"
        visible: area.barOpen
        anchors { left: parent.left; right: parent.right; top: parent.top }
        height: area.barHeight
        color: area.theme.cardFill
        border.color: area.theme.outlineVariant
        border.width: area.theme.borderWidth
        radius: area.theme.controlRadius
        HoverHandler { id: barHover }
        RowLayout {
            anchors.fill: parent
            anchors.margins: 4
            spacing: 2
            ToolButton {
                objectName: "browserBack"
                text: "‹"
                Layout.preferredWidth: 28
                ThemedToolTip { theme: area.theme; visible: parent.hovered; delay: 600; text: "Back" }
                onClicked: area.back()
            }
            ToolButton {
                objectName: "browserForward"
                text: "›"
                Layout.preferredWidth: 28
                ThemedToolTip { theme: area.theme; visible: parent.hovered; delay: 600; text: "Forward" }
                onClicked: area.forward()
            }
            ToolButton {
                objectName: "browserReload"
                text: "⟳"
                Layout.preferredWidth: 28
                ThemedToolTip { theme: area.theme; visible: parent.hovered; delay: 600; text: "Reload" }
                onClicked: area.reload()
            }
            TextField {
                id: field
                objectName: "browserAddress"
                Layout.fillWidth: true
                Layout.minimumWidth: 40
                implicitWidth: 80
                placeholderText: "Address or search"
                // Shows the page's address unless an address is being typed.
                Binding on text {
                    value: area.status.address || ""
                    when: !field.activeFocus
                    restoreMode: Binding.RestoreNone
                }
                selectByMouse: true
                onActiveFocusChanged: if (activeFocus) selectAll()
                onAccepted: {
                    const typed = text.trim();
                    if (typed === "") return;
                    area.go(typed);
                    area.asked = false;
                    focus = false;
                }
            }
        }
    }
}

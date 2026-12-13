import QtQuick
import Quickshell
import Quickshell.Io

// Client of the long-running Puck service over its private Unix socket.
// The service keeps running when this interface hides, closes or crashes;
// the bridge reconnects on its own. No shell evaluation, no network.
Scope {
    id: bridge
    property bool ready: false          // connected and first snapshot received
    property bool busy: false           // a layout change is waiting for its reply
    property string error: "Connecting to the Puck service…"
    property var dashboard: ({ revision: 0, modules: [] })
    property var notes: []              // the whole notes collection, most recently used first
    property var pinnedNotes: []        // pinned notes, in the order they were pinned
    // Which note each note card shows (protocol 9): {card place number: note}.
    property var cards: ({})
    // Parked windows and the summoning workspace, from the service's desktop adapter
    // (protocol 3+). Shown by ParkedWindows.qml; real previews are a later piece.
    property var desktop: ({ connected: false, dashboard_visible: false, parked: [], origin: null })
    // The clipboard history (protocol 7+): on/off, saving, problem, items newest first.
    // Shown by ClipboardHistory.qml.
    readonly property var clipboardOff: ({ enabled: false, running: false, saving: false, problem: "", items: [] })
    property var clipboard: clipboardOff
    // The Mini browser (protocol 13): running, address, title, failed,
    // pointer_on_page, bar_requests (counts Alt held over the page), problem.
    // Shown by MiniBrowser.qml.
    readonly property var browserOff: ({ enabled: false, running: false, address: null, title: "",
                                         failed: false, pointer_on_page: false, bar_requests: 0, problem: "" })
    property var browser: browserOff
    // The To-do list (protocol 14): {items: [{index, text, done}], problem?}.
    property var todo: ({ items: [] })
    // The file shelf: {items: [{id, name, path, uri, exists, is_dir, size, kind}]}.
    property var shelf: ({ items: [] })
    // Recent desktop notifications: {enabled, running, problem, items}.
    readonly property var notificationsOff: ({ enabled: false, running: false, problem: "", items: [] })
    property var notifications: notificationsOff
    // The Calendar: {enabled, calendars: [{name, site}], events, fetching, updated, problem}.
    readonly property var calendarOff: ({ enabled: false, calendars: [], events: [], fetching: false,
                                          updated: null, problem: "" })
    property var calendar: calendarOff
    // What the configured desktop adapter can do (snapshot.capabilities).
    property var capabilities: ({ backend: "none", retrieve: false })
    property var callbacks: ({})
    property int serial: 0
    readonly property string socketPath: Quickshell.env("PUCK_SOCKET")
        || (Quickshell.env("XDG_RUNTIME_DIR") + "/puck/puck.sock")

    function request(method, parameters, callback) {
        // Read the socket itself: `linked` may not have caught up inside its handler.
        if (socket === null || !socket.connected) {
            callback({ ok: false, error: "Puck service unavailable; your draft is kept" });
            return;
        }
        const id = ++serial;
        callbacks[id] = callback;
        socket.write(JSON.stringify(Object.assign({ id: id, method: method }, parameters)) + "\n");
        socket.flush();
    }
    // Layout changes carry the last revision this interface saw.
    // `done` (optional) gets whether the change was accepted.
    function change(method, parameters, done) {
        if (busy) { if (done) done(false); return; }
        busy = true;
        request(method, Object.assign({ revision: dashboard.revision }, parameters), function(reply) {
            if (reply.ok) { dashboard = reply.result; error = ""; }
            else error = reply.error;
            busy = false;
            if (done) done(reply.ok);
        });
    }
    // `done` (optional) runs once the new list is in.
    function refreshNotes(done) {
        request("list_notes", {}, function(reply) {
            if (reply.ok) {
                bridge.pinnedNotes = reply.result.pinned || [];
                bridge.cards = reply.result.cards || {};
                bridge.notes = reply.result.notes;
            }
            if (done) done(reply.ok);
        });
    }
    function failPending(message) {
        const pending = callbacks;
        callbacks = ({});
        for (const key in pending) pending[key]({ ok: false, error: message });
    }
    onDashboardChanged: refreshNotes()

    // The connection. Quickshell 0.2.1's Socket cannot retry: after one failed attempt
    // it keeps the dead connection and ignores later requests to connect (see its
    // src/io/socket.cpp, revision dacfa9de). So each attempt uses a fresh Socket,
    // made from this component and thrown away when it fails or drops. Found by
    // ui/tests/host_check.py, which restarts the service under a running window.
    property var socket: null
    readonly property bool linked: socket !== null && socket.connected
    function connectNow() {
        if (socket !== null) socket.destroy();
        socket = socketFactory.createObject(bridge, { path: bridge.socketPath });
        // Only now: a local connection can complete inside this call, and its
        // handler ignores sockets that are not yet `bridge.socket`.
        socket.connected = true;
    }
    Component.onCompleted: connectNow()

    Component {
        id: socketFactory
        Socket {
            id: link
            onConnectionStateChanged: {
                if (link !== bridge.socket) return;   // an abandoned attempt
                if (connected) {
                    bridge.request("snapshot", {}, function(reply) {
                        bridge.ready = reply.ok;
                        if (reply.ok) {
                            bridge.dashboard = reply.result.dashboard;
                            bridge.desktop = reply.result.desktop;
                            bridge.capabilities = reply.result.capabilities;
                            bridge.clipboard = reply.result.clipboard || bridge.clipboardOff;
                            bridge.browser = reply.result.browser || bridge.browserOff;
                            bridge.todo = reply.result.todo || { items: [] };
                            bridge.shelf = reply.result.shelf || { items: [] };
                            bridge.notifications = reply.result.notifications || bridge.notificationsOff;
                            bridge.calendar = reply.result.calendar || bridge.calendarOff;
                            bridge.error = "";
                        }
                        else bridge.error = reply.error;
                    });
                } else {
                    bridge.ready = false;
                    bridge.busy = false;
                    // Not knowing is not the same as nothing parked: drop the stale list.
                    bridge.desktop = { connected: false, dashboard_visible: false, parked: [], origin: null };
                    bridge.clipboard = bridge.clipboardOff;
                    bridge.browser = bridge.browserOff;
                    bridge.notifications = bridge.notificationsOff;
                    bridge.calendar = bridge.calendarOff;
                    bridge.error = "Puck service disconnected; reconnecting. Unsaved drafts are kept here.";
                    bridge.failPending(bridge.error);
                }
            }
            parser: SplitParser {
                onRead: data => {
                    try {
                        const message = JSON.parse(data);
                        if (message.event !== undefined) {
                            if (message.event === "dashboard") {
                                // Another client (e.g. puckctl) changed the layout.
                                if (message.dashboard.revision >= bridge.dashboard.revision)
                                    bridge.dashboard = message.dashboard;
                            } else if (message.event === "desktop") {
                                bridge.desktop = message.desktop;
                            } else if (message.event === "clipboard") {
                                bridge.clipboard = message.clipboard;
                            } else if (message.event === "browser") {
                                bridge.browser = message.browser;
                            } else if (message.event === "todo") {
                                bridge.todo = message.todo;
                            } else if (message.event === "shelf") {
                                bridge.shelf = message.shelf;
                            } else if (message.event === "notifications") {
                                bridge.notifications = message.notifications;
                            } else if (message.event === "calendar") {
                                bridge.calendar = message.calendar;
                            }
                            return; // events are never replies; unknown ones are ignored
                        }
                        const callback = bridge.callbacks[message.id];
                        delete bridge.callbacks[message.id];
                        if (callback) callback(message);
                        else bridge.error = message.error || "Unexpected service response";
                    } catch (failure) { bridge.error = "Invalid service response: " + failure; }
                }
            }
        }
    }
    // Keep trying while the service is not reachable (not started yet or restarting).
    Timer {
        interval: 1000
        repeat: true
        running: !bridge.linked
        onTriggered: bridge.connectNow()
    }
}

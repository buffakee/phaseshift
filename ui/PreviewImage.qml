import QtQuick

// A real image of a parked window, refreshed without flicker: each new image
// loads behind the one on screen and replaces it only once it is ready, so a tile
// never goes blank while the service refreshes it (about once a second while Puck
// is showing). `preview` is the service's {path, width, height, serial}, or null.
Item {
    id: shot
    property var preview: null
    readonly property bool ready: front.status === Image.Ready
    readonly property string url: preview && preview.path
        ? "file://" + preview.path + "?" + preview.serial : ""

    property Image front: one
    property Image back: two

    onUrlChanged: {
        if (url === "") { one.source = ""; two.source = ""; return; }
        if (front.source == "") front.source = url;   // first image: show it directly
        else back.source = url;
    }
    function swapIfReady(image) {
        if (image !== back || image.status !== Image.Ready) return;
        const old = front;
        front = back;
        back = old;
        back.source = "";
    }

    Image {
        id: one
        objectName: "previewImage"
        anchors.fill: parent
        visible: shot.front === one
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        cache: false
        smooth: true
        mipmap: true
        onStatusChanged: shot.swapIfReady(one)
    }
    Image {
        id: two
        objectName: "previewImage"
        anchors.fill: parent
        visible: shot.front === two
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        cache: false
        smooth: true
        mipmap: true
        onStatusChanged: shot.swapIfReady(two)
    }
}

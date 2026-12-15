import QtQuick
import QtQuick.Shapes

// A to-do's box on the scratch pad, drawn in ballpoint: a slightly wobbly square,
// and when the item is done, a quick tick in blue ink that thickens where the pen
// turns and runs out past the box, as a hand-made tick does. `seed` (from the item's
// text) makes each box and tick a little different, and the same every time it is drawn.
// Loaded by file only while the Workshop theme is chosen.
Item {
    id: mark
    property bool done: false
    property int seed: 0
    property bool hovered: false
    readonly property color ink: "#22306e"
    readonly property color tickInk: "#1c3aa0"

    // A steady "random" number from -1 to 1 for the n-th wobble.
    function jitter(n) {
        const v = Math.sin((seed + 1) * 12.9898 + n * 78.233) * 43758.5453;
        return (v - Math.floor(v)) * 2 - 1;
    }
    readonly property real w: width
    readonly property real h: height

    // The box: four strokes whose corners do not quite meet.
    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        opacity: mark.hovered ? 1 : 0.85
        ShapePath {
            strokeColor: mark.ink
            strokeWidth: 1.3
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            startX: 1 + mark.jitter(1) * 0.8; startY: 1.5 + mark.jitter(2) * 0.8
            PathQuad { x: mark.w - 1 + mark.jitter(3); y: 1 + mark.jitter(4) * 0.8
                       controlX: mark.w / 2; controlY: 1 + mark.jitter(5) * 1.2 }
            PathQuad { x: mark.w - 1.5 + mark.jitter(6) * 0.8; y: mark.h - 1 + mark.jitter(7)
                       controlX: mark.w - 1 + mark.jitter(8) * 1.2; controlY: mark.h / 2 }
            PathQuad { x: 1.5 + mark.jitter(9) * 0.8; y: mark.h - 1.5 + mark.jitter(10) * 0.8
                       controlX: mark.w / 2; controlY: mark.h - 1 + mark.jitter(11) * 1.2 }
            PathQuad { x: 1 + mark.jitter(12) * 0.6; y: 3 + mark.jitter(13)
                       controlX: 1 + mark.jitter(14) * 1.2; controlY: mark.h / 2 }
        }
    }

    // The tick: an outline around a pen stroke whose width changes along it.
    readonly property var tickOutline: {
        const W = w, H = h;
        // Down-stroke from upper left to the turn, then a long flick up and out.
        const p0 = { x: W * (0.12 + jitter(20) * 0.04), y: H * (0.48 + jitter(21) * 0.05) };
        const p1 = { x: W * (0.40 + jitter(22) * 0.04), y: H * (0.86 + jitter(23) * 0.03) };
        const p2 = { x: W * (1.22 + jitter(24) * 0.06), y: H * (-0.28 + jitter(25) * 0.06) };
        const c2 = { x: W * (0.68 + jitter(26) * 0.05), y: H * (0.30 + jitter(27) * 0.05) };
        const pts = [];
        const N = 6, M = 14;
        for (let i = 0; i <= N; ++i) {          // the short down-stroke, straight
            const t = i / N;
            pts.push({ x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t, w: 1.2 + 2.0 * t });
        }
        for (let i = 1; i <= M; ++i) {          // the flick, a gentle curve, thinning out
            const t = i / M, u = 1 - t;
            pts.push({ x: u * u * p1.x + 2 * u * t * c2.x + t * t * p2.x,
                       y: u * u * p1.y + 2 * u * t * c2.y + t * t * p2.y,
                       w: 3.2 * (1 - t) + 0.6 * t });
        }
        const left = [], right = [];
        for (let i = 0; i < pts.length; ++i) {
            const a = pts[Math.max(0, i - 1)], b = pts[Math.min(pts.length - 1, i + 1)];
            let dx = b.x - a.x, dy = b.y - a.y;
            const len = Math.hypot(dx, dy) || 1;
            dx /= len; dy /= len;
            const half = pts[i].w / 2;
            left.push(Qt.point(pts[i].x - dy * half, pts[i].y + dx * half));
            right.unshift(Qt.point(pts[i].x + dy * half, pts[i].y - dx * half));
        }
        return left.concat(right);
    }
    Shape {
        objectName: "penTick"
        visible: mark.done
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        ShapePath {
            strokeColor: Qt.alpha(mark.tickInk, 0.5)
            strokeWidth: 0.6
            fillColor: mark.tickInk
            PathPolyline { path: mark.tickOutline }
        }
    }
}

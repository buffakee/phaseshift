.pragma library
// Sizes the Workshop theme's objects share with the modules drawn on them, so a
// module's text lands on the object's paper or screen. In pixels.

// The clipboard (ClipboardBoard.qml): the board's edge around the paper, where the
// paper starts (the clip overlaps its top) and where the writing may start below the clip.
var clipboard = { edge: 12, paperTop: 34, clipBottom: 58 };

// The desk calendar (DeskCalendar.qml): the red band across the top where the month
// is printed, and the share of the page's width the big day number takes on the left.
var calendar = { band: 30, dayShare: 0.34 };

// The in-tray (InTray.qml): the wooden wall around the floor, and the height of
// the front lip with its brass "IN" label, which the letters stay above.
var inTray = { wall: 10, lip: 30 };

// The file tray (FileTray.qml): the walnut rim round the felt, where the files lie.
var fileTray = { rim: 14 };

// The terminal's CRT monitor (CrtMonitor.qml): the case round the screen. The
// docked terminal is placed on the screen inside it, never under the case.
var crt = { side: 26, top: 22, bottom: 50 };
// The screen's dark rim inside the case, drawn round the terminal, never over it.
crt.rim = 7;
function crtScreen(width, height) {
    return { x: crt.side, y: crt.top, width: Math.max(0, width - 2 * crt.side),
             height: Math.max(0, height - crt.top - crt.bottom) };
}

// The scratch pad (ScratchPad.qml): the gummed strip across the top, and the red
// margin line (from the tile's left edge). The boxes are drawn in the margin, the
// writing starts after the line.
var scratchPad = { gum: 11, margin: 24 };

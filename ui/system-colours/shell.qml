import QtQuick
import Quickshell

// Reads the desktop's own application colours for Puck's "System" theme and
// prints them as one line, then waits to be stopped. Puck runs it as a separate
// Quickshell process (ui/shell.qml, `systemColours`) with Qt's GTK platform theme, so
// it sees the colours the desktop's GTK apps use; Puck's own window keeps its
// settings. Qt's system palette is the supported way to read these colours.
//
// Output: `PUCK-SYSTEM-COLOURS {"window": "#rrggbb", ...}`, every colour opaque.
ShellRoot {
    SystemPalette { id: palette; colorGroup: SystemPalette.Active }

    // A colour as #rrggbb; a see-through one is first laid over the window colour.
    function opaque(c) {
        const w = palette.window;
        const a = c.a;
        const part = v => ("0" + Math.round(Math.max(0, Math.min(1, v)) * 255).toString(16)).slice(-2);
        return "#" + part(c.r * a + w.r * (1 - a)) + part(c.g * a + w.g * (1 - a)) + part(c.b * a + w.b * (1 - a));
    }

    Component.onCompleted: {
        const out = {};
        for (const role of ["window", "windowText", "base", "alternateBase", "text", "button", "buttonText",
                            "highlight", "highlightedText", "mid", "placeholderText"])
            out[role] = opaque(palette[role]);
        console.info("PUCK-SYSTEM-COLOURS " + JSON.stringify(out));
    }
}

.pragma library
// Where each parked window's tile goes inside the parked-windows area.
//
// Every tile keeps its window's proportions (width ÷ height). Tiles sit in rows of
// equal height, each row centred, and the whole block centred in the area. The
// row height is the largest that fits every tile into the area, capped so a
// single window does not fill the whole area. If even the smallest readable size
// does not fit, rows keep that size and the area scrolls (contentHeight says how
// far). No uniform grid: a tall window gets a tall, narrow tile.
//
// windows: [{width, height}] in logical pixels (other fields ignored)
// returns: {rects: [{x, y, width, height}] in the same order, contentHeight}

var MIN_ROW = 56;       // smallest row height that still shows a readable label
var MAX_ASPECT = 4;     // extremely wide or tall windows are clamped to this ratio

function aspectOf(window) {
    var w = Number(window.width), h = Number(window.height);
    if (!(w > 0) || !(h > 0)) return 1;      // unknown size: square tile
    return Math.min(MAX_ASPECT, Math.max(1 / MAX_ASPECT, w / h));
}

// Split into rows at height h; null if a single tile is wider than the area.
function rowsAt(aspects, h, width, spacing) {
    var rows = [], row = [], used = 0;
    for (var i = 0; i < aspects.length; ++i) {
        var w = aspects[i] * h;
        if (w > width) return null;
        var needed = row.length ? used + spacing + w : w;
        if (needed > width && row.length) {
            rows.push(row);
            row = [i];
            used = w;
        } else {
            row.push(i);
            used = needed;
        }
    }
    if (row.length) rows.push(row);
    return rows;
}

function blockHeight(rows, h, spacing) {
    return rows.length * h + Math.max(0, rows.length - 1) * spacing;
}

function arrange(windows, width, height, spacing, maxRow) {
    var count = windows ? windows.length : 0;
    if (!count || width <= 0 || height <= 0) return { rects: [], contentHeight: 0 };
    var aspects = [];
    for (var i = 0; i < count; ++i) aspects.push(aspectOf(windows[i]));
    var top = Math.max(MIN_ROW, Math.min(maxRow || height, height));

    // Largest row height that fits, found by halving the interval.
    var fits = function(h) {
        var rows = rowsAt(aspects, h, width, spacing);
        return rows !== null && blockHeight(rows, h, spacing) <= height;
    };
    var h;
    if (fits(top)) h = top;
    else if (!fits(MIN_ROW)) h = MIN_ROW;
    else {
        var low = MIN_ROW, high = top;
        for (var step = 0; step < 24; ++step) {
            var middle = (low + high) / 2;
            if (fits(middle)) low = middle; else high = middle;
        }
        h = Math.floor(low);
    }
    var rows = rowsAt(aspects, h, width, spacing);
    if (rows === null) {
        // Narrower than one tile at the minimum height: one tile per row, scaled to fit.
        rows = [];
        for (var k = 0; k < count; ++k) rows.push([k]);
    }

    var rects = new Array(count);
    var total = blockHeight(rows, h, spacing);
    var y = Math.max(0, (height - total) / 2);
    for (var r = 0; r < rows.length; ++r) {
        var rowWidth = 0;
        for (var j = 0; j < rows[r].length; ++j)
            rowWidth += Math.min(width, aspects[rows[r][j]] * h) + (j ? spacing : 0);
        var x = Math.max(0, (width - rowWidth) / 2);
        for (var n = 0; n < rows[r].length; ++n) {
            var index = rows[r][n];
            var w = Math.min(width, aspects[index] * h);
            rects[index] = { x: Math.round(x), y: Math.round(y), width: Math.round(w), height: Math.round(h) };
            x += w + spacing;
        }
        y += h + spacing;
    }
    return { rects: rects, contentHeight: Math.max(height, Math.ceil(total)) };
}

.pragma library
// The geometry of the user's own PhaseShift layout: turning saved places into
// pixels for any screen, and what moving, swapping and resizing a tile does to the
// others. Plain sums on rectangles; nothing here draws or saves. Used by Dashboard.qml
// (to lay PhaseShift out) and ArrangePage.qml (to edit it).
//
// A tile here is {id, kind, x, y, width, height} in PhaseShift's pixels. Its *cell* is
// the tile plus the gap to its right and below, so neighbours share exactly one line,
// and the screen in cells is one gap wider and taller than the screen itself.

var widgetKinds = ["clock", "focus_timer", "now_playing", "notifications", "calendar"];
// The smallest sizes the service accepts (crates/puck-core/src/layout.rs). Only a screen
// too small for the sizes below goes down to these.
function minSize(kind) {
    return widgetKinds.indexOf(kind) >= 0 ? { width: 80, height: 32 } : { width: 120, height: 100 };
}
// The smallest size at which each tile still does its job (like a widget on
// Android, which can only be made so small). Found by drawing every tile with contents
//: all nine toggles, readable gauges, every calculator key, a whole
// clipboard row, the timer's and the player's buttons. ui/tests/tst_smallest_sizes.qml
// checks them; change a tile's contents and its size here may need to change too.
var smallest = {
    recent_note: [130, 100], note: [130, 100], clipboard: [150, 150], system_toggles: [120, 120],
    system_monitor: [120, 160], calculator: [160, 220], todo: [160, 150], file_shelf: [140, 100],
    parked_windows: [240, 160], terminal: [190, 160], mini_browser: [190, 240],
    focus_timer: [145, 110], now_playing: [160, 110], calendar: [170, 110], notifications: [150, 110],
    clock: [100, 40]
};
function usableSize(kind, count) {
    if (kind === "notes") {
        // A Notes tile: its stickies at a note card's smallest size, in one row
        // up to three, else in two rows.
        const n = Math.max(1, count || 1), rows = n <= 3 ? 1 : 2, columns = Math.ceil(n / rows);
        return { width: columns * smallest.note[0] + (columns - 1) * stickyGap,
                 height: rows * smallest.note[1] + (rows - 1) * stickyGap };
    }
    const s = smallest[kind];
    return s ? { width: s[0], height: s[1] } : minSize(kind);
}
// The room between two stickies of a Notes tile: the same as between tiles.
var stickyGap = 6;
// How a Notes tile of this size lays out its stickies: the number of columns
// that gives each sticky the most room, cards a little wider than tall.
function stickyGrid(count, width, height, gap) {
    const n = Math.max(1, count);
    let best = null;
    for (let columns = 1; columns <= n; ++columns) {
        const rows = Math.ceil(n / columns);
        const w = (width - (columns - 1) * gap) / columns, h = (height - (rows - 1) * gap) / rows;
        const score = Math.min(w / 1.3, h);
        if (!best || score > best.score + 0.5) best = { columns: columns, rows: rows, width: w, height: h, score: score };
    }
    return best;
}
// The limit while editing: the usable size, or the tile's present size where a small
// screen already has it smaller (so it can be made bigger, but not smaller still).
function leastOf(t) { return t.least || usableSize(t.kind, t.count); }
function withLimits(tiles) {
    return tiles.map(t => {
        const usable = usableSize(t.kind, t.count);
        return Object.assign({}, t, { least: { width: Math.min(usable.width, t.width), height: Math.min(usable.height, t.height) } });
    });
}

// --- Saved places ------------------------------------------------------------------
var fine = 1000000;                       // places are kept to a millionth of the screen
function toPlace(t, W, H, gap) {
    function part(value, size) { return Math.min(1, Math.max(0, Math.round(value / size * fine) / fine)); }
    return { left: part(t.x, W + gap), top: part(t.y, H + gap),
             right: part(t.x + t.width + gap, W + gap), bottom: part(t.y + t.height + gap, H + gap) };
}

// One direction of `fit`. `spans` are [from, to, smallest] with from/to as parts of the
// screen. Returns pixel positions by line, or null when the screen is too small. Every
// line goes to its share of the screen, then is pushed just far enough (first to the
// right, then back to the left) for each tile to have its smallest size. The lines
// keep their order, so tiles that did not overlap still do not.
function positions(spans, size) {
    const key = v => Math.round(v * fine);
    const lines = Array.from(new Set(spans.reduce((all, s) => all.concat([key(s[0]), key(s[1])]), [])))
        .sort((a, b) => a - b);
    const at = {}, most = {};
    lines.forEach((line, i) => {
        at[line] = Math.max(Math.round(line / fine * size), i > 0 ? at[lines[i - 1]] : 0);
        for (const s of spans) if (key(s[1]) === line) at[line] = Math.max(at[line], at[key(s[0])] + s[2]);
    });
    for (let i = lines.length - 1; i >= 0; --i) {
        const line = lines[i];
        most[line] = i + 1 < lines.length ? most[lines[i + 1]] : size;
        for (const s of spans) if (key(s[0]) === line) most[line] = Math.min(most[line], most[key(s[1])] - s[2]);
        if (most[line] < 0) return null;
        at[line] = Math.min(at[line], most[line]);
    }
    return v => at[key(v)];
}

// Modules with a saved place ({id, kind, settings: {place}}) → [{module, placement}]
// on a W×H screen: each at least its usable size, else (a small screen) at least what the
// service accepts; null when not even that fits.
function fit(modules, W, H, gap) {
    return fitWith(modules, W, H, gap, usableSize) || fitWith(modules, W, H, gap, minSize);
}
function fitWith(modules, W, H, gap, sizeOf) {
    const x = positions(modules.map(m => [m.settings.place.left, m.settings.place.right,
                                          sizeOf(m.kind).width + gap]), W + gap);
    const y = positions(modules.map(m => [m.settings.place.top, m.settings.place.bottom,
                                          sizeOf(m.kind).height + gap]), H + gap);
    if (x === null || y === null) return null;
    return modules.map(m => {
        const p = m.settings.place;
        return { module: m.id, placement: { x: x(p.left), y: y(p.top), width: x(p.right) - x(p.left) - gap,
                                            height: y(p.bottom) - y(p.top) - gap } };
    });
}

// --- Editing -------------------------------------------------------------------------
function copy(tiles) { return tiles.map(t => Object.assign({}, t)); }
function find(tiles, id) { return tiles.find(t => t.id === id) || null; }
function tooClose(a, b, gap) {
    return a.x < b.x + b.width + gap && b.x < a.x + a.width + gap
        && a.y < b.y + b.height + gap && b.y < a.y + a.height + gap;
}
// Every tile on the screen, at least its smallest size, a gap away from the others.
function valid(tiles, W, H, gap) {
    return tiles.every((t, i) => {
        const least = leastOf(t);
        return t.x >= 0 && t.y >= 0 && t.x + t.width <= W && t.y + t.height <= H
            && t.width >= least.width && t.height >= least.height
            && tiles.slice(0, i).every(o => !tooClose(t, o, gap));
    });
}
// The same tiles with their lines made exact: rounding in Puck's own layout leaves some
// neighbours a pixel nearer or further than the gap. Lines at most 2 pixels apart
// become one. Null when the screen is too small for the tiles.
function tidy(tiles, W, H, gap) {
    function merged(values, size) {
        const to = {};
        let group = null;
        for (const v of Array.from(new Set(values.concat([0, size]))).sort((a, b) => a - b)) {
            if (group === null || v - group > 2) group = v;
            to[v] = size - group <= 2 ? size : group;
        }
        return to;
    }
    const xs = merged(tiles.reduce((all, t) => all.concat([t.x, t.x + t.width + gap]), []), W + gap);
    const ys = merged(tiles.reduce((all, t) => all.concat([t.y, t.y + t.height + gap]), []), H + gap);
    const placed = tiles.map(t => {
        const x = xs[t.x], y = ys[t.y];
        return { id: t.id, kind: t.kind, settings: { place: toPlace({ x: x, y: y,
            width: xs[t.x + t.width + gap] - gap - x, height: ys[t.y + t.height + gap] - gap - y }, W, H, gap) } };
    });
    const at = fit(placed, W, H, gap);
    return at && at.map((p, i) => Object.assign({ id: tiles[i].id, kind: tiles[i].kind },
                                                     tiles[i].count ? { count: tiles[i].count } : {}, p.placement));
}
function nearest(value, candidates, distance) {
    return candidates.reduce((best, c) => Math.abs(c - value) <= distance
        && (best === null || Math.abs(c - value) < Math.abs(best - value)) ? c : best, null);
}

// Tile `id` dragged to x, y, with the pointer at px, py. Returns
// {tiles, what: "moved" | "swapped", other, pushed, shrunk} or null when it cannot go
// there. A free spot takes it (snapping to the tiles around it); a free spot smaller
// than the tile makes it smaller (`shrunk`), down to its smallest usable size.
// Dropped on another tile, the two change places and sizes. If one is then too small to
// be useful, the tiles around it make room (`pushed`), as long as none of them gets too
// small itself.
function drop(tiles, id, x, y, px, py, W, H, gap, snap) {
    const next = copy(tiles), t = find(next, id), others = next.filter(o => o.id !== id);
    const under = others.find(o => px >= o.x && px < o.x + o.width && py >= o.y && py < o.y + o.height);
    if (under) {
        for (const side of ["x", "y", "width", "height"]) { const was = t[side]; t[side] = under[side]; under[side] = was; }
        if (valid(next, W, H, gap)) return { tiles: next, what: "swapped", other: under.id, pushed: false, shrunk: false };
        const roomy = fitWith(next.map(o => ({ id: o.id, kind: o.kind, settings: { place: toPlace(o, W, H, gap) } })),
                              W, H, gap, usableSize);
        return roomy && { tiles: roomy.map((p, i) => Object.assign({}, next[i], p.placement)),
                          what: "swapped", other: under.id, pushed: true, shrunk: false };
    }
    const along = (value, length, size, start, extent) => {
        const spots = others.reduce((all, o) => all.concat([o[start], o[start] + o[extent] + gap,
            o[start] - gap - length, o[start] + o[extent] - length]), [0, size - length]);
        const to = nearest(value, spots, snap);
        return Math.round(Math.min(size - length, Math.max(0, to === null ? value : to)));
    };
    t.x = along(x, t.width, W, "x", "width");
    t.y = along(y, t.height, H, "y", "height");
    if (valid(next, W, H, gap)) return { tiles: next, what: "moved", other: "", pushed: false, shrunk: false };
    // In the way: the tile is cut back, one side at a time, from each tile it would touch,
    // on the side of the pointer that loses the least, so the pointer stays inside it.
    const r = { left: t.x, top: t.y, right: t.x + t.width, bottom: t.y + t.height };
    for (let rounds = 0; rounds < others.length + 1; ++rounds) {
        const o = others.find(o => tooClose({ x: r.left, y: r.top, width: r.right - r.left, height: r.bottom - r.top }, o, gap));
        if (!o) break;
        const cuts = [];
        if (o.x > px) cuts.push(["right", o.x - gap]);
        if (o.x + o.width <= px) cuts.push(["left", o.x + o.width + gap]);
        if (o.y > py) cuts.push(["bottom", o.y - gap]);
        if (o.y + o.height <= py) cuts.push(["top", o.y + o.height + gap]);
        const lost = c => {
            const n = Object.assign({}, r, { [c[0]]: c[1] });
            return (r.right - r.left) * (r.bottom - r.top) - Math.max(0, n.right - n.left) * Math.max(0, n.bottom - n.top);
        };
        if (cuts.length === 0) return null;
        const best = cuts.reduce((a, b) => lost(b) < lost(a) ? b : a);
        r[best[0]] = best[1];
    }
    Object.assign(t, { x: Math.round(r.left), y: Math.round(r.top), width: Math.round(r.right - r.left),
                       height: Math.round(r.bottom - r.top) });
    return valid(next, W, H, gap) ? { tiles: next, what: "moved", other: "", pushed: false, shrunk: true } : null;
}

// One side ("left", "right", "top", "bottom") of tile `id` dragged by `delta`. Only that
// tile changes: made smaller it leaves empty space; made bigger it stops at the
// next tile or the screen's edge. Its edge snaps to the other tiles' edges. With
// `together` (Shift held), the tiles sharing that line, next to it or across it, follow
// instead, so no hole opens. Goes as far as it can. Returns {tiles, limit}: `limit` is
// the tile that stopped it by being at its smallest, or "".
function resize(tiles, id, side, delta, W, H, gap, snap, together) {
    return together ? resizeTogether(tiles, id, side, delta, W, H, gap, snap)
                    : resizeAlone(tiles, id, side, delta, W, H, gap, snap);
}
function resizeAlone(tiles, id, side, delta, W, H, gap, snap) {
    const across = side === "left" || side === "right";
    const start = across ? "x" : "y", extent = across ? "width" : "height";
    const beside = across ? "y" : "x", besideExtent = across ? "height" : "width";
    const size = across ? W : H;
    const t = find(tiles, id);
    if (!t || delta === 0) return { tiles: tiles, limit: "" };
    const least = leastOf(t)[extent];
    // The tiles in the way: level with it (a gap counts), on the side being moved.
    const level = tiles.filter(o => o.id !== id && o[beside] < t[beside] + t[besideExtent] + gap
                                    && t[beside] < o[beside] + o[besideExtent] + gap);
    const edges = tiles.filter(o => o.id !== id).reduce((all, o) => all.concat([o[start], o[start] + o[extent]]), [0, size]);
    const n = copy(tiles), m = find(n, id);
    if (side === "right" || side === "bottom") {
        const edge = t[start] + t[extent];
        const most = level.filter(o => o[start] >= edge).reduce((a, o) => Math.min(a, o[start] - gap), size);
        const fewest = t[start] + least;
        const snapped = nearest(edge + delta, edges.concat(level.map(o => o[start] - gap)), snap);
        const to = Math.round(Math.min(most, Math.max(fewest, snapped === null ? edge + delta : snapped)));
        m[extent] = to - t[start];
        return { tiles: n, limit: edge + delta < fewest ? id : "" };
    }
    const edge = t[start], end = t[start] + t[extent];
    const most = end - least;
    const fewest = level.filter(o => o[start] + o[extent] <= edge).reduce((a, o) => Math.max(a, o[start] + o[extent] + gap), 0);
    const snapped = nearest(edge + delta, edges.concat(level.map(o => o[start] + o[extent] + gap)), snap);
    const to = Math.round(Math.max(fewest, Math.min(most, snapped === null ? edge + delta : snapped)));
    m[start] = to;
    m[extent] = end - to;
    return { tiles: n, limit: edge + delta > most ? id : "" };
}
function resizeTogether(tiles, id, side, delta, W, H, gap, snap) {
    const across = side === "left" || side === "right";
    const start = across ? "x" : "y", extent = across ? "width" : "height";
    const beside = across ? "y" : "x", besideExtent = across ? "height" : "width";
    const size = across ? W : H;
    const t = find(tiles, id);
    if (!t || delta === 0) return { tiles: tiles, limit: "" };
    const first = o => o[start], last = o => o[start] + o[extent] + gap;      // the cell's two lines
    const atEnd = side === "right" || side === "bottom";
    const line = atEnd ? last(t) : first(t);
    // The tiles ending at the line, and those starting there, linked through touching.
    const ending = {}, starting = {};
    (atEnd ? ending : starting)[id] = true;
    const touching = (a, b) => a[beside] < b[beside] + b[besideExtent] + gap && b[beside] < a[beside] + a[besideExtent] + gap;
    for (let grew = true; grew;) {
        grew = false;
        for (const o of tiles) {
            if (!ending[o.id] && Math.abs(last(o) - line) <= 1
                && tiles.some(s => starting[s.id] && touching(o, s))) ending[o.id] = grew = true;
            if (!starting[o.id] && Math.abs(first(o) - line) <= 1
                && tiles.some(e => ending[e.id] && touching(o, e))) starting[o.id] = grew = true;
        }
    }
    const lined = tiles.filter(o => !ending[o.id] && !starting[o.id])
        .reduce((all, o) => all.concat([first(o), last(o)]), [0, size + gap]);
    const snapped = nearest(line + delta, lined, snap);
    const to = Math.round(snapped === null ? line + delta : snapped);
    const at = where => tiles.map(o => {
        const n = Object.assign({}, o);
        if (ending[o.id]) n[extent] = where - gap - o[start];
        else if (starting[o.id]) { n[extent] = last(o) - gap - where; n[start] = where; }
        return n;
    });
    if (valid(at(to), W, H, gap)) return { tiles: at(to), limit: "" };
    // Too far: the furthest whole pixel that still works.
    let good = 0, bad = Math.abs(to - line);
    const way = Math.sign(to - line);
    while (bad - good > 1) {
        const middle = Math.floor((good + bad) / 2);
        if (valid(at(line + way * middle), W, H, gap)) good = middle; else bad = middle;
    }
    const reached = good === 0 ? tiles : at(line + way * good);
    const stopper = reached.find(o => (ending[o.id] ? way < 0 : starting[o.id] && way > 0) && o[extent] <= leastOf(o)[extent]);
    return { tiles: reached, limit: stopper ? stopper.id : "" };
}

// What a newly added tile would like to be.
var likedSizes = {
    recent_note: [240, 170], clipboard: [200, 480], system_toggles: [130, 400], terminal: [240, 480],
    mini_browser: [240, 480], system_monitor: [130, 400], calculator: [240, 260], todo: [240, 240],
    file_shelf: [260, 140], clock: [240, 120], focus_timer: [260, 150], now_playing: [360, 150],
    calendar: [300, 150], notifications: [260, 150]
};
// The free spot for a new tile of this kind: the one closest to its liked size, filled
// when it is not much bigger; null when nothing is free.
function freeSpot(tiles, kind, W, H, gap, count) {
    const least = usableSize(kind, count);
    const liked = kind === "notes" ? [Math.max(least.width, (count || 1) * 220), Math.max(least.height, 200)]
                                   : likedSizes[kind] || [240, 200];
    const xs = Array.from(new Set(tiles.reduce((all, t) => all.concat([t.x, t.x + t.width + gap]), [0, W + gap])))
        .sort((a, b) => a - b);
    let best = null, bestScore = 0;
    for (let i = 0; i < xs.length; ++i) {
        for (let j = i + 1; j < xs.length; ++j) {
            const width = xs[j] - gap - xs[i];
            if (xs[i] < 0 || width < least.width || xs[j] > W + gap) continue;
            const inWay = tiles.filter(t => t.x < xs[j] && xs[i] < t.x + t.width + gap).sort((a, b) => a.y - b.y);
            let y = 0;
            for (const t of inWay.concat([{ y: H + gap, height: 0 }])) {
                const height = t.y - gap - y;
                if (height >= least.height) {
                    const w = width <= liked[0] * 1.6 ? width : liked[0], h = height <= liked[1] * 1.6 ? height : liked[1];
                    const score = Math.min(w, liked[0]) * Math.min(h, liked[1]) + Math.min(w * h, 4e6) * 1e-3;
                    if (score > bestScore) { bestScore = score; best = { x: xs[i], y: y, width: w, height: h }; }
                }
                y = Math.max(y, t.y + t.height + gap);
            }
        }
    }
    return best;
}

// WhatsApp Web in the narrow Mini browser: behaves like the phone app.
//
// Puck adds this to every page, in its own script world (WhatsApp's scripts cannot see
// it); it does nothing anywhere but web.whatsapp.com, and nothing while the window is
// wide (WIDE pixels or more), so a wide window keeps WhatsApp's own layout.
//
// What it does, while narrow:
//  - Logged out (the QR code page): shrinks the page to fit the width, so the whole QR
//    code can be scanned.
//  - Logged in: shows the chat list across the whole width; opening a chat shows only
//    that chat, with a "‹" button at the top left (or Escape) to go back to the list.
//    Panels WhatsApp opens beside a chat (contact info, search, ...) cover the chat
//    instead of squeezing it. WhatsApp's left column of icons (chats, status,
//    settings...) is hidden to save room.
//
// FRAGILE ON PURPOSE: WhatsApp's style names are scrambled and change, so this relies
// only on things that have stayed put for years: the page's `#app`, the chat list
// `#side` and the open chat `#main`. If WhatsApp renames those, this stops working
// (WhatsApp then looks as it would without Puck: cut off at the side) and needs fixing
// here. Everything it changes is marked with `data-puck-wa` attributes and one <style>
// element, `#puck-whatsapp`.
(() => {
  if (location.hostname !== "web.whatsapp.com") return;
  const WIDE = 700;
  const MARK = "data-puck-wa";
  let view = "list";          // "list" or "chat"
  let lastChat = null;         // the open chat's #main element, to notice a new one

  const css = `
    html[${MARK}-narrow] [${MARK}="up"] { min-width: 0 !important; max-width: 100vw !important; }
    html[${MARK}-narrow] [${MARK}="row"] { min-width: 0 !important; width: 100vw !important;
      max-width: 100vw !important; display: flex !important; }
    html[${MARK}-narrow] [${MARK}="rail"],
    html[${MARK}-narrow] [${MARK}="empty"] { display: none !important; }
    html[${MARK}-narrow][${MARK}-view="list"] [${MARK}="side"] {
      flex: 1 1 100% !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; }
    html[${MARK}-narrow][${MARK}-view="list"] [${MARK}="main"] { display: none !important; }
    html[${MARK}-narrow][${MARK}-view="chat"] [${MARK}="side"] { display: none !important; }
    html[${MARK}-narrow][${MARK}-view="chat"] [${MARK}="main"] {
      flex: 1 1 100% !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; }
    html[${MARK}-narrow] [${MARK}="panel"] { position: fixed !important; inset: 0 !important;
      width: 100vw !important; max-width: 100vw !important; min-width: 0 !important; z-index: 900 !important; }
    #puck-whatsapp-back { display: none; position: fixed; left: 4px; top: 14px; z-index: 950;
      width: 30px; height: 30px; border-radius: 15px; border: none; cursor: pointer;
      font: 22px/28px sans-serif; color: #fff; background: rgba(0, 0, 0, .45); padding: 0; }
    html[${MARK}-narrow][${MARK}-view="chat"] #puck-whatsapp-back { display: block; }
  `;

  function style() {
    if (document.getElementById("puck-whatsapp")) return;
    const s = document.createElement("style");
    s.id = "puck-whatsapp";
    s.textContent = css;
    (document.head || document.documentElement).appendChild(s);
  }

  function backButton() {
    if (document.getElementById("puck-whatsapp-back") || !document.body) return;
    const b = document.createElement("button");
    b.id = "puck-whatsapp-back";
    b.type = "button";
    b.title = "Back to the chats";
    b.textContent = "‹";
    b.addEventListener("click", e => { e.stopPropagation(); setView("list"); });
    document.body.appendChild(b);
  }

  function setView(v) {
    view = v;
    document.documentElement.setAttribute(MARK + "-view", v);
  }

  function clearMarks() {
    for (const el of document.querySelectorAll("[" + MARK + "]")) el.removeAttribute(MARK);
  }

  // Logged out: shrink the page so its full width fits (the QR code must be whole).
  function fitLoggedOut(narrow) {
    const body = document.body;
    if (!body) return;
    body.style.zoom = "";
    if (!narrow) return;
    // The page's natural width: what scrolls, or the furthest right edge of anything in
    // it (a wide part may be clipped rather than scroll). The QR page is small.
    let natural = document.documentElement.scrollWidth;
    const all = document.body.getElementsByTagName("*");
    for (let i = 0; i < all.length && i < 3000; i++)
      natural = Math.max(natural, all[i].getBoundingClientRect().right);
    if (natural > innerWidth + 2) body.style.zoom = String(innerWidth / natural);
  }

  // Logged in: find the row holding the chat list's column and the chat's column, in
  // WhatsApp's own layout (narrow mode is taken off for the measuring; all within one
  // step, so nothing flashes on screen). Found once and kept while it is still there.
  let found = null;            // {side, row, col, count}
  let recheck = true;          // the columns beside the chat changed: measure them again
  const open = new Map();      // column beside the chat -> showing something?

  // Run `look` with WhatsApp's own layout (narrow mode off), within one step.
  function asWhatsApp(look) {
    const root = document.documentElement;
    const narrow = root.hasAttribute(MARK + "-narrow");
    root.removeAttribute(MARK + "-narrow");
    try { return look(); } finally { if (narrow) root.setAttribute(MARK + "-narrow", ""); }
  }

  function findRow(side) {
    return asWhatsApp(() => findRowAsIs(side));
  }
  function findRowAsIs(side) {
    let col = side, row = null;
    while (col && col.parentElement && col.parentElement !== document.body) {
      const parent = col.parentElement;
      const others = [...parent.children].filter(c => c !== col && c.offsetWidth > 0);
      // The row is clearly wider than the list's column and has something beside it.
      if (others.length && parent.offsetWidth > col.offsetWidth * 1.4) { row = parent; break; }
      col = parent;
    }
    return row ? { side, row, col, count: row.childElementCount } : null;
  }

  function arrange() {
    const side = document.getElementById("side");
    const still = found && found.side === side && found.row.isConnected && found.row.contains(side)
      && found.row.childElementCount === found.count;
    if (!still) {
      clearMarks();
      found = side ? findRow(side) : null;
      recheck = true;
      if (!found) return false;
    }
    const { row, col } = found;
    for (let up = row.parentElement; up && up !== document.documentElement; up = up.parentElement)
      up.setAttribute(MARK, "up");
    row.setAttribute(MARK, "row");
    col.setAttribute(MARK, "side");
    const main = document.getElementById("main");
    const kids = [...row.children];
    const at = kids.indexOf(col);
    // After the list: the chat's column (holding #main, else the first one), then panels.
    const after = kids.slice(at + 1);
    const chatCol = (main && after.find(k => k.contains(main))) || after[0] || null;
    const extras = after.filter(k => k !== chatCol);
    // A column beside the chat covers the tile only while it shows something in
    // WhatsApp's own layout (contact info, search...). WhatsApp keeps such columns,
    // empty, when nothing is open: covering the tile with one of those would leave an
    // invisible layer over everything, catching every click and scroll.
    if (recheck || extras.some(k => !open.has(k))) {
      open.clear();
      asWhatsApp(() => { for (const k of extras) open.set(k, k.offsetWidth > 0 && k.offsetHeight > 0); });
      recheck = false;
    }
    for (const k of kids.slice(0, at)) k.setAttribute(MARK, "rail");
    if (chatCol) chatCol.setAttribute(MARK, "main");
    for (const k of extras) k.setAttribute(MARK, open.get(k) ? "panel" : "empty");
    // A chat was opened (a new #main): show it. No chat open: the list.
    if (main && main !== lastChat) setView("chat");
    if (!main) setView("list");
    lastChat = main;
    return true;
  }

  let pending = false;
  function update() {
    pending = false;
    const narrow = innerWidth < WIDE;
    const root = document.documentElement;
    style();
    if (narrow) root.setAttribute(MARK + "-narrow", ""); else root.removeAttribute(MARK + "-narrow");
    if (!root.hasAttribute(MARK + "-view")) setView(view);
    const loggedIn = !!document.getElementById("side");
    fitLoggedOut(narrow && !loggedIn);
    if (loggedIn) { arrange(); backButton(); } else { found = null; clearMarks(); }
  }
  function later() {
    if (pending) return;
    pending = true;
    requestAnimationFrame(update);
  }

  // A click on a chat in the list shows that chat, even the one already open.
  addEventListener("click", e => {
    const list = document.getElementById("pane-side");
    if (list && list.contains(e.target) && document.getElementById("main")) setTimeout(() => setView("chat"), 50);
    if (list && list.contains(e.target)) setTimeout(later, 300);
  }, true);
  addEventListener("keydown", e => { if (e.key === "Escape" && view === "chat") setView("list"); }, true);
  addEventListener("resize", () => { found = null; recheck = true; later(); });
  new MutationObserver(records => {
    // Something changed in a column beside the chat (a panel opened or closed), or
    // columns came or went: measure those columns again.
    if (found && !recheck) {
      const extras = [...found.row.children].filter(k => {
        const m = k.getAttribute(MARK);
        return m === "panel" || m === "empty";
      });
      recheck = records.some(r => r.target === found.row || extras.some(k => k.contains(r.target)));
    }
    later();
  }).observe(document, { childList: true, subtree: true });
  later();
})();

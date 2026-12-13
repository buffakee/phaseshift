#!/usr/bin/python3
"""Check the Mini browser's WhatsApp narrow layout in real Chromium.

Not WhatsApp: a stand-in page built like WhatsApp Web's (a row of columns: icons, the
chat list `#side` with `#pane-side`, the chat `#main` once one is opened, a panel
column), served locally under the name web.whatsapp.com (Chromium's
--host-resolver-rules sends that name here; a throwaway certificate, accepted with
--ignore-certificate-errors, because Chromium insists on https for whatsapp.com).
Chromium runs headless with a throwaway profile; the script is added the way the
service adds it (in the world "puck", to every new page).

What this cannot show: that WhatsApp's real page is still built this way. Only someone
logged in to WhatsApp can check that.

Run:  python3 crates/puck-browser/tests/whatsapp_check.py [--keep DIR]
(--keep saves screenshots there.) Needs chromium-browser and openssl.
"""
import base64
import http.server
import json
import os
import shutil
import ssl
import subprocess
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, '..', 'src', 'sites', 'whatsapp.js')
NARROW, TALL = 420, 760

# WhatsApp-like page. The column sizes copy WhatsApp's habits: the list has a fixed
# minimum width and the row a minimum width far wider than the narrow tile.
PAGE = """<!doctype html><html><head><meta charset="utf-8"><style>
 body { margin: 0; font: 15px sans-serif; } * { box-sizing: border-box; }
 .x1 { height: 100vh; overflow: hidden; }
 .x2 { display: flex; width: 100%; min-width: 900px; height: 100%; }
 .rail { flex: none; width: 64px; background: #ddd; }
 .list { flex: 0 0 30%; min-width: 340px; max-width: 500px; background: #fff; }
 .chat-col { flex: 1 1 auto; min-width: 480px; background: #efe; }
 .panel-col { flex: none; }
 .panel-col > #panel { width: 400px; height: 100%; background: #fee; }
 .chat { height: 72px; border-bottom: 1px solid #ccc; padding: 24px; cursor: pointer; }
 #main header { height: 60px; padding: 18px 50px; background: #cfc; }
 #main footer { position: absolute; bottom: 0; }
 .qr { width: 760px; height: 400px; margin: 40px auto; background: #000; }
</style></head><body><div id="app"></div><script>
 const app = document.getElementById('app');
 if (location.search === '?out') {
   app.innerHTML = '<div class="x1"><div class="qr" id="qr"></div></div>';
 } else {
   app.innerHTML = '<div class="x1"><div class="x2" id="row">'
     + '<div class="rail" id="rail"></div>'
     + '<div class="list" id="listcol"><div id="side"><div id="pane-side">'
     + ['Alice', 'Bob', 'Carol'].map(n => '<div class="chat" id="chat-' + n + '">' + n + '</div>').join('')
     + '</div></div></div>'
     + '<div class="chat-col" id="chatcol"><div id="intro">Keep your phone connected</div></div>'
     + '<div class="panel-col" id="panelcol"><span id="drawer"></span></div>'
     + '</div></div>';
   // As WhatsApp does: the chat column's content is replaced when a chat opens.
   document.getElementById('pane-side').addEventListener('click', e => {
     const chat = e.target.closest('.chat');
     if (!chat) return;
     document.getElementById('chatcol').innerHTML =
       '<div id="main"><header id="head">' + chat.textContent + '</header>'
       + '<button id="info">info</button></div>';
     document.getElementById('info').onclick = () => {
       document.getElementById('panelcol').innerHTML =
         '<div id="panel">Contact info <button id="close">close</button></div>';
       document.getElementById('close').onclick = () => {
         document.getElementById('panelcol').innerHTML = '<span id="drawer"></span>';
       };
     };
   });
 }
</script></body></html>"""


class Chromium:
    """Headless Chromium spoken to over --remote-debugging-pipe."""

    def __init__(self, profile, port):
        to_r, self.to_w = os.pipe()
        self.from_r, from_w = os.pipe()

        def fds():
            # Chromium reads on 3 and writes on 4 (moved out of the way first, in case
            # one of them already is 3 or 4).
            a, b = os.dup(to_r) + 100, os.dup(from_w) + 100
            os.dup2(to_r, a)
            os.dup2(from_w, b)
            os.dup2(a, 3)
            os.dup2(b, 4)

        self.proc = subprocess.Popen(
            ['chromium-browser', '--headless=new', f'--user-data-dir={profile}',
             '--remote-debugging-pipe', '--no-first-run', '--no-default-browser-check',
             f'--window-size={NARROW},{TALL}', '--ignore-certificate-errors',
             f'--host-resolver-rules=MAP web.whatsapp.com 127.0.0.1:{port}',
             'about:blank'],
            pass_fds=(3, 4), preexec_fn=fds, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        os.close(to_r)
        os.close(from_w)
        self.buffer, self.next_id, self.session = b'', 0, None

    def call(self, method, params=None, page=True):
        self.next_id += 1
        message = {'id': self.next_id, 'method': method, 'params': params or {}}
        if page and self.session:
            message['sessionId'] = self.session
        os.write(self.to_w, json.dumps(message).encode() + b'\0')
        while True:
            while b'\0' not in self.buffer:
                chunk = os.read(self.from_r, 1 << 20)
                if not chunk:
                    raise RuntimeError('Chromium went away')
                self.buffer += chunk
            raw, self.buffer = self.buffer.split(b'\0', 1)
            reply = json.loads(raw)
            if reply.get('id') == self.next_id:
                if 'error' in reply:
                    raise RuntimeError(f'{method}: {reply["error"]}')
                return reply['result']

    def attach(self):
        for _ in range(100):
            pages = [t for t in self.call('Target.getTargets', page=False)['targetInfos']
                     if t['type'] == 'page']
            if pages:
                break
            time.sleep(0.05)
        self.session = self.call('Target.attachToTarget',
                                 {'targetId': pages[0]['targetId'], 'flatten': True},
                                 page=False)['sessionId']
        self.call('Page.enable')
        self.call('Runtime.enable')

    def js(self, expression):
        result = self.call('Runtime.evaluate', {'expression': expression, 'returnByValue': True,
                                                'awaitPromise': True})
        if 'exceptionDetails' in result:
            raise RuntimeError(f'{expression}: {result["exceptionDetails"]}')
        return result['result'].get('value')

    def close(self):
        try:
            self.call('Browser.close', page=False)
        except Exception:
            pass
        try:
            self.proc.wait(5)
        except subprocess.TimeoutExpired:
            self.proc.kill()


failures = []


def check(what, ok, detail=''):
    print(('ok   ' if ok else 'FAIL ') + what + (f'  ({detail})' if detail and not ok else ''))
    if not ok:
        failures.append(what)


def main():
    keep = sys.argv[sys.argv.index('--keep') + 1] if '--keep' in sys.argv else None
    work = tempfile.mkdtemp(prefix='puck-wa-check-')
    try:
        run(work, keep)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print(f'\n{len(failures)} failed' if failures else '\nall passed')
    sys.exit(1 if failures else 0)


def run(work, keep):
    # A throwaway certificate for the stand-in server.
    cert, key = os.path.join(work, 'cert.pem'), os.path.join(work, 'key.pem')
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
                    '-subj', '/CN=web.whatsapp.com', '-keyout', key, '-out', cert],
                   check=True, capture_output=True)

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            body = PAGE.encode()
            self.send_response(200)
            self.send_header('Content-Type', 'text/html; charset=utf-8')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port = server.server_address[1]

    chrome = Chromium(os.path.join(work, 'profile'), port)
    try:
        chrome.attach()
        with open(SCRIPT) as f:
            chrome.call('Page.addScriptToEvaluateOnNewDocument',
                        {'source': f.read(), 'worldName': 'puck', 'runImmediately': True})
        scenarios(chrome, port, keep)
    finally:
        chrome.close()
        server.shutdown()


def size(chrome, width):
    chrome.call('Emulation.setDeviceMetricsOverride',
                {'width': width, 'height': TALL, 'deviceScaleFactor': 1, 'mobile': False})
    time.sleep(0.4)


def load(chrome, url):
    chrome.call('Page.navigate', {'url': url})
    for _ in range(100):
        if chrome.js('document.readyState') == 'complete':
            break
        time.sleep(0.05)
    time.sleep(0.4)


def box(chrome, element_id):
    """The element's place on screen, or None if not shown."""
    return chrome.js(f"""(() => {{ const e = document.getElementById({element_id!r});
        if (!e) return null; const r = e.getBoundingClientRect();
        if (!r.width || !r.height || getComputedStyle(e).display === 'none') return null;
        return {{x: r.x, y: r.y, w: r.width, h: r.height}}; }})()""")


def click(chrome, element_id):
    """A real pointer click in the middle of the element (as a person would)."""
    b = box(chrome, element_id)
    if b is None:
        raise RuntimeError(f'#{element_id} is not showing, cannot click it')
    x, y = b['x'] + b['w'] / 2, b['y'] + b['h'] / 2
    for kind in ('mousePressed', 'mouseReleased'):
        chrome.call('Input.dispatchMouseEvent',
                    {'type': kind, 'x': x, 'y': y, 'button': 'left', 'clickCount': 1})
    time.sleep(0.5)


def key(chrome, name, code):
    for kind in ('rawKeyDown', 'keyUp'):
        chrome.call('Input.dispatchKeyEvent',
                    {'type': kind, 'key': name, 'code': name, 'windowsVirtualKeyCode': code})
    time.sleep(0.3)


def view(chrome):
    return chrome.js("document.documentElement.getAttribute('data-puck-wa-view')")


def page_width(chrome):
    return chrome.js('document.documentElement.scrollWidth')


def shot(chrome, keep, name):
    if keep:
        os.makedirs(keep, exist_ok=True)
        data = chrome.call('Page.captureScreenshot', {'format': 'png'})['data']
        with open(os.path.join(keep, name + '.png'), 'wb') as f:
            f.write(base64.b64decode(data))


def near(a, b, slack=2):
    return a is not None and abs(a - b) <= slack


def scenarios(chrome, port, keep):
    size(chrome, NARROW)

    # Another site: untouched.
    load(chrome, f'https://127.0.0.1:{port}/')
    check('another site is left alone',
          chrome.js("!document.getElementById('puck-whatsapp')"
                    " && !document.documentElement.hasAttribute('data-puck-wa-narrow')"))

    # Logged in, narrow: the chat list across the whole width.
    load(chrome, 'https://web.whatsapp.com/')
    shot(chrome, keep, '1-list')
    check('narrow mode is on', chrome.js(
        "document.documentElement.hasAttribute('data-puck-wa-narrow')"))
    check('the chat list is shown first', view(chrome) == 'list', view(chrome))
    listcol = box(chrome, 'listcol')
    check('the chat list fills the width', listcol and near(listcol['x'], 0)
          and near(listcol['w'], NARROW), listcol)
    check('nothing is cut off at the side', page_width(chrome) <= NARROW, page_width(chrome))
    check('the icon column is hidden', box(chrome, 'rail') is None)
    check('the chat column is hidden while listing', box(chrome, 'chatcol') is None)
    check('no back button on the list', box(chrome, 'puck-whatsapp-back') is None)
    check('nothing lies over the chat list (clicks and scrolling reach it)', chrome.js(
        f"document.elementFromPoint({NARROW // 2}, 100).closest('#pane-side') !== null"),
        chrome.js(f"document.elementFromPoint({NARROW // 2}, 100).id"))

    # Opening a chat shows only that chat.
    click(chrome, 'chat-Bob')
    shot(chrome, keep, '2-chat')
    check('opening a chat shows the chat', view(chrome) == 'chat', view(chrome))
    main = box(chrome, 'main')
    check('the chat fills the width', main and near(main['x'], 0) and near(main['w'], NARROW), main)
    check('the list is hidden while chatting', box(chrome, 'listcol') is None)
    back = box(chrome, 'puck-whatsapp-back')
    check('a back button shows', back is not None and back['x'] < 40 and back['y'] < 50, back)
    check('still nothing cut off', page_width(chrome) <= NARROW, page_width(chrome))

    # The back button returns to the list; the same chat can be opened again.
    click(chrome, 'puck-whatsapp-back')
    check('the back button returns to the list', view(chrome) == 'list', view(chrome))
    listcol = box(chrome, 'listcol')
    check('the list fills the width again', listcol and near(listcol['w'], NARROW), listcol)
    click(chrome, 'chat-Bob')
    check('the chat already open opens again', view(chrome) == 'chat', view(chrome))

    # Escape also returns to the list.
    key(chrome, 'Escape', 27)
    check('Escape returns to the list', view(chrome) == 'list', view(chrome))
    click(chrome, 'chat-Carol')
    check('another chat opens', view(chrome) == 'chat'
          and chrome.js("document.getElementById('head').textContent") == 'Carol')

    on_chat = f"document.getElementById('main').contains(document.elementFromPoint({NARROW // 2}, 30))"
    check('nothing lies over the chat', chrome.js(on_chat),
          chrome.js(f"document.elementFromPoint({NARROW // 2}, 30).id"))

    # A panel beside the chat covers it instead of squeezing it.
    click(chrome, 'info')
    shot(chrome, keep, '3-panel')
    panel = box(chrome, 'panelcol')
    check('a side panel covers the tile', panel and near(panel['x'], 0)
          and near(panel['w'], NARROW) and near(panel['h'], TALL), panel)
    check('the panel is on top', chrome.js(
        f"document.elementFromPoint({NARROW // 2}, {TALL // 2}).id") == 'panel')
    click(chrome, 'close')
    check('a closed panel leaves the chat usable', chrome.js(on_chat),
          chrome.js(f"document.elementFromPoint({NARROW // 2}, 30).id"))

    # Wide: WhatsApp's own layout, untouched.
    size(chrome, 1200)
    shot(chrome, keep, '4-wide')
    check('a wide window turns narrow mode off', not chrome.js(
        "document.documentElement.hasAttribute('data-puck-wa-narrow')"))
    listcol, chatcol, rail = box(chrome, 'listcol'), box(chrome, 'chatcol'), box(chrome, 'rail')
    check('wide: icons, list and chat side by side', rail and listcol and chatcol
          and rail['x'] < listcol['x'] < chatcol['x'], (rail, listcol, chatcol))
    check('wide: no back button', box(chrome, 'puck-whatsapp-back') is None)

    # Back to narrow: the open chat is still shown.
    size(chrome, NARROW)
    main = box(chrome, 'main')
    check('narrow again keeps the open chat', view(chrome) == 'chat'
          and main and near(main['w'], NARROW), main)

    # Logged out (QR code page): shrunk to fit so the code is whole.
    load(chrome, 'https://web.whatsapp.com/?out')
    shot(chrome, keep, '5-logged-out')
    qr = box(chrome, 'qr')
    zoom = chrome.js("document.body.style.zoom")
    check('logged out: the page is shrunk', zoom not in (None, '') and float(zoom) < 1, zoom)
    check('logged out: the QR code is whole on screen', qr and qr['x'] >= -1
          and qr['x'] + qr['w'] <= NARROW + 1, qr)
    size(chrome, 1200)
    check('logged out, wide: not shrunk', chrome.js("document.body.style.zoom") == '')


if __name__ == '__main__':
    main()

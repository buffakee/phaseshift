#!/usr/bin/python3
"""Make the README's pictures and animation of Puck, from made-up data only.

Everything happens on a private, off-screen Umbriel started for this script, with a
temporary home folder: made-up notes, to-dos, clipboard items, calendar events,
notifications and app windows. It never connects to the normal desktop, never reads
the user's notes, clipboard or settings, and writes nothing outside the output folder.

Build first, then run from the project root:
  cargo build --workspace --locked
  /usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- \\
      /usr/bin/python3 scripts/demo/make_media.py OUT_DIR [--size 1920x1080] [--only NAME,...]

Needs wf-recorder and ffmpeg (screen recording of the private desktop), Alacritty and
Chromium (the terminal and Mini browser tiles). Colour schemes are read from Noctalia's
installed palettes (~/.config/noctalia/palettes, ~/.local/state/noctalia/community-palettes)
when they are there: only their colour values.
"""
import argparse
import datetime as dt
import http.server
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess as sp
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[2]
SERVICE = ROOT / 'target/debug/puck-service'
PUCKCTL = ROOT / 'target/debug/puckctl'
SHELL = ROOT / 'ui/shell.qml'
HOME = Path.home()
PALETTE_DIRS = [HOME / '.config/noctalia/palettes', HOME / '.local/state/noctalia/community-palettes']

# --- Made-up content -------------------------------------------------------------------
NOTES = [
    ('Groceries', '- oat milk\n- lemons\n- basil\n- sourdough\n- coffee beans'),
    ('Talk outline', '1. Why a second desk\n2. Parking, not closing\n3. Demo\n4. Questions'),
    ('Ideas', 'A plant that tells you when it is thirsty.\nA bike bell that plays chords.'),
    ('Reading list', 'The Dispossessed\nA Pattern Language\nThe Peregrine'),
    ('Trip', 'Train 08:42, platform 3\nBook the cabin by Friday'),
]
TODOS = [('Water the plants', True), ('Send the slides to Sam', False), ('Renew library books', False),
         ('Call the bike shop', False), ('Pick a paint colour', False)]
CLIPS = ['https://example.org/recipes/lemon-pasta', 'Meet at the north entrance at 6',
         'git switch -c new-idea', 'Seats 14A and 14B', 'The quick brown fox jumps over the lazy dog']
NOTIFICATIONS = [('Calendar', 'Design review in 15 minutes', 'Room 2 · with Ada and Lin'),
                 ('Downloads', 'Download finished', 'field-recordings.zip'),
                 ('Chat', 'Sam', 'Slides look great, see you at 3!')]

APP = '''import gi, sys
gi.require_version('Gtk', '4.0')
from gi.repository import Gtk
name, title, width, height, text = sys.argv[1:6]
app = Gtk.Application(application_id='org.example.Demo' + name)
def activate(app):
    win = Gtk.ApplicationWindow(application=app, title=title)
    win.set_default_size(int(width), int(height))
    view = Gtk.TextView(editable=False, cursor_visible=False, wrap_mode=Gtk.WrapMode.WORD,
                        left_margin=28, right_margin=28, top_margin=24)
    view.get_buffer().set_text(text.replace('|', '\\n'))
    win.set_child(view)
    win.present()
app.connect('activate', activate)
app.run([])
'''
APPS = {
    'Recipe': ('Lemon pasta — Text Editor', 900, 640,
               'Lemon pasta||Serves 2||200 g spaghetti|1 lemon, zest and juice|2 tbsp butter|'
               'Parmesan, black pepper||Cook the pasta. Melt the butter, add zest and juice, toss with '
               'a splash of pasta water, finish with cheese and pepper.'),
    'Budget': ('Budget 2027 — Spreadsheet', 980, 620,
               'Month       Rent    Food    Travel   Savings|January     900     310     60       250|'
               'February    900     290     140      200|March       900     305     45       300'),
    'Draft': ('Letter draft — Writer', 860, 700,
              'Dear neighbours,||The community garden opens again on Saturday. Bring gloves, '
              'seeds you would like to share, and a friend. Tea and cake from ten.||See you there!'),
}

PAGE = '''<!doctype html><meta charset="utf-8"><title>Field guide</title>
<style>body{font:16px/1.5 sans-serif;margin:0;background:#f4f1ea;color:#2b2a27}
header{background:#3d6b4f;color:#fff;padding:18px 22px;font-size:22px}
main{padding:12px 22px}h2{font-size:18px;margin:14px 0 4px}</style>
<header>Field guide: garden birds</header><main>
<h2>Robin</h2><p>Bright orange breast; sings all year, even at night under street lights.</p>
<h2>Blue tit</h2><p>Small, blue cap, yellow belly; loves seed feeders and nest boxes.</p>
<h2>Wren</h2><p>Tiny and loud. Its song is longer than you would expect from such a small bird.</p>
</main>'''


def calendar_ics():
    today = dt.date.today()
    def event(uid, day, start, end, summary):
        d = (today + dt.timedelta(days=day)).strftime('%Y%m%d')
        return (f'BEGIN:VEVENT\r\nUID:{uid}@demo\r\nDTSTAMP:{d}T000000Z\r\nDTSTART:{d}T{start}00\r\n'
                f'DTEND:{d}T{end}00\r\nSUMMARY:{summary}\r\nEND:VEVENT\r\n')
    return ('BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Puck demo//EN\r\n'
            + event(1, 0, '1500', '1600', 'Design review')
            + event(2, 0, '1830', '1930', 'Climbing')
            + event(3, 1, '0930', '1000', 'Dentist')
            + event(4, 2, '1200', '1300', 'Lunch with Ada')
            + 'END:VCALENDAR\r\n')


class Pages(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split('?')[0]
        body, kind = {'/guide': (PAGE, 'text/html'), '/demo.ics': (calendar_ics(), 'text/calendar')}.get(
            path, ('not here', 'text/plain'))
        self.send_response(200 if path in ('/guide', '/demo.ics') else 404)
        self.send_header('Content-Type', kind + '; charset=utf-8')
        self.end_headers()
        self.wfile.write(body.encode())

    def log_message(self, *args):
        pass


# A stand-in notification server on the private bus, so notify-send has someone to
# talk to; Puck's notifications list only watches.
NOTIFY_SERVER = '''import gi
gi.require_version('Gio', '2.0')
from gi.repository import Gio, GLib
XML = """<node><interface name="org.freedesktop.Notifications">
<method name="Notify"><arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/>
<arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="as" direction="in"/>
<arg type="a{sv}" direction="in"/><arg type="i" direction="in"/><arg type="u" direction="out"/></method>
<method name="GetCapabilities"><arg type="as" direction="out"/></method>
<method name="GetServerInformation"><arg type="s" direction="out"/><arg type="s" direction="out"/>
<arg type="s" direction="out"/><arg type="s" direction="out"/></method>
<method name="CloseNotification"><arg type="u" direction="in"/></method></interface></node>"""
count = [0]
def call(conn, sender, path, iface, method, params, inv):
    if method == 'Notify':
        count[0] += 1; inv.return_value(GLib.Variant('(u)', (count[0],)))
    elif method == 'GetCapabilities': inv.return_value(GLib.Variant('(as)', (['body'],)))
    elif method == 'GetServerInformation': inv.return_value(GLib.Variant('(ssss)', ('demo', 'demo', '1', '1.2')))
    else: inv.return_value(None)
def acquired(conn, name):
    conn.register_object('/org/freedesktop/Notifications', Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], call)
Gio.bus_own_name(Gio.BusType.SESSION, 'org.freedesktop.Notifications', 0, acquired, None, None)
GLib.MainLoop().run()
'''


WALLPAPER_QML = """import Quickshell
import Quickshell.Wayland
import QtQuick
ShellRoot {
    PanelWindow {
        anchors { top: true; bottom: true; left: true; right: true }
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Background
        WlrLayershell.namespace: "demo-wallpaper"
        color: "black"
        Image { anchors.fill: parent; source: "file://WALLPAPER"; fillMode: Image.PreserveAspectCrop }
    }
    // One near-black pixel in the corner that changes ten times a second, so the screen
    // recorder always has a new frame (it waits for one, and the demo screen is still).
    PanelWindow {
        anchors { bottom: true; right: true }
        implicitWidth: 1
        implicitHeight: 1
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "demo-ticker"
        mask: Region {}
        property bool flip: false
        color: flip ? "#020202" : "#030303"
        Timer { interval: 100; running: true; repeat: true; onTriggered: parent.flip = !parent.flip }
    }
}
"""

# A stand-in music player on the private bus (MPRIS), playing a made-up song.
PLAYER = '''import gi, sys
gi.require_version('Gio', '2.0')
from gi.repository import Gio, GLib
COVER = sys.argv[1]
XML = """<node><interface name="org.mpris.MediaPlayer2"><property name="Identity" type="s" access="read"/>
<property name="CanQuit" type="b" access="read"/><property name="CanRaise" type="b" access="read"/>
<property name="HasTrackList" type="b" access="read"/><property name="DesktopEntry" type="s" access="read"/>
<property name="SupportedUriSchemes" type="as" access="read"/><property name="SupportedMimeTypes" type="as" access="read"/>
<method name="Raise"/><method name="Quit"/></interface>
<interface name="org.mpris.MediaPlayer2.Player"><method name="Play"/><method name="Pause"/><method name="PlayPause"/>
<method name="Next"/><method name="Previous"/><method name="Stop"/>
<method name="Seek"><arg type="x" direction="in"/></method>
<method name="SetPosition"><arg type="o" direction="in"/><arg type="x" direction="in"/></method>
<property name="PlaybackStatus" type="s" access="read"/><property name="Metadata" type="a{sv}" access="read"/>
<property name="Position" type="x" access="read"/><property name="Rate" type="d" access="read"/>
<property name="Volume" type="d" access="readwrite"/><property name="MinimumRate" type="d" access="read"/>
<property name="MaximumRate" type="d" access="read"/><property name="LoopStatus" type="s" access="readwrite"/>
<property name="Shuffle" type="b" access="readwrite"/>
<property name="CanGoNext" type="b" access="read"/><property name="CanGoPrevious" type="b" access="read"/>
<property name="CanPlay" type="b" access="read"/><property name="CanPause" type="b" access="read"/>
<property name="CanSeek" type="b" access="read"/><property name="CanControl" type="b" access="read"/>
</interface></node>"""
START = GLib.get_monotonic_time()
def prop(conn, sender, path, iface, name):
    v = GLib.Variant
    meta = {'mpris:trackid': v('o', '/org/demo/track/1'), 'xesam:title': v('s', 'Low Tide Lanterns'),
            'xesam:artist': v('as', ['The Paper Boats']), 'xesam:album': v('s', 'Harbour Lights'),
            'mpris:length': v('x', 214000000), 'mpris:artUrl': v('s', 'file://' + COVER)}
    values = {'Identity': v('s', 'Demo Player'), 'CanQuit': v('b', False), 'CanRaise': v('b', False),
              'HasTrackList': v('b', False), 'DesktopEntry': v('s', 'demo-player'),
              'SupportedUriSchemes': v('as', []), 'SupportedMimeTypes': v('as', []),
              'PlaybackStatus': v('s', 'Playing'), 'Metadata': v('a{sv}', meta),
              'Position': v('x', 83000000 + (GLib.get_monotonic_time() - START)), 'Rate': v('d', 1.0),
              'Volume': v('d', 0.8), 'MinimumRate': v('d', 1.0), 'MaximumRate': v('d', 1.0),
              'LoopStatus': v('s', 'None'), 'Shuffle': v('b', False)}
    return values.get(name, v('b', True))
def call(conn, sender, path, iface, method, params, inv):
    inv.return_value(None)
def acquired(conn, name):
    info = Gio.DBusNodeInfo.new_for_xml(XML)
    for i in info.interfaces:
        conn.register_object('/org/mpris/MediaPlayer2', i, call, prop, None)
Gio.bus_own_name(Gio.BusType.SESSION, 'org.mpris.MediaPlayer2.demo', 0, acquired, None, None)
GLib.MainLoop().run()
'''


def make_art(folder, width, height):
    """A made-up wallpaper and album cover, drawn here."""
    wall, cover = folder / 'wallpaper.png', folder / 'cover.png'
    sp.run(['/usr/bin/magick', '-size', f'{width}x{height}', 'gradient:#1d3b4a-#3b2440',
            '(', '-size', f'{width}x{height}', 'radial-gradient:#e08a5a-none', '-resize', '60%', ')',
            '-gravity', 'southeast', '-compose', 'screen', '-composite',
            '(', '-size', f'{width}x{height}', 'radial-gradient:#4fa3a5-none', '-resize', '45%', ')',
            '-gravity', 'northwest', '-compose', 'screen', '-composite', '-blur', '0x30', str(wall)], check=True)
    sp.run(['/usr/bin/magick', '-size', '300x300', 'gradient:#f2b880-#c0566b',
            '-fill', '#ffffffaa', '-draw', 'circle 150,150 150,70', '-fill', '#2b2a3a',
            '-draw', 'rectangle 0,210 300,300', str(cover)], check=True)
    return wall, cover


def config(width, height):
    return f'''[general]
autostart = []
[animation]
enabled = false
[input.focus]
follows_mouse = "off"
[output.HEADLESS-1]
mode = "{width}x{height}@60"
scale = 1.0
position = [0, 0]

[[scratchpad]]
name = "puck"
hide_when_empty = true

[[scratchpad]]
name = "puck-parked"

[[window_rule]]
match.app_id = "^org\\\\.quickshell$"
match.title = "^Puck$"
default_scratchpad = "puck"
default_maximize_to_edges = true

[[window_rule]]
match.app_id = "^chrome-.*-PuckMiniBrowser$"
default_scratchpad = "puck"
default_floating = true

[[window_rule]]
match.app_id = "^org\\\\.quickshell$"
match.title = "^Puck Settings$"
default_scratchpad = "puck"
default_floating = true
default_floating_size_px = {{ width = 960, height = 700 }}

[[window_rule]]
match.app_id = "^org\\\\.example\\\\.Demo"
default_floating = true
'''


def to_palette(scheme):
    """Noctalia colour scheme (mPrimary, …) → the 21-colour file Puck's Default theme reads."""
    def mix(a, b, t):
        a, b = [int(a[i:i + 2], 16) for i in (1, 3, 5)], [int(b[i:i + 2], 16) for i in (1, 3, 5)]
        return '#' + ''.join(f'{round(x + (y - x) * t):02x}' for x, y in zip(a, b))
    c = scheme
    term = (c.get('terminal') or {}).get('normal') or {}
    return {
        'background': c['mSurface'], 'foreground': c['mOnSurface'], 'accent': c['mPrimary'],
        'on_accent': c['mOnPrimary'], 'secondary': c['mSecondary'], 'tertiary': c['mTertiary'],
        'selection_background': c['mPrimary'], 'selection_foreground': c['mOnPrimary'],
        'soft_selection': mix(c['mSurface'], c['mPrimary'], .3), 'on_soft_selection': c['mOnSurface'],
        'hover': c.get('mHover', c['mSurfaceVariant']), 'on_hover': c.get('mOnHover', c['mOnSurface']),
        'outline': c['mOutline'], 'outline_variant': c['mOutline'], 'shadow': c['mShadow'],
        'muted': c['mOnSurfaceVariant'], 'lighter_background': c['mSurfaceVariant'],
        'dark_background': c['mSurface'], 'error': c['mError'],
        'success': term.get('green', c['mSecondary']), 'warning': term.get('yellow', c['mTertiary']),
    }


def find_scheme(name):
    for folder in PALETTE_DIRS:
        for path in sorted(folder.glob('*.json')) if folder.exists() else []:
            stem = path.stem.replace('%20', ' ')
            if stem.lower().removeprefix('oma ') == name.lower():
                data = json.loads(path.read_text())
                return data.get('dark') or data
    return None


def wait_for(get, predicate, timeout=8, interval=.15):
    deadline = time.time() + timeout
    value = get()
    while not predicate(value) and time.time() < deadline:
        time.sleep(interval)
        value = get()
    return value


def make_gif(folder, width=1280, fps=12):
    """demo.mkv + demo-captions.json → demo.gif, each step captioned at the bottom."""
    captions = json.loads((folder / 'demo-captions.json').read_text())
    font = '/usr/share/fonts/google-noto/NotoSans-Bold.ttf'
    draws = []
    for this, nxt in zip(captions, captions[1:]):
        if not this['text']:
            continue
        text = this['text'].replace(':', '\\:').replace("'", "\u2019")
        draws.append(f"drawtext=fontfile={font}:text='{text}':fontsize=30:fontcolor=white:"
                     f"box=1:boxcolor=black@0.62:boxborderw=18:x=(w-text_w)/2:y=h-text_h-46:"
                     f"enable='between(t,{this['start']},{nxt['start']})'")
    chain = ','.join([f'fps={fps}', f'scale={width}:-1:flags=lanczos', *draws])
    sp.run(['/usr/bin/ffmpeg', '-loglevel', 'error', '-y', '-i', str(folder / 'demo.mkv'), '-vf',
            chain + ',split[a][b];[a]palettegen=max_colors=160:stats_mode=diff[p];'
                    '[b][p]paletteuse=dither=sierra2_4a:diff_mode=rectangle',
            '-loop', '0', str(folder / 'demo.gif')], check=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('out', type=Path)
    parser.add_argument('--size', default='1920x1080')
    parser.add_argument('--only', default='')
    parser.add_argument('--gif-only', action='store_true', help='only turn OUT/demo.mkv into OUT/demo.gif')
    parser.add_argument('--themes', default='Tokyo Night,Catppuccin,Gruvbox,Nord Aurora,Everforest,Kanagawa')
    args = parser.parse_args()
    width, height = map(int, args.size.split('x'))
    only = set(filter(None, args.only.split(',')))
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if args.gif_only:
        make_gif(out)
        return
    assert SERVICE.exists() and PUCKCTL.exists(), 'run cargo build --workspace --locked first'
    assert 'DBUS_SESSION_BUS_ADDRESS' in os.environ and '/tmp/puck-tests' in os.environ['DBUS_SESSION_BUS_ADDRESS'], \
        'run under dbus-run-session with tests/support/bus.conf (private bus only)'

    with tempfile.TemporaryDirectory(prefix='puck-demo-', dir='/tmp/puck-tests') as tmp:
        base = Path(tmp)
        run = base / 'run'
        run.mkdir(mode=0o700)
        (base / 'app.py').write_text(APP)
        # Names for the made-up apps, as their desktop files would give them.
        apps_dir = base / 'data/applications'
        apps_dir.mkdir(parents=True)
        for name, (title, *_rest) in APPS.items():
            (apps_dir / f'org.example.Demo{name}.desktop').write_text(
                f'[Desktop Entry]\nType=Application\nName={title.split(" — ")[-1]}\nExec=true\n'
                'Icon=text-x-generic\n')
        (base / 'notify.py').write_text(NOTIFY_SERVER)
        (base / 'config.toml').write_text(config(width, height))
        # The docked terminal's prompt: no user or machine name.
        (base / '.bashrc').write_text("PS1='\\[\\e[1;32m\\]~\\[\\e[0m\\] $ '\nclear\n")
        state = base / 'puck-state'
        puck_socket = run / 'puck' / 'demo.sock'
        env = {k: v for k, v in os.environ.items() if k not in (
            'WAYLAND_DISPLAY', 'WAYLAND_SOCKET', 'DISPLAY', 'UMBRIEL_SOCKET', 'NIRI_SOCKET', 'PUCK_SOCKET',
            'PUCK_STATE_DIR', 'QS_CONFIG_PATH', 'QS_CONFIG_NAME', 'QT_QPA_PLATFORM', 'INVOCATION_ID',
            'PUCK_LOGIN_SERVICE', 'HISTFILE', 'PROMPT_COMMAND')}
        env.update(HOME=str(base), XDG_CONFIG_HOME=str(base / 'config'), XDG_DATA_HOME=str(base / 'data'),
                   XDG_STATE_HOME=str(base / 'state'), XDG_CACHE_HOME=str(base / 'cache'),
                   XDG_RUNTIME_DIR=str(run), WLR_BACKENDS='headless', WLR_HEADLESS_OUTPUTS='1',
                   WLR_RENDERER='gles2', LIBGL_ALWAYS_SOFTWARE='1', GTK_A11Y='none', GIO_USE_VFS='local',
                   GTK_USE_PORTAL='0', NO_COLOR='1', SHELL='/bin/bash', USER='demo', LOGNAME='demo')
        processes = []
        logs = (base / 'logs.txt').open('w')
        pages = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Pages)
        threading.Thread(target=pages.serve_forever, daemon=True).start()
        site = f'http://127.0.0.1:{pages.server_address[1]}'
        profile = state / 'browser' / 'profile'

        def start(argv, e=None):
            p = sp.Popen(argv, env=e or env, stdout=logs, stderr=logs)
            processes.append(p)
            return p

        try:
            start(['/usr/bin/umbriel', '-c', str(base / 'config.toml')])
            sock = wait_for(lambda: list(run.glob('umbriel-*.sock')), bool, timeout=10)
            assert sock, 'the private Umbriel did not start'
            env['UMBRIEL_SOCKET'] = str(sock[0])
            env['WAYLAND_DISPLAY'] = sock[0].name.removeprefix('umbriel-').removesuffix('.sock')
            start(['/usr/bin/python3', str(base / 'notify.py')])
            wall, cover = make_art(base, width, height)
            (base / 'player.py').write_text(PLAYER)
            start(['/usr/bin/python3', str(base / 'player.py'), str(cover)])
            (base / 'wallpaper.qml').write_text(WALLPAPER_QML.replace('WALLPAPER', str(wall)))
            start(['/usr/bin/quickshell', '-p', str(base / 'wallpaper.qml')], dict(env, QT_QPA_PLATFORM='wayland'))
            time.sleep(2)

            def msg(*a, settle=.4):
                sp.run(['/usr/bin/umbriel', 'msg', *map(str, a)], env=env, capture_output=True, timeout=10)
                time.sleep(settle)

            def windows():
                p = sp.run(['/usr/bin/umbriel', 'windows', '--json'], env=env, capture_output=True, text=True)
                return json.loads(p.stdout) if p.returncode == 0 else []

            service_env = {k: v for k, v in env.items() if k != 'UMBRIEL_SOCKET'}
            start([str(SERVICE), '--state-dir', str(state), '--socket', str(puck_socket), '--desktop', 'umbriel',
                   '--umbriel-socket', str(sock[0]), '--clipboard', 'on', '--calendar', 'on',
                   '--calendar-config', str(state / 'calendars.json'), '--notifications', 'on'], service_env)
            wait_for(puck_socket.exists, bool, timeout=8)

            def puckctl(method, params=None):
                p = sp.run([str(PUCKCTL), '--socket', str(puck_socket), method,
                            *([json.dumps(params)] if params is not None else [])],
                           env=service_env, capture_output=True, text=True, timeout=20)
                try:
                    return json.loads(p.stdout)
                except ValueError:
                    return {'error': (p.stdout + p.stderr).strip()}

            # Made-up content.
            for slot, (title, text) in enumerate(NOTES):
                made = puckctl('create_note', {'slot': slot, 'text': text})
                if 'note' in made:
                    puckctl('title_note', {'note': made['note'], 'title': title})
            for text, done in TODOS:
                items = puckctl('todo_add', {'text': text}).get('items', [])
                if done and items:
                    puckctl('todo_done', {'index': items[-1]['index'], 'done': True})
            puckctl('calendar_add', {'address': site + '/demo.ics', 'name': 'Home'})

            # Puck's Umbriel keys installed into the private home's Umbriel folder, so the
            # Settings window's Keys tab shows them as on a set-up desktop.
            (base / 'config/umbriel').mkdir(parents=True, exist_ok=True)
            (base / 'config/umbriel/config.toml').write_text(
                '[general]\nautostart = []\n\n[include.optional]\nfiles = []\n\n[keybinds]\n'
                '"Mod+Y" = { action = "scratchpad-toggle", repeat = false }\n'
                '"Alt+Shift+Y" = { action = "window-toggle-scratchpad", repeat = false }\n'
                '"Mod+Ctrl+Y" = { action = "window-restore-from-scratchpad", repeat = false }\n'
                '"Mod+Alt+Y" = { action = "scratchpad-focus-next", repeat = false }\n')
            sp.run(['/usr/bin/python3', str(ROOT / 'deploy/umbriel/puck-config.py'), 'apply', '--no-reload'],
                   env=env, stdout=logs, stderr=logs, timeout=60)

            ui_env = dict(env, PUCK_SOCKET=str(puck_socket), PUCK_SOURCE_ROOT=str(ROOT), PUCK_DEV_IPC='1',
                          QT_QPA_PLATFORM='wayland', PUCK_SYSTEM_DRY_RUN='1',
                          DBUS_SYSTEM_BUS_ADDRESS='unix:path=' + str(base / 'no-system-bus'))
            start(['/usr/bin/quickshell', '-p', str(SHELL)], ui_env)
            wait_for(lambda: [w for w in windows() if w.get('title') == 'Puck'], bool, timeout=20)

            def tidy():
                """Umbriel's keybind sheet closed, the pointer out of sight (no hover tooltips)."""
                msg('cheatsheet-close', settle=.2)
                msg('cursor-hide', settle=.2)

            def ipc(function, *a):
                p = sp.run(['/usr/bin/quickshell', 'ipc', '-p', str(SHELL), 'call', 'puck-dev', function, *a],
                           env=ui_env, capture_output=True, text=True, timeout=10)
                return p.stdout.strip()

            def spawn(name):
                title, w, h, text = APPS[name]
                start(['/usr/bin/python3', str(base / 'app.py'), name, title, str(w), str(h), text])
                found = wait_for(lambda: [x for x in windows() if x.get('title') == title], bool, timeout=10)
                time.sleep(.4)
                return found[-1]['id']

            def shown():
                return any(w.get('title') == 'Puck' and not w.get('scratchpad_hidden', False)
                           and w.get('is_focused') for w in windows())

            # Clipboard: copied from a made-up app window, oldest first.
            copier = spawn('Draft')
            msg('window-focus', copier)
            for text in reversed(CLIPS):
                sp.run(['/usr/bin/wl-copy', '-n', '--', text], env=env, timeout=10)
                time.sleep(.5)
            for app_name, summary, body in NOTIFICATIONS:
                sp.run(['/usr/bin/notify-send', '-a', app_name, summary, body], env=env, timeout=10)
                time.sleep(.3)

            # Two apps parked (Puck's park key: the focused window into Puck's parking).
            for name in ('Recipe', 'Budget'):
                wid = spawn(name)
                msg('window-focus', wid)
                sp.run([str(PUCKCTL), '--socket', str(puck_socket), 'park'], env=service_env,
                       capture_output=True, timeout=15)
                time.sleep(.8)

            def recorder(path):
                return sp.Popen(['/usr/bin/wf-recorder', '-y', '-o', 'HEADLESS-1', '-c', 'ffv1', '-f', str(path)],
                                env=env, stdout=logs, stderr=logs)

            def stop_recorder(rec):
                rec.send_signal(signal.SIGINT)
                try:
                    rec.wait(15)
                except sp.TimeoutExpired:
                    rec.kill()
                    rec.wait(5)

            def still(name, settle=2.5):
                if only and name not in only:
                    return
                time.sleep(settle)
                tidy()
                raw = base / f'{name}.mkv'
                rec = recorder(raw)
                time.sleep(1.5)
                time.sleep(1)
                stop_recorder(rec)
                sp.run(['/usr/bin/ffmpeg', '-loglevel', 'error', '-y', '-sseof', '-0.5', '-i', str(raw),
                        '-update', '1', '-frames:v', '1', str(out / f'{name}.png')], check=False)
                print('wrote', out / f'{name}.png', flush=True)

            def puck_visible():
                return any(w.get('title') == 'Puck' and w.get('scratchpad') == 'puck'
                           and w.get('scratchpad_visible', w.get('visible', False)) for w in windows())

            def ipc_focus_target():
                puck = [w for w in windows() if w.get('title') == 'Puck']
                return puck[0]['id'] if puck else ''

            # --- The desktop before Puck: one app, nothing else.
            (out / 'windows.json').write_text(json.dumps(windows(), indent=1))
            if puck_visible():
                msg('scratchpad-toggle', 'puck', settle=1.5)
            msg('window-focus', copier)
            still('00-desktop')

            # --- PhaseShift summoned. The letter goes to another workspace first, so it
            # does not show through PhaseShift's see-through parts.
            msg('window-move-to-workspace-silent', 'letter', '--create', settle=.6)
            msg('scratchpad-toggle', 'puck', settle=1)
            puckctl('browser_go', {'address': site + '/guide'})
            time.sleep(4)
            still('01-phaseshift-noctalia', settle=4)

            # --- Themes from the installed Noctalia colour schemes.
            theme_file = base / 'state/noctalia/application-themes/palette.json'
            theme_file.parent.mkdir(parents=True, exist_ok=True)
            for theme in [t.strip() for t in args.themes.split(',') if t.strip()]:
                scheme = find_scheme(theme)
                if not scheme:
                    print('no installed scheme called', theme, flush=True)
                    continue
                theme_file.write_text(json.dumps(to_palette(scheme)))
                still('02-theme-' + theme.lower().replace(' ', '-'), settle=3)
            theme_file.unlink(missing_ok=True)
            time.sleep(2)

            # --- Settings window, each tab.
            ipc('settingsTab', '0')
            sp.run(['/usr/bin/quickshell', 'ipc', '-p', str(SHELL), 'call', 'puck', 'settings'], env=ui_env,
                   capture_output=True, timeout=10)
            for index, tab in enumerate(('layout', 'appearance', 'keys', 'general')):
                ipc('settingsTab', str(index))
                still(f'03-settings-{tab}', settle=2.5)
            ipc('settingsClose')
            time.sleep(1)

            # --- An animation: summon, bring a parked window back, park it again, summon.
            # Each step is captioned; the captions' times are kept beside the recording.
            if not only or 'demo' in only:
                msg('scratchpad-toggle', 'puck', settle=1.5)        # hide
                msg('workspace-switch', 'letter', settle=.8)
                msg('window-focus', copier)
                tidy()
                raw = base / 'demo.mkv'
                rec = recorder(raw)
                begun = time.time()
                captions = []

                def step(text, hold, action=None):
                    """The caption first, then what it describes, then time to look."""
                    captions.append({'start': round(time.time() - begun, 2), 'text': text})
                    time.sleep(.6)
                    if action:
                        action()
                    time.sleep(hold)

                def park():
                    sp.run([str(PUCKCTL), '--socket', str(puck_socket), 'park'], env=service_env,
                           capture_output=True, timeout=15)

                step('Your desktop, with an app open', 2)
                step('Alt+E: PhaseShift slides over everything', 3.5,
                     lambda: msg('scratchpad-toggle', 'puck', settle=0))
                parked = puckctl('list_parked').get('parked') or []
                if parked:
                    step('Click a parked window: it comes back where it was', 3,
                         lambda: puckctl('retrieve', {'window': parked[0]['id']}))
                    step('Alt+Shift+E: park it again (it keeps running)', 2.5, park)
                step('Alt+E again: it waits in PhaseShift, with a live preview', 4,
                     lambda: msg('scratchpad-toggle', 'puck', settle=0))
                captions.append({'start': round(time.time() - begun, 2), 'text': ''})
                stop_recorder(rec)
                shutil.copy(raw, out / 'demo.mkv')
                (out / 'demo-captions.json').write_text(json.dumps(captions, indent=1))
                print('wrote', out / 'demo.mkv', flush=True)

            # --- Other layouts, arranged as in Puck Settings' Layout tab. Each place is
            # {left, top, right, bottom} in parts of the screen; tiles left out are removed
            # (their notes and data stay).
            gap = 6

            def arrange(name, spec):
                snap = puckctl('snapshot')
                dash = snap.get('dashboard') or {}
                modules = dash.get('modules') or []
                print('layout', name, 'before:', sorted(m['kind'] for m in modules), flush=True)
                revision = dash.get('revision')
                wanted, placements = {}, []
                for m in modules:
                    rects = spec.get(m['kind'])
                    if isinstance(rects, list) and rects:
                        wanted[m['id']] = rects.pop(0)
                    elif isinstance(rects, tuple):
                        wanted[m['id']] = rects
                        spec = dict(spec, **{m['kind']: None})
                for m in modules:
                    if m['id'] not in wanted and m['kind'] != 'parked_windows':
                        for _ in range(5):
                            revision = (puckctl('snapshot').get('dashboard') or {}).get('revision')
                            if 'error' not in puckctl('remove', {'revision': revision, 'module': m['id']}):
                                break
                            time.sleep(1)
                left = [m['kind'] for m in (puckctl('snapshot').get('dashboard') or {}).get('modules', [])]
                # Windows of removed tiles closed (only this private desktop's windows: their
                # process ids come from the private Umbriel's own window list).
                for w in windows():
                    app = w.get('app_id') or ''
                    if (('mini_browser' not in left and app.endswith('PuckMiniBrowser'))
                            or ('terminal' not in left and app == 'puck.terminal')) and w.get('pid'):
                        try:
                            os.kill(int(w['pid']), signal.SIGTERM)
                        except OSError:
                            pass
                print('layout', name, 'tiles:', sorted(left), flush=True)
                vw, vh = width - 2 * gap, height - 2 * gap
                for mid, (l, t, r, b) in wanted.items():
                    x, y = round(l * (vw + gap)), round(t * (vh + gap))
                    placements.append({'module': mid, 'placement': {
                        'x': x, 'y': y, 'width': round(r * (vw + gap)) - gap - x,
                        'height': round(b * (vh + gap)) - gap - y},
                        'place': {'left': l, 'top': t, 'right': r, 'bottom': b}})
                for _ in range(5):
                    time.sleep(2)   # the dashboard rearranges after removals; let it finish
                    revision = (puckctl('snapshot').get('dashboard') or {}).get('revision')
                    result = puckctl('arrange', {'revision': revision, 'placements': placements})
                    if 'error' not in result:
                        break
                if 'error' in result:
                    print('layout', name, 'refused:', result['error'][:300], flush=True)
                if not puck_visible():
                    msg('scratchpad-toggle', 'puck', settle=1)
                still('04-layout-' + name, settle=5)

            if not only or any(n.startswith('04-') for n in only):
                if not puck_visible():
                    msg('scratchpad-toggle', 'puck', settle=1.5)
                # Each layout is made on its own run (--only 04-layout-NAME): removed tiles
                # stay removed.
                if not only or '04-layout-calm' in only:
                    # Calm: notes, the parked windows and a few widgets.
                    arrange('calm', {
                        'notes': (0, 0, .6, .25), 'todo': (.6, 0, .8, .25), 'calendar': (.8, 0, 1, .25),
                        'parked_windows': (0, .25, 1, .8),
                        'focus_timer': (0, .8, .25, 1), 'now_playing': (.25, .8, .75, 1),
                        'notifications': (.75, .8, 1, 1)})
                elif '04-layout-workbench' in only:
                    # Workbench: a big terminal and browser under three notes.
                    note_tile = next(m for m in (puckctl('snapshot').get('dashboard') or {}).get('modules', [])
                                     if m['kind'] == 'notes')
                    revision = (puckctl('snapshot').get('dashboard') or {}).get('revision')
                    puckctl('set_notes_count', {'revision': revision, 'module': note_tile['id'], 'count': 3})
                    arrange('workbench', {
                        'notes': (0, 0, .5, .24), 'todo': (.5, 0, .72, .24), 'clipboard': (.72, 0, 1, .24),
                        'terminal': (0, .24, .45, .76), 'mini_browser': (.45, .24, 1, .76),
                        'parked_windows': (0, .76, .6, 1), 'calculator': (.6, .76, .78, 1),
                        'system_monitor': (.78, .76, .88, 1), 'system_toggles': (.88, .76, 1, 1)})

        finally:
            for p in reversed(processes):
                if p.poll() is None:
                    p.terminate()
            for p in processes:
                try:
                    p.wait(5)
                except sp.TimeoutExpired:
                    p.kill()
            marker = f'--user-data-dir={profile}'.encode()
            for entry in Path('/proc').iterdir():
                if entry.name.isdigit():
                    try:
                        if marker in (entry / 'cmdline').read_bytes().split(b'\0'):
                            os.kill(int(entry.name), signal.SIGKILL)
                    except OSError:
                        pass
            pages.shutdown()
            logs.close()
            shutil.copy(base / 'logs.txt', out / 'logs.txt')
        if (out / 'demo-captions.json').exists() and (not only or 'demo' in only):
            make_gif(out)
            print('wrote', out / 'demo.gif', flush=True)


if __name__ == '__main__':
    main()

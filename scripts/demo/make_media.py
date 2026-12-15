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
import platform
from pathlib import Path
import shutil
import signal
import subprocess as sp
import tempfile
import sys
import threading
import time

ROOT = Path(__file__).resolve().parents[2]
SERVICE = ROOT / 'target/debug/puck-service'
PUCKCTL = ROOT / 'target/debug/puckctl'
LAUNCH = ROOT / 'target/debug/puck-launch'

# The terminal tile runs Puck's app launcher. The demo's list is the starting list with
# the trackers in their made-up --demo mode (no network, no location), and Git and Files
# opening made-up folders. The terminal starts the app named in TERMINAL_APP, else
# the menu.
DEMO_TERMINAL = '''#!/bin/sh
cd "$HOME"
app=$(cat "$HOME/terminal-app" 2>/dev/null)
if [ -n "$app" ]; then exec LAUNCH --config "$HOME/launcher.toml" --run "$app"; fi
exec LAUNCH --config "$HOME/launcher.toml"
'''
THEME_APPS = ['opencode', 'Flight tracker', 'Satellite tracker', 'Ambient', 'Bonsai', 'Files']
# Each app's close-up (the terminal tile alone), for the README's terminal apps table.
APP_IMAGES = {'opencode': 'opencode', 'Flight tracker': 'flights', 'Satellite tracker': 'satellites',
              'Ambient': 'ambient', 'Bonsai': 'bonsai', 'Files': 'yazi', 'Git': 'lazygit', '': 'menu'}
DOCUMENTS = {
    'Recipes/lemon-pasta.md': '# Lemon pasta\n\nServes 2.\n',
    'Recipes/flatbread.md': '# Flatbread\n\n250 g flour, water, salt.\n',
    'Trip/itinerary.md': '# Trip\n\nTrain 08:42, platform 3.\n',
    'Trip/packing.md': '- boots\n- rain jacket\n- charger\n',
    'Budget 2027.csv': 'Month,Rent,Food\nJanuary,900,310\n',
    'Talk outline.md': '1. Why a second desk\n2. Parking, not closing\n',
    'garden-club-letter.txt': 'Dear neighbours,\n\nThe community garden opens again on Saturday.\n',
}


def demo_project(base, env):
    """A small made-up Git project for lazygit and opencode, with a few commits."""
    project = base / 'demo-project'
    (project / 'src').mkdir(parents=True)
    git_env = dict(env, GIT_AUTHOR_NAME='Demo', GIT_AUTHOR_EMAIL='demo@example.org',
                   GIT_COMMITTER_NAME='Demo', GIT_COMMITTER_EMAIL='demo@example.org',
                   GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1')
    git = lambda *a, day=1: sp.run(['git', '-C', str(project), *a], env=dict(
        git_env, GIT_AUTHOR_DATE=f'2026-12-{day:02d}T10:00:00', GIT_COMMITTER_DATE=f'2026-12-{day:02d}T10:00:00'),
        check=True, capture_output=True)
    git('init', '-q', '-b', 'main')
    steps = [
        ('README.md', '# Garden planner\n\nPlan what to sow, and when.\n', 'Start the garden planner'),
        ('src/plants.py', 'PLANTS = ["basil", "tomato", "lettuce"]\n', 'List the first plants'),
        ('src/calendar.py', 'def sow_month(plant):\n    return {"basil": 4, "tomato": 3}.get(plant)\n',
         'Add sowing months'),
        ('src/plants.py', 'PLANTS = ["basil", "tomato", "lettuce", "beans"]\n', 'Add beans'),
    ]
    for day, (name, text, message) in enumerate(steps, start=2):
        (project / name).write_text(text)
        git('add', name, day=day)
        git('commit', '-q', '-m', message, day=day)
    (project / 'src/calendar.py').write_text(
        'def sow_month(plant):\n    return {"basil": 4, "tomato": 3, "beans": 5}.get(plant)\n')
    (project / 'NOTES.md').write_text('Ideas: a frost warning.\n')


# lazygit shows its "breaking changes" notice once per new version it sees.
LAZYGIT_VERSION = next((part.split('=', 1)[1] for part in sp.run(
    ['lazygit', '--version'], capture_output=True, text=True).stdout.split(', ')
    if part.startswith('version=')), '0') if shutil.which('lazygit') else '0'


# Runs a terminal app and types KEYS into it after DELAY seconds, as a person would
# (the flight tracker has no option for its map style). The terminal's size is passed on.
KEYS_AFTER = '''import fcntl, os, pty, signal, sys, termios, threading, time
delay, keys, argv = float(sys.argv[1]), sys.argv[2].encode(), sys.argv[3:]
master = []
def size(*_):
    if master:
        try:
            fcntl.ioctl(master[0], termios.TIOCSWINSZ, fcntl.ioctl(0, termios.TIOCGWINSZ, bytes(8)))
        except OSError:
            pass
signal.signal(signal.SIGWINCH, size)
def later():
    time.sleep(delay)
    for key in keys:
        os.write(master[0], bytes([key]))
        time.sleep(.4)
def read(fd):
    if not master:
        master.append(fd)
        size()
        threading.Thread(target=later, daemon=True).start()
    return os.read(fd, 65536)
pty.spawn(argv, read)
'''


def demo_launcher(base):
    text = (ROOT / 'crates/puck-launch/apps/launcher.toml').read_text()
    (base / 'keys-after.py').write_text(KEYS_AFTER)
    flights = ['/usr/bin/python3', str(base / 'keys-after.py'), '3', 'mm',
               str(ROOT / 'target/debug/puck-flights'), '--demo']
    for a, b in [('command = ["puck-flights"]', 'command = ' + json.dumps(flights)),
                 ('command = ["puck-satellites"]', 'command = ["puck-satellites", "--demo"]'),
                 ('command = ["lazygit"]', 'command = ["lazygit", "-p", "~/demo-project"]'),
                 ('command = ["cbonsai", "--live", "--infinite"]',
                  # (started once the window has its tile's size: cbonsai draws for the size it starts at)
                  'command = ["sh", "-c", "sleep 2; exec cbonsai --live --infinite --seed 3 --life 40"]'),
                 ('command = ["yazi"]', 'command = ["yazi", "~/Documents/Recipes"]'),
                 ('command = ["opencode"]', 'command = ["opencode", "~/demo-project"]')]:
        assert a in text, a
        text = text.replace(a, b)
    (base / 'launcher.toml').write_text(text)
    # yazi's file icons need a Nerd Font, which a stock desktop does not have: plain names.
    (base / 'config/yazi').mkdir(parents=True, exist_ok=True)
    (base / 'config/yazi/theme.toml').write_text(
        '[icon]\nglobs = []\ndirs = []\nfiles = []\nexts = []\nconds = []\n')
    # lazygit: its first-run message already seen, and no command log.
    for folder in ('config/lazygit', 'state/lazygit'):
        (base / folder).mkdir(parents=True, exist_ok=True)
        (base / folder / 'state.yml').write_text('startuppopupversion: 99\nlastversion: ' + LAZYGIT_VERSION + '\n')
    (base / 'config/lazygit/config.yml').write_text('gui:\n  showCommandLog: false\nupdate:\n  method: never\n')
    # opencode: its "system" theme, which uses the terminal's colours (and so the theme's).
    (base / 'config/opencode').mkdir(parents=True, exist_ok=True)
    (base / 'config/opencode/opencode.json').write_text(
        '{"$schema": "https://opencode.ai/config.json", "theme": "system", "autoupdate": false}\n')
    for name, body in DOCUMENTS.items():
        (base / 'Documents' / name).parent.mkdir(parents=True, exist_ok=True)
        (base / 'Documents' / name).write_text(body)
    script = base / 'demo-terminal.sh'
    script.write_text(DEMO_TERMINAL.replace('LAUNCH', str(LAUNCH)))
    script.chmod(0o755)
    return script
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
         'git switch -c new-idea', 'IMAGE cover', 'Seats 14A and 14B',
         'https://github.com/noctalia-dev/noctalia', 'sudo dnf install fastfetch lazygit yazi',
         'IMAGE wallpaper', 'Table for four, Friday 19:30, under Sam', '#7fb4ca',
         'The quick brown fox jumps over the lazy dog', 'IMAGE chart',
         'Train 08:42, platform 3', 'flatpak update', 'Ask Ada about the garden rota']
NOTIFICATIONS = [('Calendar', 'Design review in 15 minutes', 'Room 2 · with Ada and Lin'),
                 ('Downloads', 'Download finished', 'field-recordings.zip'),
                 ('Chat', 'Sam', 'Slides look great, see you at 3!')]

APP = '''import gi, sys
gi.require_version('Gtk', '4.0')
from gi.repository import Gtk, GLib
import os
name, title, width, height, text, typing = sys.argv[1:7]
app = Gtk.Application(application_id='org.example.Demo' + name)
def activate(app):
    win = Gtk.ApplicationWindow(application=app, title=title)
    win.set_default_size(int(width), int(height))
    view = Gtk.TextView(editable=True, cursor_visible=True, wrap_mode=Gtk.WrapMode.WORD,
                        left_margin=28, right_margin=28, top_margin=24)
    buffer = view.get_buffer()
    buffer.set_text(text.replace('|', '\\n'))
    buffer.place_cursor(buffer.get_end_iter())
    queue = []
    def tick():
        # Text to type arrives as a file; it is typed like a person would, then removed.
        if not queue and os.path.exists(typing):
            queue.extend(open(typing).read().replace('|', '\\n'))
            os.remove(typing)
        if queue:
            buffer.insert(buffer.get_end_iter(), queue.pop(0))
            buffer.place_cursor(buffer.get_end_iter())
        return True
    GLib.timeout_add(70, tick)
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


def config(width, height, output='HEADLESS-1', workshop=False):
    # Workshop: Puck's CRT tube for the terminal (selected by Puck at run time), shown
    # in captures as on screen, as deploy/umbriel/puck.toml sets it.
    tube = (f'''[include.optional]
files = ["{ROOT}/deploy/umbriel/effects/puck-crt/effect.toml"]
[effects]
in_capture = true
''' if workshop else '')
    return tube + f'''[general]
autostart = []
[animation]
enabled = false
[input.focus]
follows_mouse = "off"
[output.{output}]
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


# Noctalia's top bar in the demo desktop, laid out like the author's: control centre,
# taskbar and audio visualiser on the left; the Umbriel companion, network, battery and
# session on the right. Only the bar's layout and look are set here; everything that
# would hold or show someone's data (location, calendars, clipboard and notification
# history, wallpapers, plugins' settings) is left at Noctalia's empty defaults or off,
# and the setup wizard, notifications daemon, clipboard, polkit agent, wallpaper and
# desktop widgets are off so they don't compete with the demo's own.
NOCTALIA_CONFIG = """[bar]
order = ["default"]

[bar.default]
background_opacity = 1.0
border_width = 2.0
capsule_thickness = 0.55
end = ["umbriel-companion", "network", "battery", "session"]
margin_edge = 3
margin_ends = 3
radius = 0
start = ["control-center", "taskbar", "audio_visualizer"]
widget_spacing = 14
compositor_blur = false

[widget.audio_visualizer]
color_2 = "tertiary"

[widget.battery]
show_label = false

[widget.network]
show_label = false

[widget.taskbar]
colorize_icons = false
group_by_workspace = true
prefer_symbolic_icons = false
workspace_label_placement = "inside"

[widget.umbriel-companion]
type = "noctalia/umbriel-companion:bar"

[plugins]
enabled = ["noctalia/umbriel-companion"]

[theme]
mode = "dark"
source = "custom"
custom_palette = "PALETTE"
sync_color_scheme = false

[theme.templates]
builtin_ids = []
community_ids = []

[shell]
setup_wizard_enabled = false
polkit_agent = false
clipboard_enabled = false

[notification]
enable_daemon = false

[wallpaper]
enabled = false

[desktop_widgets]
enabled = false
"""
NOCTALIA_PLUGIN = Path.home() / '.local/state/noctalia/plugins/materialized/official/umbriel-companion'


def find_scheme_path(name):
    for folder in PALETTE_DIRS:
        for path in sorted(folder.glob('*.json')) if folder.exists() else []:
            if path.stem.replace('%20', ' ').lower().removeprefix('oma ') == name.lower():
                return path
    return None


def noctalia_bar(base, theme):
    """Writes the demo bar's settings for one colour scheme; Noctalia reloads them."""
    folder = base / 'config/noctalia'
    (folder / 'palettes').mkdir(parents=True, exist_ok=True)
    source = find_scheme_path(theme)
    palette = 'Noctalia'
    if source:
        palette = source.stem.replace('%20', ' ')
        shutil.copy(source, folder / 'palettes' / source.name)
    (folder / 'demo-bar.toml').write_text(NOCTALIA_CONFIG.replace('PALETTE', palette))


def find_scheme(name):
    for folder in PALETTE_DIRS:
        for path in sorted(folder.glob('*.json')) if folder.exists() else []:
            stem = path.stem.replace('%20', ' ')
            if stem.lower().removeprefix('oma ') == name.lower():
                data = json.loads(path.read_text())
                return data.get('dark') or data
    return None


def scheme_path(name):
    for folder in PALETTE_DIRS:
        for path in sorted(folder.glob('*.json')) if folder.exists() else []:
            if path.stem.replace('%20', ' ').lower().removeprefix('oma ') == name.lower():
                return path
    return None


ALACRITTY_TEMPLATE = Path('/usr/share/noctalia/assets/templates/alacritty/alacritty.toml')

# The docked terminal's own settings in the private home, like a themed desktop's: the
# colours are a file that Noctalia renders from the colour scheme, imported here.
ALACRITTY_CONFIG = """[general]
import = ["THEME"]
live_config_reload = true

[window]
padding = { x = 10, y = 8 }
"""

# fastfetch as shown in the docked terminal: colours by terminal palette name, so it
# follows the theme. No user, machine or hardware names: only made-up or general lines.
FASTFETCH_CONFIG = {
    'logo': {'type': 'builtin', 'source': 'Fedora_small', 'position': 'top',
             'color': {'1': 'blue', '2': 'cyan'}},
    'display': {'color': {'keys': 'blue', 'title': 'blue'}, 'separator': '  '},
    'modules': [
        {'type': 'custom', 'format': '{#1;34}demo{#0}@{#1;34}phaseshift'},
        'separator',
        {'type': 'os', 'key': 'os', 'format': '{name} {version-id}'},
        {'type': 'custom', 'key': 'kernel', 'format': 'Linux ' + platform.release().split('-')[0]},
        {'type': 'custom', 'key': 'wm', 'format': 'Umbriel'},
        {'type': 'custom', 'key': 'shell', 'format': 'bash'},
        {'type': 'custom', 'key': 'term', 'format': 'Alacritty'},
        {'type': 'custom', 'key': 'theme', 'format': 'Noctalia'},
        'break',
        {'type': 'colors', 'symbol': 'circle'},
    ],
}


# Real websites for the Mini browser, one per image. Sites in some countries open
# behind a cookie wall or a banner; prepare_browser answers those once, in the demo's
# own throwaway profile, the way a visitor would (always the "reject" choice).
SITES = {
    'github': 'https://github.com/noctalia-dev/noctalia',
    'youtube': 'https://www.youtube.com/',
    'google': 'https://www.google.com/',
    'poolsuite': 'https://poolsuite.net/',
}
THEME_SITES = ['youtube', 'google', 'github', 'youtube', 'google', 'github']
DISMISS_JS = r"""(() => {
  const words = /^(reject all|reject non-essential|close|dismiss|maybe later|no thanks)$/i;
  let n = 0;
  for (const b of document.querySelectorAll('button, [role=button], a.close, .close-button')) {
    const label = (b.innerText || b.getAttribute('aria-label') || '').trim();
    if (words.test(label) && b.offsetParent !== null) { b.click(); ++n; }
  }
  return n;
})()"""


def prepare_browser(profile, env):
    """Opens the demo's Mini browser profile once in a hidden Chromium, answers each
    site's cookie question with "reject", closes banners, and quits, so the choices
    are saved in the profile Puck then uses. Talks to Chromium over its DevTools pipe."""
    profile.mkdir(parents=True, exist_ok=True)
    import fcntl

    def high(fd):       # clear of 3 and 4, which Chromium's ends are moved to below
        moved = fcntl.fcntl(fd, fcntl.F_DUPFD, 10)
        os.close(fd)
        return moved
    to_chrome, from_us = map(high, os.pipe())
    to_us, from_chrome = map(high, os.pipe())

    def fds():
        os.dup2(to_chrome, 3)
        os.dup2(from_chrome, 4)
        os.set_inheritable(3, True)
        os.set_inheritable(4, True)
    chrome = sp.Popen(['/usr/bin/chromium-browser', '--headless=new', f'--user-data-dir={profile}',
                       '--profile-directory=PuckMiniBrowser', '--remote-debugging-pipe',
                       '--no-first-run', '--no-default-browser-check', '--window-size=1040,560',
                       'about:blank'],
                      env={k: v for k, v in env.items() if k != 'WAYLAND_DISPLAY'},
                      close_fds=False, preexec_fn=fds,     # (closing would undo fds())
                      stdout=sp.DEVNULL, stderr=sp.DEVNULL)
    os.close(to_chrome)
    os.close(from_chrome)
    out, buffer, counter = os.fdopen(from_us, 'wb'), b'', [0]

    def call(method, params=None, session=None, timeout=30):
        nonlocal buffer
        counter[0] += 1
        message = {'id': counter[0], 'method': method, 'params': params or {}}
        if session:
            message['sessionId'] = session
        out.write(json.dumps(message).encode() + b'\0')
        out.flush()
        end = time.time() + timeout
        while time.time() < end:
            while b'\0' in buffer:
                raw, buffer = buffer.split(b'\0', 1)
                reply = json.loads(raw)
                if reply.get('id') == counter[0]:
                    return reply.get('result', reply.get('error'))
            import select
            if select.select([to_us], [], [], 1)[0]:
                chunk = os.read(to_us, 65536)
                if not chunk:
                    return None
                buffer += chunk
        return None
    try:
        targets = call('Target.getTargets')
        assert targets, 'Chromium did not answer on its DevTools pipe'
        page = next(t['targetId'] for t in targets['targetInfos'] if t['type'] == 'page')
        session = call('Target.attachToTarget', {'targetId': page, 'flatten': True})['sessionId']
        for name, url in SITES.items():
            call('Page.navigate', {'url': url}, session)
            time.sleep(6)
            clicked = 0
            for attempt in range(10):     # a slow page shows its question late
                result = call('Runtime.evaluate', {'expression': DISMISS_JS, 'returnByValue': True}, session) or {}
                clicked += (result.get('result') or {}).get('value') or 0
                time.sleep(2)
                if clicked and attempt >= 2:
                    break
            print('prepared', name, 'buttons pressed:', clicked, flush=True)
        call('Browser.close')
    except Exception as error:      # the images still come out, perhaps with a banner
        print('preparing the browser failed:', error, flush=True)
    finally:
        try:
            chrome.wait(timeout=15)
        except sp.TimeoutExpired:
            chrome.kill()
        out.close()
        os.close(to_us)
        # Chromium's helper processes can outlive it for a moment; Puck will not start a
        # browser on a profile another Chromium still holds. Only this demo's own
        # profile folder is matched.
        for _ in range(30):
            left = sp.run(['pgrep', '-f', f'--user-data-dir={profile}'], capture_output=True, text=True).stdout.split()
            if not left:
                break
            if _ == 10:
                for pid in left:
                    try:
                        os.kill(int(pid), signal.SIGTERM)
                    except OSError:
                        pass
            time.sleep(.5)
        print('browser profile free:', not left, flush=True)


def terminal_colours(base, env, name):
    """Render Noctalia's Alacritty template from the scheme `name` into the private home."""
    path = scheme_path(name)
    if not path or not ALACRITTY_TEMPLATE.exists():
        return False
    target = base / 'config/alacritty/themes/noctalia.toml'
    target.parent.mkdir(parents=True, exist_ok=True)
    fresh = target.with_suffix('.new')
    sp.run(['/usr/bin/noctalia', 'theme', '--theme-json', str(path), '--dark',
            '-r', f'{ALACRITTY_TEMPLATE}:{fresh}'], env=env, capture_output=True, timeout=30)
    if not fresh.exists():
        return False
    fresh.replace(target)       # one change, so Alacritty reloads once
    return True


def wait_for(get, predicate, timeout=8, interval=.15):
    deadline = time.time() + timeout
    value = get()
    while not predicate(value) and time.time() < deadline:
        time.sleep(interval)
        value = get()
    return value


def make_gif(folder, width=1280, fps=12, name='demo', webp=False):
    """NAME.mkv + NAME-captions.json → NAME.gif, each step captioned at the bottom.
    With webp, NAME.webp instead: an animated WebP keeps every colour (the Workshop's
    paper and wood band badly in a GIF's 256)."""
    captions = json.loads((folder / f'{name}-captions.json').read_text())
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
    if webp:
        sp.run(['/usr/bin/ffmpeg', '-loglevel', 'error', '-y', '-i', str(folder / f'{name}.mkv'), '-vf', chain,
                '-c:v', 'libwebp', '-quality', '65', '-compression_level', '6', '-loop', '0',
                str(folder / f'{name}.webp')], check=True)
        return
    sp.run(['/usr/bin/ffmpeg', '-loglevel', 'error', '-y', '-i', str(folder / f'{name}.mkv'), '-vf',
            chain + ',split[a][b];[a]palettegen=max_colors=160:stats_mode=diff[p];'
                    '[b][p]paletteuse=dither=sierra2_4a:diff_mode=rectangle',
            '-loop', '0', str(folder / f'{name}.gif')], check=True)


STUDIO_HELP = """Commands (type one, then Enter):
  theme NAME        colours for Puck, the bar and the terminal, e.g. theme Gruvbox
                    (theme Noctalia for the default; themes: list them)
  app NAME          what the terminal shows, e.g. app Flight tracker, app Bonsai
                    (app menu for the launcher's list)
  site NAME         the mini browser: github, youtube, google, or a web address
  show / hide       PhaseShift on or off
  layout NAME       default, browser, terminal or parked (every tile kept, moved)
  notes N           how many note cards (1-12)
  zoom out|in|reset the mini browser's zoom (as Ctrl+minus / Ctrl+plus / Ctrl+0)
  snap NAME         save the whole screen as OUT/NAME.png
  snapterm NAME     save only the terminal tile as OUT/NAME.png
  help, quit
Everything else, do by hand in the window: scroll, click, type. The data is made up;
nothing here is yours. Commands can also be written to STUDIO_FIFO."""

STUDIO_FIFO = Path('/tmp/puck-tests/studio.fifo')

# Layouts for the studio: every tile kept, only moved, so any can follow any other.
# Each tile: (left, top, right, bottom) as fractions of PhaseShift.
STUDIO_LAYOUTS = {
    'browser': {   # the mini browser large in the middle
        'notes': (0, 0, .45, .26), 'todo': (.45, 0, .65, .26), 'calendar': (.65, 0, .82, .26),
        'notifications': (.82, 0, 1, .26),
        'system_toggles': (0, .26, .07, .78), 'clipboard': (.07, .26, .22, .78),
        'mini_browser': (.22, .26, .52, .78), 'terminal': (.52, .26, .78, .78),
        'parked_windows': (.78, .26, 1, .78),
        'calculator': (0, .78, .16, 1), 'system_monitor': (.16, .78, .3, 1), 'focus_timer': (.3, .78, .48, 1),
        'now_playing': (.48, .78, .75, 1), 'file_shelf': (.75, .78, 1, 1)},
    'terminal': {  # the terminal large, for the trackers and visuals
        'system_toggles': (0, 0, .07, .5), 'system_monitor': (0, .5, .07, 1),
        'clipboard': (.07, 0, .2, .65), 'file_shelf': (.07, .65, .2, 1),
        'notes': (.2, 0, .62, .24), 'terminal': (.2, .24, .62, .78), 'mini_browser': (.62, 0, .82, .78),
        'todo': (.82, 0, 1, .3), 'calendar': (.82, .3, 1, .55), 'notifications': (.82, .55, 1, .78),
        'parked_windows': (.2, .78, .5, 1), 'calculator': (.5, .78, .62, 1), 'focus_timer': (.62, .78, .75, 1),
        'now_playing': (.75, .78, 1, 1)},
    'parked': {    # the parked windows large: PhaseShift as a place for open work
        'notes': (0, 0, .55, .25), 'clipboard': (.55, 0, .75, .25), 'todo': (.75, 0, 1, .25),
        'system_toggles': (0, .25, .07, .75), 'parked_windows': (.07, .25, .56, .75),
        'mini_browser': (.56, .25, .76, .75), 'terminal': (.76, .25, 1, .75),
        'system_monitor': (0, .75, .12, 1), 'calculator': (.12, .75, .26, 1), 'focus_timer': (.26, .75, .42, 1),
        'now_playing': (.42, .75, .64, 1), 'calendar': (.64, .75, .8, 1), 'notifications': (.8, .75, .92, 1),
        'file_shelf': (.92, .75, 1, 1)},
}
KEY_ZOOM = {'out': '12', 'in': '13', 'reset': '11'}    # evdev: minus, equal, 0"""


def run_studio(scope):
    """The demo, left open for a person to adjust and snap (make_media.py --studio)."""
    s = type('Scope', (), scope)
    base, out, windows, msg, ipc = s.base, s.out, s.windows, s.msg, s.ipc
    theme_file = base / 'state/noctalia/application-themes/palette.json'
    theme_file.parent.mkdir(parents=True, exist_ok=True)
    current = {'app': ''}

    def set_theme(name):
        if name.lower() == 'noctalia':
            theme_file.unlink(missing_ok=True)
        else:
            scheme = find_scheme(name)
            if not scheme:
                print('No installed colour scheme called', repr(name), '- try: themes', flush=True)
                return
            theme_file.write_text(json.dumps(to_palette(scheme)))
        terminal_colours(base, s.env, name)
        noctalia_bar(base, name)
        s.terminal_app(current['app'], wait=3)       # the terminal takes its new colours

    msg('window-move-to-workspace-silent', 'letter', '--create', settle=.6)
    if not s.puck_visible():
        msg('scratchpad-toggle', 'puck', settle=1)
    s.show_site('github')
    s.terminal_app('', wait=2)
    print('\nThe demo is open' + (' in its window.' if not scope.get('args').studio_headless else '.'), flush=True)
    print(STUDIO_HELP.replace('STUDIO_FIFO', str(STUDIO_FIFO)), flush=True)
    import queue
    commands = queue.Queue()

    def from_tab():
        while True:
            try:
                commands.put(('', input('studio> ').strip()))
            except EOFError:
                commands.put(('', 'quit'))
                return

    def from_pipe():
        STUDIO_FIFO.unlink(missing_ok=True)
        os.mkfifo(STUDIO_FIFO, 0o600)
        while True:
            with open(STUDIO_FIFO) as pipe:
                for text in pipe:
                    if text.strip():
                        commands.put(('(sent to the studio) ', text.strip()))
    threading.Thread(target=from_tab, daemon=True).start()
    threading.Thread(target=from_pipe, daemon=True).start()
    keyboard = None
    try:
        sys.path.insert(0, str(ROOT / 'tests/support'))
        from wayland_clients import compile_clients
        keyboard = compile_clients(base)[1]
    except Exception as error:   # zoom then says it cannot
        print('(zoom unavailable:', str(error)[:120] + ')', flush=True)

    def set_layout(name):
        dash = s.puckctl('snapshot').get('dashboard') or {}
        if name == 'default':
            result = s.puckctl('reset_layout', {'revision': dash.get('revision')})
        else:
            spec = STUDIO_LAYOUTS[name]
            puck = next((w for w in windows() if w.get('title') == 'Puck'), {})
            gap, (vw, vh) = 6, (puck.get('w', s.width) - 12, puck.get('h', s.height) - 12)
            placements = []
            for m in dash.get('modules') or []:
                if m['kind'] in spec:
                    l, tp, r, b = spec[m['kind']]
                    x, y = round(l * (vw + gap)), round(tp * (vh + gap))
                    placements.append({'module': m['id'], 'place': {'left': l, 'top': tp, 'right': r, 'bottom': b},
                                       'placement': {'x': x, 'y': y, 'width': round(r * (vw + gap)) - gap - x,
                                                     'height': round(b * (vh + gap)) - gap - y}})
            result = s.puckctl('arrange', {'revision': dash.get('revision'), 'placements': placements})
        print('layout', name + ':', 'refused: ' + str(result['error'])[:300] if 'error' in result else 'done',
              flush=True)

    while True:
        source, line = commands.get()
        if source:
            print(source + line, flush=True)
        word, _, rest = line.partition(' ')
        word, rest = word.lower(), rest.strip()
        if word in ('quit', 'exit', 'q'):
            break
        elif word == 'help' or not word:
            print(STUDIO_HELP)
        elif word == 'themes':
            print(', '.join(sorted({p.stem.replace('%20', ' ').removeprefix('oma ')
                                    for d in PALETTE_DIRS if d.exists() for p in d.glob('*.json')})))
        elif word == 'theme' and rest:
            set_theme(rest)
        elif word == 'app':
            current['app'] = '' if rest.lower() in ('', 'menu') else rest
            s.terminal_app(current['app'], wait=2)
        elif word == 'site' and rest:
            if rest in SITES:
                s.show_site(rest, wait=2)
            else:
                s.puckctl('browser_go', {'address': rest})
        elif word == 'layout' and (rest in STUDIO_LAYOUTS or rest == 'default'):
            set_layout(rest)
        elif word == 'notes' and rest.isdigit():
            note = next((m for m in (s.puckctl('snapshot').get('dashboard') or {}).get('modules', [])
                         if m['kind'] == 'notes'), None)
            if note:
                revision = (s.puckctl('snapshot').get('dashboard') or {}).get('revision')
                print(s.puckctl('set_notes_count', {'revision': revision, 'module': note['id'],
                                                    'count': int(rest)}).get('error', 'notes: done'), flush=True)
        elif word == 'zoom' and rest in KEY_ZOOM:
            if not keyboard:
                print('zoom is unavailable here; use Ctrl+minus in the window', flush=True)
            else:
                s.puckctl('browser_focus')
                time.sleep(.5)
                sp.run([str(keyboard), str(s.width), str(s.height), 'keyboard-only', 'mod', 'control',
                        'tap', KEY_ZOOM[rest], 'mod', 'none'], env=s.env, capture_output=True, timeout=10)
                print('zoom', rest + ': done', flush=True)
        elif word in ('show', 'hide'):
            if (word == 'show') != s.puck_visible():
                msg('scratchpad-toggle', 'puck', settle=1)
        elif word == 'snap' and rest:
            s.still(rest, settle=.5)
        elif word == 'snapterm' and rest:
            s.still('_term', settle=.5)
            rect = json.loads(ipc('itemRect', 'tile_terminal') or 'null')
            window = next((w for w in windows() if w.get('title') == 'Puck'), {})
            if rect:
                x, y, w, h = (round(rect[k]) for k in ('x', 'y', 'width', 'height'))
                sp.run(['magick', str(out / '_term.png'), '-crop',
                        f'{w}x{h}+{x + int(window.get("x", 0))}+{y + int(window.get("y", 0))}', '+repage',
                        str(out / f'{rest}.png')], check=False)
                (out / '_term.png').unlink(missing_ok=True)
                print('wrote', out / f'{rest}.png', flush=True)
        else:
            print('Not a command:', repr(line), '- type help', flush=True)


# --- The Workshop theme: one picture and a short recording ------------------------------
WORKSHOP_NOTES = [('Plants', 'Water the fern on Sunday\nRepot the basil\nCompost run')]
WORKSHOP_LETTERS = [('Garden club', 'Seed swap on Saturday', 'Bring spares, take what you need'),
                    ('Library', 'Your books are due Friday', 'The Peregrine, A Pattern Language'),
                    ('Bike shop', 'Your bike is ready', 'Collect any time before 6'),
                    ('Chat', 'Lin', 'Found the cabin photos, sending tonight'),
                    ('Weather', 'Rain from 3 pm', 'Take the umbrella')]
# The parked browser window: the project's own public page, nothing signed in.
WORKSHOP_GITHUB = 'https://github.com/buffakee/phaseshift'


# Workshop settings for the pictures: a smaller terminal text size, and the terminal
# colours of whoever runs this, if Noctalia has rendered them for Alacritty (colour
# values only).
WORKSHOP_STYLE = {'version': 1, 'theme': 'workshop', 'terminal_font_size': 7.7}
WORKSHOP_TERMINAL_COLOURS = HOME / '.config/alacritty/themes/noctalia.toml'
WORKSHOP_ZOOM = {'poolsuite.net': -1.2239}     # 80 % (Chromium's zoom levels are powers of 1.2)


def workshop_zoom(profile):
    """The Mini browser's zoom for Poolsuite, saved in its (closed) profile, as a person's
    Ctrl+minus would be."""
    prefs_path = profile / 'PuckMiniBrowser/Preferences'
    prefs = json.loads(prefs_path.read_text()) if prefs_path.exists() else {}
    hosts = prefs.setdefault('partition', {}).setdefault('per_host_zoom_levels', {}).setdefault('x', {})
    for host, level in WORKSHOP_ZOOM.items():
        hosts[host] = {'last_modified': '13380000000000000', 'zoom_level': level}
    prefs_path.parent.mkdir(parents=True, exist_ok=True)
    prefs_path.write_text(json.dumps(prefs))


def workshop_scene(scope):
    """The Workshop desk at its most complete: the flight tracker (Ortho 3D) in the CRT
    terminal, Poolsuite in the Mini browser, the project's GitHub page parked beside two
    made-up apps; everything else made up. Writes OUT/workshop.png and OUT/workshop.webp."""
    s = type('Scope', (), scope)
    base, out, msg, puckctl, windows = s.base, s.out, s.msg, s.puckctl, s.windows
    for title, text in WORKSHOP_NOTES:
        dash = puckctl('snapshot').get('dashboard') or {}
        note = next((m for m in dash.get('modules', []) if m['kind'] == 'notes'), None)
        if note:
            puckctl('set_notes_count', {'revision': dash.get('revision'), 'module': note['id'],
                                        'count': len(NOTES) + len(WORKSHOP_NOTES)})
        made = puckctl('create_note', {'slot': len(NOTES), 'text': text})
        if 'note' in made:
            puckctl('title_note', {'note': made['note'], 'title': title})
    for app_name, summary, body in WORKSHOP_LETTERS:
        sp.run(['/usr/bin/notify-send', '-a', app_name, summary, body], env=s.env, timeout=10)
        time.sleep(.3)
    plan = base / 'Documents/Garden plan.pdf'
    sp.run(['/usr/bin/magick', '-size', '595x842', 'xc:white', '-pointsize', '28',
            '-annotate', '+60+100', 'Garden plan', str(plan)], check=False)
    print('shelf:', puckctl('shelf_add', {'files': [str(plan)]}).get('added'), flush=True)

    if WORKSHOP_TERMINAL_COLOURS.exists():
        shutil.copy(WORKSHOP_TERMINAL_COLOURS, base / 'config/alacritty/themes/noctalia.toml')

    def park_titled(match, timeout=20):
        found = wait_for(lambda: [w for w in windows() if match in (w.get('title') or '')], bool, timeout=timeout)
        time.sleep(3)
        if not found:
            print('no window called', match, flush=True)
            return
        msg('window-focus', found[-1]['id'])
        sp.run([str(PUCKCTL), '--socket', str(s.puck_socket), 'park'], env=s.service_env,
               capture_output=True, timeout=15)
        time.sleep(1)

    # Two dark made-up windows (white ones look like blank paper on the cork board):
    # lazygit on the made-up project, in a terminal of its own, and the recipe in a
    # dark text editor.
    s.start(['/usr/bin/alacritty', '--class', 'org.example.DemoGit', '-T', 'lazygit — garden-planner',
             '-o', 'window.dimensions.columns=118', '-o', 'window.dimensions.lines=34',
             '-e', 'lazygit', '-p', str(base / 'demo-project')])
    park_titled('lazygit')
    title, w, h, text = APPS['Recipe']
    s.start(['/usr/bin/python3', str(base / 'app.py'), 'Recipe', title, str(w), str(h), text,
             str(base / 'type-Recipe.txt')], dict(s.env, GTK_THEME='Adwaita:dark', ADW_DEBUG_COLOR_SCHEME='prefer-dark'))
    park_titled('Lemon pasta')

    # The project's GitHub page in a browser window of its own (its own fresh profile),
    # parked like any other window.
    github_profile = base / 'github-browser'
    s.start(['/usr/bin/chromium-browser', f'--user-data-dir={github_profile}', '--ozone-platform=wayland',
             '--no-first-run', '--no-default-browser-check', '--password-store=basic', '--force-dark-mode',
             '--enable-features=WebUIDarkMode', '--window-size=1500,1000', '--new-window', WORKSHOP_GITHUB])
    found = wait_for(lambda: [w for w in windows() if 'phaseshift' in (w.get('title') or '')], bool, timeout=40)
    time.sleep(4)
    if found:
        msg('window-focus', found[-1]['id'])
        sp.run([str(PUCKCTL), '--socket', str(s.puck_socket), 'park'], env=s.service_env,
               capture_output=True, timeout=15)
        time.sleep(1)
    else:
        print('the GitHub window did not open', flush=True)

    msg('window-move-to-workspace-silent', 'letter', '--create', settle=.6)
    if not s.puck_visible():
        msg('scratchpad-toggle', 'puck', settle=1)
    s.show_site('poolsuite', wait=10)
    s.terminal_app('Flight tracker', wait=14)      # the tracker turns to Ortho 3D after 3 s
    s.still('workshop', settle=3)

    # The recording: the desktop with one app, PhaseShift summoned, a moment on the desk.
    msg('scratchpad-toggle', 'puck', settle=1.5)
    msg('workspace-switch', 'letter', settle=.8)
    msg('window-focus', s.copier)
    s.tidy()
    raw = base / 'workshop.mkv'
    rec = s.recorder(raw)
    begun = time.time()
    captions = [{'start': 0, 'text': 'Your desktop, with an app open'}]
    time.sleep(2.6)
    captions.append({'start': round(time.time() - begun, 2), 'text': 'Alt+E: the Workshop desk'})
    time.sleep(.6)
    msg('scratchpad-toggle', 'puck', settle=0)
    time.sleep(7)
    captions.append({'start': round(time.time() - begun, 2), 'text': ''})
    s.stop_recorder(rec)
    shutil.copy(raw, out / 'workshop.mkv')
    (out / 'workshop-captions.json').write_text(json.dumps(captions, indent=1))
    make_gif(out, fps=10, name='workshop', webp=True)
    print('wrote', out / 'workshop.webp', flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('out', type=Path)
    parser.add_argument('--size', default='1920x1080')
    parser.add_argument('--only', default='')
    parser.add_argument('--gif-only', action='store_true', help='only turn OUT/demo.mkv into OUT/demo.gif')
    parser.add_argument('--themes', default='Tokyo Night,Catppuccin,Gruvbox,Nord Aurora,Everforest,Kanagawa')
    parser.add_argument('--studio', action='store_true',
                        help='open the demo as a window on your desktop and take commands (snap, theme, ...)')
    parser.add_argument('--studio-headless', action='store_true', help=argparse.SUPPRESS)  # (for checking it)
    parser.add_argument('--workshop', action='store_true',
                        help='the Workshop theme: OUT/workshop.png and OUT/workshop.webp')
    args = parser.parse_args()
    studio = args.studio or args.studio_headless
    output = 'WL-1' if args.studio else 'HEADLESS-1'
    # The studio's private Umbriel opens as a window on the desktop it is started from.
    host_display = os.environ.get('WAYLAND_DISPLAY', '')
    if host_display and not host_display.startswith('/'):
        host_display = str(Path(os.environ.get('XDG_RUNTIME_DIR', '')) / host_display)
    if args.studio:
        assert host_display and Path(host_display).exists(), 'the studio needs a Wayland desktop to open on'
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
        (base / 'config.toml').write_text(config(width, height, output, args.workshop))
        # The docked terminal's prompt: no user or machine name.
        (base / 'config/alacritty').mkdir(parents=True)
        (base / 'config/alacritty/alacritty.toml').write_text(
            ALACRITTY_CONFIG.replace('THEME', str(base / 'config/alacritty/themes/noctalia.toml')))
        (base / 'config/fastfetch').mkdir(parents=True)
        if args.workshop:
            (base / 'config/puck').mkdir(parents=True, exist_ok=True)
            (base / 'config/puck/style.json').write_text(json.dumps(WORKSHOP_STYLE) + '\n')
        (base / 'config/fastfetch/config.jsonc').write_text(json.dumps(FASTFETCH_CONFIG, indent=1))
        (base / '.bashrc').write_text("PS1='\\[\\e[1;34m\\]~\\[\\e[0m\\] $ '\nclear\nfastfetch\n")
        state = base / 'puck-state'
        puck_socket = run / 'puck' / 'demo.sock'
        terminal_script = demo_launcher(base)
        env = {k: v for k, v in os.environ.items() if k not in (
            'WAYLAND_DISPLAY', 'WAYLAND_SOCKET', 'DISPLAY', 'UMBRIEL_SOCKET', 'NIRI_SOCKET', 'PUCK_SOCKET',
            'PUCK_STATE_DIR', 'QS_CONFIG_PATH', 'QS_CONFIG_NAME', 'QT_QPA_PLATFORM', 'INVOCATION_ID',
            'PUCK_LOGIN_SERVICE', 'HISTFILE', 'PROMPT_COMMAND')}
        env.update(HOME=str(base), XDG_CONFIG_HOME=str(base / 'config'), XDG_DATA_HOME=str(base / 'data'),
                   XDG_STATE_HOME=str(base / 'state'), XDG_CACHE_HOME=str(base / 'cache'),
                   XDG_RUNTIME_DIR=str(run), WLR_BACKENDS='headless', WLR_HEADLESS_OUTPUTS='1',
                   WLR_RENDERER='gles2', LIBGL_ALWAYS_SOFTWARE='1', GTK_A11Y='none', GIO_USE_VFS='local',
                   GTK_USE_PORTAL='0', SHELL='/bin/bash', USER='demo', LOGNAME='demo')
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
            if args.studio:   # a window on the desktop, drawn with the real graphics chip
                start(['/usr/bin/umbriel', '-c', str(base / 'config.toml')],
                      {**{k: v for k, v in env.items() if k != 'LIBGL_ALWAYS_SOFTWARE'},
                       'WLR_BACKENDS': 'wayland', 'WAYLAND_DISPLAY': host_display})
            else:
                start(['/usr/bin/umbriel', '-c', str(base / 'config.toml')])
            sock = wait_for(lambda: list(run.glob('umbriel-*.sock')), bool, timeout=10)
            assert sock, 'the private Umbriel did not start'
            env['UMBRIEL_SOCKET'] = str(sock[0])
            env['WAYLAND_DISPLAY'] = sock[0].name.removeprefix('umbriel-').removesuffix('.sock')
            terminal_colours(base, env, 'Noctalia')
            prepare_browser(profile, env)
            if args.workshop:
                workshop_zoom(profile)
            start(['/usr/bin/python3', str(base / 'notify.py')])
            wall, cover = make_art(base, width, height)
            (base / 'player.py').write_text(PLAYER)
            start(['/usr/bin/python3', str(base / 'player.py'), str(cover)])
            (base / 'wallpaper.qml').write_text(WALLPAPER_QML.replace('WALLPAPER', str(wall)))
            start(['/usr/bin/quickshell', '-p', str(base / 'wallpaper.qml')], dict(env, QT_QPA_PLATFORM='wayland'))
            # The top bar (Noctalia), with the demo's own settings and the public Umbriel
            # companion plugin's code (nothing of its settings or data).
            noctalia_bar(base, 'Noctalia')
            if NOCTALIA_PLUGIN.exists():
                shutil.copytree(NOCTALIA_PLUGIN, base / 'state/noctalia/plugins/materialized/official/umbriel-companion')
            # Its system bus is a filtered, read-only view: the network and battery status
            # for the bar's icons, and nothing else (no Bluetooth agent, no changes to the
            # real machine's settings).
            system_view = run / 'system-bus-view'
            readonly = []
            for name, calls in (('org.freedesktop.NetworkManager', ['org.freedesktop.NetworkManager.GetDevices',
                                                                    'org.freedesktop.NetworkManager.GetAllDevices']),
                                ('org.freedesktop.UPower', ['org.freedesktop.UPower.EnumerateDevices',
                                                            'org.freedesktop.UPower.GetDisplayDevice']),
                                ('org.bluez', [])):
                for call in ['org.freedesktop.DBus.Properties.Get', 'org.freedesktop.DBus.Properties.GetAll',
                             'org.freedesktop.DBus.Introspectable.Introspect',
                             'org.freedesktop.DBus.ObjectManager.GetManagedObjects', *calls]:
                    readonly.append(f'--call={name}={call}@/*')
                readonly.append(f'--broadcast={name}=*@/*')
            start(['/usr/bin/xdg-dbus-proxy', 'unix:path=/run/dbus/system_bus_socket', str(system_view),
                   '--filter', *readonly])
            wait_for(system_view.exists, bool, timeout=5)
            start(['/usr/bin/noctalia'], dict(env, DBUS_SYSTEM_BUS_ADDRESS=f'unix:path={system_view}'))
            time.sleep(2)

            def msg(*a, settle=.4):
                sp.run(['/usr/bin/umbriel', 'msg', *map(str, a)], env=env, capture_output=True, timeout=10)
                time.sleep(settle)

            def show_site(name, wait=6):
                """Opens one of SITES in the Mini browser, waiting for Chromium to start."""
                went = {}
                for _ in range(30):
                    went = puckctl('browser_go', {'address': SITES[name]})
                    if not went.get('error'):
                        time.sleep(wait)
                        return
                    time.sleep(1)
                print('the Mini browser did not open', name, went, (puckctl('snapshot').get('browser')), flush=True)

            def windows():
                p = sp.run(['/usr/bin/umbriel', 'windows', '--json'], env=env, capture_output=True, text=True)
                return json.loads(p.stdout) if p.returncode == 0 else []

            demo_project(base, env)
            service_env = {k: v for k, v in env.items() if k != 'UMBRIEL_SOCKET'}
            start([str(SERVICE), '--state-dir', str(state), '--socket', str(puck_socket), '--desktop', 'umbriel',
                   '--umbriel-socket', str(sock[0]), '--clipboard', 'on', '--calendar', 'on',
                   '--calendar-config', str(state / 'calendars.json'), '--notifications', 'on',
                   '--terminal-command', f'alacritty --class puck.terminal -e {terminal_script}'], service_env)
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
                          # Read-only (see above): the toggles show whether Wi-Fi and
                          # Bluetooth are on; dry run keeps them from switching anything.
                          DBUS_SYSTEM_BUS_ADDRESS=f'unix:path={system_view}')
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
                start(['/usr/bin/python3', str(base / 'app.py'), name, title, str(w), str(h), text,
                       str(base / f'type-{name}.txt')])
                found = wait_for(lambda: [x for x in windows() if x.get('title') == title], bool, timeout=10)
                time.sleep(.4)
                return found[-1]['id']

            def shown():
                return any(w.get('title') == 'Puck' and not w.get('scratchpad_hidden', False)
                           and w.get('is_focused') for w in windows())

            # Clipboard: copied from a made-up app window, oldest first.
            copier = spawn('Draft')
            msg('window-focus', copier)
            chart = base / 'chart.png'
            sp.run(['/usr/bin/magick', '-size', '480x300', 'xc:#20242c', '-fill', '#7fb4ca',
                    '-draw', 'rectangle 60,180 110,260', '-draw', 'rectangle 140,120 190,260',
                    '-draw', 'rectangle 220,150 270,260', '-draw', 'rectangle 300,70 350,260',
                    '-fill', '#e6c384', '-draw', 'rectangle 380,40 430,260', str(chart)], check=False)
            pictures = {'cover': cover, 'wallpaper': wall, 'chart': chart}
            for text in reversed(CLIPS):
                if text.startswith('IMAGE '):
                    with open(pictures[text.split()[1]], 'rb') as picture:
                        sp.run(['/usr/bin/wl-copy', '-t', 'image/png'], stdin=picture, env=env, timeout=10)
                else:
                    sp.run(['/usr/bin/wl-copy', '-n', '--', text], env=env, timeout=10)
                time.sleep(.5)
            for app_name, summary, body in NOTIFICATIONS:
                sp.run(['/usr/bin/notify-send', '-a', app_name, summary, body], env=env, timeout=10)
                time.sleep(.3)

            # Two apps parked (Puck's park key: the focused window into Puck's parking).
            for name in (() if args.workshop else ('Recipe', 'Budget')):
                wid = spawn(name)
                msg('window-focus', wid)
                sp.run([str(PUCKCTL), '--socket', str(puck_socket), 'park'], env=service_env,
                       capture_output=True, timeout=15)
                time.sleep(.8)

            def recorder(path):
                return sp.Popen(['/usr/bin/wf-recorder', '-y', '-o', output, '-c', 'ffv1', '-f', str(path)],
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

            def terminal_app(name, wait=5):
                """Restarts the docked terminal with one of the launcher's apps ('' for the
                menu): the terminal is closed, and PhaseShift opens it again when it shows."""
                (base / 'terminal-app').write_text(name)
                for w in windows():
                    if w.get('app_id') == 'puck.terminal' and w.get('pid'):
                        try:
                            os.kill(int(w['pid']), signal.SIGTERM)
                        except OSError:
                            pass
                time.sleep(1.5)
                if puck_visible():
                    msg('scratchpad-toggle', 'puck', settle=1)
                msg('scratchpad-toggle', 'puck', settle=1.5)
                time.sleep(wait)

            def crop_terminal(source, app):
                """The terminal tile cut out of an image just taken: OUT/06-app-NAME.png."""
                image = out / f'{source}.png'
                rect = json.loads(ipc('itemRect', 'tile_terminal') or 'null')
                if not image.exists() or not rect:
                    return
                x, y, w, h = (round(rect[k]) for k in ('x', 'y', 'width', 'height'))
                # The rectangle is inside PhaseShift's window, which starts below the bar.
                window = next((w_ for w_ in windows() if w_.get('title') == 'Puck'), {})
                x, y = x + int(window.get('x', 0)), y + int(window.get('y', 0))
                sp.run(['magick', str(image), '-crop', f'{w}x{h}+{x}+{y}', '+repage',
                        str(out / f'06-app-{APP_IMAGES[app]}.png')], check=False)
                print('wrote', out / f'06-app-{APP_IMAGES[app]}.png', flush=True)

            def ipc_focus_target():
                puck = [w for w in windows() if w.get('title') == 'Puck']
                return puck[0]['id'] if puck else ''

            if studio:
                run_studio(locals())
                return
            if args.workshop:
                workshop_scene(locals())
                return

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
            # GitHub's home page in the Mini browser, once Chromium is up (it starts when
            # PhaseShift first docks it).
            show_site('github')
            still('01-phaseshift-noctalia', settle=4)
            if not only or '01-phaseshift-noctalia' in only:
                crop_terminal('01-phaseshift-noctalia', '')

            # --- Themes from the installed Noctalia colour schemes.
            theme_file = base / 'state/noctalia/application-themes/palette.json'
            theme_file.parent.mkdir(parents=True, exist_ok=True)
            for i, theme in enumerate([t.strip() for t in args.themes.split(',') if t.strip()]):
                scheme = find_scheme(theme)
                if not scheme:
                    print('no installed scheme called', theme, flush=True)
                    continue
                theme_file.write_text(json.dumps(to_palette(scheme)))
                terminal_colours(base, env, theme)
                noctalia_bar(base, theme)
                show_site(THEME_SITES[i % len(THEME_SITES)])
                if not only or ('02-theme-' + theme.lower().replace(' ', '-')) in only:
                    app = THEME_APPS[i % len(THEME_APPS)]
                    terminal_app(app, wait=25 if app == 'Bonsai' else 8)   # the tree grows slowly
                still('02-theme-' + theme.lower().replace(' ', '-'), settle=3)
                if not only or ('02-theme-' + theme.lower().replace(' ', '-')) in only:
                    crop_terminal('02-theme-' + theme.lower().replace(' ', '-'), THEME_APPS[i % len(THEME_APPS)])
            theme_file.unlink(missing_ok=True)
            if not only or any(n.startswith('02-') for n in only):
                terminal_app('')
            terminal_colours(base, env, 'Noctalia')
            noctalia_bar(base, 'Noctalia')
            time.sleep(2)

            # --- Quick use: Alt+click a parked window to work in it over PhaseShift.
            recipe = next((w['id'] for w in puckctl('list_parked').get('parked') or []
                           if w.get('title', '').startswith('Lemon pasta')), None)
            if recipe and (not only or '05-quick-use' in only):
                puckctl('borrow', {'window': recipe})
                time.sleep(1.5)
                (base / 'type-Recipe.txt').write_text('||Tip: a handful of basil at the end.')
                time.sleep(4.5)
                still('05-quick-use', settle=1)
                puckctl('return_borrowed')
                time.sleep(2)

            # --- Settings window, each tab, with the plain shell (and fastfetch) in the terminal.
            if not only or any(n.startswith('03-') for n in only):
                terminal_app('Shell')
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
                terminal_app('')                                     # the launcher's menu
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
                recipe = next((w['id'] for w in parked if w.get('title', '').startswith('Lemon pasta')), None)
                if recipe:
                    step('Alt+click a parked window: quick work, right over PhaseShift', 2.5,
                         lambda: puckctl('borrow', {'window': recipe}))
                    step('Type, check, copy: it is the real app', 4,
                         lambda: (base / 'type-Recipe.txt').write_text('||Serve with basil.'))
                    step('Click beside it: back with the parked windows', 2.5,
                         lambda: puckctl('return_borrowed'))
                if parked:
                    step('Click a parked window: it comes back to your workspace', 3,
                         lambda: puckctl('retrieve', {'window': parked[-1]['id']}))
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
                    show_site('youtube')
                    terminal_app('Git', wait=6)
                    arrange('workbench', {
                        'notes': (0, 0, .5, .24), 'todo': (.5, 0, .72, .24), 'clipboard': (.72, 0, 1, .24),
                        'terminal': (0, .24, .45, .76), 'mini_browser': (.45, .24, 1, .76),
                        'parked_windows': (0, .76, .6, 1), 'calculator': (.6, .76, .78, 1),
                        'system_monitor': (.78, .76, .88, 1), 'system_toggles': (.88, .76, 1, 1)})
                    crop_terminal('04-layout-workbench', 'Git')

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

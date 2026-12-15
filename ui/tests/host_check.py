#!/usr/bin/python3
"""The real Quickshell dashboard, the real service and a real, private, headless Umbriel.

Checks the provisional Quickshell host (ui/shell.qml) as it actually runs: the socket
bridge (connect, replies, events, hide/reopen, service restart and reconnection, note
saving and refusal) and the parked-windows area (tiles with each window's proportions,
click to bring a window back). Everything runs under a temporary HOME and runtime
folder with the environment scrubbed: it never connects to the normal desktop and
never reads or writes the user's Umbriel or Quickshell configuration.

Quickshell is the dashboard here, placed in Umbriel's `puck` scratchpad by a window
rule, as plans. The check reads the window and presses its buttons
through the window's own development IPC (`puck-dev`, enabled by PUCK_DEV_IPC=1),
which runs the same handlers as a click. It does not move a real pointer.

Build first, then run from the project root:
  cargo build --workspace --locked
  /usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 ui/tests/host_check.py

It refuses to run outside that private D-Bus: the service's clipboard history asks
the session keyring for a key, and this check must never reach the real one.

Prints each check; writes evidence and screenshots to ui/tests/host/.
Exit status is non-zero if any check fails.
"""
import http.server
import json
import os
import re
from pathlib import Path
import signal
import subprocess as sp
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[2]
OUT = Path(__file__).resolve().parent / 'host'
SERVICE = ROOT / 'target/debug/puck-service'
PUCKCTL = ROOT / 'target/debug/puckctl'
# The docked terminal runs Puck's app launcher, as scripts/puck-live.py starts it.
LAUNCHER = ROOT / 'target/debug/puck-launch'
SHELL = ROOT / 'ui/shell.qml'
# Test-only Wayland clients (screen pixels, a virtual pointer) built from the pinned
# Umbriel source checkout (tests/support/wayland_clients.py).
sys.path.insert(0, str(ROOT / 'tests/support'))

APP = '''import gi, sys
gi.require_version('Gtk', '4.0')
from gi.repository import Gtk
name, width, height = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
app = Gtk.Application(application_id='org.example.PuckHost'+name)
def activate(app):
    win = Gtk.ApplicationWindow(application=app, title=name)
    win.set_default_size(width, height)
    win.set_child(Gtk.Label(label='Synthetic Puck fixture: '+name))
    win.present()
app.connect('activate', activate)
app.run([])
'''

# Synthetic pages for the Mini browser, served on 127.0.0.1 only.
PAGE_COLOUR = '20a060'
PAGES = {
    '/green': f'<!doctype html><title>Green page</title><body style="margin:0;background:#{PAGE_COLOUR}"></body>',
    # Pasting into the Mini browser: a text box over the whole page; what is in
    # it becomes the title, which Puck's browser status reports.
    '/paste': '<!doctype html><title>empty</title><body style="margin:0">'
              '<textarea autofocus style="width:100vw;height:100vh;border:0" '
              'oninput="document.title=\'got:\'+this.value"></textarea></body>',
}


class PageHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = PAGES.get(self.path.split('?')[0])
        self.send_response(200 if body else 404)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.end_headers()
        self.wfile.write((body or 'not here').encode())

    def log_message(self, *args):
        pass


def near(seen, want, tolerance=6):
    if not seen or not want:
        return False
    return all(abs(int(seen[i:i + 2], 16) - int(want[i:i + 2], 16)) <= tolerance for i in (0, 2, 4))


def stop_check_chromium(profile):
    """Chromium started by the check's service, should anything be left: found by its
    private profile folder, so nothing else is ever touched."""
    marker = f'--user-data-dir={profile}'.encode()
    for entry in Path('/proc').iterdir():
        if entry.name.isdigit():
            try:
                if marker in (entry / 'cmdline').read_bytes().split(b'\0'):
                    os.kill(int(entry.name), signal.SIGKILL)
            except (OSError, ProcessLookupError):
                pass


# Keys checked against Umbriel's docs; the compositor log must show no "unknown key".
# Parked windows float so they keep the sizes they were opened with.
# Puck's CRT tube for the Workshop terminal, as puck.toml includes it.
EFFECT = ROOT / 'deploy/umbriel/effects/puck-crt/effect.toml'
CONFIG = f'''[include.optional]
files = ["{EFFECT}"]
''' + '''[general]
autostart = []
[animation]
enabled = false
[input.focus]
follows_mouse = "off"
[output.HEADLESS-1]
mode = "1280x800@60"
scale = 1.0
position = [0, 0]
[output.HEADLESS-2]
mode = "1280x800@60"
scale = 1.0
position = [1280, 0]

[[scratchpad]]
name = "ordinary"

[[scratchpad]]
name = "puck"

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
default_floating_size_px = { width = 960, height = 660 }

[[window_rule]]
match.app_id = "^org\\\\.example\\\\.PuckHost"
default_floating = true
'''

# PhaseShift's own key set as on the desktop, cut down to Puck's way out and its
# Ctrl+,; the spawned command reaches this check's own Quickshell, as Umbriel
# passes its private environment on.
CONFIG += f'''
[keybinds]
"submap[phaseshift],Alt+E" = {{ action = "scratchpad-toggle puck", repeat = false, submap = "reset" }}
"submap[phaseshift],Ctrl+Comma" = {{ action = "spawn /usr/bin/quickshell ipc -p {SHELL} call puck settings", repeat = false }}
'''

# Whether PhaseShift's scratchpad is modal comes from Puck's own Umbriel file, so this
# check runs what is deployed. A modal scratchpad gets Umbriel's backdrop: a black layer
# at [animation.scratchpad] dim (0.8 by default) over the workspace behind it.
DEPLOYED = (ROOT / 'deploy/umbriel/puck.toml').read_text()
PAD_MODAL = not re.search(r'name = "puck"\nhide_when_empty = true\nmodal = false', DEPLOYED)
# PUCK_CHECK_PAD_NOT_MODAL=1 tries the non-modal scratchpad without changing the file.
if os.environ.get('PUCK_CHECK_PAD_NOT_MODAL') == '1':
    PAD_MODAL = False
if not PAD_MODAL:
    CONFIG = CONFIG.replace('[[scratchpad]]\nname = "puck"\n', '[[scratchpad]]\nname = "puck"\nmodal = false\n', 1)
BACKDROP_DIM = 0.8

checks = {}
evidence = {'checks': checks, 'notes': [], 'screenshots': []}


def check(name, condition, detail=None):
    checks[name] = {'passed': bool(condition), 'detail': detail}
    print(('PASS ' if condition else 'FAIL ') + name + ('' if condition else f'  {detail}'), flush=True)


def wait_for(get, predicate, timeout=6, interval=.1):
    """Poll get() until predicate(value) holds; return the last value either way."""
    deadline = time.time() + timeout
    value = get()
    while not predicate(value) and time.time() < deadline:
        time.sleep(interval)
        value = get()
    return value


def main():
    assert SERVICE.exists() and PUCKCTL.exists(), 'run cargo build --workspace --locked first'
    # The service runs with the clipboard history on, which asks the session's keyring
    # for its key: only ever the private bus (no keyring there, so history stays in memory).
    assert '/tmp/puck-tests' in os.environ.get('DBUS_SESSION_BUS_ADDRESS', ''), \
        'run under dbus-run-session with tests/support/bus.conf (private bus only)'
    if OUT.exists():
        for old in OUT.iterdir():
            old.unlink()
    OUT.mkdir(exist_ok=True)
    evidence['installed'] = {
        package: sp.check_output(['/usr/bin/rpm', '-q', package], text=True).strip()
        for package in ('umbriel-nightly', 'quickshell')}
    with tempfile.TemporaryDirectory(prefix='puck-host-', dir='/tmp/puck-tests') as tmp:
        base = Path(tmp)
        run = base / 'run'
        run.mkdir(mode=0o700)
        app = base / 'fixture.py'
        app.write_text(APP)
        config = base / 'config.toml'
        config.write_text(CONFIG)
        state = base / 'puck-state'
        puck_socket = run / 'puck' / 'dev.sock'
        env = dict(os.environ)
        for key in ['WAYLAND_DISPLAY', 'WAYLAND_SOCKET', 'DISPLAY', 'UMBRIEL_SOCKET', 'NIRI_SOCKET',
                    'PUCK_SOCKET', 'PUCK_STATE_DIR', 'QS_CONFIG_PATH', 'QS_CONFIG_NAME', 'QT_QPA_PLATFORM',
                    'INVOCATION_ID', 'PUCK_LOGIN_SERVICE']:
            env.pop(key, None)
        env.update(HOME=str(base), XDG_CONFIG_HOME=str(base/'config'), XDG_DATA_HOME=str(base/'data'),
                   XDG_STATE_HOME=str(base/'state'), XDG_CACHE_HOME=str(base/'cache'), XDG_RUNTIME_DIR=str(run),
                   WLR_BACKENDS='headless', WLR_HEADLESS_OUTPUTS='2', WLR_RENDERER='gles2',
                   LIBGL_ALWAYS_SOFTWARE='1', GTK_A11Y='none', GIO_USE_VFS='local', GTK_USE_PORTAL='0',
                   NO_COLOR='1')
        apps = {}
        processes = []
        pages = http.server.ThreadingHTTPServer(('127.0.0.1', 0), PageHandler)
        threading.Thread(target=pages.serve_forever, daemon=True).start()
        page_url = f'http://127.0.0.1:{pages.server_address[1]}'
        browser_profile = state / 'browser' / 'profile'
        logs = {name: (OUT / f'{name}.log').open('w') for name in ('compositor', 'clients', 'service', 'quickshell')}
        try:
            def start_compositor():
                for old in run.glob('umbriel-*.sock'):
                    old.unlink()
                compositor = sp.Popen(['/usr/bin/umbriel', '-c', str(config)], env=env,
                                      stdout=logs['compositor'], stderr=logs['compositor'])
                processes.append(compositor)
                for _ in range(100):
                    sockets = list(run.glob('umbriel-*.sock'))
                    if sockets:
                        return compositor, sockets[0]
                    assert compositor.poll() is None, 'compositor startup failed'
                    time.sleep(.1)
                raise AssertionError('compositor socket did not appear')

            compositor, umbriel_socket = start_compositor()
            env['UMBRIEL_SOCKET'] = str(umbriel_socket)
            env['WAYLAND_DISPLAY'] = umbriel_socket.name.removeprefix('umbriel-').removesuffix('.sock')

            def query(command):
                p = sp.run(['/usr/bin/umbriel', command, '--json'], env=env, timeout=10,
                           capture_output=True, text=True)
                if command == 'focused-window' and p.returncode:
                    return None
                p.check_returncode()
                return json.loads(p.stdout)

            def must(*args, settle=.3):
                p = sp.run(['/usr/bin/umbriel', 'msg', *map(str, args)], env=env, capture_output=True,
                           text=True, timeout=10)
                assert p.returncode == 0, (args, p.stdout + p.stderr)
                time.sleep(settle)

            def window(wid):
                return next((w for w in query('windows') if w['id'] == wid), None)

            def spawn(name, width, height):
                apps[name] = sp.Popen(['/usr/bin/python3', str(app), name, str(width), str(height)], env=env,
                                      stdout=logs['clients'], stderr=logs['clients'])
                processes.append(apps[name])
                found = wait_for(lambda: [w for w in query('windows') if w['title'] == name], bool, timeout=8)
                assert found, 'window did not map: ' + name
                time.sleep(.2)
                return found[-1]['id']

            # Puck's service: only ever given the private sockets, explicitly. The private
            # WAYLAND_DISPLAY is kept so its preview keeper captures this Umbriel's windows.
            service_env = {k: v for k, v in env.items() if k != 'UMBRIEL_SOCKET'}

            def start_service():
                service = sp.Popen([str(SERVICE), '--state-dir', str(state), '--socket', str(puck_socket),
                                    '--desktop', 'umbriel', '--umbriel-socket', str(umbriel_socket),
                                    '--clipboard', 'on',
                                    # The Calendar with a private, empty list of
                                    # calendars: nothing is fetched. Desktop notifications
                                    # watch this check's private session bus only.
                                    '--calendar', 'on', '--calendar-config', str(state / 'calendars.json'),
                                    '--notifications', 'on',
                                    '--terminal-command', f'alacritty --class puck.terminal -e {LAUNCHER}'],
                                   env=service_env, stdout=logs['service'], stderr=logs['service'])
                processes.append(service)
                wait_for(lambda: puck_socket.exists(), bool, timeout=5, interval=.05)
                return service

            def puckctl(method, params=None):
                p = sp.run([str(PUCKCTL), '--socket', str(puck_socket), method,
                            *([json.dumps(params)] if params is not None else [])],
                           env=service_env, capture_output=True, text=True, timeout=15)
                return p.returncode, (json.loads(p.stdout) if p.returncode == 0 else p.stderr.strip())

            service = start_service()

            # The dashboard: the real ui/shell.qml in Quickshell, on the private display.
            # Hide/Escape put the dashboard away in its scratchpad, as scripts/try-dashboard.py does.
            # System toggles: every action is only recorded (PUCK_SYSTEM_DRY_RUN), and the
            # system bus is pointed at nothing, so Wi-Fi and Bluetooth are never touched.
            ui_env = dict(env, PUCK_SOCKET=str(puck_socket), PUCK_SOURCE_ROOT=str(ROOT), PUCK_DEV_IPC='1',
                          QT_QPA_PLATFORM='wayland', PUCK_SYSTEM_DRY_RUN='1',
                          DBUS_SYSTEM_BUS_ADDRESS='unix:path=' + str(base / 'no-system-bus'),
                          PUCK_DISMISS_COMMAND=json.dumps(['/usr/bin/umbriel', 'msg', 'scratchpad-toggle', 'puck']))
            ui = sp.Popen(['/usr/bin/quickshell', '-p', str(SHELL)], env=ui_env,
                          stdout=logs['quickshell'], stderr=logs['quickshell'])
            processes.append(ui)

            def ipc(function, *args):
                p = sp.run(['/usr/bin/quickshell', 'ipc', '-p', str(SHELL), 'call', 'puck-dev', function, *args],
                           env=ui_env, capture_output=True, text=True, timeout=10)
                return p.stdout.strip() if p.returncode == 0 else 'ERROR ' + (p.stderr + p.stdout).strip()

            def ui_state():
                out = ipc('status')
                try:
                    return json.loads(out)
                except ValueError:
                    return {'unreadable': out}

            def wait_ui(predicate, timeout=6):
                return wait_for(ui_state, lambda s: 'unreadable' not in s and predicate(s), timeout=timeout)

            def shot(name):
                path = OUT / f'{name}.png'
                result = ipc('capture', str(path))
                if wait_for(lambda: path.exists() and path.stat().st_size > 0, bool, timeout=4):
                    evidence['screenshots'].append(path.name)
                else:
                    evidence['notes'].append(f'screenshot {name} not written ({result})')

            def ipc_json(function, *args):
                try:
                    return json.loads(ipc(function, *args))
                except ValueError:
                    return {}

            def note(s, name):
                return next((n for n in s.get('notes', []) if n['note'] == name), None)

            # --- Host and bridge -------------------------------------------------------
            s = wait_ui(lambda s: s['ready'], timeout=15)
            evidence['first_status'] = s
            check('host_starts_and_connects', s.get('ready') is True and s.get('error') == '', s)
            check('host_sees_desktop_adapter', s.get('backend') == 'umbriel' and s['desktop']['connected'], s)
            # The parked-windows area is there from the start, with nothing to press.
            check('parked_area_present_from_start',
                  s.get('parked_area') is not None
                  and s['parked_area']['status'] == '', s)
            dash = wait_for(lambda: [w for w in query('windows') if w['scratchpad'] == 'puck'], bool)
            evidence['dashboard_window'] = dash
            check('quickshell_window_is_the_dashboard_scratchpad_member',
                  len(dash) == 1 and dash[0]['app_id'] == 'org.quickshell', query('windows'))
            dash_id = dash[0]['id'] if dash else None

            def dashboard_window():
                """Looked up each time: hiding and reopening the window remaps it with a new id."""
                found = [w for w in query('windows') if w['app_id'] == 'org.quickshell' and w['title'] == 'Puck']
                return found[0] if len(found) == 1 else {'visible': None, 'found': found}

            # Summon it the way the summoning shortcut will: toggle the `puck` scratchpad.
            must('scratchpad-toggle', 'puck', settle=1)
            check('dashboard_shows_when_summoned', dashboard_window()['visible'], dashboard_window())
            s = wait_ui(lambda s: s['desktop']['dashboard_visible'])
            check('host_hears_desktop_events', s['desktop']['dashboard_visible'] and s['desktop']['origin'], s)

            # --- The layout: one fixed screen like the reference, by itself -----
            def settled_layout():
                first = ipc_json('layout')
                time.sleep(1)
                return first if first == ipc_json('layout') else {}
            lay = wait_for(settled_layout, lambda l: l.get('arranged'), timeout=15)
            evidence['layout'] = lay
            rev0 = puckctl('snapshot')[1]['dashboard']['revision']    # revisions below count from here
            snap_l = puckctl('snapshot')[1]['dashboard']
            visible_kinds = {m['kind'] for m in snap_l['modules']
                             if m['placement']['y'] + m['placement']['height'] <= lay.get('height', 0) + 1
                             and m['placement']['x'] + m['placement']['width'] <= lay.get('width', 0) + 1}
            check('phaseshift_arranged_like_the_reference_by_itself', lay.get('arranged')
                  and {'system_toggles', 'clipboard', 'notes', 'parked_windows', 'terminal',
                       'mini_browser'} <= visible_kinds,
                  {'layout': lay, 'kinds_on_screen': sorted(visible_kinds)})
            # Every zone is built now: the new tiles are added once on first start
            # and no outline is left.
            check('last_zones_added_and_no_outlines_left', lay.get('reserved') == []
                  and {'system_monitor', 'calculator', 'todo', 'file_shelf', 'notifications', 'calendar'} <= visible_kinds
                  and 'clock' not in {m['kind'] for m in snap_l['modules']},
                  {'reserved': lay.get('reserved'), 'kinds_on_screen': sorted(visible_kinds)})
            # --- A tile's own settings: sent to the service, followed on screen -------
            snap_o = puckctl('snapshot')[1]['dashboard']
            toggles_id = next(m['id'] for m in snap_o['modules'] if m['kind'] == 'system_toggles')
            wifi_shown = lambda: ipc_json('toggles')['shown'].get('toggleWifi', {}).get('visible')
            shown_before = wifi_shown()
            code_o, set_o = puckctl('set_options', {'revision': snap_o['revision'], 'module': toggles_id,
                                                    'options': {'hidden': ['wifi']}})
            hidden_now = wait_for(wifi_shown, lambda v: v is False, 5)
            code_c, _ = puckctl('set_options', {'revision': snap_o['revision'] + 1, 'module': toggles_id,
                                                'options': {}})
            back_o = wait_for(wifi_shown, lambda v: v is True, 5)
            check('tile_settings_followed_on_screen', code_o == 0 and code_c == 0 and shown_before is True
                  and hidden_now is False and back_o is True,
                  {'before': shown_before, 'hidden': hidden_now, 'back': back_o, 'set': set_o if code_o else 'ok'})
            # --- The bottom strip's widgets: added on first start, placed in order -----
            strip = ipc_json('strip')
            evidence['strip'] = strip
            parts = [strip.get(k) or {} for k in ('timer', 'media', 'calendar', 'notifications_widget')]
            check('strip_widgets_along_the_bottom_in_order', all(parts)
                  and parts[0].get('x', 0) < parts[1].get('x', 0) < parts[2].get('x', 0) < parts[3].get('x', 0)
                  and len({p.get('y') for p in parts}) == 1
                  and all(abs(p['y'] + p['height'] - lay.get('height', 0)) <= 1 for p in parts), strip)
            check('focus_timer_read_its_state_and_starts_fresh', parts[0].get('loaded') is True
                  and parts[0].get('phase') == 'focus' and parts[0].get('time') == '25:00'
                  and parts[0].get('running') is False, strip)
            # No media player on the private bus: it says so.
            check('now_playing_says_nothing_is_playing', parts[1].get('title') == 'Nothing playing', strip)
            # The Calendar without a calendar shows "Today" and the date (no clock) and asks for an address; the
            # notifications widget is listening and has none yet (no notification server on
            # this private bus; the full path is checked with a fake one, docs/DEVELOPMENT.md).
            check('calendar_shows_date_and_asks_for_an_address', parts[2].get('asks_for_address') is True
                  and parts[2].get('today') == 'Today' and bool(parts[2].get('date')), strip)
            notes_status = puckctl('notifications_list')[1]
            check('notifications_listening_and_empty', isinstance(notes_status, dict) and notes_status.get('running')
                  and parts[3].get('empty') == 'No notifications yet.', {'strip': strip, 'service': notes_status})
            # Start and pause through its buttons; the state goes to the service, apart from
            # the layout (revision unchanged).
            rev_t = puckctl('snapshot')[1]['dashboard']['revision']
            pressed = [ipc('press', 'timerStart')]
            started = wait_for(lambda: ipc_json('strip'), lambda x: (x.get('timer') or {}).get('running'), timeout=5)
            time.sleep(1.5)
            pressed.append(ipc('press', 'timerStart'))
            paused = wait_for(lambda: ipc_json('strip'), lambda x: (x.get('timer') or {}).get('running') is False,
                              timeout=5)
            saved = json.loads((state / 'widgets.json').read_text()) \
                if (state / 'widgets.json').exists() else None
            evidence['strip_timer'] = {'pressed': pressed, 'started': started, 'paused': paused, 'saved': saved}
            check('focus_timer_runs_pauses_and_saves_apart_from_the_layout',
                  pressed == ['pressed', 'pressed'] and (started.get('timer') or {}).get('running')
                  and (paused.get('timer') or {}).get('time') in ('24:59', '24:58', '24:57')
                  and puckctl('snapshot')[1]['dashboard']['revision'] == rev_t
                  and any(v.get('running') is False and v.get('remaining', 1500000) < 1500000
                          for v in (saved or {}).values()), evidence['strip_timer'])
            pressed.append(ipc('press', 'timerReset'))
            time.sleep(.5)
            check('no_development_buttons', all(ipc('press', name) == 'missing'
                  for name in ('editLayout', 'arrangeButton', 'addClock', 'hideButton')))
            check('no_problem_message_when_all_is_well', lay.get('problem_shown') is False, lay)
            ipc('captureWindow', str(OUT / '0-phaseshift-layout.png'))

            # --- The settings window: opened as the app launcher does while
            # PhaseShift is away: PhaseShift comes up and the window floats over it; changes
            # made there are saved and PhaseShift follows --------------------------------------
            def settings():
                return ipc_json('settingsState')
            def settings_windows():
                return [w for w in query('windows') if w['title'] == 'Puck Settings']
            def tile_at(state, kind):
                t = next((t for t in state.get('tiles', []) if t['kind'] == kind), None)
                return t and [t['x'], t['y'], t['width'], t['height']]
            def saved_tiles():
                return {m['kind']: m for m in puckctl('snapshot')[1]['dashboard']['modules']}
            must('scratchpad-toggle', 'puck', settle=1)
            away = dashboard_window()['visible'] is False
            opened = sp.run(['/usr/bin/quickshell', 'ipc', '-p', str(SHELL), 'call', 'puck', 'settings'],
                            env=ui_env, capture_output=True, text=True, timeout=10)
            own_window = wait_for(settings_windows, lambda w: w and w[0]['visible'])
            time.sleep(.5)
            own_window = settings_windows()
            check('settings_from_the_launcher_open_over_phaseshift',
                  away and opened.returncode == 0 and len(own_window) == 1 and own_window[0]['scratchpad'] == 'puck'
                  and own_window[0]['visible'] and dashboard_window()['visible'] is True
                  and (query('focused-window') or {}).get('title') == 'Puck Settings',
                  {'opened': opened.stderr, 'focused': query('focused-window'), 'windows': query('windows')})
            # Floating in the middle of the screen, as Puck's Umbriel file asks.
            sw = own_window[0] if own_window else {}
            check('settings_window_floats_in_the_middle', sw.get('floating') is True
                  and abs(sw.get('x', 0) - (1280 if sw.get('output') == 'HEADLESS-2' else 0)
                          + sw.get('w', 0) / 2 - 640) <= 8
                  and abs(sw.get('y', 0) + sw.get('h', 0) / 2 - 400) <= 8
                  and abs(sw.get('w', 0) - 960) <= 4 and abs(sw.get('h', 0) - 660) <= 4, sw)
            before = settings()
            check('settings_show_phaseshifts_tiles', before.get('open') and before.get('own') is False
                  and len(before.get('tiles', [])) == len(snap_l['modules']), before)
            ipc('captureSettings', str(OUT / '0-settings-arrange.png'))
            # Swap the Calendar and Now playing by dropping one on the other.
            def drop_on(state, kind, other):
                t, o = tile_at(state, kind), tile_at(state, other)
                return ipc('settingsDrag', kind, '', str(o[0] + o[2] / 2 - t[0] - t[2] / 2),
                           str(o[1] + o[3] / 2 - t[1] - t[3] / 2))
            todo, calendar, media = (tile_at(before, k) for k in ('todo', 'calendar', 'now_playing'))
            drop_on(before, 'calendar', 'now_playing')
            swapped = wait_for(settings, lambda s: s.get('own') and not s.get('saving'))
            disk = saved_tiles()
            check('swap_saved_and_followed', tile_at(swapped, 'calendar') == media
                  and tile_at(swapped, 'now_playing') == calendar and 'place' in disk['calendar']['settings']
                  and [disk['calendar']['placement'][k] for k in ('x', 'y', 'width', 'height')] == media, swapped)
            ipc('settingsDrag', 'calendar', 'right', '-30', '0')
            resized = wait_for(settings, lambda s: tile_at(s, 'calendar') != media and not s.get('saving'))
            check('resize_saved', tile_at(resized, 'calendar')[2] < media[2], resized)
            # Smallest usable sizes: an edge stops there, and a tile swapped into a
            # place too low for it gets room from its neighbours.
            ipc('settingsDrag', 'calendar', 'right', '-2000', '0')
            stopped = wait_for(settings, lambda s: tile_at(s, 'calendar') != tile_at(resized, 'calendar') and not s.get('saving'))
            check('resizing_stops_at_the_smallest_usable_size', tile_at(stopped, 'calendar')[2] == 170
                  and 'cannot be any smaller' in stopped['message'], stopped)
            drop_on(stopped, 'todo', 'calculator')
            roomy = wait_for(settings, lambda s: tile_at(s, 'todo')[1] > 300 and not s.get('saving'))
            check('a_swapped_tile_gets_the_room_it_needs', tile_at(roomy, 'calculator')[3] >= 220
                  and tile_at(roomy, 'calculator')[:2] == todo[:2], roomy)
            ipc('captureSettings', str(OUT / '0-settings-arrange-own.png'))
            # On PhaseShift itself; the docked terminal still sits on its tile.
            ipc('settingsClose')
            check('settings_window_closes', wait_for(settings_windows, lambda w: w == []) == []
                  and dashboard_window()['visible'] is True)
            own_lay = wait_for(settled_layout, lambda l: l.get('arranged'), timeout=10)
            check('phaseshift_shows_the_own_layout', own_lay.get('arranged') and own_lay.get('reserved') == []
                  and own_lay.get('problem_shown') is False, own_lay)
            ipc('captureWindow', str(OUT / '0-phaseshift-own-layout.png'))
            ipc('openSettingsFromPhaseShift')
            check('settings_open_from_phaseshift_over_it', bool(wait_for(settings_windows, bool))
                  and wait_for(lambda: settings(), lambda s: s.get('open')).get('open')
                  and dashboard_window()['visible'] is True, settings())
            time.sleep(.5)
            check('reset_gives_pucks_layout_back', ipc('settingsPress', 'arrangeReset') == 'pressed'
                  and tile_at(wait_for(settings, lambda s: s.get('own') is False and not s.get('saving')), 'todo') == todo
                  and not any('place' in m['settings'] for m in saved_tiles().values()), settings())
            # Closed by the window manager: gone, Puck unharmed, and it opens again.
            must('window-close', settings_windows()[0]['id'], settle=1)
            check('settings_closed_by_the_window_manager', settings_windows() == [] and settings().get('open') is False
                  and dashboard_window()['visible'] is True, query('windows'))
            # Hiding PhaseShift closes it too; it does not come back with PhaseShift.
            ipc('openSettingsFromPhaseShift')
            wait_for(settings_windows, bool)
            must('scratchpad-toggle', 'puck', settle=1)
            gone = wait_for(settings_windows, lambda w: w == [])
            must('scratchpad-toggle', 'puck', settle=1)
            time.sleep(.5)
            check('hiding_phaseshift_closes_settings', gone == [] and settings_windows() == []
                  and dashboard_window()['visible'] is True and settings().get('open') is False, query('windows'))
            wait_for(settled_layout, lambda l: l.get('arranged'), timeout=10)
            rev0 = puckctl('snapshot')[1]['dashboard']['revision']

            # --- Colours and style: synthetic files in the private HOME ----------------
            # Puck follows its appearance file, else Noctalia's application colour file,
            # else Noctalia's built-in colours; the style file is separate. Files that are
            # missing at start are looked for every few seconds while PhaseShift shows.
            state_home, config_home = base / 'state', base / 'config'
            noctalia_file = state_home / 'noctalia/application-themes/palette.json'
            puck_file = state_home / 'puck/appearance.json'
            style_file = config_home / 'puck/style.json'
            for f in (noctalia_file, puck_file, style_file):
                f.parent.mkdir(parents=True, exist_ok=True)
            same = sp.run(['/usr/bin/python3', str(ROOT / 'scripts/qml-defaults.py'), '--check'],
                          capture_output=True, text=True)
            check('qml_copy_of_noctalia_defaults_matches', same.returncode == 0, same.stdout + same.stderr)
            look0 = ipc_json('look')
            check('builtin_noctalia_colours_without_files', 'built-in' in look0['source'] and look0['mode'] == 'dark'
                  and look0['background_opacity'] == 0 and look0['drawn_card'] == look0['card'], look0)

            def legacy(background, accent):
                fields = ['background', 'foreground', 'accent', 'on_accent', 'secondary', 'tertiary',
                          'selection_background', 'selection_foreground', 'soft_selection', 'on_soft_selection',
                          'hover', 'on_hover', 'outline', 'outline_variant', 'shadow', 'muted',
                          'lighter_background', 'dark_background', 'error', 'success', 'warning']
                d = {k: '#556677' for k in fields}
                d.update(background=background, accent=accent, lighter_background='#2a2b3c')
                return json.dumps(d)

            def write_atomically(path, text):
                tmp_path = path.with_name(path.name + '.new')
                tmp_path.write_text(text)
                os.replace(tmp_path, path)

            noctalia_file.write_text(legacy('#101820', '#e0a040'))
            l1 = wait_for(lambda: ipc_json('look'), lambda l: l['source'].startswith("Noctalia's colour file"), timeout=10)
            check('noctalia_colour_file_picked_up_when_it_appears', l1['surface'] == '#101820'
                  and l1['primary'] == '#e0a040' and l1['drawn_card'] == '#d9101820', l1)   # cards = the background, 85 %
            write_atomically(noctalia_file, legacy('#f4f4f0', '#3050c0'))
            l2 = wait_for(lambda: ipc_json('look'), lambda l: l['surface'] == '#f4f4f0', timeout=10)
            check('follows_a_replaced_colour_file', l2['surface'] == '#f4f4f0' and l2['mode'] == 'light', l2)
            noctalia_file.write_text('{ broken')
            time.sleep(2)
            l3 = ipc_json('look')
            check('broken_colour_file_keeps_last_colours', l3['surface'] == '#f4f4f0' and l3['problem'] != '', l3)
            colours = json.loads((ROOT / 'appearance/defaults/dark.json').read_text())['colors']
            colours.update(surface='#203040', primary='#c0ffee')
            write_atomically(puck_file, json.dumps({'version': 1, 'enabled': True, 'mode': 'dark', 'colors': colours}))
            l4 = wait_for(lambda: ipc_json('look'), lambda l: l['source'].startswith("Puck's appearance file"), timeout=10)
            check('puck_appearance_file_wins', l4['primary'] == '#c0ffee' and l4['drawn_card'] == '#d9203040', l4)
            write_atomically(style_file, json.dumps({'version': 1, 'card_radius': 6, 'background_opacity': 0.5}))
            l5 = wait_for(lambda: ipc_json('look'), lambda l: l['drawn_radius'] == 6, timeout=10)
            check('style_file_followed', l5['drawn_radius'] == 6 and l5['background_opacity'] == 0.5, l5)
            write_atomically(noctalia_file, legacy('#f4f4f0', '#3050c0'))     # mended
            time.sleep(1)
            puck_file.unlink()
            style_file.unlink()
            l6 = wait_for(lambda: ipc_json('look'), lambda l: l['source'].startswith('Noctalia') and l['drawn_radius'] == 0,
                          timeout=10)
            check('removing_files_falls_back', l6['drawn_radius'] == 0 and l6['background_opacity'] == 0
                  and "colour file" in l6['source'], l6)
            ipc('captureWindow', str(OUT / '0b-phaseshift-themed.png'))

            # The Appearance page: Default (Noctalia's colours) or System (the
            # desktop's app colours, read through Qt's GTK platform theme by a second,
            # short-lived Quickshell). The choice is the style file's `theme` key; the
            # other keys stay. The private HOME starts with GTK's own light theme.
            write_atomically(style_file, json.dumps({'version': 1, 'terminal_font_size': 9}))
            time.sleep(1.5)
            ipc('openSettingsFromPhaseShift')
            time.sleep(1)
            chose = ipc('chooseTheme', 'system')
            t1 = wait_for(lambda: ipc_json('themeStatus'), lambda t: t['source'].startswith("the desktop"), timeout=15)
            saved = json.loads(style_file.read_text()) if style_file.exists() else None
            check('system_theme_chosen_on_the_appearance_page', chose.startswith('clicked')
                  and saved == {'version': 1, 'terminal_font_size': 9, 'theme': 'system'}
                  and t1['source'].startswith('the desktop') and t1['surface'] != '#f4f4f0'
                  and t1['mode'] == 'light' and not t1['reader_running'], {'chose': chose, 'saved': saved, 'status': t1})
            check('settings_pages_drawn_in_puck_colours', t1['appearance_page_surface'] == t1['surface']
                  and t1['layout_page_surface'] == t1['surface'], t1)
            ipc('captureAppearance', str(OUT / '0c-settings-appearance.png'))
            time.sleep(.5)
            # The desktop turns dark: followed the next time PhaseShift opens.
            gtk_settings = config_home / 'gtk-3.0/settings.ini'
            gtk_settings.parent.mkdir(parents=True, exist_ok=True)
            gtk_settings.write_text('[Settings]\ngtk-application-prefer-dark-theme=true\n')
            ipc('settingsClose')
            must('scratchpad-toggle', 'puck', settle=1)
            must('scratchpad-toggle', 'puck', settle=1)
            t2 = wait_for(lambda: ipc_json('themeStatus'), lambda t: t['mode'] == 'dark', timeout=15)
            check('system_theme_follows_the_desktop_at_next_opening', t2['mode'] == 'dark'
                  and t2['source'].startswith('the desktop') and t2['surface'] != t1['surface'], {'before': t1, 'after': t2})
            ipc('openSettingsFromPhaseShift')
            time.sleep(1)
            chose = ipc('chooseTheme', 'default')
            t3 = wait_for(lambda: ipc_json('themeStatus'), lambda t: t['source'].startswith("Noctalia's colour file"), timeout=10)
            saved = json.loads(style_file.read_text()) if style_file.exists() else None
            check('default_theme_follows_noctalia_again', t3['surface'] == '#f4f4f0'
                  and saved == {'version': 1, 'terminal_font_size': 9}, {'chose': chose, 'saved': saved, 'status': t3})
            # The Keys tab: the real shortcuts' tool answers through Puck Settings.
            # Puck's Umbriel setup is not installed with puck-config.py in this private HOME,
            # so the keys are shown and cannot be changed (the tool itself is checked by
            # deploy/umbriel/tests/test_puck_keys.py, a changed key by headless_phaseshift_keys.py).
            ipc('settingsTab', '2')
            keys_seen = wait_for(lambda: ipc_json('keysStatus'),
                                 lambda k: k.get('info') and not k.get('busy'), timeout=15)
            check('keys_tab_reads_puck_keys_with_the_tool',
                  (keys_seen.get('info') or {}).get('keys', {}).get('summon') == 'Alt+E'
                  and (keys_seen.get('info') or {}).get('installed') is False
                  and 'not installed' in keys_seen.get('message', ''), keys_seen)
            time.sleep(.5)
            ipc('captureSettingsTab', str(OUT / '0d-settings-keys.png'))
            time.sleep(.5)
            # The General tab: a switch is written to general.json and waits for a
            # restart; no restart button (not the login service), no login switch here.
            general_file = config_home / 'puck/general.json'
            ipc('settingsTab', '3')
            wait_for(lambda: ipc_json('generalStatus'), lambda g: g.get('shown'), timeout=10)
            toggled = ipc('generalToggle', 'calendar')
            g1 = wait_for(lambda: ipc_json('generalStatus'), lambda g: g.get('restart_needed'), timeout=10)
            saved = wait_for(lambda: json.loads(general_file.read_text()) if general_file.exists() else None,
                             lambda d: d == {'version': 1, 'calendar': False}, timeout=5)
            check('general_switch_saved_and_waits_for_restart', toggled.strip() == 'toggled'
                  and saved == {'version': 1, 'calendar': False} and g1.get('restart_needed')
                  and not g1.get('restart_offered') and g1.get('login') == '', {'saved': saved, 'status': g1})
            time.sleep(.5)
            ipc('captureSettingsTab', str(OUT / '0e-settings-general.png'))
            time.sleep(.5)
            ipc('generalToggle', 'calendar')
            g2 = wait_for(lambda: ipc_json('generalStatus'), lambda g: not g.get('restart_needed'), timeout=10)
            saved = json.loads(general_file.read_text()) if general_file.exists() else None
            check('general_switch_back_on_leaves_only_the_version', saved == {'version': 1}
                  and not g2.get('restart_needed'), {'saved': saved, 'status': g2})
            general_file.unlink(missing_ok=True)
            ipc('settingsTab', '0')
            ipc('settingsClose')
            gtk_settings.unlink()
            style_file.unlink()
            evidence['appearance_page'] = [t1, t2, t3]
            # Back to Noctalia's built-in colours for the rest of the check.
            noctalia_file.unlink()
            wait_for(lambda: ipc_json('look'), lambda l: 'built-in' in l['source'], timeout=10)
            evidence['theme'] = [look0, l1, l2, l3, l4, l5, l6]


            # Notes through the window: five empty note cards from the start. Typing
            # into any card creates the note there, named by date and time; it saves by
            # itself; the card shows the start of the note, never the file name.
            def card_in(s, slot):
                return next((n for n in s.get('notes', []) if n.get('slot') == slot), None)

            def tile_note(result, known):
                """The note of the fixed note tile a puckctl add_note just made."""
                return next(m['settings']['note'] for m in result['modules']
                            if m['kind'] == 'note' and m['settings']['note'] not in known)

            dated = re.compile(r'^\d{4}-\d{2}-\d{2} \d{2}\.\d{2}(\.\d{2})?( \d+)?\.md$')
            s = ui_state()
            recent = [n for n in s['notes'] if n.get('slot', -1) >= 0]
            check('note_cards_present_and_empty', len(recent) == 5 and all(n['note'] == '' and n['loaded'] for n in recent)
                  and ipc_json('noteCards').get('arrangement') == {}, s['notes'])
            # The five are the stickies of one Notes tile, not five tiles.
            snap_n = puckctl('snapshot')[1]['dashboard']['modules']
            check('note_cards_are_one_notes_tile', [m['settings'].get('slots') for m in snap_n if m['kind'] == 'notes']
                  == [[0, 1, 2, 3, 4]] and not any(m['kind'] == 'recent_note' for m in snap_n),
                  [m['kind'] for m in snap_n])
            check('no_new_note_or_add_clipboard_buttons', ipc('press', 'newNote') == 'missing'
                  and ipc('press', 'addClipboard') == 'missing')
            check('type_into_middle_card', ipc('typeInCard', '2', '# Synthetic note\nfirst draft\n') == 'set')
            s = wait_ui(lambda s: card_in(s, 2)['note'] != '' and card_in(s, 2)['status'] == 'Saved')
            NOTE_A = card_in(s, 2)['note']
            notes_dir = state / 'notes'
            cards = ipc_json('noteCards')
            check('typing_creates_note_on_that_card', bool(dated.match(NOTE_A)) and cards['arrangement'].get('2') == NOTE_A
                  and s['revision'] == rev0, {'note': NOTE_A, 'cards': cards})
            check('note_saved_automatically', (notes_dir / NOTE_A).read_text() == '# Synthetic note\nfirst draft\n',
                  card_in(s, 2))
            check('card_title_is_the_note_start_not_file_name', card_in(s, 2)['title'] == 'Synthetic note'
                  and card_in(s, 2)['edited'] != '', card_in(s, 2))
            shot('1-note-saved')

            # Pins: a note typed into the leftmost card, pinned, moves to the far right.
            ipc('typeInCard', '0', 'second synthetic note\n')
            s = wait_ui(lambda s: card_in(s, 0)['note'] != '' and card_in(s, 0)['status'] == 'Saved')
            NOTE_B = card_in(s, 0)['note']
            check('pin_button', ipc('pinNote', NOTE_B, 'true') == 'pressed')
            cards = wait_for(lambda: ipc_json('noteCards'), lambda c: NOTE_B in c.get('pinned', []))
            check('pinned_note_goes_far_right', cards['arrangement'].get('4') == NOTE_B
                  and '0' not in cards['arrangement'] and cards['arrangement'].get('2') == NOTE_A, cards)
            check('pins_saved_beside_notes_not_in_them', NOTE_B in (state / 'notes-meta.json').read_text()
                  and not any(p.name == 'notes-meta.json' for p in notes_dir.iterdir()))
            ipc('pinNote', NOTE_B, 'false')
            cards = wait_for(lambda: ipc_json('noteCards'), lambda c: c.get('pinned') == [])
            check('unpinned_note_stays_put', cards['arrangement'].get('4') == NOTE_B, cards)
            # "+" with empty cards: uses the leftmost empty card, hides nothing, makes no file.
            files_before = sorted(p.name for p in notes_dir.iterdir())
            # The note menu is one corner button now; its first line is "New note".
            check('note_menu_button', ipc('press', 'noteMenuButton') == 'pressed')
            time.sleep(.3)
            check('plus_button', ipc('press', 'addNoteButton') == 'pressed')
            time.sleep(.5)
            check('plus_with_an_empty_card_hides_nothing', ipc_json('noteCards')['arrangement'] == cards['arrangement']
                  and sorted(p.name for p in notes_dir.iterdir()) == files_before, ipc_json('noteCards'))

            # Someone else changes the file; saving over it is refused and the draft kept.
            (notes_dir / NOTE_A).write_text('changed by another program\n')
            ipc('setNoteText', NOTE_A, 'my draft that must survive\n')
            s = wait_ui(lambda s: note(s, NOTE_A)['status'].startswith('Not saved'))
            n = note(s, NOTE_A)
            check('external_change_refused_draft_kept',
                  (notes_dir / NOTE_A).read_text() == 'changed by another program\n'
                  and n['dirty'] and n['text'] == 'my draft that must survive\n' and 'Saved' != n['status'], n)
            evidence['refused_save_status'] = n['status']

            # Another client changes the layout; the window follows (dashboard event).
            # Below the screen: PhaseShift is full, and tiles out of the way stay put.
            code, out = puckctl('add_note', {'revision': rev0, 'placement': {'x': 0, 'y': 2000, 'width': 400, 'height': 300}})
            TILE_2 = tile_note(out, []) if code == 0 else None
            s = wait_ui(lambda s: s['revision'] == rev0 + 1 and note(s, TILE_2))
            check('layout_change_from_other_client_shown', code == 0 and note(s, TILE_2), s)
            check('draft_survives_layout_event', note(s, NOTE_A)['text'] == 'my draft that must survive\n',
                  note(s, NOTE_A))

            # Hide and reopen the window (Quickshell's own toggle). The service connection
            # lives outside the window, so it stays up and keeps receiving events.
            cards_before = ipc_json('noteCards')['arrangement']
            p = sp.run(['/usr/bin/quickshell', 'ipc', '-p', str(SHELL), 'call', 'puck', 'toggle'],
                       env=ui_env, capture_output=True, text=True, timeout=10)
            s = wait_ui(lambda s: not s['visible'])
            check('toggle_hides_window', p.returncode == 0 and not s['visible'] and s['ready'], s)
            code, out = puckctl('add_note', {'revision': rev0 + 1, 'placement': {'x': 420, 'y': 2000, 'width': 400, 'height': 300}})
            TILE_3 = tile_note(out, [TILE_2]) if code == 0 else None
            s = wait_ui(lambda s: s['revision'] == rev0 + 2)
            check('events_received_while_hidden', code == 0 and s['revision'] == rev0 + 2, s)
            sp.run(['/usr/bin/quickshell', 'ipc', '-p', str(SHELL), 'call', 'puck', 'toggle'],
                   env=ui_env, capture_output=True, text=True, timeout=10)
            s = wait_ui(lambda s: s['visible'])
            check('toggle_reopens_with_draft_and_new_tile',
                  s['visible'] and note(s, TILE_3) and
                  note(s, NOTE_A)['text'] == 'my draft that must survive\n', s)
            check('notes_stay_where_written_after_reopen', ipc_json('noteCards')['arrangement'] == cards_before,
                  ipc_json('noteCards'))
            # Widgets are shelved and PhaseShift is full, so the
            # clock is checked by ui/tests/tst_widgets.qml only.

            # --- System toggles: dry run, no system bus, no PipeWire ----------
            toggles_tile = [m for m in puckctl('snapshot')[1]['dashboard']['modules'] if m['kind'] == 'system_toggles']
            check('toggles_tile_added_once_at_start', len(toggles_tile) == 1, toggles_tile)
            toggles = ipc_json('toggles') or {}
            shown = toggles.get('shown', {})
            evidence['toggles'] = toggles
            check('toggles_all_shown_in_dry_run', toggles.get('dry_run') is True and len(shown) == 7
                  and all(t['width'] > 0 and t['height'] > 0 for t in shown.values()), toggles)
            check('toggles_without_services_say_unavailable',
                  all(shown.get(n, {}).get('state') == 'Unavailable' and not shown[n]['enabled']
                      for n in ('toggleWifi', 'toggleBluetooth', 'toggleAudio', 'toggleDnd')), shown)
            check('toggle_unavailable_cannot_be_pressed', ipc('pressToggle', 'toggleWifi') == 'disabled')
            # Noctalia's own icons, from its installed font and
            # name list; without services: Wi-Fi "wifi-question", Bluetooth off, muted.
            noctalia_font = Path('/usr/share/noctalia/assets/fonts/noctalia-tabler.ttf').exists()
            expected_icons = {'toggleWifi': 'wifi-question', 'toggleBluetooth': 'bluetooth-off',
                              'toggleBrightness': 'brightness-low', 'toggleAudio': 'volume-mute',
                              'toggleNightLight': 'nightlight-off', 'toggleDnd': 'bell',
                              'togglePower': 'shutdown'}
            check('toggle_icons_named_as_noctalia_does',
                  all(shown.get(n, {}).get('icon') == i for n, i in expected_icons.items()), shown)
            if noctalia_font:
                check('toggle_icons_drawn_with_noctalias_font',
                      toggles.get('icon_font') == 'noctalia-tabler-icons'
                      and all(t.get('icon_from_noctalia') and t.get('icon_codepoint') for t in shown.values()), toggles)
            check('night_light_starts_not_known', shown.get('toggleNightLight', {}).get('state') == 'Not known yet', shown)
            ipc('pressToggle', 'toggleNightLight')
            night = wait_for(lambda: ipc_json('toggles'), lambda t: t and t['ran'])
            check('night_light_switch_uses_noctalia', night['ran'] == ['noctalia msg nightlight-enable']
                  and night['shown']['toggleNightLight']['state'] == 'On', night)
            # The power button opens Noctalia's own power menu, recorded in the dry run.
            ipc('pressToggle', 'togglePower')
            power = wait_for(lambda: ipc_json('toggles'), lambda t: t and len(t['ran']) > len(night['ran']))
            check('power_opens_noctalias_power_menu',
                  power and power['ran'] == night['ran'] + ['noctalia msg panel-toggle session'], power)
            ipc('captureToggles', str(OUT / '7-system-toggles.png'))

            # --- Docked terminal: the real Alacritty over the terminal tile ----------
            snap_t = puckctl('snapshot')[1]['dashboard']
            term_tiles = [m for m in snap_t['modules'] if m['kind'] == 'terminal']
            check('terminal_tile_added_once_at_start', len(term_tiles) == 1, term_tiles)
            # PhaseShift put it on screen and shows: the terminal opens and docks.
            term_ui = wait_for(lambda: ipc_json('terminal'), lambda t: t and t.get('hole_active'), timeout=20)
            evidence['terminal'] = {'docked': term_ui}

            def term_window():
                found = [w for w in query('windows') if w['app_id'] == 'puck.terminal']
                return found[-1] if found else {}
            tw, dash = term_window(), dashboard_window()
            code = 0
            hole = term_ui.get('hole') or {}
            evidence['terminal']['window'] = tw
            evidence['terminal']['dashboard'] = dash
            check('terminal_opened_and_docked', code == 0 and term_ui.get('hole_active') and not term_ui['placeholder']
                  and term_ui['mask_hole'] == hole, term_ui)

            def in_place(t):
                hole = ipc_json('terminal').get('hole') or {}     # PhaseShift may have settled its scrolling
                return bool(t) and bool(hole) and abs(t['x'] - (dash['x'] + hole['x'])) <= 4 and abs(t['y'] - (dash['y'] + hole['y'])) <= 4 \
                    and abs(t['w'] - hole['width']) <= 4 and abs(t['h'] - hole['height']) <= 4
            check('terminal_exactly_over_its_tile', in_place(tw) and tw.get('floating') and tw.get('scratchpad') == 'puck'
                  and tw.get('visible'), {'window': tw, 'hole': hole, 'dashboard': (dash.get('x'), dash.get('y'))})
            check('focus_given_back_to_phaseshift', (query('focused-window') or {}).get('id') == dash.get('id'),
                  query('focused-window'))
            # The docked Alacritty runs Puck's launcher, and Puck's look options
            # reached Alacritty (they go before -e, not to the launcher).
            term_pid = tw.get('pid')
            children = sp.run(['pgrep', '-a', '-P', str(term_pid)], capture_output=True, text=True).stdout \
                if term_pid else ''
            check('docked_terminal_runs_the_launcher', str(LAUNCHER) in children, children)
            try:
                term_args = Path(f'/proc/{term_pid}/cmdline').read_bytes().split(b'\0')
            except OSError:
                term_args = []
            e_at = term_args.index(b'-e') if b'-e' in term_args else -1
            check('terminal_look_options_go_to_alacritty', e_at > 0 and b'-o' in term_args[:e_at]
                  and term_args[e_at + 1:] in ([str(LAUNCHER).encode(), b''], [str(LAUNCHER).encode()]),
                  [a.decode(errors='replace') for a in term_args])

            try:
                from wayland_clients import compile_clients
                capture, pointer, _layer = compile_clients(base)
            except Exception as error:  # the pinned Umbriel checkout is missing
                capture = pointer = None
                evidence['notes'].append(f'terminal pixel and click checks skipped: {error}')
            # Skipping them is a failure, not a note: once it went unnoticed (a variable
            # clash broke the build of the clients).
            check('screen_pixel_and_pointer_clients_built', capture and pointer, evidence['notes'][-1:])
            if capture:
                # PhaseShift fills its screen here (no bar), so a spot in PhaseShift is the
                # same spot on that screen; pixels are read per screen, clicks over all.
                screen_left = 1280 if dash['output'] == 'HEADLESS-2' else 0

                def pixel(x, y):
                    x -= screen_left
                    p = sp.Popen([str(capture), '--output', dash['output']], env=dict(env, CAPTURE_PROBES=f'{x} {y}'),
                                 stdout=sp.PIPE, stderr=sp.STDOUT, text=True)
                    try:
                        text, _ = p.communicate(timeout=1.5)
                    except sp.TimeoutExpired:
                        p.terminate()
                        text, _ = p.communicate(timeout=5)
                    values = [part.split('=')[1] for line in text.splitlines() if line.startswith('probe ')
                              for part in line.split() if part.startswith('rgb=')]
                    return values[-1] if values else None

                def click(x, y, extent=(2560, 800)):
                    sp.run([str(pointer), str(extent[0]), str(extent[1]), 'move', str(x), str(y), 'pause', '200', 'press', '272',
                            'pause', '100', 'release', '272', 'pause', '300'], env=env, timeout=10,
                           stdout=logs['clients'], stderr=logs['clients'])
                    time.sleep(.5)
                inside = (dash['x'] + hole['x'] + hole['width'] // 2, dash['y'] + hole['y'] + hole['height'] // 2)
                beside = (dash['x'] + hole['x'] - 8, dash['y'] + hole['y'] + hole['height'] // 2)
                colours = {'inside': pixel(*inside), 'beside': pixel(*beside)}
                evidence['terminal']['pixels'] = colours
                check('terminal_seen_through_phaseshift', colours['inside'] and colours['beside']
                      and colours['inside'] != colours['beside'], colours)
                # See-through around the tiles: PhaseShift's margin and the gap beside
                # the terminal show exactly what is there with PhaseShift put away (the
                # workspace), while a tile's card is drawn in the theme's card colour.
                look = ipc_json('look')
                card = json.loads(ipc('itemRect', 'tileCard'))
                toggles_box = json.loads(ipc('itemRect', 'tile_system_toggles'))
                spots = {'margin': (dash['x'] + 3, dash['y'] + 300),
                         'gap': (dash['x'] + int(toggles_box['x'] + toggles_box['width']) + 3, dash['y'] + 300),
                         'card': (dash['x'] + int(card['x'] + card['width'] / 2), dash['y'] + int(card['y']) + 6)}
                # A window filling that workspace, so there is something to see.
                must('scratchpad-toggle', 'puck', settle=1)
                behind = spawn('Behind', 1280, 800)
                must('window-move-to', 'top_left', '0', '0', '--window', behind, settle=.5)
                hidden_px = {name: pixel(*at) for name, at in spots.items()}
                must('scratchpad-toggle', 'puck', settle=1)
                wait_for(lambda: ipc_json('terminal'), lambda t: t and t.get('hole_active'), timeout=10)
                shown_px = {name: pixel(*at) for name, at in spots.items()}
                evidence['see_through'] = {'look': look, 'spots': spots, 'shown': shown_px, 'hidden': hidden_px,
                                           'behind': window(behind)}
                must('window-close', behind, settle=.5)
                def through(seen, behind_px):
                    # Exactly what is behind; with a modal pad, darkened by Umbriel's backdrop.
                    if not seen or not behind_px:
                        return False
                    want = [int(behind_px[i:i + 2], 16) * (1 - BACKDROP_DIM if PAD_MODAL else 1) for i in (0, 2, 4)]
                    got = [int(seen[i:i + 2], 16) for i in (0, 2, 4)]
                    return all(abs(a - b) <= 2 for a, b in zip(want, got))
                evidence['see_through']['pad_modal'] = PAD_MODAL
                check('workspace_seen_around_the_tiles', hidden_px['margin'] not in (None, '000000')
                      and through(shown_px['margin'], hidden_px['margin']) and through(shown_px['gap'], hidden_px['gap']),
                      evidence['see_through'])
                # Cards are the theme colour at the style's card opacity (85 %) over what
                # is behind (darkened by Umbriel's backdrop when the pad is modal).
                def card_blend(seen, behind_px, surface, alpha):
                    if not seen or not behind_px:
                        return False
                    dim = 1 - BACKDROP_DIM if PAD_MODAL else 1
                    want = [alpha * int(surface[i:i + 2], 16) + (1 - alpha) * dim * int(behind_px[i:i + 2], 16)
                            for i in (0, 2, 4)]
                    got = [int(seen[i:i + 2], 16) for i in (0, 2, 4)]
                    return all(abs(a - b) <= 3 for a, b in zip(want, got))
                card_alpha = int(look['card'].lstrip('#')[:2], 16) / 255 if len(look['card']) == 9 else 1
                check('tiles_drawn_in_the_theme_colour_at_card_opacity',
                      card_blend(shown_px['card'], hidden_px['card'], look['surface'].lstrip('#').lower(), card_alpha)
                      and shown_px['card'] != hidden_px['card'], evidence['see_through'])
                # The virtual pointer is checked first on a quiet spot of PhaseShift (the empty
                # File drag transit shelf): a press counter in the window must go up. The first
                # virtual-pointer press of a session never reaches PhaseShift in this harness
                # (seen even before any terminal existed; later ones do), so up to two tries.
                hole0 = ipc_json('terminal').get('hole')
                for target in ((hole0['x'] - 8, hole0['y'] + 100), (hole0['x'] + 100, hole0['y'] + 100)):
                    at = (dash['x'] + target[0], dash['y'] + target[1])
                    sp.run([str(pointer), '2560', '800', 'move', str(at[0]), str(at[1]), 'pause', '300'], env=env,
                           timeout=10, stdout=logs['clients'], stderr=logs['clients'])
                    time.sleep(.3)
                    evidence['terminal'].setdefault('pointer_seen', []).append((target, ipc_json('pointer')))
                box = json.loads(ipc('itemRect', 'shelfDrop'))
                box_at = (dash['x'] + int(box['x'] + box['width'] / 2), dash['y'] + int(box['y'] + box['height'] / 2))
                mapping = None
                for attempt in (1, 2):
                    presses = ipc_json('pointer').get('presses', 0)
                    click(*box_at)
                    seen = ipc_json('pointer')
                    evidence['terminal'].setdefault('pointer_calibration', []).append((attempt, presses, seen))
                    if seen.get('presses', 0) > presses:
                        mapping = (lambda p: p, (2560, 800))
                        break
                check('virtual_pointer_reaches_phaseshift', mapping, evidence['terminal'].get('pointer_calibration'))
                convert, extent = mapping or (lambda p: p, (2560, 800))
                click_ = click

                def click(x, y):
                    click_(*convert((x, y)), extent=extent)
                click(*inside)
                focus = query('focused-window') or {}
                check('click_in_the_tile_reaches_the_terminal', focus.get('app_id') == 'puck.terminal'
                      and dashboard_window().get('visible') is True, focus)
                # Ctrl+, while the docked terminal has the keyboard: a key of PhaseShift's own
                # set, so Umbriel takes it before the terminal does.
                sp.run([str(pointer), *map(str, extent), 'keyboard-only', 'key-press', '29', 'mod', 'ctrl',
                        'pause', '100', 'tap', '51', 'pause', '100', 'key-release', '29', 'mod', 'none', 'pause', '200'],
                       env=env, timeout=10, stdout=logs['clients'], stderr=logs['clients'])
                came = wait_for(settings_windows, bool, timeout=6)
                evidence['ctrl_comma_terminal'] = {'came': [w['id'] for w in came or []], 'submap': query('submap')}
                check('ctrl_comma_works_while_the_terminal_has_the_keyboard',
                      bool(came) and dashboard_window()['visible'], evidence['ctrl_comma_terminal'])
                ipc('settingsClose')
                wait_for(settings_windows, lambda w: w == [])
                must('window-focus', term_window()['id'], settle=.5)
                # A click on PhaseShift away from the terminal, then one 8 pixels beside it
                # (recorded only).
                presses = ipc_json('pointer').get('presses')
                elsewhere = (dash['x'] + hole['x'] - 40, beside[1])
                click(*elsewhere)
                focus = query('focused-window') or {}
                check('click_on_phaseshift_reaches_it_and_terminal_stays_seen',
                      focus.get('app_id') == 'org.quickshell' and pixel(*inside) == colours['inside']
                      and ipc_json('pointer').get('presses', 0) > presses,
                      {'focus': focus.get('app_id'), 'presses': (presses, ipc_json('pointer'))})
                click(*beside)
                evidence['terminal']['click_8px_beside'] = {'focus': (query('focused-window') or {}).get('app_id'),
                                                            'pointer': ipc_json('pointer')}
                # The tile under the pointer gets the desktop's focus highlight: 3 px of
                # the tertiary colour in the gap around it, seen on the screen.
                shelf = json.loads(ipc('itemRect', 'tile_file_shelf'))
                sp.run([str(pointer), *map(str, extent), 'move', *map(str, convert(box_at)), 'pause', '300'], env=env,
                       timeout=10, stdout=logs['clients'], stderr=logs['clients'])
                lit = wait_for(lambda: ipc_json('look'), lambda l: l.get('highlighted') == 'tile_file_shelf', timeout=5)
                ring_px = pixel(dash['x'] + int(shelf['x'] + shelf['width'] / 2), dash['y'] + int(shelf['y']) - 2)
                ipc('captureWindow', str(OUT / '8-tile-highlight.png'))
                time.sleep(1)
                evidence['highlight'] = {'look': lit, 'ring_pixel': ring_px}
                check('tile_under_pointer_highlighted_like_the_desktop', lit.get('highlighted') == 'tile_file_shelf'
                      and ring_px is not None and near(ring_px, lit['highlight'].lstrip('#')[-6:].lower(), 4),
                      evidence['highlight'])

            must('scratchpad-toggle', 'puck', settle=1)
            hidden = term_window()
            must('scratchpad-toggle', 'puck', settle=1)
            back = wait_for(term_window, lambda t: t.get('visible'))
            check('terminal_hides_and_shows_with_phaseshift', hidden.get('visible') is False and in_place(back),
                  {'hidden': hidden, 'back': back})

            # Asked for the CRT tube (as PhaseShift does in the Workshop theme; the
            # component test tst_terminal checks that it asks), the service and adapter
            # have Umbriel draw Puck's preset over the terminal's window; asked without
            # it, they take it off. Sent directly: this check's 1280x800 screen is too
            # small for the Workshop layout to show the whole terminal tile.
            effect = lambda t: (t.get('window_effect') or {})
            area = ipc_json('terminal').get('hole')
            plain = term_window()
            code_on, _ = puckctl('dock_terminal', {'area': area, 'effect': 'crt'})
            tube = wait_for(term_window, lambda t: effect(t).get('name') == 'puck-crt', timeout=10)
            evidence['terminal']['effect'] = {'area': area, 'before': effect(plain), 'with_crt': effect(tube)}
            check('the_crt_tube_is_drawn_over_the_terminal_when_asked', code_on == 0
                  and effect(plain).get('name', '') == '' and effect(tube).get('name') == 'puck-crt'
                  and effect(tube).get('source') == 'runtime' and tube.get('visible') and in_place(tube),
                  evidence['terminal']['effect'])
            code_off, _ = puckctl('dock_terminal', {'area': area})
            off = wait_for(term_window, lambda t: effect(t).get('name', '') == '', timeout=10)
            evidence['terminal']['effect']['without'] = effect(off)
            check('the_crt_tube_comes_off_when_not_asked', code_off == 0 and effect(off).get('name', '') == ''
                  and off.get('visible'), evidence['terminal']['effect'])

            # Editing the layout: the terminal is kept behind PhaseShift, which paints its
            # tile over it and has focus (Umbriel cannot minimize scratchpad windows).
            def covered():
                t = ipc_json('terminal')
                return (t.get('placeholder') is True and not t.get('hole_active')
                        and (query('focused-window') or {}).get('app_id') == 'org.quickshell')
            if capture:
                click(*inside)                                      # the terminal has focus first
            ipc('setEditing', 'true')
            editing = wait_for(covered, bool, timeout=8)
            seen = pixel(*inside) if capture else None
            check('terminal_covered_while_editing_the_layout', editing and (not capture or seen != colours['inside']),
                  {'ui': ipc_json('terminal'), 'pixel': seen, 'focus': query('focused-window')})
            ipc('setEditing', 'false')
            restored = wait_for(lambda: ipc_json('terminal'), lambda t: t.get('hole_active'), timeout=8)
            check('terminal_back_after_editing', restored.get('hole_active') and in_place(term_window())
                  and (not capture or pixel(*inside) == colours['inside']), restored)
            restored = term_window()

            must('window-close', restored.get('id'), settle=1)
            closed = wait_for(lambda: ipc_json('terminal'), lambda t: t.get('window') is None and t.get('placeholder'))
            check('closed_terminal_offers_to_open_again', closed.get('window') is None and 'closed' in (closed.get('message') or ''),
                  closed)
            check('open_again_button', ipc('press', 'terminalOpen') == 'pressed')
            reopened = wait_for(lambda: ipc_json('terminal'), lambda t: t.get('hole_active'), timeout=20)
            check('terminal_reopened_in_place', reopened.get('hole_active') and in_place(term_window()), reopened)

            # Removed again so the rest of the check keeps its layout and windows; PhaseShift
            # arranges itself again and keeps the terminal's place free under To-do.
            snap_t = puckctl('snapshot')[1]['dashboard']
            puckctl('remove', {'revision': snap_t['revision'], 'module': term_tiles[0]['id']})
            if term_window():
                must('window-close', term_window()['id'], settle=1)
            rearranged = wait_for(settled_layout, lambda l: l.get('arranged'), timeout=10)
            parked_now = next(m for m in puckctl('snapshot')[1]['dashboard']['modules']
                              if m['kind'] == 'parked_windows')['placement']
            todo_now = next(m for m in puckctl('snapshot')[1]['dashboard']['modules']
                            if m['kind'] == 'todo')['placement']
            check('rearranged_after_removing_a_tile', rearranged.get('arranged')
                  and 'Terminal' in [z['name'] for z in rearranged.get('reserved', [])]
                  and abs(parked_now['x'] + parked_now['width'] + 6 - todo_now.get('x', -99)) <= 1,
                  {'parked': parked_now, 'layout': rearranged})
            check('terminal_gone_after_removal', wait_for(term_window, lambda t: not t) == {})

            # --- Mini browser: the real Chromium app window over its tile --------
            # Synthetic pages from 127.0.0.1; a private profile in the check's state folder.
            web_tiles = [m for m in puckctl('snapshot')[1]['dashboard']['modules'] if m['kind'] == 'mini_browser']
            check('mini_browser_tile_added_once_at_start', len(web_tiles) == 1, web_tiles)

            def web():
                return ipc_json('browser')

            def web_status():
                return web().get('status') or {}

            def browser_window():
                pid = web_status().get('pid')
                found = [w for w in query('windows') if pid and w.get('pid') == pid]
                return found[-1] if found else {}

            def browser_in_place(w):
                """Where PhaseShift placed it: the tile, minus the bar's strip while that is open."""
                d, t = dashboard_window(), web().get('rect') or {}
                return bool(w) and bool(t) and abs(w['x'] - (d['x'] + t['x'])) <= 4 \
                    and abs(w['y'] - (d['y'] + t['y'])) <= 4 and abs(w['w'] - t['width']) <= 4 \
                    and abs(w['h'] - t['height']) <= 4

            # PhaseShift docks it by itself; the first start of Chromium takes a while here.
            b = wait_for(web, lambda b: b.get('active') and (b.get('status') or {}).get('running')
                         and browser_window(), timeout=45)
            bw = browser_window()
            evidence['browser'] = {'docked': b, 'window': bw}
            check('mini_browser_opened_and_docked_over_its_tile', browser_in_place(bw) and bw.get('floating')
                  and bw.get('scratchpad') == 'puck' and bw.get('visible')
                  and bw.get('app_id', '').endswith('-PuckMiniBrowser'), evidence['browser'])
            pid = web_status().get('pid')
            # Chromium rewrites its arguments into one string, so they are searched in it.
            try:
                args = ' ' + Path(f'/proc/{pid}/cmdline').read_bytes().replace(b'\0', b' ').decode() + ' '
            except (OSError, TypeError, UnicodeDecodeError):
                args = ''
            evidence['browser']['args'] = args
            check('mini_browser_private_pipe_and_profile', ' --remote-debugging-pipe ' in args
                  and '--remote-debugging-port' not in args
                  and f' --user-data-dir={browser_profile} ' in args
                  and ' --ozone-platform=wayland ' in args and ' --profile-directory=PuckMiniBrowser ' in args
                  and f' --app=file://{state}/browser/puck-empty-page.html ' in args
                  and browser_profile.exists() and browser_profile.stat().st_mode & 0o777 == 0o700,
                  evidence['browser']['args'])
            tile_b = b.get('tile') or {}
            hole_b = b.get('mask_hole') or {}
            # Nothing opened yet: Puck's bar is there to type into; the page is below it.
            check('empty_page_shows_the_bar', b.get('bar_open') is True and b.get('address_field') == ''
                  and abs(hole_b.get('y', 0) - (tile_b.get('y', 0) + 40)) <= 1
                  and abs(hole_b.get('height', 0) - (tile_b.get('height', 0) - 40)) <= 1, b)
            green = page_url + '/green'
            ipc('browserGo', green)
            g = wait_for(web, lambda b: (b.get('status') or {}).get('address') == green and not b.get('bar_open')
                         and (b.get('status') or {}).get('title') == 'Green page'
                         and (b.get('mask_hole') or {}).get('height') == tile_b.get('height'), timeout=20)
            hole_g = g.get('mask_hole') or {}
            evidence['browser']['green'] = g
            check('typed_address_opens_and_the_bar_folds', g.get('bar_open') is False
                  and g['status'].get('failed') is False and hole_g.get('height') == tile_b.get('height')
                  and hole_g.get('y') == tile_b.get('y'), g)
            if capture:
                d = dashboard_window()
                centre = (d['x'] + tile_b['x'] + tile_b['width'] // 2, d['y'] + tile_b['y'] + tile_b['height'] // 2)
                top = (centre[0], d['y'] + tile_b['y'] + 12)
                seen = wait_for(lambda: pixel(*centre), lambda p: near(p, PAGE_COLOUR), timeout=15)
                # The bar folded: the page moves back up to the tile's top.
                top_seen = wait_for(lambda: pixel(*top), lambda p: near(p, PAGE_COLOUR), timeout=6)
                evidence['browser']['pixels'] = {'centre': seen, 'top': top_seen}
                check('page_seen_through_phaseshift', near(seen, PAGE_COLOUR), evidence['browser']['pixels'])
                # No bar and no strip over the page until asked.
                check('no_bar_or_strip_over_the_page', near(evidence['browser']['pixels']['top'], PAGE_COLOUR),
                      evidence['browser']['pixels'])
                # Alt held with the pointer on the page (the page has the keyboard):
                # the helper tells the service and PhaseShift opens its bar, moving the
                # page below it. Then, as a person would, the pointer goes onto the bar
                # (over the Back button), where the bar stays; back on the page, it folds.
                # Done twice: with Umbriel's focus following clicks (as the rest of this
                # check), then following the pointer (follows_mouse = "always", where
                # pointing at a window also lifts it: the reason the page is moved below
                # the bar rather than left under it).
                def alt_round(suffix, follows_pointer):
                    record = evidence['browser'].setdefault('alt_rounds', {})[suffix or 'click'] = {}
                    requests = web_status().get('bar_requests', 0)
                    on_bar = (d['x'] + tile_b['x'] + 14, d['y'] + tile_b['y'] + 20)
                    held = sp.Popen([str(pointer), '2560', '800', 'move', str(centre[0]), str(centre[1] - 20),
                                     'pause', '300', 'move', str(centre[0]), str(centre[1]), 'pause', '300',
                                     'key-press', '56', 'mod', 'alt', 'pause', '300',
                                     'move', str(centre[0]), str(centre[1] + 5), 'pause', '300',
                                     'key-release', '56', 'mod', 'none', 'pause', '200',
                                     'move', str(on_bar[0]), str(on_bar[1]), 'pause', '7000',
                                     'move', str(centre[0]), str(centre[1]), 'pause', '300'],
                                    env=env, stdout=logs['clients'], stderr=logs['clients'])
                    # Who sees Alt depends on who has the keyboard: the page's helper (counted
                    # in bar_requests) or PhaseShift itself (with focus following clicks,
                    # PhaseShift keeps it). Either opens the bar, so only that is waited for:
                    # waiting for the page's count used up the whole timeout in the click
                    # round, and the bar was then looked at only as the pointer left it.
                    opened = wait_for(web, lambda b: b.get('bar_open'), timeout=6)
                    focus_open = (query('focused-window') or {}).get('app_id')
                    bar_px = wait_for(lambda: pixel(*top), lambda p: p and not near(p, PAGE_COLOUR), timeout=4) \
                        if opened else None
                    record['opened'] = {'ui': opened, 'bar_pixel': bar_px, 'requests_before': requests,
                                        'focus': focus_open}
                    # Opening the bar does not move the keyboard.
                    check('alt_over_the_page_opens_the_bar' + suffix, opened.get('bar_open') is True
                          and bar_px is not None and not near(bar_px, PAGE_COLOUR), record['opened'])
                    # Sampled while waiting, so a fold shows what PhaseShift felt then.
                    samples, until = [], time.time() + 2   # longer than the moment it waits after Alt
                    while time.time() < until:
                        s = web()
                        samples.append({k: s.get(k) for k in ('bar_open', 'bar_hovered', 'bar_asked',
                                                              'pointer_on_phaseshift')}
                                       | {'t': round(time.time() - until + 2, 2),
                                          'on_page': (s.get('status') or {}).get('pointer_on_page'),
                                          'window_y': (s.get('window') or {}).get('y'),
                                          'hole_y': (s.get('mask_hole') or {}).get('y')})
                        time.sleep(.2)
                    record['samples'] = samples
                    still = web()
                    still_px = pixel(*top)
                    record['pointed_at'] = {'bar_open': still.get('bar_open'), 'pixel': still_px,
                                            'focus': (query('focused-window') or {}).get('app_id')}
                    check('bar_stays_while_pointed_at' + suffix, still.get('bar_open') is True
                          and not near(still_px, PAGE_COLOUR), record['pointed_at'])
                    held.wait(timeout=15)
                    # Back on the page: it folds and the page moves up. Puck does not move the
                    # keyboard itself any more (asking Umbriel to focus a window threw the
                    # pointer to its centre where the cursor follows focus), so whichever window
                    # had it when the bar opened still has it.
                    folded = wait_for(web, lambda b: b.get('bar_open') is False, timeout=6)
                    top_px = wait_for(lambda: pixel(*top), lambda p: near(p, PAGE_COLOUR), timeout=6)
                    focus = query('focused-window') or {}
                    record['folded'] = {'ui': folded, 'focus': focus.get('app_id'), 'top': top_px}
                    check('bar_folds_when_left_and_the_page_moves_back_up' + suffix,
                          folded.get('bar_open') is False and near(top_px, PAGE_COLOUR), record['folded'])
                    check('bar_leaves_the_keyboard_where_it_was' + suffix,
                          focus.get('app_id') == focus_open, record['folded'])

                alt_round('', False)
                follows = base / 'follows-pointer.toml'
                follows.write_text(CONFIG.replace('follows_mouse = "off"', 'follows_mouse = "always"'))
                replaced = sp.run(['/usr/bin/umbriel', 'config-replace', str(follows)], env=env,
                                  capture_output=True, text=True, timeout=10)
                time.sleep(.5)
                evidence['browser']['follows_pointer_config'] = (replaced.returncode, replaced.stdout + replaced.stderr)
                check('focus_follows_pointer_trial_applied', replaced.returncode == 0,
                      evidence['browser']['follows_pointer_config'])
                alt_round('_focus_follows_pointer', True)
                # With "cursor follows focus" too (Umbriel moves the
                # pointer to whichever window gets the keyboard), Alt over the page must
                # not throw the pointer to the middle of PhaseShift (the screen's centre).
                # The pointer is left still over the page after Alt; PhaseShift's own
                # hover tells where it is when it is over PhaseShift.
                warp_cfg = base / 'cursor-follows-focus.toml'
                warp_cfg.write_text(CONFIG.replace('follows_mouse = "off"',
                                                   'follows_mouse = "always"\n[input.cursor]\nfollows_focus = true'))
                warp_set = sp.run(['/usr/bin/umbriel', 'config-replace', str(warp_cfg)], env=env,
                                  capture_output=True, text=True, timeout=10)
                time.sleep(.5)
                check('cursor_follows_focus_trial_applied', warp_set.returncode == 0,
                      warp_set.stdout + warp_set.stderr)
                d = dashboard_window()
                requests = web_status().get('bar_requests', 0)
                # Onto PhaseShift first, then onto the page: pointing at it gives it the keys.
                still = sp.Popen([str(pointer), '2560', '800', 'move', str(centre[0] + 400), str(centre[1]),
                                  'pause', '400', 'move', str(centre[0]), str(centre[1] - 20),
                                  'pause', '400', 'move', str(centre[0]), str(centre[1]), 'pause', '400',
                                  'key-press', '56', 'mod', 'alt', 'pause', '300',
                                  'move', str(centre[0]), str(centre[1] + 5), 'pause', '300',
                                  'key-release', '56', 'mod', 'none', 'pause', '4000'],
                                 env=env, stdout=logs['clients'], stderr=logs['clients'])
                samples = []
                opened = wait_for(web, lambda b: b.get('bar_open')
                                  and (b.get('status') or {}).get('bar_requests', 0) > requests, timeout=6)
                for _ in range(25):            # through the bar opening and folding again
                    samples.append(ipc_json('pointer'))
                    time.sleep(.15)
                still.wait(timeout=15)
                mid = (d['w'] / 2, d['h'] / 2)
                thrown = [p for p in samples if p and p.get('hovered')
                          and abs(p['x'] - mid[0]) < 80 and abs(p['y'] - mid[1]) < 80]
                evidence['browser']['cursor_follows_focus'] = {'opened': bool(opened and opened.get('bar_open')),
                                                               'requests': (requests, web_status().get('bar_requests')),
                                                               'focus': (query('focused-window') or {}).get('app_id'),
                                                               'status': web_status(),
                                                               'samples': samples[:6] + samples[-3:],
                                                               'thrown': thrown[:3]}
                # Headless Umbriel does not move its pointer with focus, so the throw itself
                # cannot be seen here; its cause can: the page, which had the keys when Alt
                # was pressed, must still have them after the bar opened and folded.
                check('alt_does_not_throw_the_pointer_with_cursor_following_focus',
                      bool(opened and opened.get('bar_open')) and not thrown
                      and evidence['browser']['cursor_follows_focus']['focus'].endswith('-PuckMiniBrowser'),
                      evidence['browser']['cursor_follows_focus'])
                back_cfg = sp.run(['/usr/bin/umbriel', 'config-replace', str(config)], env=env,
                                  capture_output=True, text=True, timeout=10)
                check('focus_follows_clicks_again', back_cfg.returncode == 0, back_cfg.stdout + back_cfg.stderr)
                # The pointer rests on the page: give PhaseShift the keys back for what follows.
                must('window-focus', dashboard_window()['id'], settle=.5)
            # A page that cannot load: the bar shows by itself, so the address can be changed.
            ipc('browserGo', 'http://127.0.0.1:9/')
            failed = wait_for(web, lambda b: (b.get('status') or {}).get('failed') and b.get('bar_open'), timeout=20)
            check('page_that_cannot_load_shows_the_bar', failed.get('bar_open') is True
                  and failed['status'].get('failed') is True, failed)
            ipc('browserGo', green)
            wait_for(web, lambda b: (b.get('status') or {}).get('address') == green
                     and not (b.get('status') or {}).get('failed') and not b.get('bar_open'), timeout=20)

            must('scratchpad-toggle', 'puck', settle=1)
            hidden = browser_window()
            must('scratchpad-toggle', 'puck', settle=1)
            back = wait_for(browser_window, lambda w: w.get('visible'), timeout=8)
            check('mini_browser_hides_and_shows_with_phaseshift', hidden.get('visible') is False
                  and browser_in_place(back), {'hidden': hidden, 'back': back})

            # A window that slips just after PhaseShift opens (seen live: Chromium, just
            # started, ended up beside its tile) is put back by the few checks that follow
            # each opening; nothing is checked once those seconds are over.
            must('scratchpad-toggle', 'puck', settle=1)
            must('scratchpad-toggle', 'puck', settle=.6)
            wait_for(browser_window, lambda w: w.get('visible') and browser_in_place(w), timeout=8)
            must('window-move-to', 'top_left', '20', '20', '--window', browser_window().get('id'), settle=.2)
            slipped = browser_window()
            restored = wait_for(browser_window, browser_in_place, timeout=8)
            check('slipped_browser_put_back_after_opening', not browser_in_place(slipped)
                  and browser_in_place(restored), {'slipped': slipped, 'restored': restored})
            time.sleep(5)
            must('window-move-to', 'top_left', '20', '20', '--window', browser_window().get('id'), settle=2)
            late = browser_window()
            check('no_checks_after_the_opening_seconds', not browser_in_place(late), late)
            must('scratchpad-toggle', 'puck', settle=1)
            must('scratchpad-toggle', 'puck', settle=1)
            again = wait_for(browser_window, lambda w: w.get('visible') and browser_in_place(w), timeout=8)
            check('next_opening_puts_it_back', browser_in_place(again), again)

            # Gap between tiles and margin around PhaseShift, from the Appearance
            # page: the tiles move, the docked browser follows its tile, the file keeps
            # only what was changed.
            before_rect = dict(web().get('rect') or {})
            ipc('openSettingsFromPhaseShift')
            time.sleep(1)
            set_gap = ipc('appearanceSet', 'tile_gap', '16')
            set_margin = ipc('appearanceSet', 'outer_margin', '24')
            ipc('settingsClose')
            moved = wait_for(web, lambda b: (b.get('rect') or {}) != before_rect and (b.get('rect') or {}).get('x'),
                             timeout=10)
            spaced = wait_for(browser_window, browser_in_place, timeout=10)
            saved = json.loads(style_file.read_text()) if style_file.exists() else None
            evidence['browser']['spacing'] = {'before': before_rect, 'after': moved.get('rect'), 'window': spaced,
                                              'saved': saved, 'calls': (set_gap, set_margin)}
            check('gap_and_margin_move_tiles_and_docked_browser', (moved.get('rect') or {}) != before_rect
                  and browser_in_place(spaced) and saved == {'version': 1, 'tile_gap': 16, 'outer_margin': 24},
                  evidence['browser']['spacing'])
            style_file.unlink()
            back = wait_for(web, lambda b: (b.get('rect') or {}) == before_rect, timeout=10)
            check('gap_and_margin_back_when_the_file_goes', (back.get('rect') or {}) == before_rect
                  and wait_for(browser_window, browser_in_place, timeout=10) is not None
                  and browser_in_place(browser_window()), {'rect': back.get('rect'), 'want': before_rect})

            # Paste into the page (once broken while the terminal
            # pasted fine): a copy made elsewhere, a click on the page, Ctrl+V.
            if pointer and 'convert' in locals():
                ipc('browserGo', page_url + '/paste')
                wait_for(web, lambda b: (b.get('status') or {}).get('title') == 'empty'
                         and not b.get('bar_open'), timeout=20)
                paste_text = 'Puck paste check 7319'
                sp.run(['/usr/bin/wl-copy', '-n', '--', paste_text], env=env, check=True, timeout=10)
                time.sleep(.5)
                bw = browser_window()
                spot = (bw['x'] + bw['w'] // 2, bw['y'] + bw['h'] // 2)
                sp.run([str(pointer), *map(str, extent), 'move', *map(str, convert(spot)), 'pause', '200',
                        'click', '272', 'pause', '300', 'mod', 'ctrl', 'pause', '100', 'tap', '47',
                        'pause', '100', 'mod', 'none', 'pause', '300'], env=env, timeout=10,
                       stdout=logs['clients'], stderr=logs['clients'])
                # The page's title is the window's title too, which Umbriel reports at once.
                got = wait_for(browser_window, lambda w: (w or {}).get('title', '').startswith('got:'), timeout=6)
                evidence['browser']['paste'] = {'window_title': (got or {}).get('title'),
                                                'focus': (query('focused-window') or {}).get('app_id')}
                check('paste_into_the_mini_browser', (got or {}).get('title') == 'got:' + paste_text,
                      evidence['browser']['paste'])
                # The copy is the check's own: out of the clipboard history again, so the
                # clipboard checks below see only theirs.
                for item in (puckctl('clipboard_list')[1].get('items') or []):
                    if paste_text in json.dumps(item):
                        puckctl('clipboard_delete', {'item': item['id']})
                ipc('browserGo', green)
                wait_for(web, lambda b: (b.get('status') or {}).get('address') == green and not b.get('bar_open'),
                         timeout=20)

            # Closed (Alt+Q, say): the tile offers to open it again, on the same page.
            must('window-close', browser_window().get('id'), settle=2)
            closed = wait_for(web, lambda b: b.get('placeholder') and 'closed' in (b.get('message') or ''), timeout=15)
            check('closed_browser_offers_to_open_again', closed.get('placeholder') is True
                  and 'closed' in (closed.get('message') or ''), closed)
            check('browser_open_again_button', ipc('press', 'browserOpen') == 'pressed')
            reopened = wait_for(web, lambda b: b.get('active') and (b.get('status') or {}).get('running')
                                and (b.get('status') or {}).get('address') == green and browser_window(), timeout=45)
            check('browser_reopened_in_place_on_the_same_page', reopened.get('active') is True
                  and browser_in_place(browser_window()) and reopened.get('bar_open') is False, reopened)
            if capture:
                seen = wait_for(lambda: pixel(*centre), lambda p: near(p, PAGE_COLOUR), timeout=15)
                check('reopened_page_seen', near(seen, PAGE_COLOUR), seen)

            # Removed again so the rest of the check keeps its layout and windows.
            snap_b = puckctl('snapshot')[1]['dashboard']
            puckctl('remove', {'revision': snap_b['revision'], 'module': web_tiles[0]['id']})
            if browser_window():
                must('window-close', browser_window()['id'], settle=2)
            check('browser_gone_after_removal', wait_for(lambda: [w for w in query('windows')
                                                                 if w['app_id'].endswith('-PuckMiniBrowser')],
                                                         lambda found: not found, timeout=10) == [])

            reopened = dashboard_window()
            evidence['dashboard_after_reopen'] = reopened
            check('reopened_window_still_the_dashboard_member', reopened.get('scratchpad') == 'puck', reopened)
            evidence['notes'].append('window id before hide/reopen %s, after %s' % (dash_id, reopened.get('id')))

            # The Hide button puts the dashboard away in its scratchpad (same window, still
            # a member) instead of closing the window; summoning brings it straight back.
            before = dashboard_window()
            check('hide_button_pressed', ipc('dismiss') == '')       # what Escape does (no button)
            after = wait_for(dashboard_window, lambda w: w['visible'] is False)
            check('hide_button_dismisses_into_scratchpad',
                  after['visible'] is False and after.get('id') == before.get('id') and after.get('scratchpad') == 'puck',
                  {'before': before, 'after': after})
            must('scratchpad-toggle', 'puck', settle=1)
            check('summon_after_hide_button', dashboard_window()['visible'] is True, dashboard_window())

            # --- Parked-windows area ---------------------------------------------------
            check('no_add_button_for_parked_area', ipc('press', 'addParkedArea') == 'missing')
            area = next(m for m in puckctl('snapshot')[1]['dashboard']['modules'] if m['kind'] == 'parked_windows')
            rev = puckctl('snapshot')[1]['dashboard']['revision']
            # Resize it, through the protocol, as Edit layout would.
            code, out = puckctl('place', {'revision': rev, 'module': area['id'],
                                          'placement': dict(area['placement'], width=area['placement']['width'] - 20)})
            check('parked_area_placeable', code == 0, out)
            # it can be removed (its place shows as an outline) and added back.
            code_r, out_r = puckctl('remove', {'revision': rev + 1, 'module': area['id']})
            gone = wait_for(lambda: ipc_json('layout'),
                            lambda l: any(z.get('name') == 'Parked windows' for z in l.get('reserved', [])), 5)
            rev = puckctl('snapshot')[1]['dashboard']['revision']
            code_a, out_a = puckctl('add_module', {'revision': rev, 'kind': 'parked_windows',
                                                   'placement': {'x': 0, 'y': 3000, 'width': 720, 'height': 420}})
            back = wait_ui(lambda s: s['parked_area'] is not None)
            check('parked_area_removable_and_added_back', code_r == 0 and code_a == 0 and back['parked_area'] is not None
                  and any(z.get('name') == 'Parked windows' for z in gone.get('reserved', [])),
                  {'removed': out_r if code_r else 'ok', 'outline': gone.get('reserved'), 'added': out_a if code_a else 'ok'})

            # Park three windows of different shapes on the dashboard's monitor.
            must('scratchpad-toggle', 'puck', settle=.8)   # put the dashboard away to work
            work = spawn('Work', 640, 400)
            tall, wide, square = spawn('Tall', 360, 700), spawn('Wide', 900, 300), spawn('Square', 500, 500)
            for wid in (tall, wide, square):
                must('window-focus', wid)
                must('window-move-to-scratchpad', 'puck-parked')
            s = wait_ui(lambda s: s['parked_area'] and len(s['parked_area']['tiles']) == 3)
            tiles = s['parked_area']['tiles']
            evidence['tiles'] = tiles
            check('tiles_for_parked_windows_in_parking_order', [t['id'] for t in tiles] == [tall, wide, square], tiles)

            def ratio_ok(t):
                return abs(t['width'] / t['height'] - t['window_width'] / t['window_height']) \
                    <= 0.03 * (t['window_width'] / t['window_height']) + 1 / t['height']
            check('tiles_keep_window_proportions', all(ratio_ok(t) for t in tiles), tiles)
            check('tiles_labelled', [t['label'] for t in tiles] == ['Bring back Tall', 'Bring back Wide', 'Bring back Square'],
                  tiles)
            overlaps = [(a['id'], b['id']) for i, a in enumerate(tiles) for b in tiles[i+1:]
                        if a['x'] < b['x'] + b['width'] and b['x'] < a['x'] + a['width']
                        and a['y'] < b['y'] + b['height'] and b['y'] < a['y'] + a['height']]
            check('tiles_do_not_overlap', not overlaps, overlaps)

            # Real previews: captured once on parking, even with the dashboard hidden.
            def previews():
                listed = puckctl('list_parked')[1]['parked']
                return {w['id']: w.get('preview') for w in listed}
            got = wait_for(previews, lambda p: len(p) == 3 and all(p.values()), timeout=10)
            evidence['previews_on_park'] = got
            def png_size(path):
                data = Path(path).read_bytes()
                return int.from_bytes(data[16:20], 'big'), int.from_bytes(data[20:24], 'big')
            sizes = {wid: png_size(p['path']) if p and Path(p['path']).exists() else None for wid, p in got.items()}
            check('preview_captured_on_park_while_hidden', all(sizes.values())
                  and all(sizes[w] == (got[w]['width'], got[w]['height']) for w in sizes), {'sizes': sizes, 'previews': got})
            win_sizes = {w['id']: (w['w'], w['h']) for w in query('windows') if w['id'] in got}
            check('preview_keeps_window_proportions', all(
                abs(sizes[w][0] / sizes[w][1] - win_sizes[w][0] / win_sizes[w][1]) < 0.03 * win_sizes[w][0] / win_sizes[w][1]
                for w in got), {'png': sizes, 'windows': win_sizes})
            hidden_serials = {w: p['serial'] for w, p in previews().items()}
            time.sleep(2.5)
            check('no_capture_while_dashboard_hidden', {w: p['serial'] for w, p in previews().items()} == hidden_serials,
                  {'before': hidden_serials, 'after': previews()})

            # Summon from a known workspace, then click the tall window's tile.
            must('window-focus', work)
            must('window-move-to-workspace', '--index', 2, settle=.5)
            origin = next(w for w in query('workspaces') if w['focused'])
            evidence['origin'] = origin
            must('scratchpad-toggle', 'puck', settle=1)
            s = wait_ui(lambda s: (s['desktop']['origin'] or {}).get('id') == origin['id'])
            check('area_shows_no_words_when_windows_are_parked', s['parked_area']['status'] == '', s['parked_area'])
            s = wait_ui(lambda s: s['parked_area'] and all(t['shows_image'] for t in s['parked_area']['tiles']), timeout=8)
            tiles = s['parked_area']['tiles']
            check('tiles_show_real_images', len(tiles) == 3 and all(t['shows_image'] for t in tiles), tiles)
            check('image_tiles_keep_proportions', all(
                abs(t['width'] / t['height'] - t['preview']['width'] / t['preview']['height'])
                <= 0.03 * t['preview']['width'] / t['preview']['height'] + 1 / t['height'] for t in tiles), tiles)
            before = {w: p['serial'] for w, p in previews().items()}
            time.sleep(2.5)
            after = {w: p['serial'] for w, p in previews().items()}
            check('previews_refresh_while_dashboard_shows', all(after[w] > before[w] for w in before),
                  {'before': before, 'after': after})
            tall_preview = previews()[tall]['path']
            shot('2-parked-area')
            check('click_tile', ipc('clickParked', tall) == 'pressed')
            s = wait_ui(lambda s: [t['id'] for t in s['parked_area']['tiles']] == [wide, square] and not s['parked_area']['pending'])
            check('tile_removed_after_retrieval', [t['id'] for t in s['parked_area']['tiles']] == [wide, square], s['parked_area'])
            w = window(tall)
            evidence['retrieved_window'] = w
            check('clicked_window_on_summoning_workspace', w['workspace'] == origin['id'] and w['scratchpad'] == '' and w['visible'], w)
            check('clicked_window_focused', (query('focused-window') or {}).get('id') == tall)
            check('dashboard_hidden_by_retrieval', dashboard_window()['visible'] is False, dashboard_window())
            check('app_alive_after_retrieval', apps['Tall'].poll() is None)
            check('preview_removed_after_retrieval', wait_for(lambda: Path(tall_preview).exists(), lambda e: not e, timeout=3)
                  is False and tall not in previews(), tall_preview)

            # A parked app quitting: its tile goes.
            apps['Square'].terminate()
            s = wait_ui(lambda s: [t['id'] for t in s['parked_area']['tiles']] == [wide])
            check('closed_app_tile_removed', [t['id'] for t in s['parked_area']['tiles']] == [wide], s['parked_area'])

            # --- Alt+click a parked window: use it over PhaseShift -----------
            if not dashboard_window()['visible']:
                must('scratchpad-toggle', 'puck', settle=1)
            wait_ui(lambda s: s['parked_area'] and [t['id'] for t in s['parked_area']['tiles']] == [wide])
            dash = dashboard_window()
            if capture:
                box = json.loads(ipc('itemRect', 'parkedTile'))
                tile_at = (dash['x'] + int(box['x'] + box['width'] / 2), dash['y'] + int(box['y'] + box['height'] / 2))
                centre = (dash['x'] + dash['w'] // 2, dash['y'] + dash['h'] // 2)
                clip_box = json.loads(ipc('itemRect', 'tile_clipboard'))
                side = (dash['x'] + int(clip_box['x'] + clip_box['width'] / 2), dash['y'] + dash['h'] // 2)
                before_px, before_side = pixel(*centre), pixel(*side)

                def screen_picture(name, dash, step=4):
                    # A real picture of the screen (what the capture protocol sees, unlike
                    # `shot`, which is PhaseShift's own drawing): one reading every `step` px.
                    import struct
                    import zlib
                    cols, rows = dash['w'] // step, dash['h'] // step
                    spots = [(dash['x'] - screen_left + c * step, dash['y'] + r * step)
                             for r in range(rows) for c in range(cols)]
                    found = {}
                    for start in range(0, len(spots), 6000):   # an environment value is capped at 128 KiB
                        batch = spots[start:start + 6000]
                        p = sp.Popen([str(capture), '--output', dash['output']],
                                     env=dict(env, CAPTURE_PROBES=' '.join(f'{x} {y}' for x, y in batch)),
                                     stdout=sp.PIPE, stderr=sp.STDOUT, text=True)
                        try:
                            text, _ = p.communicate(timeout=20)
                        except sp.TimeoutExpired:
                            p.terminate()
                            text, _ = p.communicate(timeout=5)
                        for line in text.splitlines():   # "probe <label> frame=N x=X y=Y rgb=RRGGBB"
                            if line.startswith('probe '):
                                fields = dict(part.split('=', 1) for part in line.split() if '=' in part)
                                if {'x', 'y', 'rgb'} <= fields.keys():
                                    found[(int(fields['x']), int(fields['y']))] = fields['rgb']
                    seen = [found[spot] for spot in spots if spot in found]
                    if len(seen) != len(spots):
                        evidence['notes'].append(f'screen picture {name}: {len(seen)} of {len(spots)} readings')
                        return
                    raw = b''.join(b'\x00' + b''.join((int(seen[r * cols + c], 16) & 0xffffff).to_bytes(3, 'big')
                                                      for c in range(cols))
                                   for r in range(rows))
                    def chunk(kind, data):
                        return struct.pack('>I', len(data)) + kind + data + \
                            struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)
                    png = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', cols, rows, 8, 2, 0, 0, 0)) \
                        + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b'')
                    (OUT / f'{name}.png').write_bytes(png)
                    evidence['screenshots'].append(f'{name}.png')
                # A real Alt+click: Alt held on the virtual keyboard, then a click on the tile.
                sp.run([str(pointer), *map(str, extent), 'mod', 'alt', 'move', *map(str, convert(tile_at)),
                        'pause', '200', 'press', '272', 'pause', '100', 'release', '272', 'pause', '200',
                        'mod', 'none', 'pause', '200'], env=env, timeout=10,
                       stdout=logs['clients'], stderr=logs['clients'])
                listed = wait_for(lambda: puckctl('list_parked')[1],
                                  lambda st: (st.get('borrowed') or {}).get('visible'), timeout=10)
                w = window(wide)
                evidence['borrow'] = {'status': listed, 'window': w, 'dashboard': dash}
                check('alt_click_opens_parked_window_over_phaseshift',
                      w['scratchpad'] == 'puck' and w['visible'] and dashboard_window()['visible']
                      and (query('focused-window') or {}).get('id') == wide, evidence['borrow'])
                check('alt_click_keeps_it_listed_and_marked',
                      [(p['id'], p['borrowed']) for p in listed['parked']] == [(wide, True)], listed)
                s = wait_ui(lambda s: s['parked_area'] and s['parked_area']['tiles']
                            and s['parked_area']['tiles'][0].get('text') == 'In use over PhaseShift')
                check('tile_says_in_use', s['parked_area']['tiles'][0].get('text') == 'In use over PhaseShift',
                      s['parked_area'])
                # Seen through PhaseShift, also once PhaseShift has the focus (drawn on top):
                # nothing of PhaseShift is painted where the window is. Two spots: the centre
                # (the window's label) and one over the clipboard tile (the window's plain
                # background instead of the tile's card).
                time.sleep(.5)
                over_px = pixel(*centre)
                over_side = pixel(*side)
                must('window-focus', dash['id'], settle=.6)
                dash_focused_px = pixel(*centre)
                dash_focused_side = pixel(*side)
                try:
                    screen_picture('9-parked-window-over-phaseshift-screen', dash)
                except Exception as error:   # evidence only; never stops the check
                    evidence['notes'].append(f'screen picture failed: {error}')
                evidence['borrow']['pixels'] = {
                    'centre': {'phaseshift_alone': before_px, 'window_focused': over_px,
                               'phaseshift_focused': dash_focused_px},
                    'over_clipboard_tile': {'phaseshift_alone': before_side, 'window_focused': over_side,
                                            'phaseshift_focused': dash_focused_side}}
                check('borrowed_window_seen_through_phaseshift',
                      over_px and over_px != before_px and dash_focused_px == over_px
                      and over_side and over_side != before_side and dash_focused_side == over_side,
                      evidence['borrow']['pixels'])
                # A click on PhaseShift beside it puts it back.
                beside_at = (dash['x'] + 12, dash['y'] + dash['h'] // 2)
                click(*beside_at)
                back = wait_for(lambda: window(wide), lambda x: x['scratchpad'] == 'puck-parked', timeout=10)
                listed = puckctl('list_parked')[1]
                check('click_beside_puts_it_back_parked',
                      back['scratchpad'] == 'puck-parked' and not back['visible']
                      and dashboard_window()['visible'] and listed.get('borrowed') is None
                      and [(p['id'], p['borrowed']) for p in listed['parked']] == [(wide, False)],
                      {'window': back, 'status': listed})
                s = wait_ui(lambda s: s['parked_area'] and s['parked_area']['tiles']
                            and s['parked_area']['tiles'][0].get('text') != 'In use over PhaseShift')
                check('app_alive_after_quick_use', apps['Wide'].poll() is None)
                # Puck Settings over PhaseShift, in the same way: seen through
                # PhaseShift also once PhaseShift has the focus; a real click inside reaches
                # it and keeps it; a click on PhaseShift beside it closes it.
                ipc('openSettingsFromPhaseShift')
                reported = wait_for(lambda: puckctl('list_parked')[1],
                                    lambda st: (st.get('settings') or {}).get('visible'), timeout=10)
                spot = reported.get('settings') or {}
                sw = (settings_windows() or [{}])[0]
                time.sleep(.6)
                set_px = pixel(*centre)
                must('window-focus', dash['id'], settle=.6)
                set_dash_px = pixel(*centre)
                evidence['settings_over'] = {'report': spot, 'window': sw, 'dashboard': dash,
                                             'pixels': {'phaseshift_alone': before_px, 'settings_focused': set_px,
                                                        'phaseshift_focused': set_dash_px}}
                check('settings_seen_through_phaseshift',
                      sw.get('scratchpad') == 'puck' and sw.get('visible') and dashboard_window()['visible']
                      and spot.get('x') == sw.get('x', 0) - dash['x'] and spot.get('width') == sw.get('w')
                      and set_px and set_px != before_px and set_dash_px == set_px, evidence['settings_over'])
                click(sw['x'] + 12, sw['y'] + 12)
                focus = query('focused-window') or {}
                check('click_inside_settings_reaches_it', focus.get('title') == 'Puck Settings'
                      and len(settings_windows()) == 1, focus)
                click(*beside_at)
                check('click_beside_closes_settings', wait_for(settings_windows, lambda w: w == []) == []
                      and dashboard_window()['visible'] and settings().get('open') is False, query('windows'))
                # A real Ctrl+, (evdev 29 = Left Ctrl, 51 = comma) while PhaseShift has the
                # keyboard opens it, and it stays open.
                must('window-focus', dashboard_window()['id'], settle=.5)
                sp.run([str(pointer), *map(str, extent), 'keyboard-only', 'key-press', '29', 'mod', 'ctrl',
                        'pause', '100', 'tap', '51', 'pause', '100', 'key-release', '29', 'mod', 'none', 'pause', '200'],
                       env=env, timeout=10, stdout=logs['clients'], stderr=logs['clients'])
                came = wait_for(settings_windows, bool, timeout=5)
                time.sleep(1.5)
                evidence['ctrl_comma'] = {'came': came, 'after': settings_windows(), 'focused': query('focused-window'),
                                          'state': settings()}
                check('ctrl_comma_opens_settings_over_phaseshift', bool(came) and len(settings_windows()) == 1
                      and settings().get('open') is True and dashboard_window()['visible'], evidence['ctrl_comma'])
                ipc('settingsClose')
                wait_for(settings_windows, lambda w: w == [])

            # --- Clipboard history: synthetic copies only ----------------------
            if not dashboard_window()['visible']:
                must('scratchpad-toggle', 'puck', settle=1)
            # The tile is there without anyone adding it.
            s = wait_ui(lambda s: s.get('clipboard') is not None)
            check('clipboard_tile_present_says_not_saved_without_keyring',
                  s.get('clipboard') is not None and 'not saved' in s['clipboard']['status'], s.get('clipboard'))
            must('scratchpad-toggle', 'puck', settle=1)
            copier = spawn('Copier', 420, 300)
            must('window-focus', copier)
            clip_text = 'Synthetic clipboard text from the host check'
            sp.run(['/usr/bin/wl-copy', '-n', '--', clip_text], env=env, check=True, timeout=10)
            sp.run(['/usr/bin/wl-copy', '-t', 'image/png'], env=env, input=(ROOT / 'ui/tests/preview-a.png').read_bytes(),
                   check=True, timeout=10)
            must('scratchpad-toggle', 'puck', settle=1)
            s = wait_ui(lambda s: s.get('clipboard') and len(s['clipboard']['rows']) == 2
                        and s['clipboard']['rows'][0]['image_shown'])
            rows = (s.get('clipboard') or {}).get('rows') or []
            check('copies_listed_newest_first', [r['kind'] for r in rows] == ['image', 'text']
                  and rows[1]['headline'] == clip_text, rows)
            # The second line is only the app it came from (no desktop file for this
            # synthetic app, so its id); that it is a guess stays in the details.
            check('copy_source_shown_as_app', bool(rows) and rows[-1]['subline'] == 'org.example.PuckHostCopier'
                  and 'A guess' in rows[-1]['details'], rows)
            check('clipboard_image_thumbnail_shown', bool(rows) and rows[0]['image_shown'], rows)
            image_files = list((run / 'puck').glob('dev.sock.clipboard/*.png'))
            check('clipboard_image_file_private', len(image_files) == 1
                  and oct(image_files[0].stat().st_mode & 0o777) == '0o600', [str(p) for p in image_files])
            clip_shot = OUT / '4-clipboard-tile.png'
            ipc('captureClipboard', str(clip_shot))
            if wait_for(lambda: clip_shot.exists() and clip_shot.stat().st_size > 0, bool, timeout=4):
                evidence['screenshots'].append(clip_shot.name)
            text_id = rows[1]['id'] if len(rows) == 2 else ''
            image_id = rows[0]['id'] if rows else ''
            check('click_clipboard_row', ipc('clipboardAction', text_id, 'copy') == 'pressed')
            s = wait_ui(lambda s: s['clipboard']['rows'] and s['clipboard']['rows'][0]['id'] == text_id)
            pasted = sp.run(['/usr/bin/wl-paste', '-n'], env=env, capture_output=True, text=True, timeout=10)
            check('clicked_item_pastes', pasted.stdout == clip_text, pasted.stdout + pasted.stderr)
            check('copied_item_moves_up_without_duplicate', [r['id'] for r in s['clipboard']['rows']] == [text_id, image_id],
                  s['clipboard'])
            check('pin_from_tile', ipc('clipboardAction', text_id, 'pin') == 'pressed'
                  and wait_ui(lambda s: s['clipboard']['rows'][0]['pinned'])['clipboard']['rows'][0]['pinned'])
            ipc('clipboardAction', image_id, 'delete')
            s = wait_ui(lambda s: [r['id'] for r in s['clipboard']['rows']] == [text_id])
            check('delete_from_tile', [r['id'] for r in s['clipboard']['rows']] == [text_id], s['clipboard'])
            check('deleted_image_file_removed', wait_for(lambda: list((run / 'puck').glob('dev.sock.clipboard/*')),
                                                         lambda f: f == [], timeout=3) == [])
            check('nothing_saved_without_keyring', not (state / 'clipboard').exists())

            # --- Service restart and reconnection -------------------------------------
            if not dashboard_window()['visible']:
                must('scratchpad-toggle', 'puck', settle=1)   # so the screenshot below can be taken
            service.send_signal(signal.SIGTERM)
            service.wait(timeout=5)
            s = wait_ui(lambda s: not s['ready'])
            check('service_loss_shown', not s['ready'] and 'disconnected' in s['error'], s)
            check('parked_area_does_not_show_stale_list',
                  s['parked_area']['tiles'] == [] and 'Waiting for the Puck service' in s['parked_area']['status'],
                  s['parked_area'])
            # Typing while the service is away: kept on the card, saved once it is back.
            ipc('setNoteText', TILE_2, 'draft kept across a service restart\n')
            time.sleep(1.2)
            n = note(ui_state(), TILE_2)
            check('typing_while_service_down_keeps_draft', n['dirty'] and (notes_dir / TILE_2).read_text() == ''
                  and n['text'] == 'draft kept across a service restart\n', n)
            check('tiles_unclickable_while_service_down', ipc('clickParked', wide) == 'missing')
            shot('3-service-down')
            service = start_service()
            s = wait_ui(lambda s: s['ready'] and s['parked_area'] and len(s['parked_area']['tiles']) == 1, timeout=10)
            check('reconnects_after_service_restart', s['ready'] and s['error'] == '', s)
            check('parked_list_back_after_restart', [t['id'] for t in s['parked_area']['tiles']] == [wide], s['parked_area'])
            check('drafts_survive_service_restart',
                  note(s, TILE_2)['text'] == 'draft kept across a service restart\n'
                  and note(s, NOTE_A)['text'] == 'my draft that must survive\n', s['notes'])
            s = wait_ui(lambda s: not note(s, TILE_2)['dirty'])
            check('saved_automatically_after_reconnect',
                  (notes_dir / TILE_2).read_text() == 'draft kept across a service restart\n', note(s, TILE_2))

            # Retrieval with the dashboard put away goes to the workspace you are on.
            if dashboard_window()['visible']:
                must('scratchpad-toggle', 'puck', settle=.8)
            must('workspace-switch', '--index', 1, settle=.5)
            focused = next(x for x in query('workspaces') if x['focused'])
            check('click_while_dashboard_hidden', ipc('clickParked', wide) == 'pressed')
            s = wait_ui(lambda s: s['parked_area']['tiles'] == [] and not s['parked_area']['pending'])
            check('hidden_dashboard_retrieval_to_current_workspace',
                  window(wide)['workspace'] == focused['id'] and window(wide)['scratchpad'] == '',
                  {'window': window(wide), 'focused': focused})

            # --- Window manager lost and back -----------------------------------------
            must('window-focus', work)
            must('window-move-to-scratchpad', 'puck-parked')
            wait_ui(lambda s: len(s['parked_area']['tiles']) == 1)
            compositor.terminate()
            compositor.wait(timeout=10)
            evidence['notes'].append('Quickshell exit code after its display went away: '
                                     + str(wait_for(lambda: ui.poll(), lambda c: c is not None, timeout=3)))
            code, out = puckctl('list_parked')
            check('service_reports_umbriel_loss', code == 0 and not out['connected'], out)
        finally:
            pages.shutdown()
            log_file = state / 'browser' / 'chromium.log'
            if log_file.exists():
                (OUT / 'chromium.log').write_bytes(log_file.read_bytes())
            for p in reversed(processes):
                if p.poll() is None:
                    p.terminate()
                    try:
                        p.wait(timeout=5)
                    except sp.TimeoutExpired:
                        p.kill()
            stop_check_chromium(browser_profile)
            for log in logs.values():
                log.close()
    unknown = [line for line in (OUT/'compositor.log').read_text().splitlines() if 'unknown key' in line]
    check('umbriel_accepted_every_config_key', not unknown, unknown)
    qml_problems = [line for line in (OUT/'quickshell.log').read_text().splitlines()
                    if ('WARN' in line or 'ERROR' in line) and 'window masks' not in line]
    evidence['quickshell_warnings'] = qml_problems
    evidence['passed'] = sum(c['passed'] for c in checks.values())
    evidence['failed'] = sum(not c['passed'] for c in checks.values())
    (OUT/'results.json').write_text(json.dumps(evidence, indent=2) + '\n')
    print(f"{evidence['passed']} passed, {evidence['failed']} failed; evidence in {OUT}")
    if qml_problems:
        print('Quickshell warnings (see results.json):', *qml_problems, sep='\n  ')
    raise SystemExit(1 if evidence['failed'] else 0)


if __name__ == '__main__':
    main()

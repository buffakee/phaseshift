#!/usr/bin/python3
"""Check scripts/puck-live.py (the live launcher) inside a private, headless Umbriel only.

Everything runs under a temporary HOME, XDG folders and runtime folder, with the
environment scrubbed, so the launcher's defaults (state in ~/.local/share/puck, socket
in $XDG_RUNTIME_DIR/puck/puck.sock, Umbriel found through WAYLAND_DISPLAY) all point
into the temporary folder. It never connects to the normal desktop and never reads or
writes the user's Umbriel or Quickshell configuration.

The private Umbriel's configuration is the planned Puck setup (scratchpads `ordinary`,
`puck`, `puck-parked`; the dashboard rule matching app id *and* title). It also checks
`umbriel config-replace` as a reversible trial: a small file that includes the base
configuration and adds Puck's parts, then swapping back.

Build first, then run from the project root:
  cargo build --workspace --locked
  /usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 scripts/tests/launcher_check.py

With `--installed DIR` it checks a copy made by `scripts/install.py --files-only
--lib-dir DIR --unit-dir ...` instead of the development build.

Prints each check; writes evidence to scripts/tests/launcher/ (launcher-installed/). Exit status is non-zero
if any check fails.
"""
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess as sp
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
OUT = Path(__file__).resolve().parent / 'launcher'
LAUNCHER = ROOT / 'scripts/puck-live.py'
PUCKCTL = ROOT / 'target/debug/puckctl'
SHELL = ROOT / 'ui/shell.qml'
if sys.argv[1:2] == ['--installed']:
    LIB = Path(sys.argv[2]).resolve()
    OUT = OUT.with_name('launcher-installed')
    LAUNCHER, PUCKCTL, SHELL = LIB / 'puck-live.py', LIB / 'bin/puckctl', LIB / 'ui/shell.qml'
BIN_DIR = PUCKCTL.parent   # where puck-live.py finds puck-launch too

APP = '''import gi, sys
gi.require_version('Gtk', '4.0')
from gi.repository import Gtk
name, app_id = sys.argv[1], sys.argv[2]
app = Gtk.Application(application_id=app_id)
def activate(app):
    win = Gtk.ApplicationWindow(application=app, title=name)
    win.set_default_size(500, 400)
    win.set_child(Gtk.Label(label='Synthetic Puck fixture: '+name))
    win.present()
app.connect('activate', activate)
app.run([])
'''

OUTPUTS = '''[general]
autostart = []
[animation]
enabled = false
[input.focus]
follows_mouse = "off"
[output.HEADLESS-1]
mode = "1280x800@60"
scale = 1.0
position = [0, 0]
'''

# The user's setup *before* Puck (stand-in): only their own scratchpad.
BEFORE = OUTPUTS + '''
[[scratchpad]]
name = "ordinary"

[keybinds]
"Alt+F1" = "scratchpad-toggle ordinary"
'''

# A trial file for `umbriel config-replace`: includes the setup above, adds Puck's parts.
TRIAL = '''[include]
files = ["{before}"]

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

[keybinds]
"Alt+F2" = "scratchpad-toggle puck"
"Alt+F3" = "window-move-to-scratchpad puck-parked"
"Alt+F4" = "spawn {puckctl} recover-all"
'''

checks = {}
evidence = {'checks': checks, 'notes': []}


def check(name, condition, detail=None):
    checks[name] = {'passed': bool(condition), 'detail': detail}
    print(('PASS ' if condition else 'FAIL ') + name + ('' if condition else f'  {detail}'), flush=True)


def wait_for(get, predicate, timeout=8, interval=.1):
    deadline = time.time() + timeout
    value = get()
    while not predicate(value) and time.time() < deadline:
        time.sleep(interval)
        value = get()
    return value


def children(pid):
    p = sp.run(['/usr/bin/pgrep', '-P', str(pid)], capture_output=True, text=True)
    return [int(x) for x in p.stdout.split()]


def alive(pid):
    try:
        os.kill(pid, 0)
        return Path(f'/proc/{pid}/stat').read_text().split()[2] != 'Z'
    except (OSError, IndexError):
        return False


def main():
    assert PUCKCTL.exists(), 'run cargo build --workspace --locked first'
    OUT.mkdir(exist_ok=True)
    evidence['installed'] = {package: sp.check_output(['/usr/bin/rpm', '-q', package], text=True).strip()
                             for package in ('umbriel-nightly', 'quickshell')}
    with tempfile.TemporaryDirectory(prefix='puck-launcher-', dir='/tmp/puck-tests') as tmp:
        base = Path(tmp)
        run = base / 'run'
        run.mkdir(mode=0o700)
        app = base / 'fixture.py'
        app.write_text(APP)
        before = base / 'before.toml'
        before.write_text(BEFORE)
        trial = base / 'trial.toml'
        trial.write_text(TRIAL.format(before=before, puckctl=PUCKCTL))
        before_hash = hashlib.sha256(before.read_bytes()).hexdigest()
        env = {k: v for k, v in os.environ.items() if k not in (
            'WAYLAND_DISPLAY', 'WAYLAND_SOCKET', 'DISPLAY', 'UMBRIEL_SOCKET', 'NIRI_SOCKET', 'PUCK_SOCKET',
            'PUCK_STATE_DIR', 'PUCK_DISMISS_COMMAND', 'QS_CONFIG_PATH', 'QS_CONFIG_NAME', 'QT_QPA_PLATFORM',
            'INVOCATION_ID', 'PUCK_LOGIN_SERVICE')}
        env.update(HOME=str(base), XDG_CONFIG_HOME=str(base/'config'), XDG_DATA_HOME=str(base/'data'),
                   XDG_STATE_HOME=str(base/'state'), XDG_CACHE_HOME=str(base/'cache'), XDG_RUNTIME_DIR=str(run),
                   WLR_BACKENDS='headless', WLR_HEADLESS_OUTPUTS='1', WLR_RENDERER='gles2',
                   LIBGL_ALWAYS_SOFTWARE='1', GTK_A11Y='none', GIO_USE_VFS='local', GTK_USE_PORTAL='0',
                   NO_COLOR='1')
        processes = []
        logs = {name: (OUT / f'{name}.log').open('w') for name in ('compositor', 'clients', 'launcher')}
        try:
            compositor = sp.Popen(['/usr/bin/umbriel', '-c', str(before)], env=env,
                                  stdout=logs['compositor'], stderr=logs['compositor'])
            processes.append(compositor)
            sockets = wait_for(lambda: list(run.glob('umbriel-*.sock')), bool, timeout=10)
            assert sockets, 'compositor socket did not appear'
            # Like a real session: WAYLAND_DISPLAY set, UMBRIEL_SOCKET not; the launcher must find it.
            env['WAYLAND_DISPLAY'] = sockets[0].name.removeprefix('umbriel-').removesuffix('.sock')
            # Only so this check can press the dashboard's Hide button; the launcher passes it through.
            env['PUCK_DEV_IPC'] = '1'

            def umbriel(*args):
                return sp.run(['/usr/bin/umbriel', *map(str, args)], env=env, capture_output=True, text=True,
                              timeout=10)

            def must(*args, settle=.3):
                p = umbriel('msg', *args)
                assert p.returncode == 0, (args, p.stdout + p.stderr)
                time.sleep(settle)

            def windows():
                return json.loads(umbriel('windows', '--json').stdout)

            def window(wid):
                return next((w for w in windows() if w['id'] == wid), None)

            def spawn(name, app_id):
                p = sp.Popen(['/usr/bin/python3', str(app), name, app_id], env=env,
                             stdout=logs['clients'], stderr=logs['clients'])
                processes.append(p)
                found = wait_for(lambda: [w for w in windows() if w['title'] == name], bool)
                assert found, 'window did not map: ' + name
                time.sleep(.2)
                return found[0]['id']

            def launcher(*args, wait=True):
                command = ['/usr/bin/python3', str(LAUNCHER), *args]
                if wait:
                    return sp.run(command, env=env, capture_output=True, text=True, timeout=30)
                p = sp.Popen(command, env=env, stdout=logs['launcher'], stderr=logs['launcher'])
                processes.append(p)
                return p

            def puckctl(*args):
                return sp.run([str(PUCKCTL), *args], env=env, capture_output=True, text=True, timeout=60)

            def dashboards():
                return [w for w in windows() if w['app_id'] == 'org.quickshell' and w['title'] == 'Puck']

            def launcher_out():
                logs['launcher'].flush()
                return (OUT / 'launcher.log').read_text()

            # --- Before Puck's setup exists: the launcher refuses and changes nothing.
            p = launcher('--check-only')
            evidence['refusal_without_setup'] = p.stdout + p.stderr
            check('launcher_refuses_without_puck_setup',
                  p.returncode == 1 and 'no scratchpad named "puck"' in p.stdout
                  and 'no window rule' in p.stdout, p.stdout + p.stderr)
            check('refusal_started_nothing', not (run / 'puck' / 'puck.sock').exists()
                  and not (base / 'data' / 'puck').exists())

            # --- config-replace as a reversible trial (no edit of the base file).
            p = umbriel('config-replace', str(trial))
            time.sleep(.5)
            pads = json.loads(umbriel('config', 'get', '--json', 'scratchpad').stdout)['value']
            binds = {key: umbriel('config', 'get', f'keybinds."{key}"').stdout.strip() for key in ('Alt+F1', 'Alt+F2')}
            evidence['trial'] = {'reply': p.stdout + p.stderr, 'scratchpads': pads, 'binds': binds}
            check('config_replace_trial_applies', p.returncode == 0
                  and [x['name'] for x in pads] == ['ordinary', 'puck', 'puck-parked']
                  and binds == {'Alt+F1': 'scratchpad-toggle ordinary', 'Alt+F2': 'scratchpad-toggle puck'},
                  evidence['trial'])
            check('config_replace_left_base_file_unchanged',
                  hashlib.sha256(before.read_bytes()).hexdigest() == before_hash)

            # --- The planned setup is active: checks pass.
            p = launcher('--check-only')
            check('launcher_check_only_passes_with_setup', p.returncode == 0 and 'checks passed' in p.stdout,
                  p.stdout + p.stderr)

            # A window that is also Quickshell (say, a bar) but is not Puck must not be captured.
            decoy = spawn('Some bar', 'org.quickshell')
            mine = spawn('Mine', 'org.example.PuckLauncherMine')
            must('window-focus', mine)
            must('window-move-to-scratchpad', 'ordinary')

            # --- Start Puck by hand.
            started = launcher(wait=False)
            wait_for(launcher_out, lambda text: 'running.' in text or 'Puck: stopped' in text, timeout=30)
            evidence['first_start_output'] = launcher_out()
            check('launcher_starts', started.poll() is None and 'running.' in launcher_out(), launcher_out())
            check('no_mini_browser_rule_note_with_the_full_setup', 'Mini browser' not in launcher_out(),
                  launcher_out())
            socket = run / 'puck' / 'puck.sock'
            p = puckctl('list_parked')   # no --socket: the default path
            status = json.loads(p.stdout) if p.returncode == 0 else p.stderr
            check('service_on_default_socket_follows_umbriel',
                  socket.exists() and isinstance(status, dict) and status['connected'], status)
            clip = wait_for(lambda: puckctl('clipboard_list'),
                            lambda p: p.returncode == 0 and json.loads(p.stdout).get('running'), timeout=10)
            clip = json.loads(clip.stdout) if clip.returncode == 0 else clip.stderr
            check('launcher_turns_clipboard_on', isinstance(clip, dict) and clip.get('enabled') and clip.get('running'),
                  clip)
            # Notifications watch this check's private bus; the Calendar has no
            # calendars, so nothing is fetched.
            notes = puckctl('notifications_list')
            notes = json.loads(notes.stdout) if notes.returncode == 0 else notes.stderr
            cal = puckctl('calendar_status')
            cal = json.loads(cal.stdout) if cal.returncode == 0 else cal.stderr
            check('launcher_turns_notifications_and_calendar_on', isinstance(notes, dict) and notes.get('enabled')
                  and isinstance(cal, dict) and cal.get('enabled') and cal.get('calendars') == [],
                  {'notifications': notes, 'calendar': cal})
            check('state_in_xdg_data_home', (base / 'data' / 'puck' / 'layout.json').exists()
                  or any((base / 'data' / 'puck').glob('*')), sorted(str(x) for x in (base / 'data').rglob('*')))
            dash = dashboards()
            evidence['dashboard_window'] = dash
            check('dashboard_in_puck_scratchpad_hidden',
                  len(dash) == 1 and dash[0]['scratchpad'] == 'puck' and not dash[0]['visible'], dash)
            check('other_quickshell_window_not_captured', window(decoy)['scratchpad'] == '', window(decoy))

            # Summon, then hide (the dismiss command, what Escape does; there is no Hide button):
            # same window, back in its scratchpad.
            evidence['windows_before_summon'] = [{k: w.get(k) for k in ('app_id', 'title', 'scratchpad', 'visible',
                                                                         'focused', 'floating')}
                                                 for w in windows()]
            must('scratchpad-toggle', 'puck', settle=1)
            shown = dashboards()
            check('dashboard_summoned', len(shown) == 1 and shown[0]['visible'], shown)
            # The Mini browser: Puck's Chromium opens and joins PhaseShift's
            # scratchpad, and PhaseShift is still showing afterwards (Chromium takes the
            # focus as it opens; with a modal scratchpad that would put PhaseShift away).
            def mini_browser():
                return [w for w in windows() if w['app_id'].endswith('-PuckMiniBrowser')]
            web = wait_for(mini_browser, lambda found: found and found[0]['scratchpad'] == 'puck'
                           and found[0]['visible'] and found[0]['floating'], timeout=45)
            time.sleep(1)
            evidence['mini_browser'] = {'window': web, 'dashboard': dashboards(),
                                        'focused': (json.loads(umbriel('focused-window', '--json').stdout or '{}')
                                                    .get('app_id'))}
            check('mini_browser_joins_phaseshift_which_stays_shown',
                  len(web) == 1 and web[0]['scratchpad'] == 'puck' and web[0]['visible']
                  and len(dashboards()) == 1 and dashboards()[0]['visible'], evidence['mini_browser'])
            p = sp.run(['/usr/bin/quickshell', 'ipc', '-p', str(SHELL), 'call', 'puck-dev', 'dismiss'],
                       env=dict(env, QT_QPA_PLATFORM='wayland'), capture_output=True, text=True, timeout=10)
            hidden = wait_for(dashboards, lambda d: len(d) == 1 and not d[0]['visible'])
            check('hide_puts_it_away_in_its_scratchpad', p.returncode == 0 and len(hidden) == 1
                  and hidden[0]['id'] == shown[0]['id'] and hidden[0]['scratchpad'] == 'puck',
                  {'press': p.stdout + p.stderr, 'hidden': hidden})

            # Closing the summoned window (Umbriel's window-close, e.g. Alt+Q) hides Puck
            #: the window comes straight back, hidden, in its scratchpad;
            # Puck keeps running and summons as usual.
            ui_before = [k for k in children(started.pid) if 'quickshell' in Path(f'/proc/{k}/cmdline').read_text()]
            must('scratchpad-toggle', 'puck', settle=1)
            before_close = dashboards()
            # Umbriel closes the window with the keyboard. On summoning, that may be the
            # Mini browser instead of PhaseShift (it varies), so PhaseShift is given it.
            must('window-focus', before_close[0]['id'], settle=.5)
            must('window-close', settle=1.5)
            reopened = wait_for(dashboards, lambda d: len(d) == 1 and not d[0]['visible'], timeout=5)
            ui_after = [k for k in children(started.pid) if 'quickshell' in Path(f'/proc/{k}/cmdline').read_text()]
            evidence['close_request'] = {'before': before_close, 'after': reopened, 'ui': [ui_before, ui_after]}
            check('close_request_hides_puck', len(reopened) == 1 and reopened[0]['scratchpad'] == 'puck'
                  and not reopened[0]['visible'] and before_close and before_close[0]['visible']
                  and started.poll() is None and ui_before == ui_after and alive(ui_after[0]), evidence['close_request'])
            # PhaseShift docks the real Alacritty in the same scratchpad; it is put
            # away with PhaseShift, not left showing (the terminal is always on screen).
            terminals = [w for w in windows() if w['app_id'] == 'puck.terminal']
            check('terminal_hidden_with_puck_after_close', all(not t['visible'] for t in terminals),
                  {'terminals': terminals, 'note': 'none opened' if not terminals else ''})
            must('scratchpad-toggle', 'puck', settle=1)
            again = dashboards()
            check('summon_works_after_close', len(again) == 1 and again[0]['visible'], again)
            must('scratchpad-toggle', 'puck', settle=1)

            # The live Puck never reloads its interface when a file changes: a reload made
            # Umbriel drop the window's stretched-to-the-edges state and broke the layout
            # (reproduced, then fixed, in headless Umbriel).
            p = sp.run(['/usr/bin/quickshell', 'ipc', '-p', str(SHELL), 'call', 'puck-dev', 'watching'],
                       env=dict(env, QT_QPA_PLATFORM='wayland'), capture_output=True, text=True, timeout=10)
            check('live_puck_does_not_reload_on_file_changes', p.stdout.strip() == 'false', p.stdout + p.stderr)
            check('dashboard_still_maximized_to_edges', all(w['maximized_to_edges'] for w in dashboards()),
                  dashboards())

            # A second copy refuses and leaves the first alone.
            p = launcher()
            check('second_launcher_refuses', p.returncode == 1 and 'already running' in p.stdout, p.stdout + p.stderr)
            check('first_launcher_unaffected', started.poll() is None and len(dashboards()) == 1)

            # Recovery shortcut through the running service, with default paths, plain words.
            work = spawn('Work', 'org.example.PuckLauncherWork')
            work_app = processes[-1]
            must('window-focus', work)
            must('window-move-to-scratchpad', 'puck-parked')
            wait_for(lambda: json.loads(puckctl('list_parked').stdout)['parked'], bool)
            p = puckctl('recover-all')
            evidence['recover_plain_output'] = p.stdout + p.stderr
            check('recover_all_default_socket_plain_report',
                  p.returncode == 0 and 'Brought back 1 of 1 parked windows to a new workspace' in p.stdout
                  and p.stderr == '' and window(work)['scratchpad'] == '', p.stdout + p.stderr)

            # The dashboard crashing stops the service too, and the launcher says why.
            kids = children(started.pid)
            ui_pid = next((k for k in kids if 'quickshell' in Path(f'/proc/{k}/cmdline').read_text()), None)
            service_pid = next((k for k in kids if 'puck-service' in Path(f'/proc/{k}/cmdline').read_text()), None)
            evidence['children'] = {'quickshell': ui_pid, 'service': service_pid}
            # The docked terminal is started with Puck's app launcher in it.
            service_args = Path(f'/proc/{service_pid}/cmdline').read_bytes().split(b'\0') if service_pid else []
            want = f'alacritty --class puck.terminal -e {BIN_DIR / "puck-launch"}'.encode()
            check('service_starts_the_terminal_with_the_launcher',
                  b'--terminal-command' in service_args and want in service_args,
                  [a.decode(errors="replace") for a in service_args])
            os.kill(ui_pid, signal.SIGKILL)
            code = started.wait(timeout=20)
            check('dashboard_crash_stops_everything', code == 1 and not alive(service_pid)
                  and 'the dashboard stopped' in launcher_out(), {'code': code, 'out': launcher_out()[-800:]})

            # Start again, with clipboard history and calendar switched off in Puck Settings'
            # General tab; park a window; Ctrl+C. Both stop, the window stays parked.
            general = base / 'config' / 'puck' / 'general.json'
            general.parent.mkdir(parents=True, exist_ok=True)
            general.write_text(json.dumps({'version': 1, 'clipboard': False, 'calendar': False}))
            started = launcher(wait=False)
            wait_for(launcher_out, lambda text: text.count('running.') >= 2 or text.count('Puck: stopped') >= 2,
                     timeout=30)
            check('launcher_starts_again_after_a_crash', started.poll() is None and launcher_out().count('running.') == 2,
                  launcher_out()[-800:])
            off = [json.loads(p.stdout) if p.returncode == 0 else p.stderr
                   for p in (puckctl('clipboard_list'), puckctl('calendar_status'), puckctl('notifications_list'))]
            check('general_switches_followed_at_start', isinstance(off[0], dict) and not off[0].get('enabled')
                  and isinstance(off[1], dict) and not off[1].get('enabled')
                  and isinstance(off[2], dict) and off[2].get('enabled')
                  and 'clipboard history: off (Puck Settings, General)' in launcher_out(),
                  {'clipboard': off[0], 'calendar': off[1], 'out': launcher_out()[-600:]})
            general.unlink()
            kids = children(started.pid)
            must('window-focus', work)
            must('window-move-to-scratchpad', 'puck-parked')
            wait_for(dashboards, lambda d: len(d) == 1, timeout=10)
            must('scratchpad-toggle', 'puck', settle=1)
            must('window-close', settle=1.5)          # Ctrl+C must still stop Puck after a close
            started.send_signal(signal.SIGINT)
            code = started.wait(timeout=20)
            check('ctrl_c_stops_service_and_dashboard', code == 0 and not any(alive(k) for k in kids)
                  and dashboards() == [], {'code': code, 'kids': kids, 'out': launcher_out()[-600:]})
            parked = window(work)
            check('stopping_puck_keeps_parked_window', parked and parked['scratchpad'] == 'puck-parked'
                  and all(p.poll() is None for p in processes[1:3]), parked)
            p = puckctl('recover-all', '--json')
            result = json.loads(p.stdout) if p.stdout.strip().startswith('{') else p.stdout + p.stderr
            check('recover_all_works_after_puck_stopped', p.returncode == 0 and isinstance(result, dict)
                  and result['via'] == 'direct' and window(work)['scratchpad'] == '', result)

            # --- Undo the trial: back to the base file, Puck's scratchpads gone, nothing lost.
            must('window-focus', work)
            must('window-move-to-scratchpad', 'puck-parked')
            p = umbriel('config-replace', str(before))
            time.sleep(.6)
            pads = json.loads(umbriel('config', 'get', '--json', 'scratchpad').stdout)['value']
            back = window(work)
            evidence['undo'] = {'reply': p.stdout + p.stderr, 'scratchpads': pads, 'parked_window': back,
                                'ordinary_window': window(mine)}
            check('config_replace_undo_restores_base', p.returncode == 0 and [x['name'] for x in pads] == ['ordinary']
                  and umbriel('config', 'get', 'keybinds."Alt+F2"').returncode != 0, evidence['undo'])
            check('undo_returns_parked_window_alive', back and back['scratchpad'] == '' and back['workspace']
                  and work_app.poll() is None, back)
            check('undo_leaves_ordinary_scratchpad_alone', window(mine)['scratchpad'] == 'ordinary')
        finally:
            for p in reversed(processes):
                if p.poll() is None:
                    p.terminate()
                    try:
                        p.wait(timeout=8)
                    except sp.TimeoutExpired:
                        p.kill()
            for log in logs.values():
                log.close()
            live_log = base / 'state' / 'puck' / 'live.log'
            if live_log.exists():
                (OUT / 'live.log').write_text(live_log.read_text())
    unknown = [line for line in (OUT / 'compositor.log').read_text().splitlines() if 'unknown key' in line]
    check('umbriel_accepted_every_config_key', not unknown, unknown)
    evidence['passed'] = sum(c['passed'] for c in checks.values())
    evidence['failed'] = sum(not c['passed'] for c in checks.values())
    (OUT / 'results.json').write_text(json.dumps(evidence, indent=2) + '\n')
    print(f"{evidence['passed']} passed, {evidence['failed']} failed; evidence in {OUT}")
    raise SystemExit(1 if evidence['failed'] else 0)


if __name__ == '__main__':
    main()

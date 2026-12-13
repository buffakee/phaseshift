#!/usr/bin/python3
"""The real puck-service following a real, private, headless Umbriel.

Also checks the recovery shortcut (`puckctl recover-all`) with the service
running, with it stopped (puckctl then talks to Umbriel directly), and on a monitor
with a fixed workspace list (a runtime override inside this private Umbriel only).

Starts the installed Umbriel headless with two virtual monitors and Puck's named
scratchpads, opens synthetic GTK windows, and drives Puck's service
with `--desktop umbriel` pointed at that private Umbriel only. It never connects to
the normal desktop and never reads or writes the user's Umbriel configuration: the
environment is scrubbed and HOME/XDG folders point into a temporary directory.

Build first, then run from the project root:
  cargo build --workspace --locked
  /usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 crates/puck-umbriel/tests/headless_umbriel.py

Prints each check; writes evidence to crates/puck-umbriel/tests/headless/.
Exit status is non-zero if any check fails.
"""
import json
import os
from pathlib import Path
import socket
import subprocess as sp
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[3]
OUT = Path(__file__).resolve().parent / 'headless'
SERVICE = ROOT / 'target/debug/puck-service'
PUCKCTL = ROOT / 'target/debug/puckctl'

APP = '''import gi, sys
gi.require_version('Gtk', '4.0')
from gi.repository import Gtk
name = sys.argv[1]
app = Gtk.Application(application_id='org.example.PuckStep2'+name)
def activate(app):
    win = Gtk.ApplicationWindow(application=app, title=name)
    win.set_default_size(640 if name != 'Tall' else 400, 400 if name != 'Tall' else 700)
    win.set_child(Gtk.Label(label='Synthetic Puck fixture: '+name))
    win.present()
app.connect('activate', activate)
app.run([])
'''

# Keys checked against Umbriel's docs; the compositor log must show no "unknown key".
CONFIG = '''[general]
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
spawn_when_empty = "/usr/bin/python3 {app} Dashboard >> {log} 2>&1"
hide_when_empty = true

[[scratchpad]]
name = "puck-parked"

[[window_rule]]
match.app_id = "^org\\\\.example\\\\.PuckStep2Dashboard$"
default_scratchpad = "puck"
default_maximize_to_edges = true
'''

checks = {}
evidence = {'checks': checks, 'events': 0, 'notes': []}


def check(name, condition, detail=None):
    checks[name] = {'passed': bool(condition), 'detail': detail}
    print(('PASS ' if condition else 'FAIL ') + name + ('' if condition else f'  {detail}'), flush=True)


class Listener:
    """A Puck client that only collects events, like the dashboard would."""
    def __init__(self, path):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(str(path))
        self.events = []
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        buffer = b''
        while True:
            try:
                chunk = self.sock.recv(65536)
            except OSError:
                return
            if not chunk:
                return
            buffer += chunk
            while b'\n' in buffer:
                line, buffer = buffer.split(b'\n', 1)
                message = json.loads(line)
                if message.get('event') == 'desktop':
                    self.events.append(message['desktop'])

    def wait(self, predicate, timeout=6):
        deadline = time.time() + timeout
        while time.time() < deadline:
            if any(predicate(e) for e in self.events):
                return True
            time.sleep(.05)
        return False


def main():
    assert SERVICE.exists() and PUCKCTL.exists(), 'run cargo build --workspace --locked first'
    OUT.mkdir(exist_ok=True)
    evidence['installed'] = sp.check_output(['/usr/bin/rpm', '-q', 'umbriel-nightly'], text=True).strip()
    with tempfile.TemporaryDirectory(prefix='puck-step2-', dir='/tmp/puck-tests') as tmp:
        base = Path(tmp)
        run = base / 'run'
        run.mkdir(mode=0o700)
        app = base / 'fixture.py'
        app.write_text(APP)
        client_log = OUT / 'clients.log'
        config = base / 'config.toml'
        config.write_text(CONFIG.format(app=app, log=client_log))
        env = dict(os.environ)
        for key in ['WAYLAND_DISPLAY', 'WAYLAND_SOCKET', 'DISPLAY', 'UMBRIEL_SOCKET', 'NIRI_SOCKET']:
            env.pop(key, None)
        env.update(HOME=str(base), XDG_CONFIG_HOME=str(base/'config'), XDG_DATA_HOME=str(base/'data'),
                   XDG_STATE_HOME=str(base/'state'), XDG_CACHE_HOME=str(base/'cache'), XDG_RUNTIME_DIR=str(run),
                   WLR_BACKENDS='headless', WLR_HEADLESS_OUTPUTS='2', WLR_RENDERER='gles2',
                   LIBGL_ALWAYS_SOFTWARE='1', GTK_A11Y='none', GIO_USE_VFS='local', GTK_USE_PORTAL='0')
        apps = {}
        processes = []
        with (OUT/'compositor.log').open('w') as log, client_log.open('w') as app_log, \
                (OUT/'service.log').open('w') as service_log:

            def start_compositor():
                for old in run.glob('umbriel-*.sock'):
                    old.unlink()
                compositor = sp.Popen(['/usr/bin/umbriel', '-c', str(config)], env=env, stdout=log, stderr=log)
                processes.append(compositor)
                for _ in range(100):
                    sockets = list(run.glob('umbriel-*.sock'))
                    if sockets:
                        return compositor, sockets[0]
                    assert compositor.poll() is None, 'compositor startup failed'
                    time.sleep(.1)
                raise AssertionError('compositor socket did not appear')

            try:
                compositor, umbriel_socket = start_compositor()
                env['UMBRIEL_SOCKET'] = str(umbriel_socket)
                env['WAYLAND_DISPLAY'] = umbriel_socket.name.removeprefix('umbriel-').removesuffix('.sock')
                evidence['umbriel_socket'] = umbriel_socket.name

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

                def spawn(name):
                    apps[name] = sp.Popen(['/usr/bin/python3', str(app), name], env=env, stdout=app_log, stderr=app_log)
                    processes.append(apps[name])
                    deadline = time.time() + 8
                    while time.time() < deadline:
                        found = [w for w in query('windows') if w['title'] == name]
                        if found:
                            time.sleep(.2)
                            return found[-1]['id']
                        time.sleep(.1)
                    raise AssertionError('window did not map: ' + name)

                # Puck's service: only ever given the private socket, explicitly.
                puck_socket = base / 'puck.sock'
                service_env = {k: v for k, v in env.items() if k not in ('UMBRIEL_SOCKET', 'WAYLAND_DISPLAY')}
                service = sp.Popen([str(SERVICE), '--state-dir', str(base/'puck-state'), '--socket', str(puck_socket),
                                    '--desktop', 'umbriel', '--umbriel-socket', str(umbriel_socket)],
                                   env=service_env, stdout=service_log, stderr=service_log)
                processes.append(service)
                for _ in range(100):
                    if puck_socket.exists():
                        break
                    time.sleep(.05)

                def puckctl(method, params=None):
                    p = sp.run([str(PUCKCTL), '--socket', str(puck_socket), method,
                                *( [json.dumps(params)] if params is not None else [])],
                               env=service_env, capture_output=True, text=True, timeout=15)
                    return p.returncode, (json.loads(p.stdout) if p.returncode == 0 else p.stderr.strip())

                def parked():
                    return puckctl('list_parked')[1]

                def wait_parked(predicate, timeout=6):
                    deadline = time.time() + timeout
                    while time.time() < deadline:
                        status = parked()
                        if predicate(status):
                            return status
                        time.sleep(.1)
                    return parked()

                listener = Listener(puck_socket)
                status = wait_parked(lambda s: s['connected'])
                check('service_follows_umbriel', status['connected'], status)

                # Windows: two to work with, two to park, one for the ordinary scratchpad.
                work_a, work_b = spawn('WorkA'), spawn('WorkB')
                tall, wide = spawn('Tall'), spawn('Wide')
                mine = spawn('Mine')
                must('window-focus', mine)
                must('window-move-to-scratchpad', 'ordinary')
                for wid in (tall, wide):
                    must('window-focus', wid)
                    must('window-move-to-scratchpad', 'puck-parked')
                status = wait_parked(lambda s: len(s['parked']) == 2)
                ids = [p['id'] for p in status['parked']]
                check('parked_list_in_parking_order', ids == [tall, wide], status)
                check('ordinary_member_not_listed', mine not in ids and window(mine)['scratchpad'] == 'ordinary')
                sizes = {p['title']: (p['width'], p['height']) for p in status['parked']}
                tall_size = sizes.get('Tall', (0, 0))
                check('parked_sizes_reported', tall_size[1] > tall_size[0] > 0, sizes)
                check('parking_announced_as_event', listener.wait(lambda e: len(e['parked']) == 2))

                # Make workspace 2 on the focused monitor the summoning workspace.
                must('window-focus', work_b)
                must('window-move-to-workspace', '--index', 2, settle=.5)
                origin = next(w for w in query('workspaces') if w['focused'])
                evidence['origin_before_summon'] = origin
                must('scratchpad-toggle', 'puck', settle=1.5)
                status = wait_parked(lambda s: s['dashboard_visible'])
                check('dashboard_visible_reported', status['dashboard_visible'], status)
                check('origin_is_summoning_workspace_by_id',
                      (status['origin'] or {}).get('id') == origin['id'], {'status': status, 'expected': origin})
                check('summon_announced_as_event',
                      listener.wait(lambda e: e['dashboard_visible'] and (e['origin'] or {}).get('id') == origin['id']))

                # Retrieve with the dashboard up.
                code, result = puckctl('retrieve', {'window': tall})
                evidence['retrieve_to_origin'] = result
                check('retrieve_succeeds', code == 0, result)
                if code == 0:
                    check('retrieve_reports_origin', result['to_origin'] and result['workspace']['id'] == origin['id'], result)
                w = window(tall)
                evidence['retrieved_window'] = w
                check('window_on_summoning_workspace', w['workspace'] == origin['id'] and w['scratchpad'] == '', w)
                check('window_tiled_and_visible', not w['floating'] and w['visible'], w)
                check('window_has_focus', (query('focused-window') or {}).get('id') == tall)
                dash = next(x for x in query('windows') if x['scratchpad'] == 'puck')
                check('dashboard_hidden_by_retrieval', not dash['visible'], dash)
                status = wait_parked(lambda s: len(s['parked']) == 1 and not s['dashboard_visible'])
                check('parked_list_after_retrieval', [p['id'] for p in status['parked']] == [wide], status)
                check('origin_cleared_when_hidden', status['origin'] is None, status)
                check('retrieval_announced_as_event',
                      listener.wait(lambda e: [p['id'] for p in e['parked']] == [wide] and not e['dashboard_visible']))
                check('process_still_alive_after_retrieval', apps['Tall'].poll() is None)

                # Retrieve with the dashboard hidden: goes to the focused workspace.
                must('workspace-switch', '--index', 1, settle=.5)
                focused = next(x for x in query('workspaces') if x['focused'])
                code, result = puckctl('retrieve', {'window': wide})
                evidence['retrieve_without_dashboard'] = result
                check('retrieve_without_dashboard_goes_to_focused',
                      code == 0 and not result['to_origin'] and result['workspace']['id'] == focused['id']
                      and window(wide)['workspace'] == focused['id'], {'result': result, 'focused': focused})

                # Refusals: not parked, the ordinary scratchpad, the dashboard, nonsense.
                before = {wid: window(wid) for wid in (work_a, mine)}
                refusals = {name: puckctl('retrieve', {'window': wid}) for name, wid in
                            [('work', work_a), ('ordinary', mine), ('dashboard', dash['id']), ('unknown', 'nope')]}
                evidence['refusals'] = refusals
                check('non_parked_retrieval_refused', all(code != 0 and 'not parked' in out
                                                          for code, out in refusals.values()), refusals)
                after = {wid: window(wid) for wid in (work_a, mine)}
                check('refusal_changes_nothing',
                      all(before[k]['workspace'] == after[k]['workspace'] and before[k]['scratchpad'] == after[k]['scratchpad']
                          for k in before), after)

                # A parked application quitting leaves the list.
                must('window-focus', wide)
                must('window-move-to-scratchpad', 'puck-parked')
                wait_parked(lambda s: len(s['parked']) == 1)
                apps['Wide'].terminate()
                status = wait_parked(lambda s: not s['parked'])
                check('closed_parked_window_removed', status['parked'] == [], status)

                # The ordinary scratchpad keeps working and never reveals Puck's windows.
                must('window-focus', work_a)
                must('window-move-to-scratchpad', 'puck-parked')
                must('scratchpad-toggle', 'ordinary', settle=.5)
                shown = window(mine)['visible'], window(work_a)['visible']
                must('scratchpad-toggle', 'ordinary', settle=.5)
                check('ordinary_toggles_without_revealing_parked', shown == (True, False) and not window(mine)['visible'],
                      shown)
                check('still_parked_after_ordinary_use', [p['id'] for p in parked()['parked']] == [work_a])

                # --- A parked window in use over PhaseShift (Alt+click) ------
                marker = puck_socket.with_name(puck_socket.name + '.borrowed')

                def start_service():
                    started = sp.Popen([str(SERVICE), '--state-dir', str(base/'puck-state'), '--socket',
                                        str(puck_socket), '--desktop', 'umbriel', '--umbriel-socket',
                                        str(umbriel_socket)], env=service_env, stdout=service_log, stderr=service_log)
                    processes.append(started)
                    return started

                def dashboard_window():
                    return next(x for x in query('windows') if x['title'] == 'Dashboard')

                must('scratchpad-toggle', 'puck', settle=1.5)
                status = wait_parked(lambda s: s['dashboard_visible'])
                summoned_from = (status['origin'] or {}).get('id')
                counts_before = {x['id']: x['window_count'] for x in query('workspaces')}
                code, result = puckctl('borrow', {'window': work_a})
                evidence['borrow_reply'] = result
                check('borrow_succeeds', code == 0 and isinstance(result, dict) and result.get('id') == work_a, result)
                w, dash = window(work_a), dashboard_window()
                check('borrow_window_over_phaseshift_visible_floating',
                      w['scratchpad'] == 'puck' and w['visible'] and w['floating'], w)
                check('borrow_phaseshift_still_shown', dash['visible'], dash)
                check('borrow_window_has_focus', (query('focused-window') or {}).get('id') == work_a)
                want = (round(dash['w'] * .85), round(dash['h'] * .85))
                check('borrow_large_and_centred',
                      abs(w['w'] - want[0]) <= 4 and abs(w['h'] - want[1]) <= 4
                      and abs((w['x'] - dash['x']) - (dash['w'] - w['w']) // 2) <= 4
                      and abs((w['y'] - dash['y']) - (dash['h'] - w['h']) // 2) <= 4, {'window': w, 'dash': dash})
                status = parked()
                check('borrow_still_listed_in_place_and_marked',
                      [(p['id'], p['borrowed']) for p in status['parked']] == [(work_a, True)], status)
                hole = status.get('borrowed') or {}
                check('borrow_reported_inside_the_dashboard',
                      hole.get('id') == work_a and hole.get('x') == w['x'] - dash['x']
                      and hole.get('y') == w['y'] - dash['y'] and hole.get('visible'), hole)
                check('borrow_dashboard_not_mistaken', status['dashboard_visible'], status)
                check('borrow_summoning_workspace_kept', (status['origin'] or {}).get('id') == summoned_from, status)
                counts_after = {x['id']: x['window_count'] for x in query('workspaces')}
                check('borrow_workspaces_unchanged', counts_before == counts_after,
                      {'before': counts_before, 'after': counts_after})
                check('borrow_marker_written', marker.exists() and work_a in marker.read_text())
                code, again = puckctl('borrow', {'window': work_a})
                check('borrow_twice_refused', code != 0 and 'already in use' in str(again), again)

                # The service restarts while it is borrowed: it still knows it (marker file).
                service.terminate()
                service.wait(timeout=5)
                service = start_service()
                status = wait_parked(lambda s: isinstance(s, dict) and s.get('connected'), timeout=8)
                check('borrow_survives_service_restart',
                      [(p['id'], p['borrowed']) for p in status['parked']] == [(work_a, True)]
                      and status['dashboard_visible'] and (status.get('borrowed') or {}).get('id') == work_a, status)
                listener = Listener(puck_socket)

                code, result = puckctl('return_borrowed')
                check('return_succeeds', code == 0 and result == {'window': work_a}, result)
                w, dash = window(work_a), dashboard_window()
                check('return_parked_and_hidden', w['scratchpad'] == 'puck-parked' and not w['visible'], w)
                check('return_phaseshift_shown_and_focused',
                      dash['visible'] and (query('focused-window') or {}).get('id') == dash['id'], dash)
                status = parked()
                check('return_listed_plainly', [(p['id'], p['borrowed']) for p in status['parked']]
                      == [(work_a, False)] and status.get('borrowed') is None, status)
                check('return_marker_removed', not marker.exists())
                code, result = puckctl('return_borrowed')
                check('return_with_nothing_borrowed_is_harmless', code == 0 and result == {'window': None}, result)
                check('borrow_app_alive', apps['WorkA'].poll() is None)

                # Left borrowed for the recovery below (which must bring it back too), with
                # PhaseShift hidden: hiding takes the borrowed window along.
                code, result = puckctl('borrow', {'window': work_a})
                must('scratchpad-toggle', 'puck', settle=1)
                check('hide_takes_borrowed_along', not window(work_a)['visible'] and code == 0, window(work_a))

                # --- Recovery shortcut: every parked window back onto a new workspace.
                def recover(*extra):
                    p = sp.run([str(PUCKCTL), '--socket', str(puck_socket), 'recover-all', '--json',
                                '--umbriel-socket', str(umbriel_socket), *extra],
                               env=service_env, capture_output=True, text=True, timeout=60)
                    try:
                        return p.returncode, json.loads(p.stdout)
                    except ValueError:
                        return p.returncode, {'stdout': p.stdout, 'stderr': p.stderr}

                def park(*wids):
                    for wid in wids:
                        must('window-focus', wid)
                        must('window-move-to-scratchpad', 'puck-parked')

                def check_recovery(label, code, result, wids, before, via):
                    evidence[f'recovery_{label}'] = result
                    focused_before = next(x for x in before if x['focused'])
                    last_before = max((x for x in before if x['output'] == focused_before['output']),
                                      key=lambda x: x['index'])
                    target = (result.get('workspace') or {}).get('id')
                    check(f'recover_{label}_via_{via}', code == 0 and result.get('via') == via
                          and len(result.get('recovered', [])) == len(wids) and result.get('failed') == [], result)
                    check(f'recover_{label}_to_new_workspace_at_end_of_focused_monitor',
                          result.get('new_workspace') is True and target == last_before['id']
                          and last_before['window_count'] == 0, {'result': result, 'last_before': last_before})
                    after = query('workspaces')
                    moved = [window(wid) for wid in wids]
                    check(f'recover_{label}_windows_there_tiled_visible',
                          all(w and w['workspace'] == target and w['scratchpad'] == '' and w['visible']
                              and not w['floating'] for w in moved), moved)
                    # Workspaces that held windows keep exactly those windows. (An empty one
                    # the user was on may be tidied away by Umbriel once they are taken off it.)
                    counts_before = {x['id']: x['window_count'] for x in before
                                     if x['id'] != target and x['window_count'] > 0}
                    counts_after = {x['id']: x['window_count'] for x in after if x['id'] in counts_before}
                    check(f'recover_{label}_other_workspaces_untouched', counts_before == counts_after,
                          {'before': counts_before, 'after': counts_after})
                    check(f'recover_{label}_user_taken_there',
                          next(x for x in after if x['focused'])['id'] == target, after)
                    new_last = max((x for x in after if x['output'] == last_before['output']), key=lambda x: x['index'])
                    check(f'recover_{label}_umbriel_added_a_spare', new_last['id'] != target
                          and new_last['window_count'] == 0, new_last)
                    check(f'recover_{label}_ordinary_untouched',
                          window(mine)['scratchpad'] == 'ordinary' and not window(mine)['visible'])
                    return target

                rec_a, rec_b = spawn('RecA'), spawn('RecB')
                park(rec_a, rec_b)   # work_a is already parked: three in all
                wait_parked(lambda s: len(s['parked']) == 3)
                must('scratchpad-toggle', 'puck', settle=1.5)   # dashboard up while recovering
                wait_parked(lambda s: s['dashboard_visible'])
                before = query('workspaces')
                code, result = recover()
                first_target = check_recovery('service_running', code, result, [work_a, rec_a, rec_b], before, 'service')
                dash = next(x for x in query('windows') if x['scratchpad'] == 'puck')
                check('recover_hides_dashboard', not dash['visible'], dash)
                check('recover_apps_alive', all(apps[n].poll() is None for n in ('WorkA', 'RecA', 'RecB')))
                status = wait_parked(lambda s: not s['parked'])
                check('recover_service_list_empty', status['parked'] == [], status)

                # Service stopped (killed; its socket file is left behind): puckctl does it
                # directly, and finds the window in use over PhaseShift by the marker file.
                park(rec_a, rec_b)
                wait_parked(lambda s: len(s['parked']) == 2)
                must('scratchpad-toggle', 'puck', settle=1.5)
                wait_parked(lambda s: s['dashboard_visible'])
                code, result = puckctl('borrow', {'window': rec_a})
                check('borrow_before_direct_recovery', code == 0, result)
                must('scratchpad-toggle', 'puck', settle=1)
                service.terminate()
                service.wait(timeout=5)
                before = query('workspaces')
                code, result = recover()
                second_target = check_recovery('service_stopped', code, result, [rec_a, rec_b], before, 'direct')
                check('recover_service_stopped_reason_given', 'cannot reach' in (result.get('fallback_reason') or ''),
                      result)
                check('recover_second_time_uses_another_new_workspace', second_target != first_target)
                code, result = recover()
                check('recover_nothing_parked_is_success', code == 0 and result.get('recovered') == []
                      and result.get('workspace') is None, result)

                # The service comes back and follows Umbriel again.
                service = start_service()
                status = wait_parked(lambda s: isinstance(s, dict) and s.get('connected'), timeout=8)
                check('service_restarted_after_recovery', isinstance(status, dict) and status.get('connected'), status)
                listener = Listener(puck_socket)   # the old connection ended with the old service

                # A fixed workspace list (a runtime override in this private Umbriel only):
                # no spare workspace, so the current one is used and the reply says so.
                focused_ws = next(x for x in query('workspaces') if x['focused'])
                count = sum(1 for x in query('workspaces') if x['output'] == focused_ws['output'])
                key = f'output."{focused_ws["output"]}".workspaces'
                p = sp.run(['/usr/bin/umbriel', 'config', 'set', key, str(count)], env=env,
                           capture_output=True, text=True, timeout=10)
                evidence['fixed_override'] = {'key': key, 'value': count, 'reply': (p.stdout + p.stderr).strip(),
                                              'status': p.returncode}
                time.sleep(.5)
                focused_ws = next(x for x in query('workspaces') if x['focused'])
                park(rec_a)
                wait_parked(lambda s: len(s['parked']) == 1)
                focused_ws = next(x for x in query('workspaces') if x['focused'])
                code, result = recover()
                evidence['recovery_fixed_list'] = result
                check('recover_fixed_list_uses_current_workspace_and_says_so',
                      p.returncode == 0 and code == 0 and result.get('new_workspace') is False
                      and (result.get('workspace') or {}).get('id') == focused_ws['id']
                      and 'fixed list' in (result.get('note') or '')
                      and window(rec_a)['workspace'] == focused_ws['id'],
                      {'result': result, 'focused': focused_ws, 'override': evidence['fixed_override']})
                sp.run(['/usr/bin/umbriel', 'config', 'unset', '--all'], env=env, capture_output=True, timeout=10)

                # Umbriel restarts: Puck notices, forgets old windows, and reconnects.
                compositor.terminate()
                compositor.wait(timeout=10)
                status = wait_parked(lambda s: not s['connected'])
                check('umbriel_loss_reported', not status['connected'] and status['parked'] == [], status)
                check('umbriel_loss_announced_as_event', listener.wait(lambda e: not e['connected']))
                compositor, new_socket = start_compositor()
                evidence['umbriel_socket_after_restart'] = new_socket.name
                if new_socket == umbriel_socket:
                    status = wait_parked(lambda s: s['connected'], timeout=8)
                    check('reconnects_after_umbriel_restart', status['connected'] and status['parked'] == [], status)
                else:
                    evidence['notes'].append('restarted Umbriel used a different socket name; reconnection not tested')
                evidence['events'] = len(listener.events)
                code, result = puckctl('snapshot')
                check('service_keeps_serving', code == 0 and result['protocol_version'] == 19, result)
            finally:
                for p in reversed(processes):
                    if p.poll() is None:
                        p.terminate()
                        try:
                            p.wait(timeout=5)
                        except sp.TimeoutExpired:
                            p.kill()
    unknown = [line for line in (OUT/'compositor.log').read_text().splitlines() if 'unknown key' in line]
    check('umbriel_accepted_every_config_key', not unknown, unknown)
    evidence['passed'] = sum(c['passed'] for c in checks.values())
    evidence['failed'] = sum(not c['passed'] for c in checks.values())
    (OUT/'results.json').write_text(json.dumps(evidence, indent=2) + '\n')
    print(f"{evidence['passed']} passed, {evidence['failed']} failed; evidence in {OUT}")
    raise SystemExit(1 if evidence['failed'] else 0)


if __name__ == '__main__':
    main()

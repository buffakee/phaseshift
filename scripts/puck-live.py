#!/usr/bin/python3
"""Run Puck on your desktop: at login by the installed copy, or by hand from a terminal.

`scripts/install.py` copies this file with the programs and the interface to
~/.local/lib/puck and starts that copy at login (systemd user service `puck`). Run
from the project folder instead, it uses the development build in target/debug; stop
the installed one first (`systemctl --user stop puck`), only one can run.

Starts two programs and keeps them together:
  - Puck's service, following the Umbriel you are logged into (`--desktop umbriel`),
    with your notes and layout in ~/.local/share/puck (or --state-dir), and the
    clipboard history on (`--clipboard on`; `--no-clipboard` turns it off): saved
    encrypted in that folder's clipboard/, with its key in your desktop keyring;
    the notifications list on (`--notifications on`; `--no-notifications` turns it
    off): the notifications apps send while Puck runs, kept in memory only; and the
    Calendar on (`--calendar on`; `--no-calendar` turns it off), with the calendar
    addresses you add in ~/.config/puck/calendars.json. Puck Settings' General tab
    keeps those three choices in ~/.config/puck/general.json; the --no-...
    options win over it;
  - the Puck dashboard (Quickshell, ui/shell.qml). Umbriel places it out of sight
    until you summon it; Hide and Escape put it away again.

Before starting anything it checks, without changing anything, that Umbriel already
has Puck's setup: the scratchpads `puck` and `puck-parked` and a window rule that
puts the dashboard window (app id org.quickshell, title "Puck") in `puck`. If any of
that is missing it explains and stops. It never edits Umbriel's configuration,
shortcuts or packages.

Stop Puck with Ctrl+C (or by closing the terminal). If either program stops, the
other is stopped too and the reason is printed. Stopping Puck never closes or loses
a parked window: those live in Umbriel. `puckctl recover-all` brings them all back
whether Puck is running or not.

To run the development build by hand, build first, then from the project root:
  cargo build --workspace --locked
  python3 scripts/puck-live.py               # start
  python3 scripts/puck-live.py --check-only  # only run the checks above

The automated check (scripts/tests/launcher_check.py) runs it only inside a private
headless Umbriel, never against a live session.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess as sp
import sys
import time

HERE = Path(__file__).resolve().parent
INSTALLED = (HERE / 'bin/puck-service').exists()   # the layout scripts/install.py makes
ROOT = HERE if INSTALLED else HERE.parent
BIN = ROOT / ('bin' if INSTALLED else 'target/debug')
SERVICE, PUCKCTL, SPECTRUM = BIN / 'puck-service', BIN / 'puckctl', BIN / 'puck-spectrum'
LAUNCHER = BIN / 'puck-launch'


def terminal_launcher():
    """The docked terminal opens Puck's app launcher
    when it is built. Umbriel is given the command as one line, so a folder with a
    space in its name keeps the plain terminal rather than risk a broken command."""
    if not LAUNCHER.exists() or ' ' in str(LAUNCHER):
        return []
    return ['--terminal-command', f'alacritty --class puck.terminal -e {LAUNCHER}']
SHELL = ROOT / 'ui/shell.qml'
# The project folder, for opening source and for messages naming its scripts.
SOURCE = Path((HERE / 'source-folder').read_text().strip()) if INSTALLED else ROOT
DASHBOARD_PAD, PARKED_PAD = 'puck', 'puck-parked'
DASHBOARD_APP_ID, DASHBOARD_TITLE = 'org.quickshell', 'Puck'


def say(text):
    print(f'Puck: {text}', flush=True)


def home_dir(variable, fallback):
    value = os.environ.get(variable)
    return Path(value) if value else Path.home() / fallback


# Puck-wide switches from Puck Settings' General tab: {"version": 1, "clipboard":
# true, "notifications": true, "calendar": true}; anything missing is on. A broken file
# is reported and ignored (everything on), never rewritten here.
GENERAL_SWITCHES = ('clipboard', 'notifications', 'calendar')


def general_settings(path):
    switches = {name: True for name in GENERAL_SWITCHES}
    if not path.exists():
        return switches, None
    try:
        data = json.loads(path.read_text())
        if not isinstance(data, dict):
            raise ValueError('not a JSON object')
    except (OSError, ValueError) as error:
        return switches, f'{path} could not be read ({error}); everything stays on'
    for name in GENERAL_SWITCHES:
        if isinstance(data.get(name), bool):
            switches[name] = data[name]
    return switches, None


def umbriel_socket():
    """Umbriel's documented rule: UMBRIEL_SOCKET, else $XDG_RUNTIME_DIR/umbriel-$WAYLAND_DISPLAY.sock."""
    if os.environ.get('UMBRIEL_SOCKET'):
        return Path(os.environ['UMBRIEL_SOCKET'])
    runtime, display = os.environ.get('XDG_RUNTIME_DIR'), os.environ.get('WAYLAND_DISPLAY')
    if runtime and display:
        return Path(runtime) / f'umbriel-{Path(display).name}.sock'
    return None


def umbriel(*args, timeout=5):
    umbriel_cli = shutil.which('umbriel') or '/usr/bin/umbriel'
    return sp.run([umbriel_cli, *args], capture_output=True, text=True, timeout=timeout)


def config_value(key):
    """The active value of one Umbriel setting (read only), or None if it is not set."""
    p = umbriel('config', 'get', '--json', key)
    if p.returncode != 0:
        return None
    try:
        reply = json.loads(p.stdout)
    except ValueError:
        return None
    return reply.get('value') if isinstance(reply, dict) and 'value' in reply else reply


def dashboard_rule_present(rules):
    """A window rule puts Puck's window, matched by app id *and* title, in `puck`."""
    for rule in rules if isinstance(rules, list) else []:
        match = rule.get('match') or {}
        if rule.get('default_scratchpad') == DASHBOARD_PAD and match.get('app_id') and match.get('title'):
            app_ids = match['app_id'] if isinstance(match['app_id'], list) else [match['app_id']]
            titles = match['title'] if isinstance(match['title'], list) else [match['title']]
            if any('quickshell' in a for a in app_ids) and any(DASHBOARD_TITLE in t for t in titles):
                return True
    return False


def mini_browser_rule_present(rules):
    """A window rule puts the Mini browser's Chromium window ("chrome-...-PuckMiniBrowser")
    in `puck` (deploy/umbriel/puck.toml). Without it the browser still docks, but
    opens on the workspace for a moment first."""
    for rule in rules if isinstance(rules, list) else []:
        match = rule.get('match') or {}
        app_ids = match.get('app_id') or []
        app_ids = app_ids if isinstance(app_ids, list) else [app_ids]
        if rule.get('default_scratchpad') == DASHBOARD_PAD and any('PuckMiniBrowser' in a for a in app_ids):
            return True
    return False


def answers(*command):
    try:
        p = sp.run(command, capture_output=True, text=True, timeout=3)
    except (OSError, sp.TimeoutExpired):
        return None
    return p.stdout if p.returncode == 0 else None


def keyring_ready():
    """The desktop keyring runs and its default collection is unlocked. busctl would
    start a keyring that is not running yet, which is harmless: Puck is about to ask it."""
    locked = answers('busctl', '--user', 'get-property', 'org.freedesktop.secrets',
                     '/org/freedesktop/secrets/aliases/default', 'org.freedesktop.Secret.Collection', 'Locked')
    return locked is not None and locked.strip() == 'b false'


def wait_for_desktop(limit, stopping):
    """At login Puck starts alongside Noctalia and the keyring, and asks each only once
    (the waveform's settings; the key of the saved clipboard history). Wait for both, up
    to `limit` seconds, then start anyway: without them Puck works, with the waveform's
    own defaults and a clipboard history kept for the session only."""
    waiting = {'Noctalia': lambda: answers('noctalia', 'msg', 'config-get', 'widget') is not None,
               'the desktop keyring': keyring_ready}
    if not shutil.which('noctalia'):
        del waiting['Noctalia']
    deadline = time.time() + limit
    while not stopping['why']:
        waiting = {name: ready for name, ready in waiting.items() if not ready()}
        if not waiting or time.time() >= deadline:
            break
        time.sleep(.5)
    if waiting and not stopping['why']:
        say(f'{" and ".join(waiting)} not ready after {limit:g} s; starting anyway.')


def puck_running(socket):
    p = sp.run([str(PUCKCTL), '--socket', str(socket), 'snapshot'], capture_output=True, timeout=5)
    return p.returncode == 0


def checks(socket):
    """Everything that must hold before starting. Returns a list of problems."""
    problems = []
    if not (SERVICE.exists() and PUCKCTL.exists()):
        return ['Puck is not built yet. Run: cargo build --workspace --locked']
    if not shutil.which('quickshell'):
        problems.append('Quickshell is not installed (Fedora package: quickshell).')
    found = umbriel_socket()
    if not found or not found.exists():
        return problems + ['No running Umbriel found. Run this from a terminal inside your Umbriel session.']
    if puck_running(socket):
        problems.append(f'Puck is already running (its service answers at {socket}). '
                        'Stop the other copy first (the installed one: systemctl --user stop puck).')
    names = [pad.get('name') for pad in config_value('scratchpad') or [] if isinstance(pad, dict)]
    for pad in (DASHBOARD_PAD, PARKED_PAD):
        if pad not in names:
            problems.append(f'Umbriel has no scratchpad named "{pad}" yet: Puck\'s Umbriel setup '
                            'is not installed (that is the migration step).')
    if not dashboard_rule_present(config_value('window_rule')):
        problems.append('Umbriel has no window rule putting the Puck window (app id org.quickshell, '
                        f'title "{DASHBOARD_TITLE}") in the "{DASHBOARD_PAD}" scratchpad.')
    return problems


def dashboard_window():
    p = umbriel('windows', '--json')
    if p.returncode != 0:
        return None
    try:
        windows = json.loads(p.stdout)
    except ValueError:
        return None
    ours = [w for w in windows if w.get('app_id') == DASHBOARD_APP_ID and w.get('title') == DASHBOARD_TITLE]
    return ours[0] if ours else None


# PhaseShift's own key set: the submap Puck's service switches Umbriel to while
# PhaseShift shows (crates/puck-umbriel/src/keys.rs; written into puck.toml by
# deploy/umbriel/puck-config.py). Its way out (a key of it that leaves it: Alt+E, or the
# summon key chosen in Puck Settings) is the sign that it is loaded.
PHASESHIFT_SUBMAP = 'phaseshift'


def phaseshift_keys_note(keys):
    """A note when the PhaseShift key set is missing, or misses keys of yours that it
    copies (you changed your keys since puck-config.py wrote it); else None."""
    if not isinstance(keys, dict):
        return None
    update = f'python3 {SOURCE}/deploy/umbriel/puck-config.py update'
    prefix = f'submap[{PHASESHIFT_SUBMAP}],'
    # Its way out leaves the submap: Alt+E, or the summon key chosen in Puck Settings.
    if not any(k.startswith(prefix) and isinstance(v, dict) and v.get('submap') == 'reset'
               for k, v in keys.items()):
        return ('your Puck Umbriel file has no PhaseShift key set yet, so window and workspace '
                f'keys (Alt+R and the rest) also act on PhaseShift. To add it: {update}')
    prefix = f'submap[{PHASESHIFT_SUBMAP}],'
    copied = {k[len(prefix):]: v for k, v in keys.items() if k.startswith(prefix)}
    families = ('window-', 'column-', 'workspace-', 'output-', 'layout-', 'scratchpad-', 'overview-')
    for chord, value in keys.items():
        if chord.startswith('submap[') or (isinstance(value, dict) and 'submap' in value):
            continue
        action = value if isinstance(value, str) else (value.get('action') or value.get('release') or '')
        word = action.split(' ', 1)[0]
        if word and word != 'submap' and not word.startswith(families) and copied.get(chord) != value:
            return (f'your keys changed since the PhaseShift key set was written ({chord} is not in '
                    f'it as it is now), so that key does nothing over PhaseShift. To bring it up to date: {update}')
    return None


def leave_phaseshift_keys():
    """Puck is stopping: switch the PhaseShift key set off if it is still active."""
    try:
        p = umbriel('submap', '--json')
        if p.returncode == 0 and json.loads(p.stdout or 'null') == PHASESHIFT_SUBMAP:
            umbriel('msg', 'submap', 'reset')
    except (OSError, ValueError, sp.TimeoutExpired):
        pass


def stop(processes):
    """Dashboard first, then the service."""
    for name, process in reversed(processes):
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=5)
            except sp.TimeoutExpired:
                process.kill()
                process.wait()


def main():
    parser = argparse.ArgumentParser(description='Run Puck on your desktop.')
    parser.add_argument('--state-dir', type=Path, default=home_dir('XDG_DATA_HOME', '.local/share') / 'puck',
                        help='where notes and the layout live (default: ~/.local/share/puck)')
    parser.add_argument('--check-only', action='store_true', help='only check that Puck can start')
    parser.add_argument('--wait-for-desktop', type=float, default=0, metavar='SECONDS',
                        help='wait up to this long for Noctalia and the keyring first (used at login)')
    parser.add_argument('--no-clipboard', action='store_true', help='do not keep a clipboard history')
    parser.add_argument('--no-notifications', action='store_true', help='do not list desktop notifications')
    parser.add_argument('--no-calendar', action='store_true', help='do not fetch calendars')
    args = parser.parse_args()
    runtime = os.environ.get('XDG_RUNTIME_DIR')
    if not runtime:
        raise SystemExit('Puck: XDG_RUNTIME_DIR is not set; run this from your desktop session.')
    socket = Path(runtime) / 'puck' / 'puck.sock'   # the default puckctl uses

    problems = checks(socket)
    if problems:
        for problem in problems:
            say('cannot start: ' + problem)
        raise SystemExit(1)
    say(f'checks passed: Umbriel at {umbriel_socket()}, Puck\'s scratchpads and dashboard rule present.')
    if not mini_browser_rule_present(config_value('window_rule')):
        say('note: your Puck Umbriel file has no rule for the Mini browser yet, so its window '
            'opens on your workspace for a moment before joining PhaseShift. To add it: '
            f'python3 {SOURCE}/deploy/umbriel/puck-config.py update')
    note = phaseshift_keys_note(config_value('keybinds'))
    if note:
        say('note: ' + note)
    general, general_problem = general_settings(home_dir('XDG_CONFIG_HOME', '.config') / 'puck' / 'general.json')
    if general_problem:
        say('note: ' + general_problem)
    clipboard_on = general['clipboard'] and not args.no_clipboard
    notifications_on = general['notifications'] and not args.no_notifications
    calendar_on = general['calendar'] and not args.no_calendar
    if args.check_only:
        return

    log_dir = home_dir('XDG_STATE_HOME', '.local/state') / 'puck'
    log_dir.mkdir(parents=True, exist_ok=True)
    log_path = log_dir / 'live.log'
    log = log_path.open('a')
    log.write(f'\n=== Puck started {time.strftime("%Y-%m-%d %H:%M:%S")} ===\n')
    log.flush()

    stopping = {'why': None}

    def on_signal(number, _frame):
        stopping['why'] = signal.Signals(number).name
    for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(number, on_signal)

    processes = []
    status = 0
    try:
        if args.wait_for_desktop:
            wait_for_desktop(args.wait_for_desktop, stopping)
            if stopping['why']:
                raise RuntimeError(f'stopped while starting ({stopping["why"]})')
        processes.append(('service', sp.Popen(
            [str(SERVICE), '--state-dir', str(args.state_dir), '--socket', str(socket),
             '--desktop', 'umbriel', '--umbriel-socket', str(umbriel_socket()),
             '--clipboard', 'on' if clipboard_on else 'off',
             '--notifications', 'on' if notifications_on else 'off',
             '--calendar', 'on' if calendar_on else 'off', *terminal_launcher()],
            stdout=log, stderr=log, stdin=sp.DEVNULL)))
        deadline = time.time() + 8
        following = False
        while time.time() < deadline and not stopping['why']:
            p = sp.run([str(PUCKCTL), '--socket', str(socket), 'list_parked'], capture_output=True, text=True,
                       timeout=5)
            if p.returncode == 0 and json.loads(p.stdout).get('connected'):
                following = True
                break
            if processes[0][1].poll() is not None:
                break
            time.sleep(.2)
        if stopping['why']:
            raise RuntimeError(f'stopped while starting ({stopping["why"]})')
        if not following:
            raise RuntimeError('the service did not start following Umbriel; see ' + str(log_path))

        dismiss = [shutil.which('umbriel') or '/usr/bin/umbriel', 'msg', 'scratchpad-toggle', DASHBOARD_PAD]
        # Puck Settings may offer "Restart Puck now" only when this launcher really is the
        # login service (its own control group is puck.service), never because some
        # systemd variable was inherited.
        try:
            under_service = Path('/proc/self/cgroup').read_text().strip().endswith('/puck.service')
        except OSError:
            under_service = False
        ui_env = dict(os.environ, PUCK_SOCKET=str(socket), PUCK_SOURCE_ROOT=str(SOURCE),
                      PUCK_LOGIN_SERVICE='1' if under_service else '0',
                      PUCK_SPECTRUM_COMMAND=str(SPECTRUM),
                      PUCK_DISMISS_COMMAND=json.dumps(dismiss))
        ui_env.setdefault('QT_QPA_PLATFORM', 'wayland')
        for key in ('QS_CONFIG_PATH', 'QS_CONFIG_NAME'):
            ui_env.pop(key, None)
        processes.append(('dashboard', sp.Popen([shutil.which('quickshell'), '-p', str(SHELL)], env=ui_env,
                                                stdout=log, stderr=log, stdin=sp.DEVNULL)))
        # The dashboard must land in Umbriel's `puck` scratchpad; never leave a stray window.
        deadline = time.time() + 15
        window = None
        while time.time() < deadline and not stopping['why']:
            window = dashboard_window()
            if window or processes[1][1].poll() is not None:
                break
            time.sleep(.2)
        if stopping['why']:
            raise RuntimeError(f'stopped while starting ({stopping["why"]})')
        if not window:
            raise RuntimeError('the dashboard window did not appear; see ' + str(log_path))
        if window.get('scratchpad') != DASHBOARD_PAD:
            raise RuntimeError('the dashboard window appeared but Umbriel did not put it in the '
                               f'"{DASHBOARD_PAD}" scratchpad (window rule did not match); stopped it')

        say(f'running. Notes and layout: {args.state_dir}. Log: {log_path}')
        say(f'summon it with your Puck key, or: umbriel msg scratchpad-toggle {DASHBOARD_PAD}')
        say(f'bring every parked window back: {PUCKCTL} recover-all')
        def why_off(flag):
            return f'off ({flag})' if getattr(args, flag[2:].replace('-', '_')) else 'off (Puck Settings, General)'
        say('clipboard history: ' + ('on (its tile is on PhaseShift)' if clipboard_on else why_off('--no-clipboard')))
        say('notifications list: ' + ('on (this session only)' if notifications_on else why_off('--no-notifications')))
        say('calendar: ' + ('on (add a calendar\'s secret iCal address on its widget)' if calendar_on
                            else why_off('--no-calendar')))
        say('stop: ' + ('systemctl --user stop puck' if INSTALLED else 'Ctrl+C here.'))
        while not stopping['why']:
            ended = [(name, p.returncode) for name, p in processes if p.poll() is not None]
            if ended:
                name, code = ended[0]
                stopping['why'] = f'the {name} stopped (exit status {code})'
                status = 1
                break
            time.sleep(.3)
    except RuntimeError as problem:
        interrupted = stopping['why'] in ('SIGINT', 'SIGTERM', 'SIGHUP')
        stopping['why'] = str(problem)
        status = 0 if interrupted else 1
    finally:
        stop(processes)
        leave_phaseshift_keys()
        log.write(f'=== Puck stopped: {stopping["why"]} ===\n')
        log.close()
    say(f'stopped ({stopping["why"]}). Parked windows stay parked in Umbriel; '
        f'{PUCKCTL} recover-all brings them back.')
    raise SystemExit(status)


if __name__ == '__main__':
    main()

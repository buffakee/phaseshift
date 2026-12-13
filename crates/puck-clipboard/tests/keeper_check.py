#!/usr/bin/python3
"""Saved clipboard history on a real, private, headless Umbriel with a private,
throwaway keyring. Synthetic copies only.

Runs `puck-clipboard keep` (the whole history: watch, merge repeats, limit, pins,
encrypted saving with the key in the keyring, copying back) and checks it from the
outside. Everything runs under a temporary HOME and runtime folder on a private
D-Bus, with a desktop keyring (oo7 on Fedora 45+, GNOME Keyring before) started here
and unlocked with a made-up password, so the normal desktop, its clipboard and its keyring are never touched. Refuses to run
on the normal session bus.

Build first, then run from the project root:
  cargo build --workspace --locked
  /usr/bin/dbus-run-session --config-file=tests/support/bus.conf -- /usr/bin/python3 crates/puck-clipboard/tests/keeper_check.py

Prints each check; writes evidence to crates/puck-clipboard/tests/keeper/.
Exit status is non-zero if any check fails.
"""
import hashlib
import json
import os
from pathlib import Path
import queue
import subprocess as sp
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[3]
OUT = Path(__file__).resolve().parent / 'keeper'
TOOL = ROOT / 'target/debug/puck-clipboard'
IMAGE = ROOT / 'ui/tests/preview-a.png'
# The desktop's own keyring program: oo7 replaced GNOME Keyring in Fedora 45. Both read
# the made-up password from their input and unlock the throwaway keyring with it.
KEYRING = next(((package, command) for package, command in (
    ('oo7-daemon', ['/usr/libexec/oo7-daemon', '--login']),
    ('gnome-keyring', ['/usr/bin/gnome-keyring-daemon', '--foreground', '--unlock',
                       '--components=secrets'])) if Path(command[0]).exists()), None)
KEY_ATTRS = ['application', 'puck', 'purpose', 'clipboard-history-key']
MARKER = 'Synthetic-Marker'  # appears in every copied text; must never appear on disk

APP = '''import gi, sys
gi.require_version('Gtk', '4.0')
from gi.repository import Gtk
name = sys.argv[1]
app = Gtk.Application(application_id='org.example.PuckKeep'+name)
def activate(app):
    win = Gtk.ApplicationWindow(application=app, title=name)
    win.set_default_size(400, 300)
    win.set_child(Gtk.Label(label='Synthetic Puck clipboard fixture: '+name))
    win.present()
app.connect('activate', activate)
app.run([])
'''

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
'''

checks = {}
evidence = {'checks': checks, 'notes': []}


def check(name, condition, detail=None):
    checks[name] = {'passed': bool(condition), 'detail': detail}
    print(('PASS ' if condition else 'FAIL ') + name + ('' if condition else f'  {detail}'), flush=True)


def tree_digest(path: Path):
    """Names, sizes and content hashes of every file under path."""
    return {str(p.relative_to(path)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted(path.rglob('*')) if p.is_file()}


class Keeper:
    def __init__(self, env, args, log):
        self.p = sp.Popen([str(TOOL), 'keep', *args], env=env, stdin=sp.PIPE, stdout=sp.PIPE,
                          stderr=log, text=True, bufsize=1)
        self.lines = queue.Queue()
        threading.Thread(target=lambda: [self.lines.put(json.loads(l)) for l in self.p.stdout],
                         daemon=True).start()
        self.state = self.wait('opened', timeout=90)  # may wait on the keyring

    def wait(self, *events, timeout=5):
        deadline = time.time() + timeout
        while time.time() < deadline:
            try:
                line = self.lines.get(timeout=max(.01, deadline - time.time()))
            except queue.Empty:
                break
            if line.get('event') in events or line.get('reply') in events:
                if 'entries' in line:
                    self.state = line
                return line
            if 'entries' in line:
                self.state = line
        return None

    def send(self, **cmd):
        self.p.stdin.write(json.dumps(cmd) + '\n')
        self.p.stdin.flush()
        reply = self.wait(cmd['cmd'])
        self.wait('state', timeout=2)
        return reply

    def entries(self):
        return (self.state or {}).get('entries', [])

    def quit(self):
        if self.p.poll() is None:
            self.p.stdin.write('{"cmd":"quit"}\n')
            self.p.stdin.flush()
            try:
                self.p.wait(timeout=5)
            except sp.TimeoutExpired:
                self.p.kill()


def main():
    assert TOOL.exists(), 'run cargo build --workspace --locked first'
    assert KEYRING, 'no desktop keyring program found (oo7-daemon or gnome-keyring)'
    bus = os.environ.get('DBUS_SESSION_BUS_ADDRESS', '')
    assert '/tmp/puck-tests' in bus, 'run under dbus-run-session with tests/support/bus.conf (private bus only)'
    if OUT.exists():
        for old in OUT.iterdir():
            old.unlink()
    OUT.mkdir(exist_ok=True)
    evidence['installed'] = {p: sp.check_output(['/usr/bin/rpm', '-q', p], text=True).strip()
                             for p in ('umbriel-nightly', 'wl-clipboard', KEYRING[0], 'libsecret')}
    with tempfile.TemporaryDirectory(prefix='puck-keep-', dir='/tmp/puck-tests') as tmp:
        base = Path(tmp)
        run = base / 'run'
        run.mkdir(mode=0o700)
        (base / 'fixture.py').write_text(APP)
        (base / 'config.toml').write_text(CONFIG)
        history_dir = base / 'data' / 'puck' / 'clipboard'
        env = dict(os.environ)
        for key in ['WAYLAND_DISPLAY', 'WAYLAND_SOCKET', 'DISPLAY', 'UMBRIEL_SOCKET', 'NIRI_SOCKET',
                    'GNOME_KEYRING_CONTROL', 'SSH_AUTH_SOCK']:
            env.pop(key, None)
        env.update(HOME=str(base), XDG_CONFIG_HOME=str(base / 'config'), XDG_DATA_HOME=str(base / 'data'),
                   XDG_STATE_HOME=str(base / 'state'), XDG_CACHE_HOME=str(base / 'cache'),
                   XDG_RUNTIME_DIR=str(run), WLR_BACKENDS='headless', WLR_HEADLESS_OUTPUTS='1',
                   WLR_RENDERER='gles2', LIBGL_ALWAYS_SOFTWARE='1', GTK_A11Y='none',
                   GIO_USE_VFS='local', GTK_USE_PORTAL='0', NO_COLOR='1')
        logs = {n: (OUT / f'{n}.log').open('w') for n in ('compositor', 'clients', 'keeper', 'keyring')}
        processes, keepers = [], []
        try:
            # A private keyring, created and unlocked with a made-up password.
            keyring = sp.Popen(KEYRING[1], env=env, stdin=sp.PIPE,
                               stdout=logs['keyring'], stderr=logs['keyring'])
            processes.append(keyring)
            keyring.stdin.write(b'synthetic-keyring-password')
            keyring.stdin.close()

            def secret(*args, data=None):
                return sp.run(['/usr/bin/secret-tool', *args], env=env, input=data, capture_output=True,
                              timeout=20)

            for _ in range(50):
                if secret('search', '--all', 'probe', 'x').returncode == 0:
                    break
                time.sleep(.1)

            compositor = sp.Popen(['/usr/bin/umbriel', '-c', str(base / 'config.toml')], env=env,
                                  stdout=logs['compositor'], stderr=logs['compositor'])
            processes.append(compositor)
            for _ in range(100):
                sockets = list(run.glob('umbriel-*.sock'))
                if sockets:
                    break
                assert compositor.poll() is None, 'compositor startup failed'
                time.sleep(.1)
            socket = sockets[0]
            env['UMBRIEL_SOCKET'] = str(socket)
            env['WAYLAND_DISPLAY'] = socket.name.removeprefix('umbriel-').removesuffix('.sock')

            def windows():
                return json.loads(sp.check_output(['/usr/bin/umbriel', 'windows', '--json'], env=env, text=True))

            def focus(w):
                sp.run(['/usr/bin/umbriel', 'msg', 'window-focus', w['id']], env=env, check=True,
                       capture_output=True, timeout=10)
                time.sleep(.3)

            def spawn(name):
                p = sp.Popen(['/usr/bin/python3', str(base / 'fixture.py'), name], env=env,
                             stdout=logs['clients'], stderr=logs['clients'])
                processes.append(p)
                for _ in range(80):
                    found = [w for w in windows() if w['title'] == name]
                    if found:
                        time.sleep(.2)
                        return found[-1]
                    time.sleep(.1)
                raise AssertionError('window did not map: ' + name)

            def copy(*args, data=None):
                sp.run(['/usr/bin/wl-copy', *args], env=env, input=data, check=True, timeout=10,
                       stdout=logs['clients'], stderr=logs['clients'])

            def start(args, environment=None):
                k = Keeper(environment or env, args, logs['keeper'])
                keepers.append(k)
                return k

            editor, browser = spawn('Editor'), spawn('Browser')
            args = ['--dir', str(history_dir), '--limit', '3', '--umbriel-socket', str(socket)]

            k = start(args)
            check('opens_saving_with_new_key', k.state and k.state['persistent'] and k.state['problem'] is None
                  and k.entries() == [], k.state)
            looked = secret('lookup', *KEY_ATTRS)
            check('key_kept_in_keyring', looked.returncode == 0 and len(looked.stdout.strip()) == 64,
                  looked.returncode)

            focus(editor)
            text_a = f'{MARKER} text A, ünïcödé'
            copy('-n', '--', text_a)
            k.wait('changed')
            top = (k.entries() or [{}])[0]
            check('text_item_recorded', top.get('kind') == 'text' and top.get('excerpt') == text_a, top)
            src = top.get('source') or {}
            check('source_is_focused_window_inferred', src.get('window') == editor['id']
                  and src.get('how_known', '').startswith('inferred'), src)

            focus(browser)
            copy('-t', 'image/png', data=IMAGE.read_bytes())
            k.wait('changed')
            top = (k.entries() or [{}])[0]
            check('image_item_recorded', top.get('kind') == 'image' and top.get('image_size') == [160, 80], top)
            image_id = top.get('id')

            copy('-n', '--', f'https://example.org/{MARKER}')
            k.wait('changed')
            check('link_item_recorded', (k.entries() or [{}])[0].get('kind') == 'link', k.entries()[:1])
            link_id = k.entries()[0]['id']

            # The same text again, now with another window focused.
            copy('-n', '--', text_a)
            k.wait('changed')
            e = k.entries()
            check('repeat_merged_to_top', len(e) == 3 and e[0]['excerpt'] == text_a and e[0]['times'] == 2, e)
            check('repeat_keeps_original_source', (e[0].get('source') or {}).get('window') == editor['id'],
                  e[0].get('source'))

            # A password manager's copy is kept briefly, as a secret item: shown
            # without its text, never written to disk. (Removed again here, so the
            # limit checks below count as before.)
            files_before = sorted(p.name for p in (history_dir / 'items').glob('*.puck'))
            copy('--sensitive', '-n', '--', 'synthetic-not-a-real-password')
            k.wait('changed', timeout=3)
            e = k.entries()
            secret_item = e[0] if e else {}
            check('secret_kept_briefly_without_text', len(e) == 4 and secret_item.get('kind') == 'secret'
                  and secret_item.get('excerpt') == '' and secret_item.get('expires_ms'), e[:1])
            check('secret_not_written_to_disk',
                  sorted(p.name for p in (history_dir / 'items').glob('*.puck')) == files_before)
            r = k.send(cmd='pin', id=secret_item.get('id'), pinned=True)
            check('secret_cannot_be_pinned', r is not None and not r.get('ok'), r)
            k.send(cmd='delete', id=secret_item.get('id'))
            check('secret_deleted', len(k.entries()) == 3, k.entries())

            r = k.send(cmd='pin', id=image_id, pinned=True)
            check('pin_works', r and r['ok'] and any(x['id'] == image_id and x['pinned'] for x in k.entries()), r)
            for s in ('B', 'C'):
                copy('-n', '--', f'{MARKER} text {s}')
                k.wait('changed')
            e = k.entries()
            unpinned = [x for x in e if not x['pinned']]
            check('limit_trims_oldest_unpinned', len(unpinned) == 3 and all(x['id'] != link_id for x in e)
                  and any(x['id'] == image_id for x in e), [(x['excerpt'][:20], x['pinned']) for x in e])
            items = list((history_dir / 'items').glob('*.puck'))
            check('trimmed_contents_deleted_from_disk', len(items) == len(e), [p.name for p in items])

            blobs = b''.join(p.read_bytes() for p in history_dir.rglob('*') if p.is_file())
            check('nothing_readable_on_disk', MARKER.encode() not in blobs and b'example.org' not in blobs
                  and IMAGE.read_bytes()[16:40] not in blobs)
            modes = {p.name: oct(p.stat().st_mode & 0o777) for p in history_dir.rglob('*')}
            check('only_owner_can_open', all(m in ('0o600', '0o700') for m in modes.values()), modes)

            r = k.send(cmd='copy', id=image_id)
            pasted = sp.run(['/usr/bin/wl-paste', '--type', 'image/png'], env=env, capture_output=True, timeout=10)
            check('copy_back_pastes_exact_image', r and r['ok'] and pasted.stdout == IMAGE.read_bytes(),
                  (r, len(pasted.stdout)))
            time.sleep(.5)
            k.wait('changed', timeout=1)
            e = k.entries()
            check('copy_back_moves_up_without_duplicate', e and e[0]['id'] == image_id and len(e) == 4,
                  [x['id'][:6] for x in e])

            before = [(x['id'], x['pinned']) for x in k.entries()]
            k.quit()
            k = start(args)
            after = [(x['id'], x['pinned']) for x in k.entries()]
            check('history_survives_restart', k.state['persistent'] and after == before, (before, after))

            b_id = next(x['id'] for x in k.entries() if x['excerpt'].endswith('text B'))
            r = k.send(cmd='delete', id=b_id)
            check('delete_works', r and r['ok'] and all(x['id'] != b_id for x in k.entries())
                  and not (history_dir / 'items' / f'{b_id}.puck').exists(), r)
            r = k.send(cmd='clear', keep_pinned=True)
            e = k.entries()
            check('clear_keeps_pinned', r and r['ok'] and [x['id'] for x in e] == [image_id], e)
            k.quit()

            # No keyring at all: session only, nothing written.
            other_dir = base / 'data' / 'puck' / 'clipboard-nokeyring'
            no_bus = dict(env, DBUS_SESSION_BUS_ADDRESS='unix:path=' + str(base / 'no-such-bus'))
            k = start(['--dir', str(other_dir), '--umbriel-socket', str(socket)], no_bus)
            check('no_keyring_means_session_only', not k.state['persistent'] and k.state['problem'], k.state)
            copy('-n', '--', f'{MARKER} session only')
            k.wait('changed')
            check('session_only_still_records', len(k.entries()) == 1, k.entries())
            check('session_only_writes_nothing', not other_dir.exists() or not any(other_dir.rglob('*.puck')))
            k.quit()

            # Saved history but its key gone from the keyring: never replaced, files untouched.
            digest = tree_digest(history_dir)
            cleared = secret('clear', *KEY_ATTRS)
            k = start(args)
            check('missing_key_with_data_is_session_only', not k.state['persistent']
                  and 'untouched' in (k.state['problem'] or ''), k.state)
            copy('-n', '--', f'{MARKER} after key loss')
            k.wait('changed')
            k.quit()
            check('missing_key_leaves_files_untouched', cleared.returncode == 0 and tree_digest(history_dir) == digest)
            check('missing_key_not_recreated', secret('lookup', *KEY_ATTRS).stdout.strip() == b'')
        finally:
            for k in keepers:
                k.quit()
            for p in reversed(processes):
                if p.poll() is None:
                    p.terminate()
            for p in processes:
                try:
                    p.wait(timeout=5)
                except sp.TimeoutExpired:
                    p.kill()
            for f in logs.values():
                f.close()
    passed = sum(c['passed'] for c in checks.values())
    evidence['summary'] = f'{passed}/{len(checks)} passed'
    (OUT / 'results.json').write_text(json.dumps(evidence, indent=2, ensure_ascii=False) + '\n')
    print(evidence['summary'])
    raise SystemExit(0 if passed == len(checks) else 1)


if __name__ == '__main__':
    main()

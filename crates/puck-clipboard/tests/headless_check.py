#!/usr/bin/python3
"""Clipboard watching on a real, private, headless Umbriel, with synthetic copies only.

First feasibility check for Puck's clipboard history. It runs the
`puck-clipboard` tool against a throwaway Umbriel under a temporary HOME and runtime
folder with the environment scrubbed, so it never sees the normal desktop's clipboard.
Every copy is made up here (wl-copy, the synthetic PNG fixtures in ui/tests/, a
generated large file); nothing personal is read.

What it checks:
- each new copy is heard, and its text / link / rich text / image is read back exactly;
- the window that had focus at the moment of copying is reported, labelled as inferred;
- a copy marked secret by a password manager is noticed and read as plain text only;
- what was already on the clipboard at start is marked "existing";
- Puck can put text back on the clipboard (re-copy), another app can paste it, and
  Puck recognises its own copy instead of recording it again;
- very large copies are cut off at the limit instead of filling memory;
- the clipboard being emptied is reported.

Build first, then run from the project root:
  cargo build --workspace --locked
  /usr/bin/python3 crates/puck-clipboard/tests/headless_check.py

Prints each check; writes evidence to crates/puck-clipboard/tests/headless/.
Exit status is non-zero if any check fails.
"""
import json
import os
from pathlib import Path
import queue
import subprocess as sp
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[3]
OUT = Path(__file__).resolve().parent / 'headless'
TOOL = ROOT / 'target/debug/puck-clipboard'
IMAGE = ROOT / 'ui/tests/preview-a.png'

APP = '''import gi, sys
gi.require_version('Gtk', '4.0')
from gi.repository import Gtk
name = sys.argv[1]
app = Gtk.Application(application_id='org.example.PuckClip'+name)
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
evidence = {'checks': checks, 'changes': [], 'notes': []}


def check(name, condition, detail=None):
    checks[name] = {'passed': bool(condition), 'detail': detail}
    print(('PASS ' if condition else 'FAIL ') + name + ('' if condition else f'  {detail}'), flush=True)


def fnv(data: bytes) -> str:
    h = 0xcbf29ce484222325
    for b in data:
        h ^= b
        h = (h * 0x100000001b3) & 0xffffffffffffffff
    return f'{h:016x}'


def main():
    assert TOOL.exists(), 'run cargo build --workspace --locked first'
    if OUT.exists():
        for old in OUT.iterdir():
            old.unlink()
    OUT.mkdir(exist_ok=True)
    evidence['installed'] = {p: sp.check_output(['/usr/bin/rpm', '-q', p], text=True).strip()
                             for p in ('umbriel-nightly', 'wl-clipboard')}
    with tempfile.TemporaryDirectory(prefix='puck-clip-', dir='/tmp/puck-tests') as tmp:
        base = Path(tmp)
        run = base / 'run'
        run.mkdir(mode=0o700)
        (base / 'fixture.py').write_text(APP)
        (base / 'config.toml').write_text(CONFIG)
        env = dict(os.environ)
        for key in ['WAYLAND_DISPLAY', 'WAYLAND_SOCKET', 'DISPLAY', 'UMBRIEL_SOCKET', 'NIRI_SOCKET']:
            env.pop(key, None)
        env.update(HOME=str(base), XDG_CONFIG_HOME=str(base / 'config'), XDG_DATA_HOME=str(base / 'data'),
                   XDG_STATE_HOME=str(base / 'state'), XDG_CACHE_HOME=str(base / 'cache'),
                   XDG_RUNTIME_DIR=str(run), WLR_BACKENDS='headless', WLR_HEADLESS_OUTPUTS='1',
                   WLR_RENDERER='gles2', LIBGL_ALWAYS_SOFTWARE='1', GTK_A11Y='none',
                   GIO_USE_VFS='local', GTK_USE_PORTAL='0', NO_COLOR='1')
        logs = {n: (OUT / f'{n}.log').open('w') for n in ('compositor', 'clients', 'watcher')}
        processes = []
        try:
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

            def msg(*args):
                sp.run(['/usr/bin/umbriel', 'msg', *args], env=env, check=True, capture_output=True, timeout=10)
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

            # The watcher: the real tool, given the private sockets only.
            watcher = sp.Popen([str(TOOL), 'watch', '--umbriel-socket', str(socket), '--seconds', '90'],
                               env=env, stdout=sp.PIPE, stderr=logs['watcher'], text=True)
            processes.append(watcher)
            lines = queue.Queue()
            threading.Thread(target=lambda: [lines.put(json.loads(l)) for l in watcher.stdout],
                             daemon=True).start()

            def next_change(timeout=5):
                try:
                    change = lines.get(timeout=timeout)
                except queue.Empty:
                    return None
                evidence['changes'].append(change)
                return change

            def copy(*args, data=None):
                started = time.monotonic()
                sp.run(['/usr/bin/wl-copy', *args], env=env, input=data, check=True, timeout=10,
                       stdout=logs['clients'], stderr=logs['clients'])
                change = next_change()
                if change is not None:
                    change['_seen_after_ms'] = round((time.monotonic() - started) * 1000)
                return change

            def content(change, mime_prefix):
                return next((c for c in (change or {}).get('contents', []) if c['mime'].startswith(mime_prefix)),
                            None)

            first = next_change()
            check('start_state_marked_existing', first is not None and first['existing'], first)

            editor = spawn('Editor')
            browser = spawn('Browser')
            msg('window-focus', editor['id'])

            text = 'Synthetic clipboard text: Ünïcödé ✓ and a second line\nline two'
            change = copy('-n', '--', text)
            got = content(change, 'text/plain')
            check('text_read_exactly', got is not None and got['checksum'] == fnv(text.encode())
                  and got.get('excerpt') == text, change)
            check('text_not_marked_existing_or_secret', change and not change['existing']
                  and not change['secret'] and not change['from_puck'], change)
            focus = (change or {}).get('focused') or {}
            check('focused_window_reported', focus.get('id') == editor['id'] and focus.get('title') == 'Editor',
                  focus)
            check('focus_labelled_as_inferred', str(focus.get('how_known', '')).startswith('inferred'), focus)

            msg('window-focus', browser['id'])
            png = IMAGE.read_bytes()
            change = copy('-t', 'image/png', data=png)
            got = content(change, 'image/')
            check('image_read_byte_for_byte', got is not None and got['bytes'] == len(png)
                  and got['checksum'] == fnv(png), change)
            check('image_focus_follows_window', ((change or {}).get('focused') or {}).get('id') == browser['id'],
                  change)

            link = 'file:///tmp/synthetic/Report%20draft.txt\r\n'
            change = copy('-t', 'text/uri-list', data=link.encode())
            got = content(change, 'text/uri-list')
            check('copied_file_reference_read', got is not None and got.get('excerpt') == link, change)

            html = '<p>Synthetic <b>rich</b> text</p>'
            change = copy('-t', 'text/html', data=html.encode())
            got = content(change, 'text/html')
            check('rich_text_read', got is not None and got.get('excerpt') == html, change)

            change = copy('--sensitive', '-n', '--', 'synthetic-not-a-real-password')
            # A secret is read as plain text only (kept briefly by the keeper).
            check('secret_copy_noticed_read_as_text_only', change is not None and change['secret']
                  and len(change['contents']) == 1 and change['contents'][0]['mime'].startswith('text/plain'),
                  change)

            # Re-copy: Puck offers text; another app (wl-paste) pastes it; the watcher
            # sees Puck's own mark and reads nothing; replacing it ends Puck's offer.
            recopy_text = 'Synthetic text Puck copies back'
            recopier = sp.Popen([str(TOOL), 'copy-text', recopy_text, '--seconds', '20'], env=env,
                                stdout=sp.PIPE, stderr=logs['clients'], text=True)
            processes.append(recopier)
            change = next_change()
            check('own_copy_recognised', change is not None and change['from_puck']
                  and change['contents'] == [], change)
            pasted = sp.run(['/usr/bin/wl-paste', '-n'], env=env, capture_output=True, text=True, timeout=10)
            check('recopied_text_pastes', pasted.returncode == 0 and pasted.stdout == recopy_text,
                  pasted.stdout + pasted.stderr)
            change = copy('-n', '--', 'Synthetic text copied after Puck')
            out, _ = recopier.communicate(timeout=10)
            result = json.loads(out.strip() or '{}')
            evidence['recopy_result'] = result
            check('recopy_ends_when_replaced', result.get('ended') == 'something else was copied'
                  and result.get('echo_recognised_as_puck') is True, result)

            big = os.urandom(40 * 1024 * 1024)
            change = copy('-t', 'image/png', data=big)
            got = content(change, 'image/')
            check('large_copy_cut_at_limit', got is not None and got['truncated']
                  and got['bytes'] == 32 * 1024 * 1024, change)
            evidence['notes'].append(f"40 MiB copy seen and read (32 MiB kept) after "
                                     f"{(change or {}).get('_seen_after_ms')} ms")

            sp.run(['/usr/bin/wl-copy', '--clear'], env=env, check=True, timeout=10)
            change = next_change()
            check('clear_reported', change is not None and change['cleared'], change)

            check('watcher_still_running', watcher.poll() is None, watcher.returncode)
            log = (OUT / 'compositor.log').read_text(errors='replace')
            check('compositor_reported_no_unknown_keys', 'unknown key' not in log.lower())
        finally:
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

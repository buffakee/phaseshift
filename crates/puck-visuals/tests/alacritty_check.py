#!/usr/bin/python3
"""A visualiser in a real Alacritty inside a private, headless Umbriel, with screenshots.

usage: python3 -I crates/puck-visuals/tests/alacritty_check.py PUCK_CAPTURE OUT_DIR \
           NAME SECONDS PROGRAM [ARGS...]

Opens PROGRAM ARGS twice, at about the terminal tile's size (380x520, NAME-tile.png) and
larger (800x880, NAME-big.png), waits SECONDS, checks it is still running and takes a
screenshot of each. Never touches the live session: its own runtime folder, HOME and
settings folder. Without --demo in ARGS the program may use the network.
"""
import json, os, subprocess as sp, sys, tempfile, time
from pathlib import Path

capture, out = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
name, seconds = sys.argv[3], float(sys.argv[4])
program = [str(Path(sys.argv[5]).resolve()), *sys.argv[6:]]
out.mkdir(parents=True, exist_ok=True)
checks = []

UMBRIEL = '''[general]
autostart = []
[animation]
enabled = false
[input.focus]
follows_mouse = "off"
[output.HEADLESS-1]
mode = "1600x900@60"
scale = 1.0
position = [0, 0]

[[window_rule]]
match.app_id = "^tile[.]size$"
default_floating = true
default_floating_size_px = { width = 380, height = 520 }

[[window_rule]]
match.app_id = "^big[.]size$"
default_floating = true
default_floating_size_px = { width = 800, height = 880 }
'''


def check(what, ok, detail=''):
    checks.append(ok)
    print(('PASS ' if ok else 'FAIL ') + what + ('' if ok else f'  ({detail})'))


def wait_for(fn, timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        v = fn()
        if v:
            return v
        time.sleep(.2)
    return fn()


with tempfile.TemporaryDirectory(prefix='visual-', dir=out) as tmp:
    base = Path(tmp)
    run = base / 'run'
    run.mkdir(mode=0o700)
    (base / 'umbriel.toml').write_text(UMBRIEL)
    env = {k: v for k, v in os.environ.items() if k not in (
        'WAYLAND_DISPLAY', 'WAYLAND_SOCKET', 'DISPLAY', 'UMBRIEL_SOCKET', 'NIRI_SOCKET', 'TERM_PROGRAM',
        'KITTY_WINDOW_ID', 'GHOSTTY_RESOURCES_DIR', 'KONSOLE_VERSION', 'TMUX', 'NO_COLOR',
        # Without the desktop's message bus the private compositor cannot write its
        # socket into the real login session's environment.
        'DBUS_SESSION_BUS_ADDRESS')}
    env.update(HOME=str(base), XDG_CONFIG_HOME=str(base / 'config'), XDG_CACHE_HOME=str(base / 'cache'),
               XDG_DATA_HOME=str(base / 'data'), XDG_STATE_HOME=str(base / 'state'), XDG_RUNTIME_DIR=str(run),
               WLR_BACKENDS='headless', WLR_HEADLESS_OUTPUTS='1', WLR_RENDERER='gles2', LIBGL_ALWAYS_SOFTWARE='1')
    log = (out / 'compositor.log').open('w')
    procs = []
    try:
        comp = sp.Popen(['/usr/bin/umbriel', '-c', str(base / 'umbriel.toml')], env=env, stdout=log, stderr=log)
        procs.append(comp)
        sock = wait_for(lambda: next(iter(run.glob('umbriel-*.sock')), None))
        assert sock, 'compositor socket did not appear'
        env['UMBRIEL_SOCKET'] = str(sock)
        env['WAYLAND_DISPLAY'] = sock.name.removeprefix('umbriel-').removesuffix('.sock')

        def windows():
            p = sp.run(['/usr/bin/umbriel', 'windows', '--json'], env=env, capture_output=True, text=True, timeout=10)
            return json.loads(p.stdout) if p.returncode == 0 else []

        # One window at a time: a covered Alacritty window stops repainting.
        for cls in ('tile.size', 'big.size'):
            alog = (out / f'{name}-{cls}.log').open('w')
            # --hold keeps the window (and any error message) if the program ends.
            a = sp.Popen(['/usr/bin/alacritty', '--class', cls, '--hold', '-o', 'font.size=10', '-e', *program],
                         env=env, stdout=alog, stderr=alog)
            procs.append(a)
            check(f'{name}: {cls} window opened',
                  bool(wait_for(lambda: [w for w in windows() if w.get('app_id') == cls])))
            time.sleep(seconds)
            kids = sp.run(['pgrep', '-P', str(a.pid)], capture_output=True, text=True).stdout.split()
            check(f'{name}: still running in {cls} after {seconds:g} s', bool(kids), 'the program ended')
            listing = sp.run([str(capture), 'list'], env=env, capture_output=True, text=True, timeout=10).stdout
            ident = next((l.split('\t')[0] for l in listing.splitlines() if l.split('\t')[1:2] == [cls]), None)
            path = out / f'{name}-{cls.split(".")[0]}.png'
            path.unlink(missing_ok=True)
            if ident:
                sp.run([str(capture), 'shot', ident, str(path)], env=env, capture_output=True, timeout=20)
            check(f'{name}: screenshot {path.name}', path.exists())
            a.terminate()
            a.wait(5)
    finally:
        for p in reversed(procs):
            if p.poll() is None:
                p.terminate()
                try:
                    p.wait(5)
                except sp.TimeoutExpired:
                    p.kill()

print(f'{sum(checks)}/{len(checks)} passed')
sys.exit(0 if all(checks) else 1)

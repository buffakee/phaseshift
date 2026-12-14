#!/usr/bin/python3
"""puck-launch in a real Alacritty inside a private, headless Umbriel, with screenshots.

usage: python3 -I crates/puck-launch/tests/alacritty_check.py PUCK_LAUNCH PUCK_CAPTURE \
           OUT_DIR [--flights [--live]]

1. The menu at about the size of PhaseShift's terminal tile (380x520): `menu.png`.
2. With --flights (needs `puck-flights` built beside PUCK_LAUNCH): a larger Alacritty
   runs `puck-launch --run "Flight tracker"` (`flights.png`, taken after 25 s), which
   also shows the launcher finds Puck's own programs beside itself, not on PATH. Then
   puck-flights is ended from outside and the menu must come back
   (`back-to-menu.png`). With --live real aircraft are fetched over the network;
   otherwise a small list file adds `--demo`, so nothing is fetched.

Never touches the live session: its own runtime folder, HOME and settings folder.
"""
import json, os, subprocess as sp, sys, tempfile, time
from pathlib import Path

launch, capture, out = (Path(a).resolve() for a in sys.argv[1:4])
flights = '--flights' in sys.argv[4:]
live = '--live' in sys.argv[4:]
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


def check(name, ok, detail=''):
    checks.append(ok)
    print(('PASS ' if ok else 'FAIL ') + name + ('' if ok else f'  ({detail})'))


def wait_for(fn, timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        v = fn()
        if v:
            return v
        time.sleep(.2)
    return fn()


with tempfile.TemporaryDirectory(prefix='launch-', dir=out) as tmp:
    base = Path(tmp)
    run = base / 'run'
    run.mkdir(mode=0o700)
    (base / 'umbriel.toml').write_text(UMBRIEL)
    env = {k: v for k, v in os.environ.items() if k not in (
        'WAYLAND_DISPLAY', 'WAYLAND_SOCKET', 'DISPLAY', 'UMBRIEL_SOCKET', 'NIRI_SOCKET', 'TERM_PROGRAM',
        'KITTY_WINDOW_ID', 'GHOSTTY_RESOURCES_DIR', 'KONSOLE_VERSION', 'TMUX', 'NO_COLOR', 'VISUAL', 'EDITOR',
        # Without the desktop's message bus the private compositor cannot write its
        # socket into the real login session's environment.
        'DBUS_SESSION_BUS_ADDRESS')}
    env.update(HOME=str(base), XDG_CONFIG_HOME=str(base / 'config'), XDG_CACHE_HOME=str(base / 'cache'),
               XDG_DATA_HOME=str(base / 'data'), XDG_STATE_HOME=str(base / 'state'), XDG_RUNTIME_DIR=str(run),
               WLR_BACKENDS='headless', WLR_HEADLESS_OUTPUTS='1', WLR_RENDERER='gles2', LIBGL_ALWAYS_SOFTWARE='1',
               SHELL='/bin/sh')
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

        def shot(cls, name):
            listing = sp.run([str(capture), 'list'], env=env, capture_output=True, text=True, timeout=10).stdout
            ident = next((l.split('\t')[0] for l in listing.splitlines() if l.split('\t')[1:2] == [cls]), None)
            path = out / f'{name}.png'
            path.unlink(missing_ok=True)
            if ident:
                sp.run([str(capture), 'shot', ident, str(path)], env=env, capture_output=True, timeout=20)
            check(f'screenshot {path.name}', path.exists(), f'window {cls} id {ident}')

        def open_terminal(cls, *args):
            alog = (out / f'alacritty-{cls}.log').open('w')
            a = sp.Popen(['/usr/bin/alacritty', '--class', cls, '-o', 'font.size=10', '-e', str(launch), *args],
                         env=env, stdout=alog, stderr=alog)
            procs.append(a)
            check(f'{cls} window opened', bool(wait_for(lambda: [w for w in windows() if w.get('app_id') == cls])))
            return a

        tile = open_terminal('tile.size')
        time.sleep(2)
        shot('tile.size', 'menu')
        check('launcher still running at tile size', tile.poll() is None)

        if flights:
            if not live:
                # Same app, offline: a list file whose Flight tracker adds --demo.
                listing = base / 'config/puck/launcher.toml'
                listing.parent.mkdir(parents=True, exist_ok=True)
                listing.write_text('[[app]]\nname = "Flight tracker"\ncommand = ["puck-flights", "--demo"]\n')
            # The tile is covered from here on; its screenshot is already taken.
            tile.terminate()
            big = open_terminal('big.size', '--run', 'Flight tracker')

            def flights_pid():
                p = sp.run(['pgrep', '-P', str(big.pid), '-f', 'puck-launch'], capture_output=True, text=True)
                for launcher_pid in p.stdout.split():
                    q = sp.run(['pgrep', '-P', launcher_pid, 'puck-flights'], capture_output=True, text=True)
                    if q.stdout.strip():
                        return int(q.stdout.split()[0])
                return None

            pid = wait_for(flights_pid, timeout=8)
            check('the launcher started puck-flights from beside itself', pid is not None)
            time.sleep(25)  # live: the first aircraft fetch
            check('puck-flights still running after 25 s', pid is not None and flights_pid() == pid)
            shot('big.size', 'flights')
            if pid:
                os.kill(pid, 15)
            time.sleep(2)
            check('the launcher is still there after puck-flights ends', big.poll() is None)
            shot('big.size', 'back-to-menu')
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

#!/usr/bin/python3
"""The real puck-launch in a pseudo-terminal, driven by real key presses.

usage: python3 -I crates/puck-launch/tests/pty_check.py target/debug/puck-launch

Uses its own HOME and settings folder (in a temporary folder) and small synthetic
apps (sh one-liners); nothing of yours is read or written. Prints each check
and exits 1 if any fails.
"""
import fcntl, os, pty, re, select, struct, sys, tempfile, termios, time
from pathlib import Path

LAUNCH = Path(sys.argv[1]).resolve()
checks = []
ANSI = re.compile(rb'\x1b\[[0-9;?]*[A-Za-z]|\x1b[()][A-Z0-9]|\x1b[=>78]')


def check(name, ok, detail=''):
    checks.append(ok)
    print(('PASS ' if ok else 'FAIL ') + name + ('' if ok else f'  ({detail!r})'))


with tempfile.TemporaryDirectory(prefix='puck-launch-') as tmp:
    base = Path(tmp)
    config = base / 'config'
    (config / 'puck').mkdir(parents=True)
    listing = config / 'puck/launcher.toml'
    editor = base / 'editor.sh'
    editor.write_text('#!/bin/sh\nprintf \'\\n[[app]]\\nname = "Added by editor"\\ncommand = ["true"]\\n\' >> "$1"\n')
    editor.chmod(0o755)

    def app(name, script):
        return f'[[app]]\nname = "{name}"\ncommand = ["sh", "-c", """{script}"""]\n\n'

    listing.write_text(
        app('Marker', f'echo ran > {base}/marker')
        + app('Fails', 'echo oops-from-the-app; exit 3')
        + '[[app]]\nname = "Missing"\ncommand = ["no-such-program-here"]\n\n'
        + app('Interrupt', f"trap 'echo int > {base}/int; exit 0' INT; echo app-ready; sleep 5")
        + app('Suspend', f'echo app-ready; sleep 1; echo z > {base}/z')
        + app('Summary', 'echo summary-text').rstrip() + '\nwait = true\n\n')
    env = {'HOME': str(base), 'XDG_CONFIG_HOME': str(config), 'PATH': os.environ['PATH'],
           'TERM': 'xterm-256color', 'EDITOR': str(editor), 'LANG': 'C.UTF-8'}

    pid, fd = pty.fork()
    if pid == 0:
        os.execve(str(LAUNCH), [str(LAUNCH)], env)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack('HHHH', 24, 60, 0, 0))
    seen = b''

    def read_until(*words, timeout=5):
        global seen
        end = time.time() + timeout
        while time.time() < end:
            plain = ANSI.sub(b'', seen)
            if all(w.encode() in plain for w in words):
                return True
            r, _, _ = select.select([fd], [], [], .1)
            if r:
                try:
                    chunk = os.read(fd, 65536)
                except OSError:
                    break
                seen += chunk
                # Answer "where is the cursor?" as a real terminal does.
                for _ in range(chunk.count(b'\x1b[6n')):
                    os.write(fd, b'\x1b[1;1R')
        return all(w.encode() in ANSI.sub(b'', seen) for w in words)

    def send(data, settle=.2):
        global seen
        seen = b''
        os.write(fd, data)
        time.sleep(settle)

    def alive():
        return os.waitpid(pid, os.WNOHANG) == (0, 0)

    check('menu shows the list', read_until('Apps', '1 Marker', '3 Missing', 'not installed'), seen[-300:])

    send(b'1')
    check('Enter or a number runs the app', read_until('Marker closed') and (base / 'marker').exists(),
          ANSI.sub(b'', seen)[-200:])

    send(b'2')
    check('a quick failure stays on screen until Enter',
          read_until('oops-from-the-app', 'Press Enter to go back'), ANSI.sub(b'', seen)[-200:])
    send(b'\r')
    check('then the menu says how it ended', read_until('Fails ended (exit status 3)'), ANSI.sub(b'', seen)[-200:])

    send(b'3')
    check('an app not installed is not run and says why',
          read_until('no-such-program-here'), ANSI.sub(b'', seen)[-200:])

    send(b'4')
    read_until('app-ready')
    send(b'\x03', settle=.5)
    check('Ctrl+C goes to the app, not the launcher',
          (base / 'int').exists() and alive() and read_until('Interrupt closed'), ANSI.sub(b'', seen)[-200:])

    send(b'5')
    read_until('app-ready')
    send(b'\x1a', settle=.3)
    check('Ctrl+Z does not leave the app stopped',
          read_until('Suspend closed', timeout=4) and (base / 'z').exists() and alive(), ANSI.sub(b'', seen)[-200:])

    send(b'6')
    check('wait = true keeps a finished app on screen until Enter',
          read_until('summary-text', 'Press Enter to go back') and alive(), ANSI.sub(b'', seen)[-200:])
    send(b'\r')
    check('then the menu comes back', read_until('Summary closed'), ANSI.sub(b'', seen)[-200:])

    send(b'e', settle=.5)
    check('e opens the list in the editor, and the menu reads it again',
          read_until('Added by editor') and 'Added by editor' in listing.read_text(), ANSI.sub(b'', seen)[-200:])

    time.sleep(1.1)  # a different modification time
    listing.write_text(listing.read_text().replace('name = "Marker"', 'name = "Renamed outside"'))
    seen = b''
    check('a list changed elsewhere is read again by itself', read_until('Renamed outside', timeout=4),
          ANSI.sub(b'', seen)[-200:])

    time.sleep(1.1)
    listing.write_text('[[app]]\nname = 3\n')
    seen = b''
    check('a broken list keeps the starting list and says why',
          read_until('used: invalid type', 'Flight tracker', timeout=4), ANSI.sub(b'', seen)[-300:])

    send(b'\x1b', settle=.3)
    check('Esc does not close the launcher', alive())
    send(b'q', settle=.5)
    gone = os.waitpid(pid, 0)
    check('q closes it cleanly', os.waitstatus_to_exitcode(gone[1]) == 0, gone)

print(f'{sum(checks)}/{len(checks)} passed')
sys.exit(0 if all(checks) else 1)

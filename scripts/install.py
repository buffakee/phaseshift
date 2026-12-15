#!/usr/bin/python3
"""Install Puck for this user, so it starts at login and no longer runs from the build folder.

  python3 scripts/install.py             build, install (or update) and start it
  python3 scripts/install.py status      what is installed and running (changes nothing)
  python3 scripts/install.py rollback    go back to the copy installed before this one
  python3 scripts/install.py uninstall   stop it and remove the installed copy

Run it again after changing Puck: the installed copy does not follow the project folder.

What it writes, all in your home folder (no administrator rights, no system packages):
  ~/.local/lib/puck/            bin/ (the programs, optimised build), ui/ (the interface),
                                puck-live.py (the launcher), deploy/umbriel/ (the
                                shortcuts' tool, for Puck Settings' Keys tab),
                                appearance/noctalia/puck.json (colour template), version.json
  ~/.local/lib/puck.previous/   the copy it replaced, for `rollback`
  ~/.config/systemd/user/puck.service   the login service (from deploy/puck.service),
                                enabled for Umbriel sessions only
  ~/.local/share/applications/puck-settings.desktop   "Puck Settings" in the app launcher

Never touched: your notes, layout, clipboard history and settings (~/.local/share/puck,
~/.config/puck), and Umbriel's configuration. The shortcuts' file is separate:
deploy/umbriel/puck-config.py. `uninstall` leaves all of those, so after it Alt+E shows
nothing and the park key finds no program; undo the shortcuts with that script.

The whole copy is prepared next to the installed one before anything is stopped, so a
failed build or copy changes nothing. --lib-dir, --unit-dir, --app-dir and --files-only (do not
talk to systemd) are for the automated check.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess as sp
import time

ROOT = Path(__file__).resolve().parents[1]
PROGRAMS = ('puck-service', 'puckctl', 'puck-spectrum', 'puck-launch',
            'puck-flights', 'puck-satellites', 'puck-ambient')
UNIT = 'puck.service'
SETTINGS_ENTRY = 'puck-settings.desktop'


def systemctl(*args, check=False):
    p = sp.run(['systemctl', '--user', *args], capture_output=True, text=True)
    if check and p.returncode != 0:
        raise SystemExit(f'systemctl --user {" ".join(args)} failed: {(p.stdout + p.stderr).strip()}')
    return p.stdout.strip()


def git(*args):
    p = sp.run(['git', '-C', str(ROOT), *args], capture_output=True, text=True)
    return p.stdout.strip() if p.returncode == 0 else ''


def version_of(lib):
    try:
        v = json.loads((lib / 'version.json').read_text())
    except (OSError, ValueError):
        return 'unknown version'
    return f'commit {v["commit"] or "?"}{" plus uncommitted changes" if v["uncommitted"] else ""}, {v["installed"]}'


def prepare(lib):
    """Build and copy everything into LIB.new; nothing installed is touched."""
    sp.run(['cargo', 'build', '--release', '--workspace', '--locked'], cwd=ROOT, check=True)
    target = Path(os.environ.get('CARGO_TARGET_DIR') or ROOT / 'target') / 'release'
    new = lib.with_name(lib.name + '.new')
    shutil.rmtree(new, ignore_errors=True)
    (new / 'bin').mkdir(parents=True)
    for program in PROGRAMS:
        shutil.copy2(target / program, new / 'bin' / program)
    shutil.copytree(ROOT / 'ui', new / 'ui', ignore=shutil.ignore_patterns('tests', '*.md'))
    shutil.copy2(ROOT / 'scripts/puck-live.py', new / 'puck-live.py')
    # Puck Settings' Keys tab runs the shortcuts' tool: the same relative place
    # beside ui/ as in the project folder.
    (new / 'deploy/umbriel').mkdir(parents=True)
    for name in ('puck-config.py', 'puck.toml'):
        shutil.copy2(ROOT / 'deploy/umbriel' / name, new / 'deploy/umbriel' / name)
    # Puck's Umbriel window effects, included from puck.toml.
    shutil.copytree(ROOT / 'deploy/umbriel/effects', new / 'deploy/umbriel/effects')
    # Puck's Noctalia colour template, for a Noctalia template registration that points
    # at the installed copy (appearance/README.md).
    (new / 'appearance/noctalia').mkdir(parents=True)
    shutil.copy2(ROOT / 'appearance/noctalia/puck.json', new / 'appearance/noctalia/puck.json')
    (new / 'source-folder').write_text(str(ROOT) + '\n')
    (new / 'version.json').write_text(json.dumps({
        'commit': git('rev-parse', '--short', 'HEAD'), 'uncommitted': bool(git('status', '--porcelain')),
        'installed': time.strftime('%Y-%m-%d %H:%M')}, indent=2) + '\n')
    return new


def wait_running(lib, seconds=45):
    """Whether the service is up and its Puck answers and follows Umbriel."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        if systemctl('is-active', UNIT) == 'failed':
            return False
        p = sp.run([str(lib / 'bin/puckctl'), 'list_parked'], capture_output=True, text=True)
        if p.returncode == 0 and json.loads(p.stdout).get('connected'):
            return True
        time.sleep(.5)
    return False


def start(lib):
    systemctl('reset-failed', UNIT)
    systemctl('start', UNIT, check=True)
    if not wait_running(lib):
        raise SystemExit('Puck is installed but did not start. Why: journalctl --user -u puck -n 30')
    print('Puck is running, and starts by itself at each login.')


def stop_puck(lib):
    systemctl('stop', UNIT)
    ctl = next((p for p in (lib / 'bin/puckctl', ROOT / 'target/release/puckctl') if p.exists()), None)
    if ctl and sp.run([str(ctl), 'snapshot'], capture_output=True).returncode == 0:
        raise SystemExit('Puck is also running from a terminal. Stop it there (Ctrl+C), then try again.')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('action', nargs='?', default='install', choices=['install', 'status', 'rollback', 'uninstall'])
    home = Path.home()
    parser.add_argument('--lib-dir', type=Path, default=home / '.local/lib/puck')
    parser.add_argument('--unit-dir', type=Path,
                        default=Path(os.environ.get('XDG_CONFIG_HOME') or home / '.config') / 'systemd/user')
    parser.add_argument('--app-dir', type=Path,
                        default=Path(os.environ.get('XDG_DATA_HOME') or home / '.local/share') / 'applications')
    parser.add_argument('--files-only', action='store_true', help='do not talk to systemd (automated check)')
    args = parser.parse_args()
    lib, unit, live = args.lib_dir.absolute(), args.unit_dir.absolute() / UNIT, not args.files_only
    entry = args.app_dir.absolute() / SETTINGS_ENTRY
    previous = lib.with_name(lib.name + '.previous')

    if args.action == 'status':
        print(f'Installed: {version_of(lib) if lib.exists() else "no"} ({lib})')
        print(f'Kept for rollback: {version_of(previous) if previous.exists() else "nothing"}')
        if live:
            print(f'Starts at login: {systemctl("is-enabled", UNIT) or "no"}')
            print(f'Now: {systemctl("is-active", UNIT)}')
        return

    if args.action == 'uninstall':
        if live:
            stop_puck(lib)
            systemctl('disable', UNIT)
        unit.unlink(missing_ok=True)
        entry.unlink(missing_ok=True)
        for folder in (lib, previous):
            shutil.rmtree(folder, ignore_errors=True)
        if live:
            systemctl('daemon-reload')
        print('Removed. Your notes, layout and settings are untouched; the shortcuts are still set '
              '(deploy/umbriel/puck-config.py undo).')
        return

    if args.action == 'rollback':
        if not previous.exists():
            raise SystemExit('There is no earlier copy to go back to.')
        if live:
            stop_puck(lib)
        aside = lib.with_name(lib.name + '.aside')
        shutil.rmtree(aside, ignore_errors=True)
        lib.rename(aside)
        previous.rename(lib)
        aside.rename(previous)
        print(f'Back to: {version_of(lib)}')
    else:
        new = prepare(lib)
        if live:
            stop_puck(new)
        if lib.exists():
            shutil.rmtree(previous, ignore_errors=True)
            lib.rename(previous)
        new.rename(lib)
        unit.parent.mkdir(parents=True, exist_ok=True)
        unit.write_text((ROOT / 'deploy/puck.service').read_text().replace('@LIB@', str(lib)))
        entry.parent.mkdir(parents=True, exist_ok=True)
        entry.write_text((ROOT / 'deploy' / SETTINGS_ENTRY).read_text().replace('@LIB@', str(lib)))
        print(f'Installed {version_of(lib)} in {lib}')
    if live:
        systemctl('daemon-reload', check=True)
        systemctl('enable', UNIT, check=True)
        start(lib)


if __name__ == '__main__':
    main()

#!/usr/bin/python3
"""Make Puck's Umbriel setup permanent, or undo it, in one step each.

  python3 deploy/umbriel/puck-config.py status    what is installed now (changes nothing)
  python3 deploy/umbriel/puck-config.py preview   show the exact change (changes nothing)
  python3 deploy/umbriel/puck-config.py apply     back up, install, and switch Umbriel to it
  python3 deploy/umbriel/puck-config.py undo      put everything back as it was
  python3 deploy/umbriel/puck-config.py keys      Puck's keys now, and the keys you use
                                                  (JSON, changes nothing; Puck Settings)
  python3 deploy/umbriel/puck-config.py set-keys '{"summon": "Alt+P"}'
                                                  check a new set of Puck's keys; if it is
                                                  fine, keep it in ~/.config/puck/keys.json
                                                  and update puck.toml like `update`
                                                  (JSON result; Puck Settings)
  python3 deploy/umbriel/puck-config.py update    bring an installed puck.toml up to date
                                                  with deploy/umbriel/puck.toml and your
                                                  keys (shows the change; --dry-run
                                                  writes nothing). Run it again after
                                                  changing your keys in config.toml.

What `apply` does to the Umbriel config folder (normally ~/.config/umbriel):
  1. copies config.toml to config.toml.before-puck (refuses if that already exists);
  2. writes puck.toml (Puck's scratchpads, window rule and three keys, from
     deploy/umbriel/puck.toml), followed by PhaseShift's own key set: a copy
     of every key of yours that is not window or workspace management, which Puck
     switches to while PhaseShift shows (see phaseshift_keys below);
  3. edits config.toml in three places, each marked "# Puck:":
     - adds "puck.toml" to the [include.optional] files list,
     - adds your scratchpad by name, [[scratchpad]] name = "ordinary", before [keybinds],
     - makes every key of yours for the unnamed scratchpad (for example
       scratchpad-toggle) name "ordinary". These stay in config.toml because the main file wins over
       its includes;
  4. checks the result with `umbriel config validate` before writing anything, and
     refuses if your file does not look as expected;
  5. tells the running Umbriel to load config.toml (`umbriel config-replace`), which
     also ends a config-replace trial. Skipped with --no-reload or outside Umbriel.

`undo` restores the backup if config.toml has not been changed since; if it has (by
you, Noctalia or anything else), it removes only Puck's marked changes and keeps the
rest. It deletes puck.toml if Puck's file is unchanged, then reloads Umbriel. Stop
Puck first (Ctrl+C in its terminal): undo refuses while Puck's service is running.

`update` replaces only puck.toml, and only if it is still exactly what Puck installed
(any edit of yours is never overwritten); config.toml is not touched. It validates
first, records the new file for `undo`, and reloads Umbriel like `apply`.

Exit status: 0 done; 1 refused, nothing changed; 2 files written but the running
Umbriel did not load them (it keeps its previous configuration).

A record of what was installed is kept in $XDG_STATE_HOME/puck/umbriel-install.json.
--config-dir and --state-dir point elsewhere (used on copies); Umbriel is told to
reload only when the folder is the one it loads from (never for a copy elsewhere).
"""
import argparse
import difflib
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess as sp
import sys
import tempfile
import time
import tomllib

HERE = Path(__file__).resolve().parent
TEMPLATE = HERE / 'puck.toml'
UMBRIEL = '/usr/bin/umbriel'
BACKUP_NAME = 'config.toml.before-puck'
MARK = '# Puck:'

# Umbriel's scratchpad actions. A key of yours bound to one of them without a name gets
# the name "ordinary" (Umbriel ignores unnamed scratchpad keys once named scratchpads
# exist); whatever key it is, in the long or the short form.
SCRATCHPAD_ACTIONS = ('scratchpad-toggle', 'window-toggle-scratchpad', 'window-move-to-scratchpad',
                      'window-restore-from-scratchpad', 'scratchpad-focus-next')


def installed_lib():
    """Where Puck's programs are: this folder's lib when this tool is the installed copy
    (<lib>/deploy/umbriel), otherwise where scripts/install.py puts them."""
    lib = HERE.parents[1]
    if (lib / 'bin' / 'puckctl').exists():
        return lib
    return Path(os.environ.get('PUCK_LIB_DIR') or Path.home() / '.local/lib/puck')
ORDINARY_BLOCK = (
    f'{MARK} your scratchpad, by name. Umbriel drops its unnamed scratchpad as soon as\n'
    f'{MARK} Puck\'s named ones exist, so it is "ordinary", with the same settings.\n'
    '[[scratchpad]]\n'
    'name = "ordinary"\n'
    '\n'
)
INCLUDE_COMMENT = f'  {MARK} puck.toml added'
KEY_COMMENT = f'  {MARK} was "{{}}"'


class Refused(Exception):
    """The file does not look as expected; nothing was written."""


# --- Puck's own keys ---------------------------------------------------------------
# The user can change them in Puck Settings (Keys tab). The choice is kept in Puck's
# own file, $XDG_CONFIG_HOME/puck/keys.json ({"version": 1, "summon": "Alt+P", ...}; a
# missing key means Puck's own), and written into puck.toml in place of the template's.
# `phaseshift` keys work only while PhaseShift shows.
ROLES = {
    'summon': {'default': 'Alt+E', 'phaseshift_only': False},
    'park': {'default': 'Alt+Shift+E', 'phaseshift_only': False},
    'recover': {'default': 'Mod+Ctrl+E', 'phaseshift_only': False},
    'settings': {'default': 'Ctrl+Comma', 'phaseshift_only': True},
}
MODIFIERS = {'alt': 'Alt', 'shift': 'Shift', 'ctrl': 'Ctrl', 'control': 'Ctrl', 'super': 'Super',
             'logo': 'Super', 'win': 'Super', 'meta': 'Super', 'mod': 'Mod'}


def keys_path(env=os.environ):
    return Path(env.get('XDG_CONFIG_HOME') or Path.home() / '.config') / 'puck' / 'keys.json'


def chosen_keys(path):
    """Puck's keys: the defaults, with the user's choices from keys.json over them.
    A broken file is reported, never silently replaced."""
    keys = {role: r['default'] for role, r in ROLES.items()}
    if path.exists():
        try:
            data = json.loads(path.read_text())
        except ValueError as error:
            raise Refused(f'{path} is not valid JSON ({error}); fix or remove it')
        for role in ROLES:
            if isinstance(data.get(role), str) and data[role].strip():
                keys[role] = data[role].strip()
    return keys


def normal_chord(chord):
    """A chord in one spelling, so Alt+Shift+E and shift+alt+e compare equal."""
    parts = [p.strip() for p in chord.split('+')]
    mods = sorted({MODIFIERS.get(p.lower(), p) for p in parts[:-1]})
    key = parts[-1]
    return '+'.join(mods + [key.upper() if len(key) == 1 else key.lower()])


def chord_problem(chord):
    """Why a chord cannot be one of Puck's keys, or None (Umbriel still checks the name)."""
    parts = [p.strip() for p in chord.split('+')]
    if not chord.strip() or any(not p for p in parts):
        return 'is empty or has an empty part'
    if '"' in chord or ',' in chord or chord.startswith('submap['):
        return 'is not a key combination'
    unknown = [p for p in parts[:-1] if p.lower() not in MODIFIERS]
    if unknown:
        return f'{unknown[0]} is not a modifier (Alt, Shift, Ctrl, Super or Mod)'
    if parts[-1].lower() in MODIFIERS:
        return 'needs a key besides the modifiers'
    key = parts[-1]
    if len(parts) == 1 and not (re.fullmatch(r'F\d{1,2}', key) or key.startswith('XF86')):
        return 'needs a modifier (Alt, Ctrl, Super...), or every press of that key would go to Puck'
    return None


def key_problems(config_dir, keys):
    """{role: why} for keys that cannot be used: malformed, twice among Puck's, or one
    of the user's own keys (theirs would win, or be lost over PhaseShift)."""
    problems = {}
    for role, chord in keys.items():
        why = chord_problem(chord)
        if why:
            problems[role] = f'{chord} {why}'
    seen = {}
    for role, chord in keys.items():
        if role in problems:
            continue
        n = normal_chord(chord)
        if n in seen:
            problems[role] = f'{chord} is already Puck\'s key to {LABELS[seen[n]]}'
        else:
            seen[n] = role
    mine = {normal_chord(c): (c, v) for c, v in your_keys(config_dir).items() if not c.startswith('submap[')}
    for role, chord in keys.items():
        if role in problems:
            continue
        hit = mine.get(normal_chord(chord))
        if hit is None:
            continue
        theirs, value = hit
        # The settings key only exists over PhaseShift, where only your kept keys are.
        if ROLES[role]['phaseshift_only'] and not kept_over_phaseshift(theirs, value):
            continue
        problems[role] = f'{chord} is already your key for "{action_of(value)}"'
    return problems


LABELS = {'summon': 'show or hide PhaseShift', 'park': 'park the focused window',
          'recover': 'bring every parked window back', 'settings': 'open Puck Settings'}


def with_keys(template, keys):
    """The template with Puck's default keys replaced by `keys`."""
    for role, r in ROLES.items():
        old = ('submap[phaseshift],' if r['phaseshift_only'] else '') + r['default']
        new = ('submap[phaseshift],' if r['phaseshift_only'] else '') + keys[role]
        pattern = re.compile(r'^"' + re.escape(old) + r'"(\s*=)', re.M)
        if len(pattern.findall(template)) != 1:
            raise Refused(f'the template does not bind {old} exactly once')
        template = pattern.sub(lambda m: json.dumps(new) + m.group(1), template)
    return template


# --- PhaseShift's own key set ---------------------------------------------------
# While PhaseShift shows, Puck switches Umbriel to the submap "phaseshift" (keys.rs in
# crates/puck-umbriel). A submap replaces every other key, so it holds a copy of each
# of your keys that has nothing to do with windows or workspaces (apps, volume, media,
# brightness, screenshots, lock...), plus Puck's own keys. Its Alt+E also leaves the
# submap, so the keyboard can never be stuck in it. Generated from your config.toml
# and the files it includes; `update` regenerates it.
SUBMAP = 'phaseshift'
# Umbriel's window and workspace management: off while PhaseShift shows.
WINDOW_FAMILIES = ('window-', 'column-', 'workspace-', 'output-', 'layout-', 'scratchpad-', 'overview-')


def your_keys(config_dir):
    """Your keys as Umbriel loads them: config.toml over the files it includes
    (Puck's own puck.toml left out)."""
    main = tomllib.loads((config_dir / 'config.toml').read_text())
    include = main.get('include') or {}
    names = list(include.get('files') or []) + list((include.get('optional') or {}).get('files') or [])
    keys = {}
    for name in names:
        path = config_dir / name
        if name != 'puck.toml' and path.exists():
            keys.update(tomllib.loads(path.read_text()).get('keybinds') or {})
    keys.update(main.get('keybinds') or {})
    return keys


def action_of(value):
    return value if isinstance(value, str) else (value.get('action') or value.get('release') or '')


def kept_over_phaseshift(chord, value):
    """True for a key that has nothing to do with window or workspace management."""
    if chord.startswith('submap['):
        return False            # a key of another submap
    if isinstance(value, dict) and 'submap' in value:
        return False            # switches to another submap afterwards
    word = action_of(value).split(' ', 1)[0]
    return bool(word) and word != 'submap' and not word.startswith(WINDOW_FAMILIES)


def toml_value(value):
    if isinstance(value, bool):
        return 'true' if value else 'false'
    if isinstance(value, (int, float)):
        return repr(value)
    if isinstance(value, str):
        return json.dumps(value, ensure_ascii=False)
    if isinstance(value, dict):
        return '{ ' + ', '.join(f'{k} = {toml_value(v)}' for k, v in value.items()) + ' }'
    raise Refused(f'a key setting Puck cannot copy: {value!r}')


def phaseshift_keys(config_dir, template):
    """The text that follows the template in puck.toml: PhaseShift's key set."""
    puck = tomllib.loads(template).get('keybinds') or {}
    mine = your_keys(config_dir)
    lines = [
        '',
        f'# PhaseShift\'s own keys, generated by puck-config.py from your config.toml:',
        '# while PhaseShift shows, Puck switches to them, so window and workspace keys (Alt+R',
        '# and the rest) do nothing there. After changing your keys, run',
        f'#   python3 {installed_lib()}/deploy/umbriel/puck-config.py update',
    ]
    for chord, value in puck.items():
        if chord.startswith(f'submap[{SUBMAP}],'):
            continue                # a PhaseShift-only key of Puck's: already in the template
        if action_of(value) == 'scratchpad-toggle puck':   # dismiss PhaseShift (Alt+E or the
            # user's choice), and leave the submap in any case
            value = dict(value) if isinstance(value, dict) else {'action': value}
            value['submap'] = 'reset'
        lines.append(f'"submap[{SUBMAP}],{chord}" = {toml_value(value)}')
    skipped = 0
    for chord, value in mine.items():
        if chord in puck:
            continue
        if kept_over_phaseshift(chord, value):
            lines.append(f'"submap[{SUBMAP}],{chord}" = {toml_value(value)}')
        else:
            skipped += 1
    lines.append(f'# ({skipped} window and workspace keys of yours are left out.)')
    return '\n'.join(lines) + '\n'


def puck_toml(config_dir, keys=None):
    """The whole puck.toml for this config folder: the template with Puck's keys (the
    user's choice), then the key set."""
    template = with_keys(TEMPLATE.read_text().replace('@PUCK_LIB@', str(installed_lib())),
                         keys or chosen_keys(keys_path()))
    return template + phaseshift_keys(config_dir, template)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def section_span(lines, header):
    """(start, end) line indexes of a [header] table's body, or None."""
    start = next((i for i, l in enumerate(lines) if l.strip() == f'[{header}]'), None)
    if start is None:
        return None
    end = next((i for i in range(start + 1, len(lines)) if lines[i].lstrip().startswith('[')), len(lines))
    return start + 1, end


def install_text(text):
    """config.toml with Puck's three changes, or Refused."""
    data = tomllib.loads(text)
    if MARK in text or 'puck.toml' in text:
        raise Refused('config.toml already contains Puck\'s changes (or mentions puck.toml)')
    if any(p.get('name') in ('ordinary', 'puck', 'puck-parked') for p in data.get('scratchpad', [])):
        raise Refused('config.toml already defines a scratchpad named ordinary, puck or puck-parked')
    binds = data.get('keybinds', {})
    for key in [k for role, k in chosen_keys(keys_path()).items() if not ROLES[role]['phaseshift_only']]:
        if key in binds:
            raise Refused(f'{key} is already bound in config.toml ({binds[key]}); it would win over Puck\'s key')
    lines = text.splitlines(keepends=True)

    # 1. "puck.toml" at the end of the optional include list (a single-line list).
    span = section_span(lines, 'include.optional')
    if span is None:
        raise Refused('config.toml has no [include.optional] table')
    files = [i for i in range(*span) if re.match(r'\s*files\s*=', lines[i])]
    m = files and re.fullmatch(r'(\s*files\s*=\s*\[)(.*?)(\]\s*)', lines[files[0]].rstrip('\n'))
    if not m:
        raise Refused('the [include.optional] files list is not a one-line list')
    inner = m.group(2).strip()
    lines[files[0]] = (m.group(1) + (inner + ', ' if inner else '') + '"puck.toml"' + m.group(3).rstrip()
                       + INCLUDE_COMMENT + '\n')

    # 2. Your scratchpad keys name "ordinary": `"Key" = "action"` or `"Key" = { action =
    # "action", ... }`, for each scratchpad action without a name (none is fine).
    actions = '|'.join(map(re.escape, SCRATCHPAD_ACTIONS))
    pattern = re.compile(r'(\s*"[^"]+"\s*=\s*(?:\{\s*action\s*=\s*)?")(' + actions + r')("[^\n]*)$')
    for i, line in enumerate(lines):
        m = pattern.match(line.rstrip('\n'))
        if m and MARK not in line:
            lines[i] = m.group(1) + m.group(2) + ' ordinary' + m.group(3) + KEY_COMMENT.format(m.group(2)) + '\n'

    # 3. Your scratchpad by name, just before [keybinds].
    keybinds = [i for i, l in enumerate(lines) if l.strip() == '[keybinds]']
    if len(keybinds) != 1:
        raise Refused('expected exactly one [keybinds] table')
    at = keybinds[0]
    while at > 0 and lines[at - 1].startswith('#'):   # keep [keybinds]' own comment with it
        at -= 1
    lines.insert(at, ORDINARY_BLOCK)
    return ''.join(lines)


def uninstall_text(text):
    """config.toml with Puck's marked changes taken out, or Refused."""
    lines = text.splitlines(keepends=True)
    out, i = [], 0
    while i < len(lines):
        line = lines[i]
        if line.startswith(MARK):
            # The ordinary block: two comment lines, the table, its name, a blank line.
            block = ''.join(lines[i:i + 5])
            if block != ORDINARY_BLOCK:
                raise Refused('the "ordinary" scratchpad block marked by Puck was edited; remove it by hand')
            i += 5
            continue
        if INCLUDE_COMMENT in line:
            line = line.replace(INCLUDE_COMMENT, '')
            line = re.sub(r',\s*"puck\.toml"', '', line)
            line = re.sub(r'"puck\.toml"\s*,?\s*', '', line)
        elif MARK in line:
            m = re.search(r'  # Puck: was "([^"]+)"$', line.rstrip('\n'))
            if not m:
                raise Refused(f'a line marked by Puck was edited: {line.strip()}')
            action = m.group(1)
            line = line[:m.start()].replace(f'"{action} ordinary"', f'"{action}"') + '\n'
        out.append(line)
        i += 1
    result = ''.join(out)
    if MARK in result or 'puck.toml' in result:
        raise Refused('some Puck changes could not be taken out automatically')
    return result


def validate(config_dir, new_config, puck_toml):
    """Run `umbriel config validate` on a temporary copy of the folder with the new files."""
    with tempfile.TemporaryDirectory(prefix='puck-config-') as tmp:
        tmp = Path(tmp)
        for f in config_dir.glob('*.toml'):
            shutil.copy2(f, tmp / f.name)
        (tmp / 'config.toml').write_text(new_config)
        if puck_toml is not None:
            (tmp / 'puck.toml').write_text(puck_toml)
        else:
            (tmp / 'puck.toml').unlink(missing_ok=True)
        p = sp.run([UMBRIEL, 'config', 'validate', '-c', str(tmp / 'config.toml'), '--json'],
                   capture_output=True, text=True)
        try:
            diagnostics = json.loads(p.stdout)['diagnostics']
        except (ValueError, KeyError):
            diagnostics = [p.stdout + p.stderr]
        if p.returncode != 0 or diagnostics:
            raise Refused('umbriel config validate reported: ' + json.dumps(diagnostics))


def write(path, text):
    """Replace a file's contents in place (keeps the same file, so watchers keep it)."""
    with open(path, 'r+' if path.exists() else 'w') as f:
        f.seek(0)
        f.write(text)
        f.truncate()


def umbriel_running(env):
    return bool(env.get('UMBRIEL_SOCKET') or env.get('WAYLAND_DISPLAY')) and sp.run(
        [UMBRIEL, 'config', 'get', 'scratchpad'], capture_output=True, env=env, timeout=10).returncode == 0


def reload(config, env):
    p = sp.run([UMBRIEL, 'config-replace', str(config)], capture_output=True, text=True, env=env, timeout=15)
    time.sleep(1)
    if p.returncode != 0:
        print('Umbriel did not load it: ' + (p.stdout + p.stderr).strip())
        return False
    pads = sp.run([UMBRIEL, 'config', 'get', 'scratchpad'], capture_output=True, text=True, env=env).stdout.strip()
    print(f'Umbriel now uses {config}; its scratchpads: {pads or "(the unnamed one)"}')
    return True


def puck_running(env):
    runtime = env.get('XDG_RUNTIME_DIR')
    path = Path(env.get('PUCK_SOCKET') or (Path(runtime) / 'puck/puck.sock' if runtime else ''))
    if not runtime or not path.exists():
        return False
    s = socket.socket(socket.AF_UNIX)
    try:
        s.connect(str(path))
        return True
    except OSError:
        return False
    finally:
        s.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('action', choices=['status', 'preview', 'apply', 'undo', 'update', 'keys', 'set-keys'])
    parser.add_argument('keys_json', nargs='?', help='set-keys: the keys, as JSON')
    parser.add_argument('--keys-file', type=Path, help='keys.json elsewhere (used on copies)')
    parser.add_argument('--dry-run', action='store_true', help='update: show the change, write nothing')
    parser.add_argument('--config-dir', type=Path)
    parser.add_argument('--state-dir', type=Path)
    parser.add_argument('--no-reload', action='store_true', help='do not tell the running Umbriel')
    args = parser.parse_args()
    env = dict(os.environ)
    home = Path.home()
    default_dir = Path(env.get('XDG_CONFIG_HOME') or home / '.config') / 'umbriel'
    config_dir = (args.config_dir or default_dir).expanduser()
    # Only the folder this session's Umbriel loads from may be handed to it; a copy
    # elsewhere is never loaded into the running compositor.
    may_reload = not args.no_reload and config_dir.resolve() == default_dir.resolve()
    state_dir = (args.state_dir or Path(env.get('XDG_STATE_HOME') or home / '.local/state') / 'puck').expanduser()
    config, backup, puck = config_dir / 'config.toml', config_dir / BACKUP_NAME, config_dir / 'puck.toml'
    record_path = state_dir / 'umbriel-install.json'
    record = json.loads(record_path.read_text()) if record_path.exists() else None
    keys_file = (args.keys_file or keys_path(env)).expanduser()

    try:
        if args.action == 'status':
            print(f'Config folder: {config_dir}')
            print(f'Installed by Puck: {"yes, " + record["time"] if record else "no"}')
            if record:
                now = sha(config.read_bytes())
                print('config.toml: ' + ('as Puck left it' if now == record['config_after']
                                         else 'changed since Puck installed (undo keeps those changes)'))
            print(f'Backup {backup.name}: {"present" if backup.exists() else "absent"}')
            print(f'puck.toml: {"present" if puck.exists() else "absent"}')
            text = config.read_text()
            print(f'config.toml includes puck.toml: {"yes" if "puck.toml" in text else "no"}')
            if umbriel_running(env):
                pads = sp.run([UMBRIEL, 'config', 'get', 'scratchpad'], capture_output=True, text=True,
                              env=env).stdout.strip()
                print(f'Running Umbriel scratchpads: {pads}')
            print(f'Puck running: {"yes" if puck_running(env) else "no"}')
            return 0

        if args.action in ('preview', 'apply'):
            if record or backup.exists():
                raise Refused(f'already installed or a backup exists ({backup}); run undo first')
            before = config.read_bytes()
            new = install_text(before.decode())
            template = puck_toml(config_dir, chosen_keys(keys_file))
            validate(config_dir, new, template)
            if args.action == 'preview':
                print(f'--- Changes to {config} ---')
                sys.stdout.writelines(difflib.unified_diff(
                    before.decode().splitlines(keepends=True), new.splitlines(keepends=True),
                    'config.toml (now)', 'config.toml (with Puck)', n=1))
                print(f'\n--- New file {puck} ---')
                print(template)
                print('Checked with umbriel config validate: no problems. Nothing was written.')
                return 0
            if puck.exists() and puck.read_text() != template:
                raise Refused(f'{puck} already exists with other contents; move it away first')
            shutil.copy2(config, backup)
            if backup.read_bytes() != before:
                raise Refused('the backup copy does not match config.toml; nothing else was changed')
            puck.write_text(template)
            write(config, new)
            state_dir.mkdir(parents=True, exist_ok=True)
            record = {'time': time.strftime('%Y-%m-%d %H:%M:%S'), 'config_dir': str(config_dir),
                      'config_before': sha(before), 'config_after': sha(config.read_bytes()),
                      'puck_toml': sha(puck.read_bytes()), 'backup': str(backup)}
            record_path.write_text(json.dumps(record, indent=2) + '\n')
            print(f'Backed up config.toml to {backup}')
            print(f'Wrote {puck} and changed config.toml (lines marked "{MARK}")')
            undo_hint = 'python3 ' + str(Path(__file__).resolve()) + ' undo'
            if may_reload and umbriel_running(env) and not reload(config, env):
                print('The files are written, but the running Umbriel did not switch to them '
                      '(it keeps its previous configuration; the next login would use the new '
                      f'files). Undo: {undo_hint}', file=sys.stderr)
                return 2
            print(f'Undo at any time: {undo_hint}')
            return 0

        if args.action == 'keys':
            # Always answers with JSON (Puck Settings reads it), even without an Umbriel
            # config here or with a broken keys.json: the reason goes in `problem`.
            problem = None
            try:
                keys = chosen_keys(keys_file)
            except Refused as error:
                keys, problem = {role: r['default'] for role, r in ROLES.items()}, str(error)
            try:
                mine = your_keys(config_dir)
            except (OSError, ValueError) as error:
                mine, problem = {}, problem or f'your Umbriel config could not be read ({error})'
            print(json.dumps({
                'keys': keys,
                'defaults': {role: r['default'] for role, r in ROLES.items()},
                'labels': LABELS,
                'phaseshift_only': [role for role, r in ROLES.items() if r['phaseshift_only']],
                'file': str(keys_file),
                'installed': bool(record),
                'editable': bool(record) and puck.exists() and sha(puck.read_bytes()) == record['puck_toml'],
                'yours': {chord: action_of(value) for chord, value in mine.items() if not chord.startswith('submap[')},
                'problem': problem,
            }))
            return 0

        if args.action == 'set-keys':
            def answer(ok, **more):
                print(json.dumps(dict(ok=ok, **more)))
                return 0 if ok else 1
            try:
                wanted = json.loads(args.keys_json or '')
            except ValueError:
                return answer(False, problem='the keys are not JSON')
            if not isinstance(wanted, dict) or any(r not in ROLES or not isinstance(v, (str, type(None)))
                                                   for r, v in wanted.items()):
                return answer(False, problem='unknown key names: ' + ', '.join(sorted(set(wanted) - set(ROLES))))
            keys = chosen_keys(keys_file)
            for role, chord in wanted.items():
                keys[role] = (chord or ROLES[role]['default']).strip()
            problems = key_problems(config_dir, keys)
            if problems:
                return answer(False, problems=problems)
            if not record:
                return answer(False, problem='Puck\'s Umbriel setup is not installed, so there is no puck.toml '
                              'to change (deploy/umbriel/puck-config.py apply)')
            if not puck.exists() or sha(puck.read_bytes()) != record['puck_toml']:
                return answer(False, problem=f'{puck} was changed by hand after Puck installed it, so Puck '
                              'does not overwrite it; change the keys there, or put it back and try again')
            template = puck_toml(config_dir, keys)
            try:
                validate(config_dir, config.read_text(), template)
            except Refused as error:
                return answer(False, problem=f'Umbriel does not accept these keys: {error}')
            keys_file.parent.mkdir(parents=True, exist_ok=True)
            choice = {'version': 1}
            choice.update({role: chord for role, chord in keys.items() if chord != ROLES[role]['default']})
            tmp_keys = keys_file.with_name(keys_file.name + '.new')
            tmp_keys.write_text(json.dumps(choice, indent=2) + '\n')
            os.replace(tmp_keys, keys_file)
            if puck.read_text() != template:
                write(puck, template)
                record['puck_toml'] = sha(puck.read_bytes())
                record['updated'] = time.strftime('%Y-%m-%d %H:%M:%S')
                record_path.write_text(json.dumps(record, indent=2) + '\n')
            loaded = None
            if may_reload and umbriel_running(env):
                with open(os.devnull, 'w') as quiet:
                    saved, sys.stdout = sys.stdout, quiet
                    try:
                        loaded = reload(config, env)
                    finally:
                        sys.stdout = saved
            return answer(True, keys=keys, reloaded=loaded)

        if args.action == 'update':
            if not record:
                raise Refused(f'Puck\'s Umbriel setup is not installed ({record_path}); use apply')
            if not puck.exists() or sha(puck.read_bytes()) != record['puck_toml']:
                raise Refused(f'{puck} was changed after Puck installed it; update it by hand')
            current, template = puck.read_text(), puck_toml(config_dir, chosen_keys(keys_file))
            if current == template:
                print(f'{puck} is already up to date.')
                return 0
            validate(config_dir, config.read_text(), template)
            sys.stdout.writelines(difflib.unified_diff(
                current.splitlines(keepends=True), template.splitlines(keepends=True),
                'puck.toml (installed)', 'puck.toml (new)', n=1))
            if args.dry_run:
                print('Checked with umbriel config validate: no problems. Nothing was written.')
                return 0
            write(puck, template)
            record['puck_toml'] = sha(puck.read_bytes())
            record['updated'] = time.strftime('%Y-%m-%d %H:%M:%S')
            record_path.write_text(json.dumps(record, indent=2) + '\n')
            print(f'Updated {puck} (checked with umbriel config validate).')
            if may_reload and umbriel_running(env) and not reload(config, env):
                print('The file is written, but the running Umbriel did not switch to it '
                      '(the next login uses it).', file=sys.stderr)
                return 2
            return 0

        if args.action == 'undo':
            if not record:
                raise Refused(f'no record of an installation ({record_path}); nothing to undo')
            if puck_running(env):
                raise Refused('Puck is running; stop it first (Ctrl+C in its terminal), then undo')
            current = config.read_bytes()
            if sha(current) == record['config_after'] and backup.exists() \
                    and sha(backup.read_bytes()) == record['config_before']:
                restored, how = backup.read_text(), 'restored the backup (config.toml was as Puck left it)'
            else:
                restored = uninstall_text(current.decode())
                how = 'took out only Puck\'s marked changes (config.toml was changed since; those changes kept)'
            validate(config_dir, restored, None)
            write(config, restored)
            print(f'config.toml: {how}')
            if puck.exists() and sha(puck.read_bytes()) == record['puck_toml']:
                puck.unlink()
                print(f'Removed {puck}')
            elif puck.exists():
                print(f'Left {puck} in place: it was changed after installation (no longer included)')
            if backup.exists() and backup.read_bytes() == config.read_bytes():
                backup.unlink()
                print(f'Removed {backup.name} (identical to config.toml now)')
            elif backup.exists():
                print(f'Kept {backup} (your file as it was before Puck)')
            record_path.rename(record_path.with_name(f'umbriel-install.undone-{int(time.time())}.json'))
            if may_reload and umbriel_running(env) and not reload(config, env):
                print('Your files are restored, but the running Umbriel did not switch to them; '
                      'logging out and back in loads them.', file=sys.stderr)
                return 2
            return 0
    except Refused as error:
        print(f'Nothing was changed: {error}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())

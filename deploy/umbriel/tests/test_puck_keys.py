#!/usr/bin/python3
"""Puck's own keys in puck-config.py, on synthetic Umbriel config folders only.

  /usr/bin/python3 -m unittest deploy/umbriel/tests/test_puck_keys.py

Each test makes a throwaway config folder, state folder and keys.json, runs
`puck-config.py apply` there (with --no-reload: never the running Umbriel), then
`keys` and `set-keys`. Umbriel's own `umbriel config validate` checks every result.
"""
import json
import os
from pathlib import Path
import subprocess as sp
import sys
import tempfile
import tomllib
import unittest

TOOL = Path(__file__).resolve().parents[1] / 'puck-config.py'

CONFIG = '''[include.optional]
files = []

# Your keys.
[keybinds]
"Mod+Y" = { action = "scratchpad-toggle", repeat = false }
"Alt+Shift+Y" = { action = "window-toggle-scratchpad", repeat = false }
"Mod+Ctrl+Y" = { action = "window-restore-from-scratchpad", repeat = false }
"Mod+Alt+Y" = { action = "scratchpad-focus-next", repeat = false }
"Alt+P" = "spawn foot"
"Alt+R" = "window-close"
'''


class Keys(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='puck-keys-test-')
        base = Path(self.tmp.name)
        self.config_dir, self.state_dir = base / 'umbriel', base / 'state'
        self.keys_file = base / 'config' / 'puck' / 'keys.json'
        self.config_dir.mkdir()
        (self.config_dir / 'config.toml').write_text(CONFIG)
        # A private environment: nothing reaches the real desktop.
        self.env = {k: v for k, v in os.environ.items()
                    if k not in ('WAYLAND_DISPLAY', 'UMBRIEL_SOCKET', 'NIRI_SOCKET', 'DISPLAY')}
        self.env.update(XDG_CONFIG_HOME=str(base / 'config'), XDG_STATE_HOME=str(base / 'state-home'),
                        XDG_RUNTIME_DIR=str(base))
        p = self.run_tool('apply')
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)

    def tearDown(self):
        self.tmp.cleanup()

    def run_tool(self, *args):
        return sp.run([sys.executable, str(TOOL), *args, '--config-dir', str(self.config_dir),
                       '--state-dir', str(self.state_dir), '--keys-file', str(self.keys_file), '--no-reload'],
                      capture_output=True, text=True, env=self.env, timeout=60)

    def set_keys(self, keys):
        p = self.run_tool('set-keys', json.dumps(keys))
        return p.returncode, json.loads(p.stdout)

    def puck_keys(self):
        return tomllib.loads((self.config_dir / 'puck.toml').read_text())['keybinds']

    def test_reports_puck_keys_and_yours(self):
        p = self.run_tool('keys')
        self.assertEqual(p.returncode, 0, p.stderr)
        info = json.loads(p.stdout)
        self.assertEqual(info['keys'], {'summon': 'Alt+E', 'park': 'Alt+Shift+E', 'recover': 'Mod+Ctrl+E',
                                        'settings': 'Ctrl+Comma'})
        self.assertTrue(info['installed'] and info['editable'])
        self.assertEqual(info['yours']['Alt+P'], 'spawn foot')

    def test_a_new_summon_key_replaces_alt_e_everywhere(self):
        code, result = self.set_keys({'summon': 'Super+P'})
        self.assertEqual(code, 0, result)
        keys = self.puck_keys()
        self.assertEqual(keys['Super+P']['action'], 'scratchpad-toggle puck')
        self.assertNotIn('Alt+E', keys)
        # Over PhaseShift it is the way out of Puck's key set.
        self.assertEqual(keys['submap[phaseshift],Super+P'].get('submap'), 'reset')
        self.assertNotIn('submap[phaseshift],Alt+E', keys)
        self.assertEqual(json.loads(self.keys_file.read_text()), {'version': 1, 'summon': 'Super+P'})
        # `update` keeps the choice.
        self.assertEqual(self.run_tool('update').returncode, 0)
        self.assertIn('Super+P', self.puck_keys())
        # Back to Puck's own key: only the version is left in keys.json.
        code, result = self.set_keys({'summon': None})
        self.assertEqual(code, 0, result)
        self.assertIn('Alt+E', self.puck_keys())
        self.assertEqual(json.loads(self.keys_file.read_text()), {'version': 1})

    def test_refused_keys_change_nothing(self):
        before = (self.config_dir / 'puck.toml').read_text()
        cases = [
            ({'summon': 'Alt+P'}, 'summon', 'already your key'),          # one of yours
            ({'park': 'alt+p'}, 'park', 'already your key'),              # the same, spelt otherwise
            ({'recover': 'Shift+Alt+E'}, 'recover', "already Puck's key"),  # Alt+Shift+E reordered
            ({'park': 'Alt+E'}, 'park', "already Puck's key"),            # Puck's summon key
            ({'recover': 'P'}, 'recover', 'needs a modifier'),
            ({'recover': 'Hyper+P'}, 'recover', 'not a modifier'),
            ({'settings': 'Alt+P'}, 'settings', 'already your key'),      # kept over PhaseShift
        ]
        for keys, role, why in cases:
            code, result = self.set_keys(keys)
            self.assertEqual(code, 1, keys)
            self.assertIn(why, result['problems'][role], result)
        self.assertEqual((self.config_dir / 'puck.toml').read_text(), before)
        self.assertFalse(self.keys_file.exists())

    def test_settings_key_may_be_a_window_key_of_yours(self):
        # Window keys are switched off over PhaseShift, where the settings key works.
        code, result = self.set_keys({'settings': 'Alt+R'})
        self.assertEqual(code, 0, result)
        self.assertIn('submap[phaseshift],Alt+R', self.puck_keys())

    def test_a_name_umbriel_does_not_know_is_refused_by_umbriel(self):
        code, result = self.set_keys({'park': 'Alt+NoSuchKey'})
        self.assertEqual(code, 1, result)
        self.assertIn('Umbriel does not accept', result['problem'])

    def test_a_hand_edited_puck_toml_is_never_overwritten(self):
        puck = self.config_dir / 'puck.toml'
        puck.write_text(puck.read_text() + '\n# mine\n')
        code, result = self.set_keys({'summon': 'Super+P'})
        self.assertEqual(code, 1)
        self.assertIn('changed by hand', result['problem'])
        self.assertTrue(puck.read_text().endswith('# mine\n'))


DEFAULT_CONFIG = Path('/usr/share/umbriel/config.toml')


class OtherConfigs(unittest.TestCase):
    """Configs that are not laid out like the one Puck was first set up on: Umbriel's own
    default config, and scratchpad keys written in the short form."""
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='puck-config-test-')
        base = Path(self.tmp.name)
        self.config_dir, self.state_dir = base / 'umbriel', base / 'state'
        self.keys_file = base / 'config' / 'puck' / 'keys.json'
        self.config_dir.mkdir()
        self.env = {k: v for k, v in os.environ.items()
                    if k not in ('WAYLAND_DISPLAY', 'UMBRIEL_SOCKET', 'NIRI_SOCKET', 'DISPLAY')}
        self.env.update(XDG_CONFIG_HOME=str(base / 'config'), XDG_STATE_HOME=str(base / 'state-home'),
                        XDG_RUNTIME_DIR=str(base), PUCK_LIB_DIR='/opt/example/puck')

    def tearDown(self):
        self.tmp.cleanup()

    def run_tool(self, *args):
        return sp.run([sys.executable, str(TOOL), *args, '--config-dir', str(self.config_dir),
                       '--state-dir', str(self.state_dir), '--keys-file', str(self.keys_file), '--no-reload'],
                      capture_output=True, text=True, env=self.env, timeout=60)

    def apply_and_undo(self, original):
        (self.config_dir / 'config.toml').write_text(original)
        p = self.run_tool('apply')
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        config = (self.config_dir / 'config.toml').read_text()
        puck = (self.config_dir / 'puck.toml').read_text()
        self.assertNotIn('@PUCK_LIB@', puck)
        self.assertIn('/opt/example/puck/bin/puckctl', puck)
        # Every key for the unnamed scratchpad now names "ordinary"; none is left unnamed.
        binds = tomllib.loads(config).get('keybinds', {})
        for chord, value in binds.items():
            action = value['action'] if isinstance(value, dict) else value
            if action.split()[0] in ('scratchpad-toggle', 'window-toggle-scratchpad', 'window-move-to-scratchpad',
                                     'window-restore-from-scratchpad', 'scratchpad-focus-next'):
                self.assertEqual(action.split()[1:], ['ordinary'], (chord, action))
        p = self.run_tool('undo')
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertEqual((self.config_dir / 'config.toml').read_text(), original)
        self.assertFalse((self.config_dir / 'puck.toml').exists())
        return binds

    @unittest.skipUnless(DEFAULT_CONFIG.exists(), 'Umbriel default config not installed')
    def test_umbriel_default_config(self):
        self.apply_and_undo(DEFAULT_CONFIG.read_text())

    def test_short_form_scratchpad_keys(self):
        binds = self.apply_and_undo(CONFIG.replace('{ action = "scratchpad-toggle", repeat = false }',
                                                   '"scratchpad-toggle"'))
        self.assertEqual(binds['Mod+Y'], 'scratchpad-toggle ordinary')


if __name__ == '__main__':
    unittest.main()

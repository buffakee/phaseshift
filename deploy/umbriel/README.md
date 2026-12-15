# Setting Puck up on Umbriel

Puck needs a few things in your Umbriel configuration: two named scratchpads, some
window rules and its keys. `puck-config.py` adds them in one step, with a backup, and
removes them again in one step.

| File | What it is |
|---|---|
| `puck.toml` | Puck's part of the setup, installed as `~/.config/umbriel/puck.toml` |
| `puck-config.py` | Shows, installs, updates and removes that setup |
| `tests/test_puck_keys.py` | Tests for `puck-config.py`, on made-up config folders |
| `effects/puck-crt/` | The CRT tube Puck draws over its docked terminal in the Workshop theme: a window effect (`effect.toml`, `shader.glsl`), included from `puck.toml` |

## Before you start

Install Puck first (`python3 scripts/install.py` from the project root). The keys in
`puck.toml` run the installed programs in `~/.local/lib/puck`.

## See the change first

```bash
python3 deploy/umbriel/puck-config.py preview
```

This shows exactly what would change, and checks it with `umbriel config validate`. It
changes nothing.

## Install

```bash
python3 deploy/umbriel/puck-config.py apply
```

It:

1. copies your `config.toml` to `config.toml.before-puck` (and refuses if that backup
   already exists);
2. writes `puck.toml`:
   - two scratchpads: `puck` (PhaseShift) and `puck-parked` (parked windows);
   - window rules for PhaseShift, the mini browser and Puck Settings;
   - Puck's keys;
   - PhaseShift's own key mode (below);
3. edits `config.toml` in three places, each marked `# Puck:`:
   - adds `puck.toml` to the `[include.optional]` files;
   - names your existing scratchpad `ordinary` (see below);
   - points your scratchpad keys at `ordinary`;
4. reloads Umbriel. If Umbriel won't load the new files, `apply` says so and exits
   with status 2; your desktop keeps its previous setup.

`puck.toml` is an *optional* include: if it's ever deleted, Umbriel carries on
without Puck.

### Why your scratchpad gets a name

Umbriel stops using its unnamed scratchpad as soon as any named one exists. So
`apply` gives yours the name `ordinary`, with the same settings, and points your
scratchpad keys at it. Your keys keep doing what they did.

**One visible effect:** when you apply or undo, windows sitting in your scratchpad come
back onto their workspaces, still open. Put them back afterwards, or start with your
scratchpad empty.

## Keys

| Key | Does |
|---|---|
| **Alt+E** | Show or hide PhaseShift |
| **Alt+Shift+E** | Park the focused window. Does nothing while PhaseShift has focus |
| **Mod+Ctrl+E** | Bring every parked window back, onto a new workspace. Works even if Puck is not running |
| **Ctrl+Comma** | Open Puck Settings (only while PhaseShift shows) |

`apply` and Puck Settings refuse keys you already use. Change them in Puck Settings →
Keys, or from a terminal:

```bash
python3 deploy/umbriel/puck-config.py keys
python3 deploy/umbriel/puck-config.py set-keys '{"summon": "Alt+P"}'
```

Your choice is kept in `~/.config/puck/keys.json`.

### PhaseShift's key mode

While PhaseShift shows, Umbriel switches to a key mode called `phaseshift`. Only your
keys that aren't window or workspace management work there (launching apps, volume,
media, brightness, screenshots, locking), plus Puck's keys, so a window key can't
move windows under PhaseShift. `puck-config.py` builds this mode from your
`config.toml`. **After changing your own keys, run:**

```bash
python3 deploy/umbriel/puck-config.py update
```

Puck's launcher warns when the key mode is missing or out of date. The show/hide key
always leaves it, even if Puck has stopped.

## Check what is installed

```bash
python3 deploy/umbriel/puck-config.py status
```

## Undo

Stop Puck first (`systemctl --user stop puck`, or `python3 scripts/install.py
uninstall`), then:

```bash
python3 deploy/umbriel/puck-config.py undo
```

If `config.toml` hasn't changed since `apply`, the backup is restored. If it has (by
you, Noctalia or anything else), only Puck's marked changes are removed and the rest
is kept. `puck.toml` is deleted if you haven't edited it. Umbriel reloads, and parked
windows come back to their workspaces, still open.

## If Puck won't bring windows back

1. Press **Mod+Ctrl+E**. It works without the service.
2. Run `~/.local/lib/puck/bin/puckctl recover-all`. It reports each window, and why
   any failed.
3. Last resort, with no Puck code at all: delete the `[[scratchpad]] name =
   "puck-parked"` entry from `~/.config/umbriel/puck.toml` and save. Umbriel returns
   that scratchpad's windows to their workspaces, still open.

## Testing changes to the setup tool

```bash
python3 deploy/umbriel/tests/test_puck_keys.py
```

It works on made-up config folders only. Use `--config-dir` and `--state-dir` to point
`puck-config.py` at copies when experimenting; Umbriel is told to reload only when the
folder is the one it actually loads.

# Contributing to Puck

Thanks for your interest. Puck is a small project run by one person, so please be
patient with replies.

## Reporting problems

Open an issue with:

- what you did, what you expected and what happened;
- your distribution, Umbriel version (`umbriel --version`), Noctalia version and
  Quickshell version;
- the end of `~/.local/state/puck/live.log` and `journalctl --user -u puck -n 50`.

**Check logs and screenshots for private information before posting.** Puck shows
your notes, clipboard, notifications and window titles.

## Changing code

1. Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and, for anything that touches
   how the interface talks to the service, [docs/PROTOCOL.md](docs/PROTOCOL.md).
2. Build and run the tests in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md). Add or
   update tests for the behaviour you change.
3. Keep compositor-specific code in `crates/puck-umbriel` (or a new adapter crate),
   not in shared code.
4. Run `cargo fmt --all` and `cargo clippy --workspace --all-targets --locked -- -D warnings`.
5. Open a pull request that explains what changed, why, and how you tested it,
   including which checks you could not run.

If you used an AI coding tool, say so in the pull request. That's fine here. You're
still responsible for understanding and testing the change. AI agents should read
[AGENTS.md](AGENTS.md).

## Licence

By contributing you agree that your contribution is licensed under the project's
licence, GPL-3.0-only. Changes to files in `crates/puck-visuals` that came from
Cybercenter stay under their own licence, MPL-2.0.

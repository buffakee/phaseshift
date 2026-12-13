# How Puck was made: use of AI

This file explains how much of Puck was written by AI and how it was checked, so you
can decide how far to trust it.

## Who did what

- **The owner** (a single person, not a programmer) came up with Puck and decided
  what each part should do, how it should look and what to prioritise. They tested
  every change on their own desktop and reported problems.
- **Claude**, Anthropic's AI model, running in the Claude Code coding tool, did the
  technical work. It chose the architecture and languages (Rust for the service,
  QML on Quickshell for the interface, Python for tooling and tests) and wrote
  nearly all of the code, tests, scripts and documentation in this repository.
  That includes this file and the README.
- No experienced human developer has reviewed the code line by line.

The owner made the decisions; the AI did the implementation. Read the code with that
in mind.

## How it was checked

AI-written code can look right and still be wrong. These are the safeguards used:

- **Automated tests at three levels:**
  - Rust unit and integration tests (`cargo test`);
  - offscreen Qt tests for each interface component (`ui/tests/tst_*.qml`);
  - end-to-end checks that start a real, private, invisible (headless) Umbriel session
    with made-up windows and data, and run the real service and interface inside it.
    They press real keys and read real pixels where needed.

  Commands are in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).
- **Tests never touch a real desktop.** Each end-to-end check uses its own temporary
  home folder, its own D-Bus session and its own compositor socket.
- **Platform claims were tested.** Features that depend on what Umbriel can do, such
  as parking, capturing previews of hidden windows, docking windows into tiles and
  dragging files out, were built only after small experiments on Umbriel showed they
  worked.
- **Daily use** on the owner's machine (Fedora 45, Umbriel 1.0, Noctalia).

## What the tests don't cover

- Other machines, distributions, GPUs, screen layouts or Umbriel configurations.
- A security review. The code is written to be careful: the service socket is
  private to your user, the clipboard history is encrypted, and the mini browser
  runs in its own profile with no network debugging port. But nobody independent
  has audited it.
- Long-term behaviour across Umbriel and Noctalia updates.

## Repository history

Development happened in a private repository whose history contains personal notes
and working conversations. This public repository starts from a single clean commit
of the same code. Before publishing, comments that pointed to private planning notes were
reworded. A few things were also changed so the code works outside the owner's
machine: install paths are no longer fixed to one home folder, and the helpers the
tests need were moved into `tests/support/`.

## Contributions

Human and AI-assisted contributions are both welcome. If you use an AI tool, say so
in your pull request, and make sure you understand and have tested what you submit.
[AGENTS.md](AGENTS.md) gives AI coding agents the project's rules.

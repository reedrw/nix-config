# Privileges

You run as user `reed` (in `wheel`). Do not use `sudo` or `run0` — avoid
running things as root if at all possible.

## Inspection that works without root

Run these directly as `reed`:

- `journalctl` — wheel grants read access to all journal logs.
- Read-only `systemctl` verbs: `status`, `show`, `cat`, `list-units`,
  `list-unit-files`, `list-timers`, `list-sockets`, `list-jobs`,
  `list-dependencies`, `is-active`, `is-enabled`, `is-failed`,
  `is-system-running`, `show-environment`.

If a task seems to need root, look for a non-root approach instead; if there
is none, say so rather than escalating.

## Comments

Avoid overly-wordy comments. Code should explain itself: if a comment only
restates what the code does, delete it or extract a well-named function
instead. Keep only comments that explain non-obvious code — intent,
constraints, or consequences the code cannot carry. Never treat comments as a
work log: no narration of the change, no "fixed X by doing
Y" history, no bylines. That belongs in the commit message.

## Commits

Before proposing a commit message, check the repo's conventions for commit
messages — a commit skill, CONTRIBUTING, or recent `git log` — and follow them.
Do not invent a format from scratch.

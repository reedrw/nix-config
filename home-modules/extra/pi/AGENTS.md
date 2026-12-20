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

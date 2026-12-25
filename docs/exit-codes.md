---
title: "Scripts and exit codes"
group: Reference
order: 41
---

Three commands could leave you unable to reach the Mac: `golem remote off`, and `golem off` and `golem uninstall` when the lid is closed. In a terminal they ask `Continue? [y/N]` first. In a script, pass `--yes`; without it, they change nothing and exit with code 4.

## Exit codes

Every `golem` command exits with one of these codes, so a script can tell what happened.

| Code | Meaning |
|---|---|
| `0` | Success |
| `1` | Failure. Also when you answer no, when `golem check` finds something to fix, and when `golem heartbeat test` gets no 2xx reply |
| `2` | Usage error |
| `3` | The daemon isn't running |
| `4` | Confirmation needed |
| `5` | The password was saved, but the web console failed to start |
| `6` | Remote access is blocked because Tailscale isn't set up |

---
title: "Scripts and exit codes"
group: Reference
order: 41
---

A few commands could leave you unable to reach the Mac, so in a terminal they stop and ask `Continue? [y/N]`. In a script nobody is there to answer, so pass `--yes`. Without it, the command exits with code 4 and does nothing.

## Exit codes

Every `golem` command exits with one of these codes, so a script can tell what happened.

| Code | Meaning |
|---|---|
| `0` | Success |
| `1` | Failure |
| `2` | Usage error |
| `3` | The daemon isn't running |
| `4` | Confirmation needed |
| `5` | The web console failed to start |
| `6` | Remote access is blocked because Tailscale isn't set up |

---
title: "Usage"
group: Use
order: 10
---

You control everything with the `golem` command. Here is the full list.

| Command | What it does |
|---|---|
| `golem status [--json]` | Shows how the Mac is doing: headless mode, protections, power, battery, load, temperature, remote access and heartbeat. |
| `golem on` | Turns headless mode on. |
| `golem off [--yes]` | Turns headless mode off. If the lid is closed it asks first, because the Mac will go to sleep. |
| `golem protect <display\|input\|mic> <on\|off>` | Turns one protection on or off. All three start on. |
| `golem threshold <percent>` | Sets the battery level, from 5 to 50, at which the battery guard puts the Mac to sleep. |
| `golem password` | Sets the web console password and starts the console. |
| `golem remote <on\|off> [--yes]` | Allows or blocks SSH from your tailnet, and publishes or withdraws the console. |
| `golem heartbeat show\|set <url>\|clear\|test` | Manages the heartbeat URL. |
| `golem check [--json]` | Lists what Golem still needs on this Mac. |
| `sudo golem install` | Installs Golem from the build output. |
| `sudo golem uninstall [--yes]` | Turns headless mode off and removes Golem. |

## Confirmations and scripts

A few commands could leave you unable to reach the Mac, so in a terminal they stop and ask `Continue? [y/N]`. In a script nobody is there to answer, so pass `--yes`. Without it, the command exits with code 4 and does nothing.

## Exit codes

| Code | Meaning |
|---|---|
| `0` | Success |
| `1` | Failure |
| `2` | Usage error |
| `3` | The daemon isn't running |
| `4` | Confirmation needed |
| `5` | The web console failed to start |
| `6` | Remote access is blocked because Tailscale isn't set up |

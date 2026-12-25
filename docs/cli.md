---
title: "CLI commands"
group: Reference
order: 40
---

You control everything with the `golem` command. Run `golem help` or `golem <command> --help` for the same list in the terminal.

| Command | What it does |
|---|---|
| `golem status [--json]` | Shows how the Mac is doing: headless mode, protections, power, battery, load, temperature, remote access and heartbeat. |
| `golem on` | Turns headless mode on. |
| `golem off [--yes]` | Turns headless mode off. If the lid is closed it asks first, because the Mac will go to sleep. |
| `golem protect <display\|input\|mic> <on\|off>` | Turns one protection on or off. All three start on. |
| `golem threshold <percent>` | Sets the battery level, from 5 to 50, at which the battery guard puts the Mac to sleep. |
| `golem password` | Sets the web console password and starts the console. |
| `golem remote <on\|off> [--yes]` | Allows or blocks SSH from your tailnet, and publishes or withdraws the console. |
| `golem heartbeat <show\|set <url>\|clear\|test>` | Prints, saves or removes the heartbeat URL, or sends a test ping. |
| `golem check [--json]` | Lists what Golem still needs on this Mac. Works even when the daemon isn't running. |
| `sudo /opt/homebrew/bin/golem install` | Installs or upgrades Golem from the Homebrew package. |
| `sudo golem uninstall [--yes] [--purge]` | Turns headless mode off and removes Golem. `--purge` also deletes settings and logs. |
| `golem --version` | Prints the version of the command-line tool. |

Each feature page explains its commands in more detail: [headless mode](./headless-mode.md), [protections](./protections.md), [battery guard](./battery-guard.md), [remote access](./remote-access.md), [web console](./web-console.md) and [heartbeat](./heartbeat.md). For scripts, see [Scripts and exit codes](./exit-codes.md).

---
title: "What Golem changes on your Mac"
group: Reference
order: 42
---

## What Golem does on each Mac

Golem looks at the hardware it runs on and offers only what makes sense there.

<!-- golem:support-table -->
| | Mac mini, Mac Studio, Mac Pro¹ | iMac¹ | MacBook |
|---|:-:|:-:|:-:|
| Stay awake around the clock | ✓ | ✓ | ✓ |
| Restart by itself after a power cut | ✓ | ✓ | ✓ |
| Remote access, web console, heartbeat | ✓ | ✓ | ✓ |
| Built-in screen turned off | | ✓ | ✓ |
| Built-in microphone muted | | ✓ | ✓ |
| Keep running with the lid closed | | | ✓ |
| Built-in keyboard and trackpad locked | | | ✓ |
| Battery guard | | | ✓ |

¹ Expected to work, but not tested yet. If you run Golem on one, please share how it went in [Discussions](https://github.com/rizanw/golem/discussions).
<!-- /golem:support-table -->

## What it touches

Golem runs as root and changes power and firewall settings, so you deserve to know exactly what it does before you install it. Here is all of it.

### When you install it

**Installing changes no system settings.** It only adds files and registers services:

| Item | Location |
|---|---|
| Programs and data | `/Library/Application Support/Golem/` |
| Command link | `/usr/local/bin/golem` |
| Daemon (root) | `/Library/LaunchDaemons/xyz.rzndwb.golem.daemon.plist` |
| Agent (owner's login session) | `/Library/LaunchAgents/xyz.rzndwb.golem.agent.plist` |
| Daemon log | `/var/log/golemd.log` |
| Control socket | `/var/run/golem/golemd.sock` (only root and the owner are accepted) |
| Application firewall | `golemd` is added to the allow list so the console can accept connections |

### When you turn on headless mode

- It runs `pmset -a disablesleep 1`, plus `pmset -a autorestart 1` where the Mac supports it.
- It holds a power assertion that keeps the Mac from sleeping when idle.
- It writes down each setting's previous value in `ledger.json`. When you turn headless mode off, Golem puts a setting back only if it still holds the value Golem set. If you changed it yourself in the meantime, your change stays.

### While it runs

- It writes its own rules to the packet filter anchor `com.apple/250.Golem` and makes sure pf is enabled. It never edits `/etc/pf.conf`.
- It sets the built-in screen's brightness through the private `DisplayServices` framework.

### When you uninstall it

[Uninstalling](./uninstall.md) turns headless mode off, clears the firewall anchor and removes the programs, the command link, both launchd files and the control socket. Your settings in `/Library/Application Support/Golem/` and the daemon log stay, unless you add `--purge`.

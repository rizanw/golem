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
| Restart by itself after a power cut | ✓ | ✓ | ✓² |
| Remote access, web console, heartbeat | ✓ | ✓ | ✓ |
| Built-in screen turned off | | ✓ | ✓ |
| Built-in microphone muted | | ✓ | ✓ |
| Keep running with the lid closed | | | ✓ |
| Built-in keyboard and trackpad locked | | | ✓ |
| Battery guard | | | ✓ |

¹ Expected to work, but not tested yet. If you run Golem on one, please share how it went in [Discussions](https://github.com/rizanw/golem/discussions).

² Depends on the MacBook and its settings. After the battery runs flat, some start when the charger is back; others need you to press the power button.
<!-- /golem:support-table -->

## What it touches

Golem runs as root and changes power and firewall settings, so you deserve to know exactly what it does before you install it. Here is all of it.

### When you install it

Installing adds these files and services. It leaves your power settings alone until you turn on headless mode:

| Item | Location |
|---|---|
| Programs and data | `/Library/Application Support/Golem/` |
| Command link | `/usr/local/bin/golem` |
| Daemon (root) | `/Library/LaunchDaemons/xyz.rzndwb.golem.daemon.plist` |
| Agent (owner's login session) | `/Library/LaunchAgents/xyz.rzndwb.golem.agent.plist` |
| Daemon log | `/var/log/golemd.log` |
| Control socket | `/var/run/golem/golemd.sock` (only root and the owner are accepted) |
| Application firewall | `golemd` is added to the allow list so the console can accept connections |

The daemon starts right away, and with it the firewall rule below.

### When you turn on headless mode

- It runs `pmset -a disablesleep 1`, plus `pmset -a autorestart 1` where the Mac supports it.
- It holds a power assertion that keeps the Mac from sleeping when idle.
- The [protections](./protections.md) set the built-in screen's brightness to 0 through Apple's private `DisplayServices` framework, turn off the Touch Bar, take over the trackpad, map every key on the built-in keyboard to nothing, and mute the built-in microphone. All of it is undone when headless mode ends.
- On a low battery, the [battery guard](./battery-guard.md) schedules a wake and puts the Mac to sleep.
- It writes down the previous value of each `pmset` setting in `ledger.json`, and puts it back when headless mode ends, unless you [changed it yourself](./headless-mode.md#what-turning-it-off-restores).

### While it runs

- **Firewall:** it keeps the packet filter (pf) enabled and writes to its own anchor, `com.apple/250.Golem`. With [remote access](./remote-access.md) off, one rule there blocks new SSH connections from your tailnet. With it on, the anchor is empty. Golem never edits `/etc/pf.conf`.
- **Tailscale:** with remote access on and a console password set, it publishes the console on port 443 of your tailnet name with `tailscale serve`.
- **Network:** once you set a password, it listens on port 8420 for the [web console](./web-console.md). If you set a [heartbeat](./heartbeat.md) URL, it sends a request there every 5 minutes.

### When you uninstall it

[Uninstalling](./uninstall.md) turns headless mode off, clears the pf anchor and removes the programs, the command link, both launchd files and the control socket. Your settings and the daemon log stay, unless you add `--purge`. A few system entries [stay behind](./uninstall.md#what-stays-behind) too.

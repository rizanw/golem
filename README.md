<p align="center">
  <img src=".github/golem-icon.png" width="128" height="128" alt="">
</p>

<h1 align="center">Golem</h1>

<p align="center"><strong>A tireless worker for your Mac.</strong></p>

Golem turns any Apple Silicon Mac into an always-on home server you never have to look at.

Put a Mac mini on a shelf, give a spare iMac a second life, or close the lid of an old MacBook (even one with a broken screen) and slide it into a drawer. Golem keeps the machine awake, brings it back after a power cut, lets you reach it from anywhere over [Tailscale](https://tailscale.com), and tells you when it stops answering. You manage it from the terminal or from a small web console on your phone.

## Why Golem?

Tools like `caffeinate` or menu bar keep-awake apps are made for a Mac that someone is using. Golem is made for a Mac that nobody is using:

- **It runs in the background.** Golem is a system service with a command-line tool and a web console. There is no menu bar icon to click and no app window to keep open.
- **It owns the whole job of being a server:** staying awake, recovering after a restart, remote access, uptime pings and a status page.
- **It undoes everything it changes.** Every system setting Golem changes is recorded, and turning it off restores exactly what was there before, unless you changed that setting yourself in the meantime.

## Works with any Mac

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

On a MacBook, Golem goes all the way: lid shut, screen dark, keys dead, quietly working until you need it.

> [!WARNING]
> Golem runs a root service and changes power and firewall settings. Read [What Golem changes on your Mac](https://golem.rzndwb.xyz/what-golem-changes/) before you install it.

## Features

- **Headless mode.** Keeps the Mac from sleeping (on a MacBook, even with the lid closed) and turns on automatic restart after a power failure where the Mac supports it. When you turn it off, Golem puts back only the settings it changed. Anything you changed by hand in the meantime stays the way you set it.
- **Protections.** While headless mode is on, Golem switches off the built-in devices your Mac has:
  - `display` turns off the built-in screen's backlight. External displays are left alone.
  - `input` locks the built-in keyboard and trackpad, so a closed lid pressing on the keys does nothing. External keyboards and mice keep working.
  - `mic` mutes the built-in microphone.

  You can switch each one on or off by itself, and when headless mode ends, Golem gives every device back the way it found it.
- **Battery guard.** If the Mac is running on battery and the charge drops to your threshold (20% by default), Golem lets it sleep rather than drain to zero. It wakes every 30 minutes to check, and gets back to work as soon as you plug in the charger.
- **Remote access over Tailscale.** One command decides whether SSH from your tailnet is allowed, and publishes the web console over HTTPS at your Mac's tailnet name.
- **Web console.** A password-protected page with the Mac's status, its settings, and read-only lists of running processes and listening ports.
- **Heartbeat.** Pings an uptime monitor (for example [Healthchecks.io](https://healthchecks.io)) every 5 minutes, so you get an alert if the Mac goes quiet.
- **Readiness check.** `golem check` lists what Golem still needs on this Mac and how to fix each item.

## Install

<!-- golem:install -->
```sh
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/rizanw/golem/main/scripts/install.sh)"
```
<!-- /golem:install -->

Read the [install guide](https://golem.rzndwb.xyz/install/) before you run it. It explains what the script does, how to build Golem by hand and how code signing works.

## Documentation

The full documentation lives at [golem.rzndwb.xyz](https://golem.rzndwb.xyz).

- **Get started:** [Requirements](https://golem.rzndwb.xyz/requirements/), [Install](https://golem.rzndwb.xyz/install/), [First run](https://golem.rzndwb.xyz/first-run/)
- **Use:** [Usage](https://golem.rzndwb.xyz/usage/), [Web console](https://golem.rzndwb.xyz/web-console/), [Remote access](https://golem.rzndwb.xyz/remote-access/), [Heartbeat](https://golem.rzndwb.xyz/heartbeat/)
- **Reference:** [What Golem changes on your Mac](https://golem.rzndwb.xyz/what-golem-changes/), [Known limitations](https://golem.rzndwb.xyz/known-limitations/), [Uninstall](https://golem.rzndwb.xyz/uninstall/), [Web console security](https://golem.rzndwb.xyz/web-console-security/)

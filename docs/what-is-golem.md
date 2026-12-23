---
title: "What's Golem"
group: Overview
order: 1
---

Golem turns an Apple Silicon Mac into an always-on home server you never have to look at. It is a background service with a command-line tool, `golem`, and a small web console for your phone. There is no app window or menu bar icon to keep open.

Ready to set it up? Start with the [requirements](./requirements.md), then [install](./install.md).

## What Golem does

**It keeps the Mac awake.** [Headless mode](./headless-mode.md) stops the Mac from sleeping, even a MacBook with its lid closed. It also turns on automatic restart after a power cut. When you turn headless mode off, Golem puts back exactly the settings it changed.

**It switches off the built-in hardware nobody uses.** [Protections](./protections.md) turn off the built-in screen, lock the built-in keyboard and trackpad, and mute the built-in microphone. External displays, keyboards and mice keep working.

**It looks after the battery.** On a MacBook, the [battery guard](./battery-guard.md) lets the Mac sleep before the battery runs flat, and gets back to work once the charger is back.

**You can reach it from anywhere.** [Remote access](./remote-access.md) opens SSH to your Tailscale network, and the [web console](./web-console.md) shows status and settings from any browser.

**It tells you when it goes quiet.** The [heartbeat](./heartbeat.md) pings an uptime service every 5 minutes, so you hear about it when the pings stop.

**It recovers by itself.** After a reboot or a power cut, Golem starts at boot and turns headless mode back on. See [Running unattended](./running-unattended.md).

## How Golem is put together

Golem has three parts. You only ever talk to the first one.

- **`golem`**, the command-line tool. Every command in [CLI commands](./cli.md) goes through it.
- **The daemon, `golemd`.** A system service that runs as root, starts at boot and owns all the settings: power, firewall, remote access, heartbeat and the web console.
- **The agent, `GolemAgent.app`.** A small helper that runs in the owner's login session and handles the protections, because macOS only lets a logged-in user's process touch the screen, keyboard and microphone.

## Words used in these docs

- **Owner:** the one person allowed to control Golem. It is whoever ran `sudo` to install it.
- **Headless mode:** Golem's main switch. While it is on, the Mac stays awake and the protections run.
- **Protection:** one built-in device Golem switches off while headless mode is on: `display`, `input` or `mic`.
- **Installed copy:** the programs Golem copies to `/Library/Application Support/Golem`. Homebrew only holds the download; the installed copy is what runs.

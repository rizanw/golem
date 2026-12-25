---
title: "Running unattended"
group: Maintain
order: 32
---

A home server has to come back by itself after a power cut or a restart, with nobody there to log in. Here's what Golem does on its own and what you need to set up.

## What Golem does by itself

- **The daemon starts at boot,** before anyone logs in, and restarts if it ever stops unexpectedly.
- **Headless mode comes back.** If it was on before the restart, the daemon applies its settings again. Remote access, the web console and the heartbeat start with the daemon, whether or not headless mode is on.
- **The Mac powers on after a power cut,** where the Mac supports automatic restart. Headless mode turns that on. A MacBook keeps running on its battery first. If the battery runs flat, some MacBooks start when the charger is back and others need you to press the power button. `golem check` warns you if yours needs that.

## What needs the owner logged in

The [protections](./protections.md) run in the agent, which starts only when the owner logs in. Until then, `golem status` marks them with `▲` and `no agent connected`. To have them back without anyone at the Mac, turn on automatic login for the owner in System Settings > Users & Groups.

## FileVault or automatic login

FileVault doesn't allow automatic login, so you have to choose between recovering unattended and encrypting the disk. Pick whichever matters more for this machine. `golem check` shows a warning either way: with FileVault on, the Mac can't recover by itself; with it off, anyone who takes the Mac can read the disk.

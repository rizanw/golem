---
title: "Known limitations"
group: Reference
order: 21
---

Golem works around a few things macOS doesn't make easy. Here is where it falls short, so none of it catches you by surprise.

- **Turning headless mode off with the lid closed puts the Mac to sleep,** and you can't reach it again until it wakes. Golem asks before it does this.
- **The trackpad sometimes refuses to lock.** macOS can keep hold of the built-in trackpad, so only the keyboard gets locked. `golem status` tells you when this happens.
- **The battery guard puts the Mac to sleep.** It then wakes every 30 minutes to check, until the charger is back.
- **Recovering unattended after a restart needs automatic login,** and FileVault doesn't allow automatic login.
- **The display protection relies on a private Apple framework,** which a future macOS release could break.
- **On your local network the console is plain HTTP.** [Web console security](./web-console-security.md) explains what that means and how to avoid it.

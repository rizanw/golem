---
title: "Requirements"
group: Overview
order: 2
---

Here is what you need before you install Golem.

- **An Apple Silicon Mac running macOS 26 or 27.** So far Golem has been tested only on MacBooks; it should work on [every other model](./what-golem-changes.md) too. It also runs on newer macOS versions, but `golem check` flags them as unsupported.
- **[Homebrew](https://brew.sh)**, which downloads Golem.
- **An administrator account.** Installing and uninstalling both use `sudo`.
- **The owner account logged in.** The protections run inside your login session, so a Mac that should run unattended needs automatic login turned on for that account.
- **[Tailscale](https://tailscale.com/download)**, installed and signed in, if you want to reach the Mac from outside your home.

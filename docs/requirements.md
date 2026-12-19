---
title: "Requirements"
group: Get started
order: 1
---

Here is what you need before you install Golem.

- **An Apple Silicon Mac running macOS 26 or 27.** Any model works. Golem also runs on newer macOS versions, but nobody has tested them, so `golem check` flags them as unsupported. If your Mac has no battery or no lid, the features that need one simply don't show up.
- **A Swift 6 toolchain** to build Golem: Xcode 16 or later, or just the Command Line Tools.
- **An administrator account.** Installing and uninstalling both use `sudo`.
- **The owner account logged in.** The protections run inside your login session, so a Mac that should run unattended needs automatic login turned on for that account.
- **[Tailscale](https://tailscale.com/download)**, installed and signed in, if you want to reach the Mac from outside your home.

---
title: "Install"
group: Overview
order: 3
---

Golem installs with [Homebrew](https://brew.sh) in two steps:

<!-- golem:install -->
```sh
brew install rizanw/tap/golem
sudo /opt/homebrew/bin/golem install
```
<!-- /golem:install -->

The first command downloads a prebuilt, signed release of Golem. It only puts files in Homebrew's own folder and changes nothing on your Mac yet.

The second command is the one that installs Golem. It checks that every program is signed with the Golem release certificate, copies them to `/Library/Application Support/Golem`, links `/usr/local/bin/golem` and starts the daemon and the agent. Run it from your own account with `sudo`, not from a root shell: Golem remembers whoever ran `sudo` as the **owner**, the one person allowed to control it. It needs no screen and works over SSH, whether or not anyone is logged in.

Use the full `/opt/homebrew/bin/golem` path. Once Golem is installed, a plain `sudo golem` finds the installed copy in `/usr/local/bin`, and that copy refuses to install over itself.

Next, follow [First run](./first-run.md): allow Input Monitoring once, then turn headless mode on. To move to a newer release later, see [Upgrade](./upgrade.md).

Want to build Golem from source instead? See [Building from source](https://github.com/rizanw/golem/blob/main/CONTRIBUTING.md#building-from-source) in the contributor guide.

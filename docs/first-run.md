---
title: "First run"
group: Get started
order: 3
---

Golem is installed. Three steps get it to work, and you need the screen for only the first one.

1. **Allow Input Monitoring.** Open System Settings > Privacy & Security > Input Monitoring and turn on **GolemAgent**. Sit at the Mac or connect with Screen Sharing for this. Without the permission, the `input` protection can't lock the keyboard and trackpad.
2. **Ask Golem what it still needs.**

   ```sh
   golem check
   ```

   You get a list of everything Golem needs, each marked met or unmet, with the step that fixes it. The check works even when the daemon isn't running.
3. **Turn on headless mode.**

   ```sh
   golem on
   golem status
   ```

4. If you like, [set a web console password](./web-console.md), [turn on remote access](./remote-access.md) and [add a heartbeat](./heartbeat.md).

## Coming back after a power cut

If the Mac should start up and get back to work with nobody around, turn on automatic login for the owner. There's a catch: FileVault doesn't allow automatic login, so `golem check` warns you when FileVault is on. You have to pick between recovering unattended and encrypting the disk. Choose whichever matters more for this machine.

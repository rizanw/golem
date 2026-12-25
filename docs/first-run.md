---
title: "First run"
group: Overview
order: 4
---

Golem is installed. Three steps get it to work, and only the first one needs a screen.

1. **Allow Input Monitoring.** Open System Settings > Privacy & Security > Input Monitoring and turn on **GolemAgent**. Sit at the Mac or connect with Screen Sharing for this. Without the permission, the `input` protection can't lock the keyboard and trackpad.
2. **Ask Golem what it still needs.**

   ```sh
   golem check
   ```

   Each item marked `▲` comes with the step that fixes it. Warnings at the end, such as FileVault being on, don't stop Golem from working.
3. **Turn on headless mode.**

   ```sh
   golem on
   golem status
   ```

## Next

- [Turn on remote access](./remote-access.md) to reach the Mac over Tailscale.
- [Set a password](./web-console.md) to use the web console.
- [Add a heartbeat](./heartbeat.md) to hear about it when the Mac goes quiet.
- Read [Running unattended](./running-unattended.md) so the Mac comes back by itself after a power cut.

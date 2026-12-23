---
title: "First run"
group: Overview
order: 4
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

## Next

To have the Mac come back by itself after a power cut, read [Running unattended](./running-unattended.md). For every command, see [CLI commands](./cli.md).

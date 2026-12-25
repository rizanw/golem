---
title: "Uninstall"
group: Maintain
order: 31
---

Remove Golem in this order: first Golem's own uninstaller, then the Homebrew package.

```sh
sudo golem uninstall
brew uninstall golem
```

`golem uninstall` turns headless mode off and waits for the protections to hand the built-in devices back. Then it stops both services, takes down the console's Tailscale address, clears its firewall rules and deletes the programs, the launchd files and the `/usr/local/bin/golem` link. The power settings go back to what they were, unless you changed one yourself in the meantime.

Your settings and logs stay behind, and the uninstaller prints where they are, so a later install picks up where you left off. To delete them as well, add `--purge`:

```sh
sudo golem uninstall --purge
```

With the lid closed, the uninstaller asks first, because the Mac will go to sleep. In a script, add `--yes` to skip the question.

## What stays behind

A few things outside Golem's own files aren't undone:

- **The packet filter (pf)** stays enabled, without Golem's rules.
- **The `golemd` entry** stays in the application firewall's list. You can delete it in System Settings > Network > Firewall.
- **The Input Monitoring permission** for GolemAgent. Clear it with `sudo tccutil reset ListenEvent xyz.rzndwb.golem.agent`.

## If you ran `brew uninstall` first

Golem is still installed and running: the uninstaller lives in the installed copy and needs nothing from Homebrew. Run it the usual way, or by its full path if `/usr/local/bin/golem` is gone:

```sh
sudo golem uninstall
sudo "/Library/Application Support/Golem/golem" uninstall
```

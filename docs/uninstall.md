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

`golem uninstall` turns headless mode off and waits for the protections to hand the built-in devices back. Then it stops both services, clears its firewall anchor and deletes the programs, the launchd files and the `/usr/local/bin/golem` link, as listed in [What Golem changes on your Mac](./what-golem-changes.md). Every setting Golem changed goes back to what it was, unless you changed it yourself in the meantime.

Your settings and logs stay behind, and the uninstaller prints where they are, so a later install picks up where you left off. To delete them as well, add `--purge`:

```sh
sudo golem uninstall --purge
```

In a script, add `--yes` to skip the confirmation.

`brew uninstall golem` then removes the downloaded release from Homebrew's folder.

## If you ran `brew uninstall` first

Golem is still installed and running: the uninstaller lives in the installed copy and needs nothing from Homebrew. Run it the usual way, or by its full path if `/usr/local/bin/golem` is gone:

```sh
sudo golem uninstall
sudo "/Library/Application Support/Golem/golem" uninstall
```

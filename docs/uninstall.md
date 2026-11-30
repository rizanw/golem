---
title: "Uninstall"
group: Reference
order: 22
---

Removing Golem takes one command:

```sh
sudo golem uninstall
```

Golem turns headless mode off and waits for the protections to hand the built-in devices back. Then it stops both services, clears its firewall anchor and deletes every file listed in [What Golem changes on your Mac](./what-golem-changes.md). Every setting Golem changed goes back to what it was, unless you changed it yourself in the meantime.

In a script, add `--yes` to skip the confirmation.

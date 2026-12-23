---
title: "Headless mode"
group: Features
order: 10
---

Headless mode is Golem's main switch. While it is on, the Mac does not sleep, not even with the lid closed, and the [protections](./protections.md) switch off the built-in devices.

```sh
golem on        # Headless mode: on
golem off       # Headless mode: off
golem status    # shows it, along with everything else
```

## What turning it on changes

- `pmset -a disablesleep 1`, so the Mac never sleeps, including with the lid closed.
- `pmset -a autorestart 1`, so the Mac starts again by itself after a power failure. Golem sets this only where macOS offers it.
- A power assertion called "Golem headless mode is on", which keeps the Mac from sleeping when idle.

Golem writes down each setting's value before it changes it. The full list of what Golem touches is in [What Golem changes on your Mac](./what-golem-changes.md).

## What turning it off restores

`golem off` releases the power assertion and puts each setting back the way it found it. There is one exception: if you changed a setting by hand while headless mode was on, Golem leaves your value alone and tells you:

```
Left unchanged (changed by hand): <setting>
```

## Turning it off with the lid closed

With the lid closed, turning headless mode off puts the Mac to sleep, and you can't reach it until it wakes. So `golem off` asks first:

```
Turning headless mode off with the lid closed will put this Mac to sleep, and you will not be able to reach it until it wakes.
Continue? [y/N]
```

Only `y` or `yes` goes ahead. In a script, pass `--yes`; without it, the command changes nothing and exits with code 4 ([exit codes](./exit-codes.md)).

## After a restart

Headless mode survives a restart. The daemon starts at boot and, if headless mode was on, applies its settings again. See [Running unattended](./running-unattended.md).

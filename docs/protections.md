---
title: "Protections"
group: Features
order: 11
---

A Mac in a drawer still has a screen that glows, keys that a closed lid presses on and a microphone that listens. Protections switch those built-in devices off while [headless mode](./headless-mode.md) is on, and give them back when it ends.

| Protection | What it does |
|---|---|
| `display` | Turns the built-in screen's brightness to 0 and the Touch Bar off. |
| `input` | Locks the built-in keyboard, trackpad and Touch Bar. |
| `mic` | Mutes the built-in microphone. |

All three start enabled. Each one acts only while headless mode is on; when headless mode ends, every device goes back to how Golem found it. External displays, keyboards, mice and microphones are never touched.

```sh
golem protect display off   # Display protection: disabled
golem protect display on    # Display protection: enabled
```

If your Mac has no such device, for example a Mac mini with no built-in screen, Golem refuses to enable that protection and `golem status` doesn't show it.

## Display

Golem checks the screen every second. If anything turns the brightness back up or the lid opens, it goes dark again within about a second. When the protection ends, the screen gets its old brightness back.

On a MacBook with a Touch Bar, the bar goes dark and comes back together with the screen.

## Input

Input locks the built-in keyboard, trackpad and Touch Bar, so a closed lid pressing on the keys does nothing. It needs the **Input Monitoring** permission for GolemAgent, which you grant once in [First run](./first-run.md).

macOS doesn't let Golem take over the built-in keyboard the way it does the trackpad, so Golem maps every key on it to nothing instead. If you had remapped keys yourself, they come back when the protection ends. If the agent stops while the keyboard is locked, launchd starts it again, and `golem protect input off` unlocks the keys. A restart of the Mac clears the lock too, until Golem applies it again.

Sometimes macOS keeps hold of the trackpad or the Touch Bar and Golem can't lock it. `golem status` names the part that still works.

## Mic

Mic mutes the built-in microphone, or sets its input volume to 0 when it can't be muted. If something unmutes it, Golem mutes it again. It records nothing, so it needs no microphone permission.

## Reading the status

`golem status` shows one line per protection:

| Status | Meaning |
|---|---|
| `disabled` | You turned this protection off. |
| `enabled, inactive` | It will act once headless mode is on. |
| `enabled, active` | It is working. A note in brackets may add detail, such as `lid closed, built-in display off`. |
| `enabled, active, not applied (…)` | It should be working but isn't. The reason is in brackets. |

The reasons you're most likely to see for `not applied`:

- `no agent connected`: the agent isn't running, usually because the owner isn't logged in. See [Running unattended](./running-unattended.md).
- `permission missing, run golem check`: Input Monitoring hasn't been granted.
- `macOS does not allow locking the built-in keyboard and trackpad`: macOS refused every built-in input device.

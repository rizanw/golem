---
title: "Battery guard"
group: Features
order: 12
---

A MacBook running as a server can lose its charger without you noticing. The battery guard stops it from draining to zero: when the charge drops to your threshold, Golem lets the Mac sleep, and it gets back to work once the charger is back.

```sh
golem threshold 25   # Low battery threshold: 25 %
```

The threshold starts at 20% and accepts values from 5 to 50. Macs without a battery don't have a battery guard.

## How it works

The guard acts only while [headless mode](./headless-mode.md) is on and the Mac is running on battery. It checks every 30 seconds, and also whenever the power source changes or the Mac wakes.

1. When the charge is at or below the threshold, Golem lifts its keep-awake settings and puts the Mac to sleep.
2. It schedules a wake in 30 minutes. If the Mac is still on battery and still low, it goes back to sleep. Most of the time is spent asleep, so the battery lasts as long as possible during an outage.
3. As soon as the charger is plugged in, the episode ends: the Mac wakes fully, the scheduled wake is cancelled and headless mode carries on.

Only the charger ends an episode. A battery that climbs back above the threshold on its own doesn't.

## Checking on it

While headless mode is on and the Mac runs on battery, `golem status` shows the charge at which it goes to sleep. If the guard has put the Mac to sleep before, it also shows when:

```
Power:            battery
Battery:          18 %, sleeps at 20 %
Battery health:   91 % (212 cycles)
Last guard sleep: 2026-12-20 03:14 at 20 %
```

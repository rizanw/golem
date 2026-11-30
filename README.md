# Golem

**A tireless worker for your Mac.**

Golem turns any Apple Silicon Mac into an always-on home server you never have to look at.

Put a Mac mini on a shelf, give a spare iMac a second life, or close the lid of an old MacBook (even one with a broken screen) and slide it into a drawer. Golem keeps the machine awake, brings it back after a power cut, lets you reach it from anywhere over [Tailscale](https://tailscale.com), and tells you when it stops answering. You manage it from the terminal or from a small web console on your phone.

## Why Golem?

Tools like `caffeinate` or menu bar keep-awake apps are made for a Mac that someone is using. Golem is made for a Mac that nobody is using:

- **It runs in the background.** Golem is a system service with a command-line tool and a web console. There is no menu bar icon to click and no app window to keep open.
- **It owns the whole job of being a server:** staying awake, recovering after a restart, remote access, uptime pings and a status page.
- **It undoes everything it changes.** Every system setting Golem changes is recorded, and turning it off restores exactly what was there before, unless you changed that setting yourself in the meantime.

## Works with any Mac

Golem looks at the hardware it runs on and offers only what makes sense there.

| | Mac mini, Mac Studio, Mac Pro¹ | iMac¹ | MacBook |
|---|:-:|:-:|:-:|
| Stay awake around the clock | ✓ | ✓ | ✓ |
| Restart by itself after a power cut | ✓ | ✓ | ✓ |
| Remote access, web console, heartbeat | ✓ | ✓ | ✓ |
| Built-in screen turned off | | ✓ | ✓ |
| Built-in microphone muted | | ✓ | ✓ |
| Keep running with the lid closed | | | ✓ |
| Built-in keyboard and trackpad locked | | | ✓ |
| Battery guard | | | ✓ |

¹ Expected to work, but not tested yet. If you run Golem on one, please share how it went in [Discussions](https://github.com/rizanw/golem/discussions).

On a MacBook, Golem goes all the way: lid shut, screen dark, keys dead, quietly working until you need it.

> [!WARNING]
> Golem runs a root daemon and changes power and firewall settings. Read [What Golem changes on your Mac](#what-golem-changes-on-your-mac) before you install it.

## Contents

- [Why Golem?](#why-golem)
- [Works with any Mac](#works-with-any-mac)
- [Features](#features)
- [Requirements](#requirements)
- [Install](#install)
- [First run](#first-run)
- [Usage](#usage)
- [Web console](#web-console)
- [Remote access](#remote-access)
- [Heartbeat](#heartbeat)
- [What Golem changes on your Mac](#what-golem-changes-on-your-mac)
- [Known limitations](#known-limitations)
- [Uninstall](#uninstall)
- [Contributing](#contributing)
- [Support](#support)
- [License](#license)

## Features

- **Headless mode.** Stops the Mac from sleeping (on a MacBook, even with the lid closed) and turns on automatic restart after a power failure where the Mac supports it. When you turn it off, Golem puts back only the settings it changed; anything you changed by hand in the meantime stays as you set it.
- **Protections.** While headless mode is on, Golem shuts down the built-in devices this Mac has:
  - `display` turns the built-in screen's backlight off. External displays are not touched.
  - `input` locks the built-in keyboard and trackpad, so a closed lid pressing on keys does nothing. External keyboards and mice keep working.
  - `mic` mutes the built-in microphone.

  You can turn each one on or off separately, and Golem puts each device back the way it was when headless mode ends.
- **Battery guard.** If the Mac is on battery and the charge falls to your threshold (20% by default), Golem lets it sleep instead of letting it drain to zero. It wakes every 30 minutes to check again, and goes back to work as soon as you plug in the charger.
- **Remote access over Tailscale.** One command controls whether SSH from your tailnet is allowed, and publishes the web console over HTTPS at your Mac's tailnet name.
- **Web console.** A password-protected page with status, settings, and read-only lists of running processes and listening ports.
- **Heartbeat.** Sends a request to an uptime-monitor URL (for example [Healthchecks.io](https://healthchecks.io)) every 5 minutes, so you get an alert if the Mac goes dark.
- **Readiness check.** `golem check` lists what Golem still needs on this Mac and how to fix each item.

## Requirements

- An Apple Silicon Mac (any model) running **macOS 26 or 27**. Golem runs on other versions but is not tested there, and `golem check` reports them as unsupported. Features that need hardware the Mac does not have, such as a battery or a lid, are hidden.
- A Swift 6 toolchain (Xcode 16 or later, or the Command Line Tools) to build it.
- An administrator account, because install and uninstall use `sudo`.
- A logged-in session for the owner account. The protections run in a per-user agent, so for unattended use set up automatic login for that account.
- [Tailscale](https://tailscale.com/download), installed and signed in, if you want remote access.

## Install

Golem is installed from source for now.

```sh
git clone https://github.com/rizanw/golem.git
cd golem
./scripts/build.sh
sudo ./dist/golem install
```

`scripts/build.sh` builds a release and puts `golemd`, `golem`, `GolemAgent.app` and the launchd files in `dist/`. Run `sudo ./dist/golem install` from your own account, not a root shell: Golem records whoever ran `sudo` as the **owner**, the one user allowed to control it.

### Code signing

macOS ties the Input Monitoring permission to the app's signature, so `build.sh` never uses ad-hoc signing.

- **Default:** on the first build it creates a self-signed certificate named `Golem Local Signing` in a separate keychain, `~/Library/Keychains/golem-signing.keychain-db`, and reuses it on every later build. Your Input Monitoring grant then survives rebuilds. This keychain has a known password (`golem-local`, change it with `GOLEM_KEYCHAIN_PASSWORD`) so the build works over SSH; it holds nothing but this certificate.
- **Your own identity:** set `GOLEM_SIGN_IDENTITY` to a Developer ID name or SHA-1 hash.

Other build variables: `GOLEM_VERSION` (default `0.1.0`), `GOLEM_DIST` (output folder), `GOLEM_LOCAL_CERT_CN`, `GOLEM_KEYCHAIN`.

## First run

1. **Allow Input Monitoring.** Open System Settings > Privacy & Security > Input Monitoring and turn on **GolemAgent**. You need the screen for this, either directly or through Screen Sharing. Without it, the `input` protection cannot lock the keyboard and trackpad.
2. **Check readiness.**

   ```sh
   golem check
   ```

   Each item is shown as met or unmet, with the step that fixes it. The command works even when the daemon is down.
3. **Turn on headless mode.**

   ```sh
   golem on
   golem status
   ```

4. Optional: [set a web console password](#web-console), [turn on remote access](#remote-access) and [add a heartbeat](#heartbeat).

For a Mac that should recover by itself after a power cut, turn on automatic login for the owner. FileVault prevents automatic login, so `golem check` warns when FileVault is on. That leaves you choosing between unattended recovery and disk encryption; decide which matters more for your machine.

## Usage

| Command | What it does |
|---|---|
| `golem status [--json]` | Show headless mode, protections, power, battery, load, temperature, remote access and heartbeat. |
| `golem on` | Turn headless mode on. |
| `golem off [--yes]` | Turn headless mode off. Asks first if the lid is closed, because the Mac will then sleep. |
| `golem protect <display\|input\|mic> <on\|off>` | Turn one protection on or off. All three are on by default. |
| `golem threshold <percent>` | Set the battery guard threshold, from 5 to 50. |
| `golem password` | Set the web console password and start the console. |
| `golem remote <on\|off> [--yes]` | Allow or block SSH from your tailnet and publish or withdraw the console. |
| `golem heartbeat show\|set <url>\|clear\|test` | Manage the heartbeat URL. |
| `golem check [--json]` | List what Golem still needs on this Mac. |
| `sudo golem install` | Install from the build output. |
| `sudo golem uninstall [--yes]` | Turn headless mode off and remove Golem. |

Commands that need confirmation ask `Continue? [y/N]` in a terminal. In scripts, pass `--yes`; without it they exit with code 4.

Exit codes: `0` success, `1` failure, `2` usage error, `3` daemon not running, `4` confirmation needed, `5` web console failed to start, `6` remote access blocked by missing Tailscale setup.

## Web console

```sh
golem password
```

The console stays off until you set a password. The password must be at least 12 characters. You type it twice with echo off, or pipe it in as a single line on stdin; it is never accepted as a command-line argument. The command then prints the console's address, `http://<your-mac>.local:8420/`.

The console shows status and lets you change the same settings as the CLI. It also lists running processes and listening ports, read-only: it cannot stop processes.

How it is secured:

- The password is stored as a PBKDF2-SHA256 hash (600,000 iterations) in a file only root can read.
- Five wrong passwords in a row lock that client out for 5 minutes.
- Sessions use HttpOnly, SameSite=Strict cookies and end after 7 days without use. Restarting the daemon or changing the password signs everyone out.
- On your local network the console is **plain HTTP**. Use it only on a network you trust, or use the HTTPS address that [remote access](#remote-access) gives you.

## Remote access

Golem uses Tailscale for remote access, so Tailscale must be installed, signed in and connected first. If it is not, `golem remote on` stops and tells you what is missing.

```sh
golem remote on
```

- **SSH:** allows new SSH connections from tailnet addresses. Golem does **not** turn on Remote Login itself; enable it in System Settings > General > Sharing.
- **Web console:** if a password is set, the console is published over HTTPS at `https://<your-mac>.<tailnet>.ts.net/` using `tailscale serve`. Golem never replaces a port 443 serve configuration that something else created.

`golem remote off` blocks **new** SSH connections from the tailnet; sessions already open stay up. It asks for confirmation first, because you could lock yourself out.

> [!IMPORTANT]
> Remote access starts **off**. Right after install, new SSH connections from your tailnet are blocked until you run `golem remote on`. SSH over your local network is not affected.

## Heartbeat

```sh
golem heartbeat set https://hc-ping.com/<your-uuid>
golem heartbeat test
```

Golem sends a plain GET to the URL every 5 minutes, at startup and after each wake. Only a 2xx response counts as success; redirects are not followed. Any `http://` or `https://` URL works, so use whichever uptime service you like.

The URL is a secret, since anyone who has it can fake your pings. Status output and the web console show only its host; `golem heartbeat show` is the only command that prints the full URL.

## What Golem changes on your Mac

Here is everything Golem touches, so you know what you are installing.

**Installing changes no system settings.** It only adds files and registers services:

| Item | Location |
|---|---|
| Programs and data | `/Library/Application Support/Golem/` |
| Command link | `/usr/local/bin/golem` |
| Daemon (root) | `/Library/LaunchDaemons/xyz.rzndwb.golem.daemon.plist` |
| Agent (owner's login session) | `/Library/LaunchAgents/xyz.rzndwb.golem.agent.plist` |
| Daemon log | `/var/log/golemd.log` |
| Control socket | `/var/run/golem/golemd.sock` (only root and the owner are accepted) |
| Application firewall | `golemd` is added to the allow list so the console can accept connections |

**Turning on headless mode:**

- Runs `pmset -a disablesleep 1`, plus `pmset -a autorestart 1` where supported.
- Holds a power assertion that prevents idle sleep.
- Records each setting's previous value in `ledger.json`. Turning headless mode off restores a setting only if it still holds the value Golem set.

**While running:**

- Writes its own rules to the packet filter anchor `com.apple/250.Golem` and makes sure pf is enabled. `/etc/pf.conf` is never edited.
- Uses the private `DisplayServices` framework to set the built-in screen's brightness.

**Uninstalling** removes all of the above and clears the firewall anchor.

## Known limitations

- **Turning headless mode off with the lid closed puts the Mac to sleep,** and you cannot reach it until it wakes. Golem asks before it does this.
- **The trackpad may not lock on Apple Silicon.** macOS sometimes keeps hold of the built-in trackpad, so only the keyboard is locked. `golem status` says so when this happens.
- **The battery guard sleeps the Mac** and wakes it every 30 minutes until the charger is back.
- **Unattended recovery after a restart** needs automatic login, which FileVault blocks.
- **The display protection uses a private Apple framework,** which a future macOS release could break.
- **The console over your local network is plain HTTP.**

## Uninstall

```sh
sudo golem uninstall
```

This turns headless mode off, waits for the protections to give the built-in devices back, stops both services, clears the firewall anchor and deletes every file listed above. In scripts, add `--yes` to skip the confirmation.

## Contributing

Contributions are welcome: bug reports, fixes, documentation and features. See [CONTRIBUTING.md](CONTRIBUTING.md) for building, testing and pull request guidelines. Report security issues privately as described in [SECURITY.md](SECURITY.md).

## Support

- **Questions and ideas:** [GitHub Discussions](https://github.com/rizanw/golem/discussions)
- **Bugs:** [GitHub Issues](https://github.com/rizanw/golem/issues). Please include the output of `golem check` and `golem status`.

## License

Copyright 2026 rizanw and the Golem contributors.

Licensed under the [Apache License, Version 2.0](LICENSE). See [NOTICE](NOTICE).

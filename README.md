<p align="center">
  <img src=".github/golem-icon.png" width="128" height="128" alt="">
</p>

<h1 align="center">Golem</h1>

<p align="center"><strong>A tireless worker for your Mac.</strong></p>

Golem turns any Apple Silicon Mac into an always-on home server you never have to look at.

Put a Mac mini on a shelf, give a spare iMac a second life, or close the lid of an old MacBook (even one with a broken screen) and slide it into a drawer. Golem keeps the machine awake, brings it back after a power cut, lets you reach it from anywhere over [Tailscale](https://tailscale.com), and tells you when it stops answering. You manage it from the terminal or from a small web console on your phone.

## Why Golem?

Tools like `caffeinate` or menu bar keep-awake apps are made for a Mac that someone is using. Golem is made for a Mac that nobody is using:

- **It runs in the background.** Golem is a system service with a command-line tool and a web console. There is no menu bar icon to click and no app window to keep open.
- **It owns the whole job of being a server:** staying awake, recovering after a restart, remote access, uptime pings and a status page.
- **It undoes everything it changes.** Every system setting Golem changes is recorded, and turning it off restores exactly what was there before, unless you changed that setting yourself in the meantime.

## Works with any Mac

Golem looks at the hardware it runs on and offers only what makes sense there.

<!-- golem:support-table -->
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
<!-- /golem:support-table -->

On a MacBook, Golem goes all the way: lid shut, screen dark, keys dead, quietly working until you need it.

> [!WARNING]
> Golem runs a root service and changes power and firewall settings. Read [What Golem changes on your Mac](#what-golem-changes-on-your-mac) before you install it.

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

- **Headless mode.** Keeps the Mac from sleeping (on a MacBook, even with the lid closed) and turns on automatic restart after a power failure where the Mac supports it. When you turn it off, Golem puts back only the settings it changed. Anything you changed by hand in the meantime stays the way you set it.
- **Protections.** While headless mode is on, Golem switches off the built-in devices your Mac has:
  - `display` turns off the built-in screen's backlight. External displays are left alone.
  - `input` locks the built-in keyboard and trackpad, so a closed lid pressing on the keys does nothing. External keyboards and mice keep working.
  - `mic` mutes the built-in microphone.

  You can switch each one on or off by itself, and when headless mode ends, Golem gives every device back the way it found it.
- **Battery guard.** If the Mac is running on battery and the charge drops to your threshold (20% by default), Golem lets it sleep rather than drain to zero. It wakes every 30 minutes to check, and gets back to work as soon as you plug in the charger.
- **Remote access over Tailscale.** One command decides whether SSH from your tailnet is allowed, and publishes the web console over HTTPS at your Mac's tailnet name.
- **Web console.** A password-protected page with the Mac's status, its settings, and read-only lists of running processes and listening ports.
- **Heartbeat.** Pings an uptime monitor (for example [Healthchecks.io](https://healthchecks.io)) every 5 minutes, so you get an alert if the Mac goes quiet.
- **Readiness check.** `golem check` lists what Golem still needs on this Mac and how to fix each item.

## Requirements

Here is what you need before you install Golem.

- **An Apple Silicon Mac running macOS 26 or 27.** Any model works. Golem also runs on newer macOS versions, but nobody has tested them, so `golem check` flags them as unsupported. If your Mac has no battery or no lid, the features that need one simply don't show up.
- **A Swift 6 toolchain** to build Golem: Xcode 16 or later, or just the Command Line Tools.
- **An administrator account.** Installing and uninstalling both use `sudo`.
- **The owner account logged in.** The protections run inside your login session, so a Mac that should run unattended needs automatic login turned on for that account.
- **[Tailscale](https://tailscale.com/download)**, installed and signed in, if you want to reach the Mac from outside your home.

## Install

Golem builds from source on your Mac. One command does it all:

<!-- golem:install -->
```sh
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/rizanw/golem/main/scripts/install.sh)"
```
<!-- /golem:install -->

Run it from your own account, not from a root shell. The script asks for your password when it reaches `sudo`, and Golem remembers whoever ran `sudo` as the **owner**: the one person allowed to control it.

[`scripts/install.sh`](https://github.com/rizanw/golem/blob/main/scripts/install.sh) is short, and it's worth reading before you run it. It checks that the Mac is Apple Silicon on macOS 26 or later and that Swift 6 is installed (Xcode or the Command Line Tools; run `xcode-select --install` if you have neither). Then it clones Golem into a temporary folder, builds it with `scripts/build.sh`, runs `sudo golem install` and deletes the folder. The first build takes a few minutes.

Run the same command again to update. `golem install` replaces the program files and keeps your state and settings. To build a tag or another branch, set `GOLEM_REF`, for example `GOLEM_REF=v0.2.0` before the command.

### Build it yourself

If you'd rather run each step by hand:

```sh
git clone https://github.com/rizanw/golem.git
cd golem
./scripts/build.sh
sudo ./dist/golem install
```

`scripts/build.sh` builds a release and puts `golemd`, `golem`, `GolemAgent.app` and the launchd files in `dist/`. Run the last command from your own account with `sudo`, not from a root shell.

### Code signing

macOS links the Input Monitoring permission to the app's signature. If the signature changed on every build, you would have to grant the permission again each time, so `build.sh` never signs ad hoc. You have two options:

- **Let the build handle it (the default).** On the first build, `build.sh` creates a self-signed certificate called `Golem Local Signing` in its own keychain, `~/Library/Keychains/golem-signing.keychain-db`, and reuses it from then on. Your Input Monitoring grant survives every rebuild. The keychain has a known password (`golem-local`; set `GOLEM_KEYCHAIN_PASSWORD` to change it) so the build also works over SSH. It holds nothing but this one certificate.
- **Use your own identity.** Set `GOLEM_SIGN_IDENTITY` to a Developer ID name or its SHA-1 hash.

A few other variables tune the build: `GOLEM_VERSION` (default `0.1.0`), `GOLEM_DIST` (the output folder), `GOLEM_LOCAL_CERT_CN` and `GOLEM_KEYCHAIN`.

## First run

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

4. If you like, [set a web console password](#web-console), [turn on remote access](#remote-access) and [add a heartbeat](#heartbeat).

### Coming back after a power cut

If the Mac should start up and get back to work with nobody around, turn on automatic login for the owner. There's a catch: FileVault doesn't allow automatic login, so `golem check` warns you when FileVault is on. You have to pick between recovering unattended and encrypting the disk. Choose whichever matters more for this machine.

## Usage

You control everything with the `golem` command. Here is the full list.

| Command | What it does |
|---|---|
| `golem status [--json]` | Shows how the Mac is doing: headless mode, protections, power, battery, load, temperature, remote access and heartbeat. |
| `golem on` | Turns headless mode on. |
| `golem off [--yes]` | Turns headless mode off. If the lid is closed it asks first, because the Mac will go to sleep. |
| `golem protect <display\|input\|mic> <on\|off>` | Turns one protection on or off. All three start on. |
| `golem threshold <percent>` | Sets the battery level, from 5 to 50, at which the battery guard puts the Mac to sleep. |
| `golem password` | Sets the web console password and starts the console. |
| `golem remote <on\|off> [--yes]` | Allows or blocks SSH from your tailnet, and publishes or withdraws the console. |
| `golem heartbeat show\|set <url>\|clear\|test` | Manages the heartbeat URL. |
| `golem check [--json]` | Lists what Golem still needs on this Mac. |
| `sudo golem install` | Installs Golem from the build output. |
| `sudo golem uninstall [--yes]` | Turns headless mode off and removes Golem. |

### Confirmations and scripts

A few commands could leave you unable to reach the Mac, so in a terminal they stop and ask `Continue? [y/N]`. In a script nobody is there to answer, so pass `--yes`. Without it, the command exits with code 4 and does nothing.

### Exit codes

| Code | Meaning |
|---|---|
| `0` | Success |
| `1` | Failure |
| `2` | Usage error |
| `3` | The daemon isn't running |
| `4` | Confirmation needed |
| `5` | The web console failed to start |
| `6` | Remote access is blocked because Tailscale isn't set up |

## Web console

The web console is a small page for checking on the Mac and changing its settings from your phone or another computer. It stays off until you give it a password:

```sh
golem password
```

The password must be at least 12 characters. Type it twice (nothing appears as you type), or pipe it in as a single line on stdin. Golem never accepts it as a command-line argument, which would leave it in your shell history. Once the password is set, the command prints the console's address, `http://<your-mac>.local:8420/`.

### What you can do there

The console shows the same status as `golem status` and changes the same settings as the CLI. It also lists running processes and listening ports so you can see what the Mac is up to. Those lists are read-only: the console can't stop anything.

### How it keeps others out

- The password is stored only as a PBKDF2-SHA256 hash (600,000 iterations), in a file only root can read.
- After five wrong passwords in a row, that IP address is locked out for 5 minutes.
- Sessions use HttpOnly, SameSite=Strict cookies and end after 7 days without use. Restarting the daemon or changing the password signs everyone out.
- On your local network the console runs over **plain HTTP**, so use it there only if you trust the network. Otherwise, use the HTTPS address that [remote access](#remote-access) gives you. [Web console security](docs/web-console-security.md) explains the trade-off.

## Remote access

Remote access lets you reach the Mac from anywhere, not only from your home network. Golem does this through Tailscale, so install Tailscale, sign in and connect first. If something is missing, `golem remote on` stops and tells you what.

```sh
golem remote on
```

That one command does two things:

- **SSH:** it lets new SSH connections in from your tailnet. Golem doesn't turn on Remote Login for you; switch it on in System Settings > General > Sharing.
- **Web console:** if you've set a password, it publishes the console over HTTPS at `https://<your-mac>.<tailnet>.ts.net/` with `tailscale serve`. If something else already serves port 443, Golem leaves it alone.

`golem remote off` blocks **new** SSH connections from your tailnet. Sessions that are already open stay connected.

> [!WARNING]
> `golem remote off` asks for confirmation first, because you could lock yourself out.

> [!IMPORTANT]
> Remote access starts **off**. Right after you install Golem, new SSH connections from your tailnet are blocked until you run `golem remote on`. SSH over your local network isn't affected.

## Heartbeat

A Mac in a drawer can't tell you when it stops working. A heartbeat can: Golem pings an uptime service regularly, and the service alerts you when the pings stop.

```sh
golem heartbeat set https://hc-ping.com/<your-uuid>
golem heartbeat test
```

Golem sends a plain GET to your URL every 5 minutes, and also at startup and after each wake. Only a 2xx response counts as success, and redirects aren't followed. Any `http://` or `https://` URL works, so use whichever uptime service you like.

Keep the URL private: anyone who has it can send pings that pretend everything is fine. That's why `golem status` and the web console show only the host. `golem heartbeat show` is the only command that prints the full URL.

## What Golem changes on your Mac

Golem runs as root and changes power and firewall settings, so you deserve to know exactly what it does before you install it. Here is all of it.

### When you install it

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

### When you turn on headless mode

- It runs `pmset -a disablesleep 1`, plus `pmset -a autorestart 1` where the Mac supports it.
- It holds a power assertion that keeps the Mac from sleeping when idle.
- It writes down each setting's previous value in `ledger.json`. When you turn headless mode off, Golem puts a setting back only if it still holds the value Golem set. If you changed it yourself in the meantime, your change stays.

### While it runs

- It writes its own rules to the packet filter anchor `com.apple/250.Golem` and makes sure pf is enabled. It never edits `/etc/pf.conf`.
- It sets the built-in screen's brightness through the private `DisplayServices` framework.

### When you uninstall it

[Uninstalling](#uninstall) removes everything above and clears the firewall anchor.

## Known limitations

Golem works around a few things macOS doesn't make easy. Here is where it falls short, so none of it catches you by surprise.

- **Turning headless mode off with the lid closed puts the Mac to sleep,** and you can't reach it again until it wakes. Golem asks before it does this.
- **The trackpad sometimes refuses to lock.** macOS can keep hold of the built-in trackpad, so only the keyboard gets locked. `golem status` tells you when this happens.
- **The battery guard puts the Mac to sleep.** It then wakes every 30 minutes to check, until the charger is back.
- **Recovering unattended after a restart needs automatic login,** and FileVault doesn't allow automatic login.
- **The display protection relies on a private Apple framework,** which a future macOS release could break.
- **On your local network the console is plain HTTP.** [Web console security](docs/web-console-security.md) explains what that means and how to avoid it.

## Uninstall

Removing Golem takes one command:

```sh
sudo golem uninstall
```

Golem turns headless mode off and waits for the protections to hand the built-in devices back. Then it stops both services, clears its firewall anchor and deletes every file listed in [What Golem changes on your Mac](#what-golem-changes-on-your-mac). Every setting Golem changed goes back to what it was, unless you changed it yourself in the meantime.

In a script, add `--yes` to skip the confirmation.

## Contributing

Contributions of every size are welcome: bug reports, fixes, documentation and features. [CONTRIBUTING.md](CONTRIBUTING.md) covers building, testing and opening a pull request. If you find a security problem, please report it privately as described in [SECURITY.md](SECURITY.md).

## Support

- **Questions and ideas:** ask in [GitHub Discussions](https://github.com/rizanw/golem/discussions).
- **Bugs:** open a [GitHub issue](https://github.com/rizanw/golem/issues), and please paste in the output of `golem check` and `golem status`. It makes the problem much faster to track down.

## License

Copyright 2026 rizanw and the Golem contributors.

Licensed under the [Apache License, Version 2.0](LICENSE). See [NOTICE](NOTICE).

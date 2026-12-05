---
title: "Install"
group: Get started
order: 2
---

Golem builds from source on your Mac. One command does it all:

<!-- golem:install -->
```sh
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/rizanw/golem/main/scripts/install.sh)"
```
<!-- /golem:install -->

Run it from your own account, not from a root shell. The script asks for your password when it reaches `sudo`, and Golem remembers whoever ran `sudo` as the **owner**: the one person allowed to control it.

[`scripts/install.sh`](https://github.com/rizanw/golem/blob/main/scripts/install.sh) is short, and it's worth reading before you run it. It checks that the Mac is Apple Silicon on macOS 15 or later and that Swift 6 is installed (Xcode or the Command Line Tools; run `xcode-select --install` if you have neither). Then it clones Golem into a temporary folder, builds it with `scripts/build.sh`, runs `sudo golem install` and deletes the folder. The first build takes a few minutes.

Run the same command again to update. `golem install` replaces the program files and keeps your state and settings. To build a tag or another branch, set `GOLEM_REF`, for example `GOLEM_REF=v0.2.0` before the command.

## Build it yourself

If you'd rather run each step by hand:

```sh
git clone https://github.com/rizanw/golem.git
cd golem
./scripts/build.sh
sudo ./dist/golem install
```

`scripts/build.sh` builds a release and puts `golemd`, `golem`, `GolemAgent.app` and the launchd files in `dist/`. Run the last command from your own account with `sudo`, not from a root shell.

## Code signing

macOS links the Input Monitoring permission to the app's signature. If the signature changed on every build, you would have to grant the permission again each time, so `build.sh` never signs ad hoc. You have two options:

- **Let the build handle it (the default).** On the first build, `build.sh` creates a self-signed certificate called `Golem Local Signing` in its own keychain, `~/Library/Keychains/golem-signing.keychain-db`, and reuses it from then on. Your Input Monitoring grant survives every rebuild. The keychain has a known password (`golem-local`; set `GOLEM_KEYCHAIN_PASSWORD` to change it) so the build also works over SSH. It holds nothing but this one certificate.
- **Use your own identity.** Set `GOLEM_SIGN_IDENTITY` to a Developer ID name or its SHA-1 hash.

A few other variables tune the build: `GOLEM_VERSION` (default `0.1.0`), `GOLEM_DIST` (the output folder), `GOLEM_LOCAL_CERT_CN` and `GOLEM_KEYCHAIN`.

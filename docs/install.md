---
title: "Install"
group: Get started
order: 2
---

For now you build Golem from source. It takes four commands:

<!-- golem:install -->
```sh
git clone https://github.com/rizanw/golem.git
cd golem
./scripts/build.sh
sudo ./dist/golem install
```
<!-- /golem:install -->

`scripts/build.sh` builds a release and puts `golemd`, `golem`, `GolemAgent.app` and the launchd files in `dist/`.

Run the last command from your own account with `sudo`, not from a root shell. Golem remembers whoever ran `sudo` as the **owner**: the one person allowed to control it.

## Code signing

macOS links the Input Monitoring permission to the app's signature. If the signature changed on every build, you would have to grant the permission again each time, so `build.sh` never signs ad hoc. You have two options:

- **Let the build handle it (the default).** On the first build, `build.sh` creates a self-signed certificate called `Golem Local Signing` in its own keychain, `~/Library/Keychains/golem-signing.keychain-db`, and reuses it from then on. Your Input Monitoring grant survives every rebuild. The keychain has a known password (`golem-local`; set `GOLEM_KEYCHAIN_PASSWORD` to change it) so the build also works over SSH. It holds nothing but this one certificate.
- **Use your own identity.** Set `GOLEM_SIGN_IDENTITY` to a Developer ID name or its SHA-1 hash.

A few other variables tune the build: `GOLEM_VERSION` (default `0.1.0`), `GOLEM_DIST` (the output folder), `GOLEM_LOCAL_CERT_CN` and `GOLEM_KEYCHAIN`.

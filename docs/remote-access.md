---
title: "Remote access"
group: Remote
order: 20
---

Remote access lets you reach the Mac from anywhere, not only from your home network. Golem does this through Tailscale, so install Tailscale, sign in and connect first. If something is missing, `golem remote on` stops and tells you what.

```sh
golem remote on
```

That one command does two things:

- **SSH:** it lets new SSH connections in from your tailnet. Golem doesn't turn on Remote Login for you; switch it on in System Settings > General > Sharing.
- **Web console:** if you've set a password, it publishes the console over HTTPS at `https://<your-mac>.<tailnet>.ts.net/` with `tailscale serve`. If something else already serves port 443, Golem leaves it alone.

`golem remote off` blocks **new** SSH connections from your tailnet and takes down the console's HTTPS address. SSH sessions that are already open stay connected.

> [!WARNING]
> `golem remote off` asks for confirmation first, because you could lock yourself out.

> [!IMPORTANT]
> Remote access starts **off**. Right after you install Golem, new SSH connections from your tailnet are blocked until you run `golem remote on`. SSH over your local network isn't affected.

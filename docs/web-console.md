---
title: "Web console"
group: Remote
order: 21
---

The web console is a small page for checking on the Mac and changing its settings from your phone or another computer. It stays off until you give it a password:

```sh
golem password
```

The password must be at least 12 characters. Type it twice (nothing appears as you type), or pipe it in as a single line on stdin. Golem never accepts it as a command-line argument, which would leave it in your shell history. Once the password is set, the command prints the console's address, `http://<your-mac>.local:8420/`.

## What you can do there

The console shows the same status as `golem status` and changes the same settings as the CLI. It also lists running processes and listening ports so you can see what the Mac is up to. Those lists are read-only: the console can't stop anything.

## How it keeps others out

- The password is stored only as a PBKDF2-SHA256 hash (600,000 iterations), in a file only root can read.
- After five wrong passwords in a row, that IP address is locked out for 5 minutes.
- Signing in gives your browser a session token, which only the console's own page can read. It isn't a cookie, because a browser would send a cookie to every port on the Mac, and so to every app you open there. The token stays on the device after you close the browser, so sign out on a device you share.
- Sessions end after 7 days without use. Restarting the daemon or changing the password signs everyone out.
- On your local network the console runs over **plain HTTP**, so use it there only if you trust the network. Otherwise, use the HTTPS address that [remote access](./remote-access.md) gives you. [Web console security](./web-console-security.md) explains the trade-off.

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

In the Ports view, a web app that accepts connections from the network has an **Open** link. It opens `http://<the console's host>:<port>/` in a new tab, so you can get to a web app on the Mac without typing its address.

If a web app accepts connections only from this Mac, the console shows a hint instead of the link. To open that app from another device, make it listen on all interfaces, which also exposes it to your home network.

Other ports have neither. To tell them apart, Golem asks each TCP port for its front page, from the Mac itself, and looks for an HTML page or a redirect. It does this only while the Ports view is open, and sends nothing about you or your sign-in. An app you start while the view is open gets its link within about a minute, usually in a few seconds.

- Golem never asks the console's own port, macOS sharing services (SSH, file sharing and Screen Sharing) or the usual ports of databases and message services: 1433, 1521, 3306, 5432, 5672, 6379, 9092, 11211 and 27017.
- A database on another port may log a bad connection, up to once a minute while the view is open.
- An app that answers only over HTTPS, or whose front page isn't HTML, gets no link. You can still type its address.

## How it keeps others out

- The password is stored only as a PBKDF2-SHA256 hash (600,000 iterations), in a file only root can read.
- After five wrong passwords in a row, that IP address is locked out for 5 minutes.
- Signing in gives your browser a session token, which only the console's own page can read. It isn't a cookie, because a browser would send a cookie to every port on the Mac, and so to every app you open there. The token stays on the device after you close the browser, so sign out on a device you share.
- Sessions end after 7 days without use. Restarting the daemon or changing the password signs everyone out.
- On your local network the console runs over **plain HTTP**, so use it there only if you trust the network. Otherwise, use the HTTPS address that [remote access](./remote-access.md) gives you. [Web console security](./web-console-security.md) explains the trade-off.

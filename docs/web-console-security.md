---
title: "Web console security"
group: Security & Privacy
order: 50
---

On your local network, `golemd` serves the web console on port 8420 over **plain HTTP**. That was a deliberate trade-off. This page covers what is protected, what is still exposed, and how to close the gap.

## What is protected

- **Nothing works without the password.** Every `/api/*` route except `/api/login` answers 401 until you sign in, on every network. The page shell at `/` contains no status.
- **Guessing is slow.** After five wrong passwords in a row from one IP address, that address is locked out for five minutes. Visitors over Tailscale all count as one address, so one of them can lock the others out.
- **Tailscale visitors always get HTTPS.** The console refuses direct connections from your tailnet to port 8420; only the HTTPS address works.
- **Other websites and other apps on the Mac can't use your session.** The console's page keeps a session token in the browser's local storage, which only pages from the console's own address and port can read, and sends it in an `Authorization` header. No other page can show the console in a frame. Every POST must be `Content-Type: application/json`, and a request with a cross-origin `Origin` gets 403. A page open in another tab can't drive the console through your browser.
- **Sessions don't last forever.** They end after 7 idle days, when you sign out, when the password changes and when the daemon restarts.
- **The password itself is never stored.** Only a PBKDF2-HMAC-SHA256 hash is kept, in `/Library/Application Support/Golem/web-password.json`, mode 0600, owned by root.

## What is still exposed: your home network

Over plain HTTP, the password (when you sign in) and the session token (on every request) cross the network unencrypted. **Anyone who can capture traffic on the same network** can read them. A stolen token works until that session ends, a stolen password until you change it. That could be:

- another device or person on the same Wi-Fi, including guests;
- anyone nearby, if the Wi-Fi is open or uses WEP;
- a compromised router, or another device on the LAN that can see or redirect traffic.

Such an attacker can do only what the console can do:

- read the status and the lists of processes and ports;
- turn headless mode, the protections and remote access on or off;
- change the battery guard threshold;
- replace, remove or test the heartbeat URL, though they can't read the full saved one.

They can't change the password, run commands or read files.

The two lists don't even need a sign-in: they can be read by watching the replies the console sends to your browser. The process list shows the installed software, program paths and the user names programs run as. The port list shows which ports are open and which program holds each one. Together they are a map of what to attack on the Mac. **Tailscale prevents this:** it encrypts the replies end to end.

## Why a token and not a cookie?

Browsers don't keep cookies separate by port. A session cookie for the console would also go to every other port on the Mac, so any app you opened there, from the console's **Open** link or by typing its address, would receive it and could control Golem with it. The browser never sends the token anywhere by itself: only the console's page does, and only to the console.

This has two costs, which we accept:

- **A script running in the console's page could read the token.** An `HttpOnly` cookie would have prevented that.
- **The token stays on the device after the browser closes.** Anyone who can use that browser can open the console until the session ends. Sign out when you finish on a device you share.

## How to close the gap

- **Use the console through Tailscale.** With [remote access](./remote-access.md) on, the console is served over HTTPS on your tailnet, and nothing in between can read it.
- **At home, use it only on a network you trust:** Wi-Fi secured with WPA2 or WPA3, with every device and person on it trusted.
- **Give the console its own password.** Don't reuse one from anywhere else, since it may be seen in transit.
- **If you think the password or a session leaked,** run `golem password` and set a new one. That ends every session at once.
- **To turn the console off completely,** delete the password file and restart the daemon. With no password, the port isn't opened at all.

  ```sh
  sudo rm "/Library/Application Support/Golem/web-password.json"
  sudo launchctl kickstart -k system/xyz.rzndwb.golem.daemon
  ```

## Why not HTTPS on the local network?

Both ways of doing it make everyday use worse:

- A self-signed certificate makes every phone show a browser warning or go through a manual trust step.
- HTTPS only through Tailscale would mean every device needs Tailscale, even at home.

## Firewall

`golem install` adds `golemd` to the allowed list of the macOS application firewall (`socketfilterfw --add` and `--unblockapp`). Otherwise the firewall could pop up a prompt that nobody is around to answer on a headless Mac, and port 8420 would stay blocked. If this step fails, install prints a note and carries on. You can then allow `golemd` yourself in System Settings > Network > Firewall.

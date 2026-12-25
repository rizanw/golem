---
title: "Heartbeat"
group: Remote
order: 22
---

A Mac in a drawer can't tell you when it stops working. A heartbeat can: Golem pings an uptime service regularly, and the service alerts you when the pings stop.

```sh
golem heartbeat set https://hc-ping.com/<your-uuid>
golem heartbeat test
```

Golem sends a plain GET to your URL every 5 minutes while the Mac is awake, and also at startup and after each wake. Only a 2xx response counts as success, and redirects aren't followed. Any `http://` or `https://` URL works, so use whichever uptime service you like.

Keep the URL private: anyone who has it can send pings that pretend everything is fine. That's why `golem status` and the web console show only the host. `golem heartbeat show` is the only command that prints the full URL. To stop the pings, run `golem heartbeat clear`.

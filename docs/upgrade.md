---
title: "Upgrade"
group: Maintain
order: 30
---

Upgrading takes the same two steps as installing:

```sh
brew upgrade golem
sudo /opt/homebrew/bin/golem install
```

`brew upgrade` only downloads the new release into Homebrew's folder. Nothing changes until you run the installer again: it stops the services, replaces the program files and starts them back up. Your settings, state and logs are kept.

The Input Monitoring permission carries over, because every release is signed with the same certificate. You don't need to grant it again, unless a release's notes say the certificate was replaced (see [Release certificate](./release-certificate.md)).

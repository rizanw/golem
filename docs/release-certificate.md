---
title: "Release certificate"
group: Security & Privacy
order: 51
---

Every Golem release is signed with one certificate, the Golem release certificate. `golem install` checks that every program carries it before copying anything, and macOS ties the Input Monitoring permission to it. That's why the permission survives every [upgrade](./upgrade.md).

## Check the certificate on your Mac

The certificate's SHA-256 fingerprint is:

```
1e5df57b7f3c232869219dfa5556287e37e2fb39495014e06ffa8a9cc7611af3
```

Extract the installed agent's signing certificate and hash it:

```sh
codesign -d --extract-certificates=/tmp/golem "/Library/Application Support/Golem/GolemAgent.app" && shasum -a 256 /tmp/golem0
```

The first value printed should match the fingerprint above. If it doesn't, the Mac is running a local build or something that isn't a Golem release.

## If the certificate is replaced

If the certificate's private key is ever leaked or lost, a security advisory goes out on the repository along with a release signed with a new certificate. The steps to move to it, including granting Input Monitoring again, are in the [security policy](https://github.com/rizanw/golem/blob/main/SECURITY.md#if-the-release-certificate-is-replaced).

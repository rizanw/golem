# Security policy

Golem runs a root service, changes firewall rules and serves a password-protected web console. A security bug here can hurt people, so we take every report seriously and are grateful for each one.

## Reporting a vulnerability

**Please don't open a public issue for a security problem.**

Report it privately through GitHub: open the repository's **Security** tab and click **Report a vulnerability** ([direct link](https://github.com/rizanw/golem/security/advisories/new)).

Please include:

- what an attacker can do, and from where (local user, local network, tailnet, internet);
- steps to reproduce;
- the Golem version or commit, the macOS version and the Mac model.

You should hear back within a week. We'll keep you posted while we work on a fix, and we'll credit you in the advisory unless you'd rather we didn't.

## Supported versions

Only the latest release gets security fixes. Upgrade with `brew upgrade golem`, then `sudo /opt/homebrew/bin/golem install` ([how](docs/upgrade.md)).

## Release certificate

Every release is signed with one self-signed Golem release certificate, and `golem install` refuses to copy programs that are not validly signed. Its SHA-256 fingerprint is:

```
1e5df57b7f3c232869219dfa5556287e37e2fb39495014e06ffa8a9cc7611af3
```

To check that the Golem installed on your Mac carries it, extract the agent's signing certificate and hash it:

```sh
codesign -d --extract-certificates=/tmp/golem "/Library/Application Support/Golem/GolemAgent.app" && shasum -a 256 /tmp/golem0
```

The first value printed should match the fingerprint above. If it doesn't, you are running a local build or something that isn't a Golem release.

### If the release certificate is replaced

If the certificate's private key is ever leaked or lost, we publish a security advisory on this repository and ship a release signed with a new certificate. Watch the repository's releases or advisories to hear about it. macOS ties the Input Monitoring permission to the certificate, so after that release you need to grant it again:

1. Upgrade and install the new release:

   ```sh
   brew upgrade golem
   sudo /opt/homebrew/bin/golem install
   ```

2. Clear the old Input Monitoring permission, which still names the old certificate:

   ```sh
   sudo tccutil reset ListenEvent xyz.rzndwb.golem.agent
   ```

3. Connect with Screen Sharing (or sit at the Mac), open System Settings > Privacy & Security > Input Monitoring and turn on **GolemAgent** again.

4. Check the new fingerprint, published in the advisory and on this page, with the command above.

## Scope

We especially want to hear about:

- getting control of the daemon (the control socket or the web console) without being root or the owner;
- bypassing the web console login, session or request checks;
- Golem leaving a Mac reachable when remote access is off, or unreachable when it is on;
- Golem leaking the heartbeat URL or the console password;
- Golem failing to restore a system setting it changed.

Some trade-offs are deliberate and documented, so they aren't vulnerabilities on their own. For example, the console is plain HTTP on the local network ([why](docs/web-console-security.md)), and the local build keychain has a fixed default password ([why](CONTRIBUTING.md#code-signing)). That password covers only builds you make yourself; releases are signed with the release certificate, which never touches that keychain.

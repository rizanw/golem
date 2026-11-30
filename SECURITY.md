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

Golem has not had a stable release yet. Only the latest commit on `main` gets security fixes.

## Scope

We especially want to hear about:

- getting control of the daemon (the control socket or the web console) without being root or the owner;
- bypassing the web console login, session or request checks;
- Golem leaving a Mac reachable when remote access is off, or unreachable when it is on;
- Golem leaking the heartbeat URL or the console password;
- Golem failing to restore a system setting it changed.

Some trade-offs are deliberate and documented, so they aren't vulnerabilities on their own. For example, the console is plain HTTP on the local network ([why](docs/web-console-security.md)), and the build keychain has a fixed default password ([why](docs/install.md#code-signing)).

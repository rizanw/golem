# Security policy

Golem runs a root daemon, changes firewall rules and serves a password-protected web console, so security reports matter a great deal to us.

## Reporting a vulnerability

**Do not open a public issue for a security problem.**

Report it privately through GitHub: open the repository's **Security** tab and click **Report a vulnerability** ([direct link](https://github.com/rizanw/golem/security/advisories/new)).

Please include:

- what an attacker can do, and from where (local user, local network, tailnet, internet);
- steps to reproduce;
- the Golem version or commit, the macOS version and the Mac model.

You should get a first reply within a week. We will keep you updated while we work on a fix and credit you in the advisory unless you ask us not to.

## Supported versions

Golem has not had a stable release yet. Only the latest commit on `main` gets security fixes.

## Scope

Examples of what we want to hear about:

- getting control of the daemon (the control socket or the web console) without being root or the owner;
- bypassing the web console login, session or request checks;
- Golem leaving a Mac reachable when remote access is off, or unreachable when it is on;
- Golem leaking the heartbeat URL or the console password;
- Golem failing to restore a system setting it changed.

Known trade-offs are documented in the README and are not vulnerabilities on their own. For example: the console is plain HTTP on the local network, and the build keychain has a fixed default password.

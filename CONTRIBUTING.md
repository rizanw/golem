# Contributing to Golem

Thanks for helping. You can contribute bug reports, fixes, documentation and features.

## Before you start

- **Questions and ideas:** start a thread in [Discussions](https://github.com/rizanw/golem/discussions).
- **Bugs:** open an [issue](https://github.com/rizanw/golem/issues) and include the output of `golem check` and `golem status`.
- **Larger changes:** open an issue or discussion first so we can agree on the approach before you write code.
- **Security problems:** do not open a public issue. Follow [SECURITY.md](SECURITY.md).

## Development setup

You need an Apple Silicon Mac with macOS 26 or 27 and a Swift 6 toolchain (Xcode 16 or later, or the Command Line Tools).

```sh
git clone https://github.com/rizanw/golem.git
cd golem
swift build
swift test
```

The repository has three executables and two libraries:

| Target | Role |
|---|---|
| `GolemCore` | Pure logic and models with no system calls: state, transitions, policies, protocol. Unit tested. |
| `GolemSystem` | Adapters for macOS: pmset, IOKit, pf, Tailscale, launchd, IPC. |
| `golemd` | Root daemon: controller, battery guard, remote access, heartbeat, web server. |
| `golem-agent` | Per-user agent in `GolemAgent.app`: the display, input and microphone protections. |
| `golem` | Command-line client. |

Put logic in `GolemCore` when you can, and keep `GolemSystem` thin, so the behaviour can be tested without root or real hardware.

## Tests

Tests use [Swift Testing](https://developer.apple.com/documentation/testing) (`import Testing`), not XCTest.

```sh
swift test                                      # everything
swift test --filter GolemCoreTests              # unit tests only
GOLEM_LIVE_TAILSCALE=1 swift test --filter Tailscale   # also run the live Tailscale test
```

The tests do not need root and do not change your system settings: the integration tests run the daemon, CLI and installer against fakes and a temporary install root. Keep it that way. A new test must not call `pmset`, `pfctl`, `launchctl` or real hardware.

Add or update tests for every behaviour change.

## Trying a build on your Mac

```sh
./scripts/build.sh
sudo ./dist/golem install
```

To point the CLI at a daemon you are running yourself without installing it, set `GOLEM_SOCKET` to that daemon's socket path. See the README for what install changes on your system.

## Pull requests

- Keep each pull request focused on one change.
- Make sure `swift build` and `swift test` pass.
- Update `README.md` when you change a command, a default or anything Golem does to the system.
- Write commit messages in the [Conventional Commits](https://www.conventionalcommits.org) style used in the history, with a scope where it helps:
  - `feat(remote): ...`
  - `fix(uninstall): ...`
  - `test(core): ...`
  - `docs: ...`
  - `refactor: ...`
- Explain in the pull request description what changed and how you tested it, especially on real hardware.

### Changes that need extra care

Golem runs as root and changes power and firewall settings, so reviewers look closely at changes to:

- what Golem writes to the system (pmset, pf rules, launchd, files under `/Library`);
- restoring settings when headless mode turns off or Golem is uninstalled;
- the web console's authentication, sessions and request checks;
- anything that could lock the owner out of a Mac they cannot physically reach.

## Licensing of contributions

By submitting a contribution, you agree that it is licensed under the project's [license](LICENSE).

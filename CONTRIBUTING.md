# Contributing to Golem

Thanks for wanting to help. Bug reports, fixes, documentation and features are all welcome, and this page tells you how to get started.

## Before you start

- **Questions and ideas:** start a thread in [Discussions](https://github.com/rizanw/golem/discussions).
- **Bugs:** open an [issue](https://github.com/rizanw/golem/issues) and include the output of `golem check` and `golem status`.
- **Larger changes:** open an issue or discussion first. Agreeing on the approach up front saves you from writing code that has to be redone.
- **Security problems:** please don't open a public issue. Follow [SECURITY.md](SECURITY.md) instead.

## Development setup

You need an Apple Silicon Mac with macOS 26 or 27 and a Swift 6 toolchain (Xcode 16 or later, or the Command Line Tools).

```sh
git clone https://github.com/rizanw/golem.git
cd golem
swift build
swift test
```

The code is split into two libraries and three executables:

| Target | Role |
|---|---|
| `GolemCore` | Pure logic and models with no system calls: state, transitions, policies, protocol. Unit tested. |
| `GolemSystem` | Adapters for macOS: pmset, IOKit, pf, Tailscale, launchd, IPC. |
| `golemd` | Root daemon: controller, battery guard, remote access, heartbeat, web server. |
| `golem-agent` | Per-user agent in `GolemAgent.app`: the display, input and microphone protections. |
| `golem` | Command-line client. |

Put logic in `GolemCore` whenever you can, and keep `GolemSystem` thin. That way the behaviour can be tested without root or real hardware.

## Tests

Tests use [Swift Testing](https://developer.apple.com/documentation/testing) (`import Testing`), not XCTest.

```sh
swift test                                      # everything
swift test --filter GolemCoreTests              # unit tests only
GOLEM_LIVE_TAILSCALE=1 swift test --filter Tailscale   # also run the live Tailscale test
```

The tests don't need root and never touch your system settings: the integration tests run the daemon, CLI and installer against fakes and a temporary install root. Please keep it that way. A new test must not call `pmset`, `pfctl`, `launchctl` or real hardware.

Every behaviour change comes with new or updated tests.

## Trying a build on your Mac

```sh
./scripts/build.sh
sudo ./dist/golem install
```

To point the CLI at a daemon you started yourself, without installing it, set `GOLEM_SOCKET` to that daemon's socket path. Before you install on your own Mac, read [What Golem changes on your Mac](docs/what-golem-changes.md).

## Pull requests

- Keep each pull request focused on one change.
- Make sure `swift build` and `swift test` pass.
- When you change a command, a default or anything Golem does to the system, update the matching page in `docs/` and the same section of `README.md`. The install snippet and the Mac support table live in `docs/install.md` and `docs/what-golem-changes.md`; copy any change to them into the README word for word, because the site build checks that the copies match.
- Write commit messages in the [Conventional Commits](https://www.conventionalcommits.org) style used in the history, with a scope where it helps:
  - `feat(remote): ...`
  - `fix(uninstall): ...`
  - `test(core): ...`
  - `docs: ...`
  - `refactor: ...`
- In the pull request description, say what changed and how you tested it, especially if you tried it on real hardware.

### Changes that need extra care

Golem runs as root and changes power and firewall settings, so reviewers take extra time over changes to:

- what Golem writes to the system (pmset, pf rules, launchd, files under `/Library`);
- restoring settings when headless mode turns off or Golem is uninstalled;
- the web console's authentication, sessions and request checks;
- anything that could lock the owner out of a Mac they cannot physically reach.

## The website

The site at [golem.rzndwb.xyz](https://golem.rzndwb.xyz) lives in `site/` and is built from `docs/` and `README.md`. To work on it, use the Node version in `site/.nvmrc`:

```sh
cd site
npm ci
npm run dev      # local preview
npm run build    # the same build the publish workflow runs
```

The `Site` workflow (`.github/workflows/site.yml`) builds the site on every pull request and on every push to `main`. Only a push to `main` deploys it. If the build or the deploy fails, the last good version stays live.

### One-time GitHub Pages setup

The workflow can't change these settings, so a maintainer sets them once:

1. In the repository's **Settings → Pages**, set **Source** to **GitHub Actions**.
2. In the same page, set **Custom domain** to `golem.rzndwb.xyz`. Don't add a `CNAME` file to the repo; `deploy-pages` ignores it.
3. At the DNS provider for `rzndwb.xyz`, add the record `CNAME golem → rizanw.github.io`.
4. Once GitHub has checked the domain and issued the certificate, turn on **Enforce HTTPS**, so plain HTTP redirects to HTTPS.

## Licensing of contributions

By submitting a contribution, you agree that it is licensed under the project's [license](LICENSE).

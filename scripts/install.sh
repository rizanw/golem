#!/bin/bash
# Install Golem from source with one command:
#
#   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/rizanw/golem/main/scripts/install.sh)"
#
# What it does, in order:
#   1. Checks the Mac: Apple Silicon, macOS 15 or later, run from your own account (not root).
#   2. Checks for git and a Swift 6 toolchain (Xcode or the Command Line Tools).
#   3. Clones Golem into a temporary folder and builds it with scripts/build.sh,
#      which signs it with your local "Golem Local Signing" certificate.
#   4. Runs `sudo golem install` from the build output; sudo asks for your password here.
#   5. Deletes the temporary folder.
#
# Running it again updates an existing install: `golem install` replaces the program
# files and keeps your state and settings.
#
# Environment:
#   GOLEM_REF   branch or tag to build (default: main)
#   GOLEM_REPO  git URL to clone (default: https://github.com/rizanw/golem.git)
#   Every build.sh variable (GOLEM_SIGN_IDENTITY, GOLEM_VERSION, ...) passes through.
#
# The whole script sits in main(), called on the last line, so a download cut short
# runs nothing.
set -euo pipefail

main() {
    local repo="${GOLEM_REPO:-https://github.com/rizanw/golem.git}"
    local ref="${GOLEM_REF:-main}"

    log() { printf '==> %s\n' "$*" >&2; }
    die() { printf 'golem install: %s\n' "$*" >&2; exit 1; }

    # --- 1. The Mac
    [[ "$(uname -s)" == "Darwin" ]] || die "Golem runs on macOS only."
    # uname -m says x86_64 under Rosetta, so ask the hardware directly.
    [[ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" == "1" ]] \
        || die "Golem needs an Apple Silicon Mac."
    local os_major
    os_major="$(sw_vers -productVersion | cut -d. -f1)"
    (( os_major >= 15 )) || die "Golem needs macOS 15 or later (this Mac runs $(sw_vers -productVersion))."
    # Golem records whoever runs sudo as its owner, and the signing keychain lives in
    # your home folder, so the build must run as you.
    (( EUID != 0 )) || die "run this from your own account, not as root or with sudo; it asks for sudo itself when it needs it."

    # --- 2. Tools
    if ! xcode-select -p >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
        die "the Xcode Command Line Tools are missing. Install them with \`xcode-select --install\`, then run this again."
    fi
    command -v swift >/dev/null 2>&1 \
        || die "no Swift toolchain found. Install Xcode or the Command Line Tools (\`xcode-select --install\`), then run this again."
    local swift_major
    swift_major="$(swift --version 2>/dev/null | sed -nE 's/.*Swift version ([0-9]+)\..*/\1/p' | head -n1)"
    [[ -n "$swift_major" ]] && (( swift_major >= 6 )) \
        || die "Golem needs Swift 6 or later (found: ${swift_major:-unknown}). Update Xcode or the Command Line Tools, then run this again."

    # --- 3. Clone and build
    local work
    work="$(mktemp -d "${TMPDIR:-/tmp}/golem-install.XXXXXX")"
    # shellcheck disable=SC2064  # expand $work now: it is local to main
    trap "rm -rf '$work'" EXIT

    log "cloning $repo ($ref)"
    git clone --quiet --depth 1 --branch "$ref" "$repo" "$work/golem"

    log "building (the first build takes a few minutes)"
    GOLEM_DIST="$work/dist" "$work/golem/scripts/build.sh"

    # --- 4. Install
    log "installing; sudo may ask for your password"
    sudo "$work/dist/golem" install

    log "Golem is installed."
    cat >&2 <<'EOF'

Next steps:
  1. Open System Settings > Privacy & Security > Input Monitoring and turn on GolemAgent.
  2. Run `golem check` to see what Golem still needs.
  3. Run `golem on` to turn on headless mode.

To remove Golem later: sudo golem uninstall
EOF
}

main "$@"

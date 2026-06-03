#!/bin/bash
# Build and sign Headless Mac.
#
# Produces in dist/:
#   headlessd, headless, HeadlessMacAgent.app, com.headlessmac.{daemon,agent}.plist
#   Install from there with: sudo ./dist/headless install
#
# Signing:
#   - HEADLESS_SIGN_IDENTITY set: sign with that identity (Developer ID name or SHA-1 hash).
#   - otherwise: create a local self-signed code-signing certificate once, in a dedicated
#     keychain, and reuse it on every later build so the designated requirement stays
#     stable and the Input Monitoring grant survives rebuilds.
#   Ad-hoc signing is never used.
#
# Works over SSH: the dedicated keychain has a known password and is unlocked here,
# so no GUI prompt is needed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="${HEADLESS_DIST:-$ROOT/dist}"
APP_NAME="HeadlessMacAgent.app"
BUNDLE_ID="com.headlessmac.agent"
VERSION="${HEADLESS_VERSION:-0.1.0}"

CERT_CN="${HEADLESS_LOCAL_CERT_CN:-HeadlessMac Local Signing}"
KEYCHAIN="${HEADLESS_KEYCHAIN:-$HOME/Library/Keychains/headless-mac-signing.keychain-db}"
KEYCHAIN_PASSWORD="${HEADLESS_KEYCHAIN_PASSWORD:-headless-mac-local}"
OPENSSL=/usr/bin/openssl   # LibreSSL: writes PKCS#12 that `security import` accepts.

log() { printf '==> %s\n' "$*" >&2; }
die() { printf 'build.sh: %s\n' "$*" >&2; exit 1; }

# --- 1. Release build
log "swift build -c release"
cd "$ROOT"
swift build -c release
BIN="$(swift build -c release --show-bin-path)"
for p in headlessd headless headless-agent; do
    [[ -x "$BIN/$p" ]] || die "missing build product $BIN/$p"
done

# --- 2. Stage and bundle
log "staging into $DIST"
rm -rf "$DIST"
mkdir -p "$DIST/$APP_NAME/Contents/MacOS"
cp "$BIN/headlessd" "$BIN/headless" "$DIST/"
cp "$BIN/headless-agent" "$DIST/$APP_NAME/Contents/MacOS/headless-agent"
# launchd plists, read by `sudo ./dist/headless install` from its own directory.
for plist in "$ROOT"/Resources/launchd/*.plist; do
    plutil -lint "$plist" >/dev/null || die "invalid plist $plist"
    cp "$plist" "$DIST/"
done

cat > "$DIST/$APP_NAME/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>HeadlessMacAgent</string>
    <key>CFBundleExecutable</key>
    <string>headless-agent</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF
plutil -lint "$DIST/$APP_NAME/Contents/Info.plist" >/dev/null

# --- 3. Resolve the signing identity
KEYCHAIN_ARGS=()

# SHA-1 of the self-signed cert in our keychain, or empty. No -v: an untrusted
# self-signed identity is hidden by -v, which would mint a new cert every run.
local_identity_hash() {
    [[ -f "$KEYCHAIN" ]] || return 0
    security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null \
        | awk -v cn="\"$CERT_CN\"" 'index($0, cn) { print $2; exit }'
}

ensure_keychain() {
    if [[ ! -f "$KEYCHAIN" ]]; then
        log "creating keychain $KEYCHAIN"
        security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
    fi
    security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
    security set-keychain-settings "$KEYCHAIN"   # no auto-lock timeout
}

create_local_cert() {
    log "creating self-signed certificate \"$CERT_CN\" (once)"
    local tmp; tmp="$(mktemp -d)"
    cat > "$tmp/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $CERT_CN
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF
    "$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -config "$tmp/cert.cnf" -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
    local p12pass="headless"
    "$OPENSSL" pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
        -name "$CERT_CN" -passout "pass:$p12pass" -out "$tmp/id.p12"
    security import "$tmp/id.p12" -k "$KEYCHAIN" -P "$p12pass" -T /usr/bin/codesign >/dev/null
    # Let codesign use the key without a GUI prompt.
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
        -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
    rm -rf "$tmp"
}

if [[ -n "${HEADLESS_SIGN_IDENTITY:-}" ]]; then
    IDENTITY="$HEADLESS_SIGN_IDENTITY"
    log "signing with HEADLESS_SIGN_IDENTITY"
    TIMESTAMP_ARGS=(--timestamp)
else
    ensure_keychain
    IDENTITY="$(local_identity_hash)"
    if [[ -z "$IDENTITY" ]]; then
        create_local_cert
        IDENTITY="$(local_identity_hash)"
    else
        log "reusing self-signed certificate \"$CERT_CN\""
    fi
    KEYCHAIN_ARGS=(--keychain "$KEYCHAIN")
    TIMESTAMP_ARGS=(--timestamp=none)
fi

# Never ad-hoc: refuse empty or "-".
[[ -n "$IDENTITY" && "$IDENTITY" != "-" ]] || die "no signing identity resolved; refusing ad-hoc signing"
log "identity: $IDENTITY"

# --- 4. Sign
sign() {
    local ident="$1" target="$2"
    codesign --force --options runtime "${TIMESTAMP_ARGS[@]}" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} \
        --identifier "$ident" --sign "$IDENTITY" "$target"
}
sign com.headlessmac.daemon "$DIST/headlessd"
sign com.headlessmac.cli    "$DIST/headless"
sign "$BUNDLE_ID"           "$DIST/$APP_NAME"

# --- 5. Verify
for t in "$DIST/headlessd" "$DIST/headless" "$DIST/$APP_NAME"; do
    codesign --verify --deep --strict "$t" || die "codesign verify failed: $t"
    if codesign -dv "$t" 2>&1 | grep -q 'Signature=adhoc'; then
        die "ad-hoc signature found on $t"
    fi
done
log "verified: codesign --verify --deep --strict $DIST/$APP_NAME"
log "done: $DIST"

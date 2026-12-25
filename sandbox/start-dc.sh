#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Start Desktop Commander's remote agent inside the sandbox, pinned and logged.
# Run as the agent user: bash /usr/local/lib/dc-sandbox/start-dc.sh [--install-only]
set -eu

PKG=@wonderwhy-er/desktop-commander
VERSION=0.3.6
INTEGRITY=sha512-Kx4szf2A3PZXLyJ1AUPb56qk6XX5VFZCBWygAWxIUXMW2eN6B6eQNNNHqJNO16Hm3+wyFB5z4Nby2tvBepag8g==
# This kit's frozen dependency tree, put here by setup-sandbox.sh. Root owns it, so the agent cannot change it.
LOCK=/usr/local/lib/dc-sandbox/locks/$VERSION/package-lock.json
ROOT="$HOME/dc"
DIR="$ROOT/$VERSION"
ENTRY="$DIR/node_modules/$PKG/dist/index.js"

[ "$(id -u)" -ne 0 ] || { echo "start-dc: do not run as root" >&2; exit 1; }

locked=$(node -e 'try{const l=require(process.argv[1]);const p=(l.packages||{})["node_modules/"+process.argv[2]]||{};console.log(p.version+" "+p.integrity)}catch(e){}' "$LOCK" "$PKG")
if [ "$locked" != "$VERSION $INTEGRITY" ]; then
    echo "start-dc: $LOCK has '$locked', not the pin; re-run New-DcSandbox.ps1" >&2
    exit 1
fi

installed_version() {
    node -e 'try{console.log(require(process.argv[1]).version)}catch(e){}' "$DIR/node_modules/$PKG/package.json"
}
# npm ci installs exactly the locked tree and checks every package against its hash. The copy of the lockfile
# beside the install is written last, so a half-finished install, or one from another lockfile, is redone.
# This does not detect edits the agent makes to its own installed files: it runs as the same user. The sandbox,
# not this check, is what contains it.
if [ "$(installed_version)" != "$VERSION" ] || ! cmp -s "$LOCK" "$DIR/installed-lock.json"; then
    mkdir -p "$DIR"
    rm -rf "$DIR/node_modules" "$DIR/installed-lock.json"
    printf '{"private":true,"name":"desktop-commander-pinned","version":"0.0.0","dependencies":{"%s":"%s"}}\n' "$PKG" "$VERSION" > "$DIR/package.json"
    cp "$LOCK" "$DIR/package-lock.json"
    # --ignore-scripts: skips install-time telemetry and Puppeteer's browser download;
    # ripgrep arrives as a normal platform package and needs no script.
    (cd "$DIR" && npm ci --ignore-scripts --no-audit --no-fund)
    [ "$(installed_version)" = "$VERSION" ] || { echo "start-dc: install of $VERSION is incomplete" >&2; exit 1; }
    cp "$LOCK" "$DIR/installed-lock.json"
fi
echo "start-dc: $PKG $VERSION installed and pinned"
[ "${1:-}" = "--install-only" ] && exit 0

sh /usr/local/lib/dc-sandbox/verify-sandbox.sh || { echo "start-dc: sandbox checks failed; not starting" >&2; exit 1; }

mkdir -p "$ROOT/logs"
LOG="$ROOT/logs/$(date -u +%Y%m%dT%H%M%SZ).log"
echo "start-dc: logging to $LOG; leave this window open"
cd "$HOME/work"
set +e
node "$ENTRY" remote 2>&1 | tee -a "$LOG"
status=${PIPESTATUS[0]}
echo "=== exited $status at $(date -u +%FT%TZ)" | tee -a "$LOG"
exit "$status"

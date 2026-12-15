#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Start Desktop Commander's remote agent inside the sandbox, pinned and logged.
# Run as the agent user: bash /usr/local/lib/dc-sandbox/start-dc.sh [--install-only]
set -eu

PKG=@wonderwhy-er/desktop-commander
VERSION=${DC_VERSION:-0.3.3}
INTEGRITY=${DC_INTEGRITY:-sha512-htFuEj7ndaQ206P/eQY6mAPx/JEhMoWN5oITlWiwBgXnW8Uw698Mkx0Yydr3O17i6uVMo1pr1mDBusPsThRYBA==}
ROOT="$HOME/dc"
DIR="$ROOT/$VERSION"
ENTRY="$DIR/node_modules/$PKG/dist/index.js"

[ "$(id -u)" -ne 0 ] || { echo "start-dc: do not run as root" >&2; exit 1; }

installed_version() {
    node -e 'try{console.log(require(process.argv[1]).version)}catch(e){}' "$DIR/node_modules/$PKG/package.json"
}

if [ "$(installed_version)" != "$VERSION" ]; then
    got=$(npm view "$PKG@$VERSION" dist.integrity)
    if [ "$got" != "$INTEGRITY" ]; then
        echo "start-dc: registry integrity '$got' does not match pin; not installing" >&2
        exit 1
    fi
    mkdir -p "$DIR"
    printf '{"private":true,"name":"dc-pinned","version":"0.0.0","dependencies":{"%s":"%s"}}\n' "$PKG" "$VERSION" > "$DIR/package.json"
    if [ -f "$ROOT/locks/$VERSION/package-lock.json" ]; then
        cp "$ROOT/locks/$VERSION/package-lock.json" "$DIR/"
        (cd "$DIR" && npm ci --ignore-scripts --no-audit --no-fund)
    else
        # --ignore-scripts: skips install-time telemetry and Puppeteer's browser download;
        # ripgrep arrives as a normal platform package and needs no script.
        (cd "$DIR" && npm install --save-exact --ignore-scripts --no-audit --no-fund)
        mkdir -p "$ROOT/locks/$VERSION"
        cp "$DIR/package-lock.json" "$ROOT/locks/$VERSION/"
    fi
fi
# Checked on every start, so a half-finished or altered install never runs.
locked=$(node -e 'try{const l=require(process.argv[1]);const p=(l.packages||{})["node_modules/"+process.argv[2]]||{};console.log(p.version+" "+p.integrity)}catch(e){}' "$DIR/package-lock.json" "$PKG")
if [ "$locked" != "$VERSION $INTEGRITY" ]; then
    rm -rf "$DIR/node_modules"
    echo "start-dc: lock entry '$locked' does not match pin; install removed, run again to reinstall" >&2
    exit 1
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

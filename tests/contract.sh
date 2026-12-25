#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Install the pinned tree into a temporary folder exactly as the kit does, then run contract.mjs against it.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd); root=$(dirname "$here")
version=$(sed -n 's/^VERSION=//p' "$root/sandbox/start-dc.sh")
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
cp "$root/windows/locks/$version/package-lock.json" "$tmp/"
printf '{"private":true,"name":"desktop-commander-pinned","version":"0.0.0","dependencies":{"@wonderwhy-er/desktop-commander":"%s"}}\n' "$version" > "$tmp/package.json"
cd "$tmp"
npm ci --ignore-scripts --no-audit --no-fund
node "$here/contract.mjs" node_modules/@wonderwhy-er/desktop-commander/dist/index.js "$version"

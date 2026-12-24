#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Install the doors inside the dc-sandbox distro. Run as root there. Turns nothing on.
# Undo: rm -rf /opt/doors /usr/local/bin/doors
set -euo pipefail
GATEWAY=v2.11.5     # github.com/sigbit/mcp-auth-proxy/v2, checked against Go's public checksum database
DC=0.3.6            # Desktop Commander, from this kit's frozen lockfile
lib=${DOORS_LIB:-/opt/doors}; here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
[ "$(id -u)" = 0 ] || { echo "install: run as root" >&2; exit 1; }
lock=$here/package-lock.json; [ -f "$lock" ] || lock=$here/../windows/locks/$DC/package-lock.json
[ -f "$lock" ] || { echo "install: the lockfile for $DC is missing" >&2; exit 1; }
node=$(dirname "$(dirname "$(readlink -f "$(command -v node)")")"); [ -x "$node/bin/node" ] || { echo "install: set up the sandbox first (Node is missing)" >&2; exit 1; }
need=(); for p in bwrap:bubblewrap jq:jq curl:curl go:golang-go nginx:nginx-light pgrep:procps openssl:openssl; do command -v "${p%%:*}" >/dev/null || need+=("${p#*:}"); done
export DEBIAN_FRONTEND=noninteractive
# Nothing may start by itself, so services are held back while packages install, and nginx is never run as a service.
if [ ${#need[@]} != 0 ]; then
  held=; [ -e /usr/sbin/policy-rc.d ] || { held=1; printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d; chmod 755 /usr/sbin/policy-rc.d; }
  apt-get update -q; r=0; apt-get install -y -q --no-install-recommends ca-certificates "${need[@]}" || r=$?
  [ -z "$held" ] || rm -f /usr/sbin/policy-rc.d; [ $r = 0 ] || exit $r
  case " ${need[*]} " in *" nginx-light "*) update-rc.d nginx disable >/dev/null 2>&1 || true ;; esac
fi
if ! command -v cloudflared >/dev/null; then   # the tunnel, from Cloudflare's signed package source; its key is pinned here
  key=/usr/share/keyrings/cloudflare-main.gpg
  curl -fsSL --proto "=https" https://pkg.cloudflare.com/cloudflare-main.gpg -o "$key"
  echo "1bd95f4082b320d541bee351560fc2765aa9f9cd8efa4c9e32135e63f252721d  $key" | sha256sum -c - || { rm -f "$key"; echo "install: Cloudflare's key is not the expected one" >&2; exit 1; }
  echo "deb [signed-by=$key] https://pkg.cloudflare.com/cloudflared any main" > /etc/apt/sources.list.d/cloudflared.list
  apt-get update -q; apt-get install -y -q --no-install-recommends cloudflared
fi
tmp=$(mktemp -d); trap 'chmod -R u+w "$tmp"; rm -rf "$tmp"' EXIT
echo "Building the sign-in gateway. This takes a few minutes."
env -u GONOSUMDB -u GONOSUMCHECK -u GOFLAGS -u GOINSECURE -u GOPRIVATE HOME="$tmp" GOPATH="$tmp/go" GOBIN="$tmp/bin" GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org GOTOOLCHAIN=auto \
  go install "github.com/sigbit/mcp-auth-proxy/v2@$GATEWAY"
mkdir "$tmp/dc"; cp "$lock" "$tmp/dc/package-lock.json"
printf '{"name":"desktop-commander-pinned","version":"0.0.0","private":true,"dependencies":{"@wonderwhy-er/desktop-commander":"%s"}}\n' "$DC" > "$tmp/dc/package.json"
(cd "$tmp/dc" && HOME=$tmp "$node/bin/npm" ci --ignore-scripts --no-audit --no-fund)
install -d -m 755 "$lib" "$lib/bin"; rm -rf "$lib/dc" "$lib/node"
install -m 755 "$tmp/bin/mcp-auth-proxy" "$lib/bin/"; cp -r "$tmp/dc" "$lib/dc"; 
# Debian's own Node lives in /usr, which the sandbox already sees; anything else is copied in.
if [ "$node" = /usr ]; then install -d "$lib/node/bin"; ln -s /usr/bin/node "$lib/node/bin/node"; else cp -r "$node" "$lib/node"; fi
install -m 755 "$here"/{doors,door-outer,door-inner,front,test-doors,test-signin}.sh "$lib/"
chown -R root:root "$lib"; chmod -R u=rwX,go=rX "$lib"
[ "$lib" != /opt/doors ] || ln -sf "$lib/doors.sh" /usr/local/bin/doors
echo "Installed. Nothing is on. Now, as the ordinary user: $lib/test-doors.sh"

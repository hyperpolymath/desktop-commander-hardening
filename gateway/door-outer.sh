#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Runs one open door: the front, the sign-in gateway, and a watch for new secret files. When any of them ends,
# the whole door closes. Started by doors.sh, never by hand:  door-outer.sh <~/.doors/NAME/data>, key in $PASSWORD
set -euo pipefail
d=${1%/data}; n=$(basename "$d"); conf=$d/$n.conf; lib=${DOORS_LIB:-/opt/doors}; me=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
get() { sed -n "s/^$1=//p" "$conf" | tail -n 1; }
key=$PASSWORD; unset PASSWORD; umask 077; mkdir -p "$d/tmp"
say() { jq -nc --arg d "$n" --arg w "$1" '{time: (now | todate), door: $d, closed: $w}' >> "$d/log"; echo "door-outer: closed: $1" >&2; }
found() { "$me/door-inner.sh" --list "$(get folder)" | LC_ALL=C sort -z | base64 -w0; }
# Secret files are covered over as the door opens. One that turns up later, or is saved again as a new file, is
# not covered, so the door closes; opening it again covers the file.
watch() { local before=$1 now new t miss=0
  while kill -0 $$ 2>/dev/null; do t=$SECONDS   # as long as this script itself runs
    if now=$(found 2>/dev/null); then miss=0; else miss=$((miss + 1)); [ $miss -lt 5 ] || { say "the folder can no longer be checked"; return; }; sleep 1; continue; fi
    new=$(LC_ALL=C comm -z -13 <(base64 -d <<<"$before") <(base64 -d <<<"$now") | head -z -n 1 | tr -d '\0')
    [ -z "$new" ] || { say "a protected file appeared: ${new#* }"; return; }
    sleep $((1 + 4 * (SECONDS - t))); done; }
"$me/front.sh" "$conf" "$d" > "$d/front.nginx"
if [ "$(get server)" = files ]; then before=$(found) || { say "the folder cannot be checked"; exit 1; }; watch "$before" & fi
setpriv --pdeathsig TERM nginx -e "$d/front.log" -p "$d" -c "$d/front.nginx" &
PASSWORD=$key setpriv --pdeathsig TERM "$lib/bin/mcp-auth-proxy" --listen "127.0.0.1:$(($(get port) + 1000))" --no-auto-tls --external-url "$(get address)" \
  --data-path "$d/data" --repository-backend local --consent-title "Door: $n" \
  --consent-description "For $(get return). Folder $(get folder). Writing: $(get write). Commands: $(get commands)." \
  -- "$me/door-inner.sh" "$conf" "$d/log" &
unset key; wait -n || true
trap : TERM; kill -TERM 0; sleep 1; kill -KILL 0

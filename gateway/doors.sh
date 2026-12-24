#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# One door per AI, each with its own address, key, folder and off switch. Everything is off until you turn it on,
# and nothing starts by itself after a restart.
#
#   doors.sh new NAME https://ADDRESS FOLDER AI   make a door, read only, no commands. AI: claude, chatgpt or a web host
#   doors.sh key NAME                          show its key (type it only into the gateway's own sign-in page)
#   doors.sh on NAME | off [NAME]              off with no name closes every door and the tunnel
#   doors.sh forget NAME                       close it and cancel everything signed in through it; makes a new key
#   doors.sh status | log NAME
#   doors.sh tunnel token | on | off           let the internet reach the doors that are on (Cloudflare Tunnel)
#
# To allow writing or commands, edit ~/.doors/NAME/NAME.conf (write=yes, commands=yes), then turn it off and on.
set -euo pipefail
home=$HOME/.doors; lib=${DOORS_LIB:-/opt/doors}; self=$(readlink -f "${BASH_SOURCE[0]}"); me=$(dirname "$self")
die() { echo "doors: $*" >&2; exit 1; }
umask 077; mkdir -p "$home"
name() { [[ ${1:-} =~ ^[a-z][a-z0-9-]{0,30}$ ]] || die "a door name is small letters, digits and dashes"; n=$1; d=$home/$n; [ "${2:-}" = new ] || [ -f "$d/$n.conf" ] || die "no door called $n"; }
get() { sed -n "s/^$1=//p" "$d/$n.conf" | tail -n 1; }
# The process is known by the door folder in its command line, which is there from its first moment to its last.
pid() { local p; p=$(cat "$d/pid" 2>/dev/null) && [ -n "$p" ] && kill -0 "$p" 2>/dev/null && { tr "\0" "\n" < "/proc/$p/cmdline"; } 2>/dev/null | grep -cxF -- "$d/data" >/dev/null && echo "$p"; }
answers() { local a; a=$(get address); curl -s --noproxy "*" -m 2 -o /dev/null -w "%{http_code}" -H "Host: ${a#*://}" -X POST "http://127.0.0.1:$(($(get port) + ${1:-0}))/mcp" -d "{}" || true; }
newkey() { head -c 24 /dev/urandom | base64 | tr '+/' '-_' > "$d/key"; }
close() { local p; if p=$(pid); then kill -- "-$p" 2>/dev/null || true; for _ in $(seq 30); do kill -0 -- "-$p" 2>/dev/null || break; sleep 0.1; done; kill -9 -- "-$p" 2>/dev/null || true; fi
  # Say "off" only when nothing answers there any more.
  for _ in $(seq 20); do [ "$(answers)$(answers 1000)" = 000000 ] && { rm -f "$d/pid"; echo "$n is off"; return 0; }; sleep 0.1; done
  echo "doors: WARNING: something still answers at $n, port $(get port). Stop it by hand." >&2; return 1; }
tunnel_off() { local p; p=$(cat "$home/tunnel.pid" 2>/dev/null || true); if [ -n "$p" ] && { tr "\0" "\n" < "/proc/$p/cmdline"; } 2>/dev/null | grep -cxF -- "$home/tunnel.token" >/dev/null; then kill "$p"; for _ in $(seq 50); do kill -0 "$p" 2>/dev/null || break; sleep 0.1; done; kill -9 "$p" 2>/dev/null || true; fi; rm -f "$home/tunnel.pid"; }
case ${1:-} in
  new) name "${2:-}" new; [ $# -ge 5 ] || die "usage: doors.sh new NAME https://ADDRESS FOLDER claude|chatgpt|HOST"
    [ ! -e "$d" ] || die "$n already exists"
    [[ $3 =~ ^https://[a-z0-9.-]+$ || $3 =~ ^http://localhost:[0-9]+$ ]] || die "the address looks like https://claude.example.net"
    [ -d "$4" ] || die "no such folder: $4"; [[ $4 != *$'\n'* ]] || die "odd folder name"
    case $5 in claude) back="claude.ai claude.com" ;; chatgpt) back=chatgpt.com ;; *) back=${*:5} ;; esac
    for h in $back; do [[ $h =~ ^[a-z0-9-]+(\.[a-z0-9-]+)+$ ]] || die "the AI is claude, chatgpt or a web host such as ai.example.com"; done
    port=18100; while grep -qsx "port=$port" "$home"/*/*.conf; do port=$((port + 1)); done
    mkdir "$d"; printf 'address=%s\nport=%s\nserver=files\nfolder=%s\nwrite=no\ncommands=no\nreturn=%s\n' "$3" "$port" "$(realpath -e -- "$4")" "$back" > "$d/$n.conf"; newkey
    echo "made $n: read only, no commands, off. Turn it on with: doors.sh on $n" ;;
  key) name "${2:-}"; [ -t 1 ] || [ "${DOORS_TEST:-}" = 1 ] || die "a key is shown on a terminal only"; cat "$d/key" ;;
  on) name "${2:-}"; ! pid >/dev/null || die "$n is already on"; [ "$(answers)$(answers 1000)" = 000000 ] || die "something else is using port $(get port) or $(($(get port) + 1000))"
    [ -n "$(get return)" ] || die "$n.conf does not say which AI it is for (return=)"
    # Its own process group, a bare environment, this computer only. The key goes in by environment, so it is not in the process list.
    k=$(cat "$d/key")
    ( for v in $(compgen -e); do unset "$v" 2>/dev/null || true; done; PASSWORD=$k PATH=$lib/bin:$lib/node/bin:/usr/sbin:/usr/bin:/bin HOME=${home%/.doors} DOORS_LIB=$lib
      export PASSWORD PATH HOME DOORS_LIB
      exec setsid "$me/door-outer.sh" "$d/data" > "$d/gateway.log" 2>&1 < /dev/null ) &
    p=$!; echo "$p" > "$d/pid"
    for _ in $(seq 150); do [ "$(answers)" = 401 ] && pid >/dev/null && { echo "$n is on, and refuses callers with no key"; exit 0; }; kill -0 "$p" 2>/dev/null || break; sleep 0.2; done
    tail -n 5 "$d/gateway.log" >&2; close >&2 || true; die "$n did not start" ;;
  off) if [ -n "${2:-}" ]; then name "$2"; close; else tunnel_off; left=0; for c in "$home"/*/*.conf; do [ -f "$c" ] || continue; n=$(basename "$c" .conf); d=$home/$n; close || left=1; done; [ $left = 0 ] || exit 1; echo "everything is off"; fi ;;
  forget) name "${2:-}"; close; rm -rf -- "${d:?}/data"; newkey; echo "$n: every sign-in is cancelled and there is a new key" ;;
  tunnel) case ${2:-} in
      token) [ -t 0 ] || die "paste the token on a terminal"; read -rsp "Paste the token, or the whole install command, from Cloudflare (it will not show): " k; echo; k=${k##* }; [[ $k =~ ^[A-Za-z0-9+/=_-]{60,}$ ]] || die "that does not look like a tunnel token"; printf %s "$k" > "$home/tunnel.token"; echo "saved" ;;
      on) [ -s "$home/tunnel.token" ] || die "first: doors.sh tunnel token"; tunnel_off; command -v cloudflared >/dev/null || die "cloudflared is not installed"
        setsid cloudflared tunnel --no-autoupdate run --token-file "$home/tunnel.token" > "$home/tunnel.log" 2>&1 < /dev/null &
        echo $! > "$home/tunnel.pid"; sleep 3; kill -0 "$(cat "$home/tunnel.pid")" 2>/dev/null || { tail -n 3 "$home/tunnel.log" >&2; die "the tunnel did not start"; }; echo "the tunnel is on" ;;
      off) tunnel_off; echo "the tunnel is off" ;;
      *) die "tunnel token, on or off" ;; esac ;;
  status) for c in "$home"/*/*.conf; do [ -f "$c" ] || continue; n=$(basename "$c" .conf); d=$home/$n; printf '%-20s %-4s %s  write=%s commands=%s  %s\n' "$n" "$(pid >/dev/null && echo ON || echo off)" "$(get address)" "$(get write)" "$(get commands)" "$(get folder)"; pid >/dev/null || jq -r 'select(.closed) | "    closed itself at \(.time): \(.closed)"' "$d/log" 2>/dev/null | tail -n 1 || true; done ;;
  log) name "${2:-}"; [ -f "$d/log" ] && cat "$d/log" ;;
  *) sed -n "/^# One door per AI/,/^set /{/^#/s/^# \{0,1\}//p}" "$self"; exit 2 ;;
esac

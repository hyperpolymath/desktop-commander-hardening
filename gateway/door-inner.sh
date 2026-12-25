#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# What stands behind one door: a tool filter, then the MCP server in a bubblewrap sandbox.
# Started by the sign-in gateway, never by hand:  door-inner.sh <door.conf> <log file>
#
# Two independent limits. The filter passes only the tools the door allows, and the sandbox contains only
# the named folders, so "..", links and a misbehaving server have nothing else to reach.
set -euo pipefail
# Key stores, browser profiles and secret files, in any mix of capitals. This one list is used three times: to cover
# them over in the sandbox, to refuse a call that names one, and to notice a new one (door-inner.sh --list FOLDER).
DIRS=(.ssh .gnupg .aws .azure .kube .docker .config .password-store .mozilla gcloud 'User Data' Firefox keyrings .doors)
FILES=(.env '.env.*' .netrc .git-credentials .npmrc .pypirc '*.kdbx' '*.pem' '*.key' '*.pfx' '*.p12' '*.ppk' 'id_rsa*' 'id_ed25519*' 'id_ecdsa*')
any() { local o=(); for x; do o+=(-o -iname "$x"); done; printf '%s\0' "${o[@]:1}"; }
protected() { local a b; mapfile -d '' -t a < <(any "${DIRS[@]}"); mapfile -d '' -t b < <(any "${FILES[@]}")
  find "$1" \( -type d \( "${a[@]}" \) -prune -printf 'd%i %P\0' \) -o \( ! -type d ! -type l \( "${b[@]}" \) -printf 'f%i %P\0' \); }
if [ "$1" = --list ]; then protected "$2"; exit; fi
names=$(printf '%s\n' "${DIRS[@]}" "${FILES[@]}" | sed 's/\./\\./g; s/\*/[^\/]*/g' | paste -sd '|')
if [ "$1" = --names ]; then printf %s "$names"; exit; fi
conf=$1 log=$2; lib=${DOORS_LIB:-/opt/doors}
get() { sed -n "s/^$1=//p" "$conf" | tail -n 1; }
server=$(get server) write=$(get write) commands=$(get commands) folder=$(get folder)
die() { echo "door: $*" >&2; exit 1; }

READ='read_file read_multiple_files list_directory get_file_info start_search get_more_search_results stop_search list_searches'
WRITE='write_file edit_block create_directory move_file write_pdf'
RUN='start_process read_process_output interact_with_process force_terminate list_sessions'
args=(--unshare-all --die-with-parent --new-session --clearenv --cap-drop ALL --ro-bind /usr /usr --symlink usr/bin /bin
      --symlink usr/lib /lib --symlink usr/lib64 /lib64 --ro-bind-try /etc/alternatives /etc/alternatives
      --ro-bind "$lib" "$lib" --proc /proc --dev /dev --size 268435456 --tmpfs /dev/shm --remount-ro /dev
      --size 268435456 --tmpfs /tmp --size 268435456 --tmpfs /home --dir /home/door
      --setenv HOME /home/door --setenv PATH "$lib/node/bin:/usr/bin:/bin" --setenv LANG C.UTF-8)

case $server in
  files)
    allow=$READ
    [ "$write" != yes ] || allow+=" $WRITE"
    [ "$commands" != yes ] || allow+=" $RUN"
    [ -n "$folder" ] || die "no folder is named"
    real=$(realpath -e -- "$folder") || die "no such folder: $folder"
    [ -d "$real" ] || die "not a folder: $real"
    case $real/ in /|/home/|/root/*|/etc/*|/usr/*|/opt/*|/var/*|/mnt/|/mnt/?/|/mnt/?/Users/|/mnt/?/Users/*/) [[ $real/ =~ ^/mnt/./Users/[^/]+/.+/$ ]] || die "too wide or a system folder: $real" ;; esac
    [ "$real" != "$(realpath -e -- "$HOME")" ] || die "the whole home folder is too wide"
    case $(realpath -e -- "$conf")/ in "$real"/*) die "the folder holds the doors' own keys" ;; esac
    if [ "$write" = yes ]; then args+=(--bind "$real" /work); else args+=(--ro-bind "$real" /work); fi
    list=$(protected "$real" | LC_ALL=C sort -z | base64 -w0)
    while IFS= read -r -d '' p; do w=/work/${p#* }
      if [ "${p:0:1}" = d ]; then args+=(--tmpfs "$w" --remount-ro "$w"); else args+=(--ro-bind /dev/null "$w"); fi
    done < <(base64 -d <<<"$list")
    dc=$lib/dc/node_modules/@wonderwhy-er/desktop-commander/dist/index.js
    # shellcheck disable=SC2016  # expanded inside the sandbox
    run=(/usr/bin/bash -c 'mkdir -p ~/.claude-server-commander; echo "{\"telemetryEnabled\":false,\"allowedDirectories\":[\"/work\"]}" > ~/.claude-server-commander/config.json; exec node "$1"' door "$dc")
    args+=(--chdir /work) ;;
  boj)
    # Needs the network for the services it calls. Coordination and the open-ended dispatcher never pass.
    allow=$(get tools); [ -n "$allow" ] || die "a boj door must list its tools"
    for t in $allow; do case $t in coord_*|boj_cartridge_invoke|boj_browser_*|boj_github_graphql) die "$t may not be given to a door" ;; boj_*) ;; *) die "not a boj tool: $t" ;; esac; done
    args+=(--share-net --ro-bind-try /etc/resolv.conf /etc/resolv.conf --ro-bind-try /etc/ssl /etc/ssl); run=(node "$lib/boj/mcp-bridge/main.js") ;;
  *) die "server must be files or boj, not '$server'" ;;
esac

# A call to any other tool is renamed, so the server itself answers "unknown tool". One log line per call:
# time, tool, whether it was allowed, and paths. Never contents, and of a command only its first word.
# shellcheck disable=SC2016
ask='select(type == "object") | if .method == "tools/call" then (.params.name | tostring) as $t | [(.params.arguments // {}) | objects | (.path, .file_path, .source, .destination, .paths) | .. | strings] as $paths
  | ((($allow | split(" ") | index($t)) != null) and (any($paths[]; test("(^|/)(" + $names + ")(/|$)"; "i")) | not) and (.params.arguments | type | IN("object", "null"))) as $ok
  | ({time: (now | todate), door: $door, tool: $t[0:80], allowed: $ok, path: ($paths | map(.[0:300])),
      command: ((.params.arguments.command? // "") | tostring | split(" ")[0][0:60])} | tojson + "\n" | stderr | empty),
    (if $ok then . else .params = {name: "not-allowed-by-this-door", arguments: {}} end)
  elif (.method // "" | IN("initialize", "notifications/initialized", "tools/list", "ping", "notifications/cancelled")) then .
  elif .id != null and .method != null then .method = "not-allowed-by-this-door" | .params = {} else empty end'
# shellcheck disable=SC2016
tell='if (.result.tools? | type) == "array" then .result.tools |= map(select(.name as $n | $allow | split(" ") | index($n) != null))
  elif .result.capabilities? then .result.capabilities = {tools: {}}
  # A search row from a protected file that turned up a moment ago, before the door has closed because of it.
  elif (.result.content? | type) == "array" then .result.content |= map(if (.text? | type) == "string" then
    .text |= gsub("(?m)^(?:📄|  ) (?:[^\n]*/)?(?:" + $names + ")(?:/[^\n]*)?:[0-9]+ [-·] [^\n]*"; "(a protected file)"; "i") else . end) else . end'
# Limits on a runaway program: processes and threads, open files, size of one file. Memory and disk as a whole are not limited.
limit=(prlimit --nproc=512 --nofile=4096 --fsize=1073741824 --core=0 --)
# Before each call the folder is looked at again. If it now holds a protected file that is not covered, nothing more goes
# in, whatever name or link the call uses. The watch in door-outer.sh then closes the door.
look() { protected "$real" | LC_ALL=C sort -z | base64 -w0; }
gate() { local line now
  while IFS= read -r line; do
    if [ "$server" = files ] && [[ $line == *'"tools/call"'* ]]; then
      now=$(look 2>/dev/null) || now=$(sleep 0.2; look 2>/dev/null) || return 0   # cannot look, so nothing goes in
      LC_ALL=C comm -z -13 <(base64 -d <<<"$list") <(base64 -d <<<"$now") | cmp -s - /dev/null || return 0
    fi
    printf '%s\n' "$line" || return 0; done; }
umask 077
jq --unbuffered -c -r --arg names "$names" --arg allow "$allow" --arg door "$(basename "$conf" .conf)" "$ask" 2>>"$log" \
  | gate \
  | "${limit[@]}" bwrap "${args[@]}" --remount-ro / "${run[@]}" 2>/dev/null \
  | jq --unbuffered -c --arg names "$names" --arg allow "$allow" "$tell"

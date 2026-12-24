#!/usr/bin/env bash
# What stands behind one door: a tool filter, then the MCP server in a bubblewrap sandbox.
# Started by the sign-in gateway, never by hand:  door-inner.sh <door.conf> <log file>
#
# Two independent limits. The filter passes only the tools the door allows, and the sandbox contains only
# the named folders, so "..", links and a misbehaving server have nothing else to reach.
set -euo pipefail
conf=$1 log=$2; lib=${DOORS_LIB:-/opt/doors}
get() { sed -n "s/^$1=//p" "$conf" | tail -n 1; }
server=$(get server) write=$(get write) commands=$(get commands) folder=$(get folder)
die() { echo "door: $*" >&2; exit 1; }

READ='read_file read_multiple_files list_directory get_file_info start_search get_more_search_results stop_search list_searches'
WRITE='write_file edit_block create_directory move_file write_pdf'
RUN='start_process read_process_output interact_with_process force_terminate list_sessions'
args=(--unshare-all --die-with-parent --new-session --clearenv --cap-drop ALL --ro-bind /usr /usr --symlink usr/bin /bin
      --symlink usr/lib /lib --symlink usr/lib64 /lib64 --ro-bind-try /etc/alternatives /etc/alternatives
      --ro-bind "$lib" "$lib" --proc /proc --dev /dev --tmpfs /tmp --tmpfs /home --dir /home/door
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
    # Key stores, browser profiles and secret files are covered over even inside a named folder.
    list=$(find "$real" \( -type d \( -name .ssh -o -name .gnupg -o -name .aws -o -name .azure -o -name .kube -o -name .docker -o -name .password-store \
        -o -name .mozilla -o -name gcloud -o -name 'User Data' -o -name Firefox -o -name keyrings -o -name .doors \) -prune -printf 'd%P\0' \) \
      -o \( ! -type d \( -name '.env' -o -name '.env.*' -o -name .netrc -o -name .git-credentials -o -name .npmrc -o -name .pypirc -o -name '*.kdbx' \
        -o -name '*.pem' -o -name '*.key' -o -name '*.pfx' -o -name '*.p12' -o -name '*.ppk' -o -name 'id_rsa*' -o -name 'id_ed25519*' -o -name 'id_ecdsa*' \) -printf 'f%P\0' \) | base64 -w0)
    while IFS= read -r -d '' p; do
      if [ "${p:0:1}" = d ]; then args+=(--tmpfs "/work/${p:1}" --remount-ro "/work/${p:1}")
      elif [ ! -L "$real/${p:1}" ]; then args+=(--ro-bind /dev/null "/work/${p:1}"); fi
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
ask='select(type == "object") | if .method == "tools/call" then (.params.name | tostring) as $t | (($allow | split(" ") | index($t)) != null) as $ok
  | ({time: (now | todate), door: $door, tool: $t[0:80], allowed: $ok, path: ((.params.arguments // {}) | [.path?, .file_path?, .source?, .destination?, (.paths? // [] | arrays | .[])] | map(select(type == "string") | .[0:300])),
      command: ((.params.arguments.command? // "") | tostring | split(" ")[0][0:60])} | tojson + "\n" | stderr | empty),
    (if $ok then . else .params = {name: "not-allowed-by-this-door", arguments: {}} end)
  elif (.method // "" | IN("initialize", "notifications/initialized", "tools/list", "ping", "notifications/cancelled")) then .
  elif .id != null and .method != null then .method = "not-allowed-by-this-door" | .params = {} else empty end'
# shellcheck disable=SC2016
tell='if (.result.tools? | type) == "array" then .result.tools |= map(select(.name as $n | $allow | split(" ") | index($n) != null))
  elif .result.capabilities? then .result.capabilities = {tools: {}} else . end'
umask 077
jq --unbuffered -c -r --arg allow "$allow" --arg door "$(basename "$conf" .conf)" "$ask" 2>>"$log" \
  | bwrap "${args[@]}" "${run[@]}" 2>/dev/null \
  | jq --unbuffered -c --arg allow "$allow" "$tell"

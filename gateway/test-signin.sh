#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# End-to-end test of a sign-in gateway in front of an MCP server, acting as a web AI would.
#   e2e.sh <base url> <password> [desktop]     "desktop" also writes, reads and runs something through it
set -uo pipefail
U=$1 PW=$2 MODE=${3:-}; export no_proxy='*'; w=$(mktemp -d); trap 'rm -rf "$w"' EXIT; J=$w/c; ok=0; bad=0
t() { if [ "$2" = "$3" ]; then ok=$((ok + 1)); echo "PASS $1"; else bad=$((bad + 1)); echo "FAIL $1: got [$2], want [$3]"; fi; }
post() { curl -s -m 20 -X POST "$@"; }
code() { curl -s -m 20 -o /dev/null -w '%{http_code}' "$@"; }
t "no token is refused" "$(code -X POST "$U/mcp" -d '{}')" 401
t "a made-up token is refused" "$(code -X POST "$U/mcp" -H 'authorization: Bearer x.y.z' -d '{}')" 401
CB=${BACK:-https://claude.ai/api/mcp/auth_callback}
CID=$(post "$U/.idp/register" -H 'content-type: application/json' -d "{\"client_name\":\"t\",\"redirect_uris\":[\"$CB\"],\"token_endpoint_auth_method\":\"none\",\"grant_types\":[\"authorization_code\",\"refresh_token\"],\"response_types\":[\"code\"]}" | jq -r .client_id)
V=$(openssl rand -hex 32); C=$(printf %s "$V" | openssl dgst -sha256 -binary | base64 | tr '+/' '-_' | tr -d '=')
start() { curl -s -m 9 -o /dev/null -c "$J" -b "$J" -w '%{redirect_url}' "$U/.idp/auth?response_type=code&client_id=$CID&redirect_uri=$(jq -rn --arg x "$1" '$x|@uri')&state=abc12345678&code_challenge=$C&code_challenge_method=S256"; }
case "$(start https://evil.invalid/cb)" in *evil*) t "an unregistered return address is refused" sent-there refused ;; *) t "an unregistered return address is refused" refused refused ;; esac
P=$(start $CB); login() { curl -s -m 9 -o "$w/page" -c "$J" -b "$J" -w '%{redirect_url}' -X POST "$U/.auth/login" --data-urlencode "rd=${P#"$U"}" --data-urlencode "password=$1"; }
curl -s -o /dev/null -c "$J" -b "$J" "$P"; r=$(login wrong); t "a wrong password goes nowhere" "$r" ""
r=$(login "$PW"); back=$(curl -s -m 9 -o "$w/page" -c "$J" -b "$J" -w '%{redirect_url}' "$r"); page=$(cat "$w/page")
if [ -z "$back" ]; then # consent page
  act=$(grep -oE 'action="[^"]*"' <<<"$page" | head -1 | cut -d'"' -f2 | sed 's/&amp;/\&/g'); args=()
  while read -r line; do n=$(grep -oE 'name="[^"]*"' <<<"$line" | cut -d'"' -f2); v=$(grep -oE 'value="[^"]*"' <<<"$line" | cut -d'"' -f2); [ -n "$n" ] && args+=(--data-urlencode "$n=$v"); done < <(tr '\n' ' ' <<<"$page" | grep -oE '<(input|button)[^>]*>' | grep -viE 'deny|cancel')
  back=$(curl -s -m 9 -o "$w/after" -c "$J" -b "$J" -w '%{redirect_url}' -X POST "$U${act:-${r#"$U"}}" "${args[@]}"); echo "note: a consent page was shown"
fi
[ -z "${DEBUG:-}" ] || { echo "page: $page" | grep -iE '<form|<input|<button' ; echo "back=$back"; }
code_=$(sed -nE 's/.*[?&]code=([^&]*).*/\1/p' <<<"$back"); t "the right password returns a code" "$([ -n "$code_" ] && echo yes || echo no)" yes
[ -z "${TOKEN_FILE:-}" ] || exec 3>"$TOKEN_FILE"
tok() { post "$U/.idp/token" -d "$1"; }
j=$(tok "grant_type=authorization_code&client_id=$CID&code=$code_&redirect_uri=$(jq -rn --arg x $CB '$x|@uri')&code_verifier=$V")
AT=$(jq -r '.access_token // empty' <<<"$j"); RT=$(jq -r '.refresh_token // empty' <<<"$j"); t "the code gives a token" "$([ -n "$AT" ] && echo yes || echo no)" yes
j2=$(tok "grant_type=authorization_code&client_id=$CID&code=$code_&redirect_uri=$(jq -rn --arg x $CB '$x|@uri')&code_verifier=$V"); t "a code works only once" "$(jq -r 'has("access_token")' <<<"$j2")" false
[ -z "${TOKEN_FILE:-}" ] || { printf %s "$AT" >&3; exit 0; }
rpc() { post "$U/mcp" -H "authorization: Bearer ${T:-$AT}" -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' ${SID:+-H "mcp-session-id: $SID"} -D "$w/h" -d "$1" | sed -n 's/^data: //p;/^{/p' | tail -n 1; }
connect() { SID=; rpc '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"'"$1"'","version":"1"}}}' > "$w/i"; SID=$(tr -d '\r' < "$w/h" | awk -F': ' 'tolower($1)=="mcp-session-id"{print $2}'); rpc '{"jsonrpc":"2.0","method":"notifications/initialized"}' >/dev/null; }
if [ -n "$AT" ]; then
  connect one; echo "server: $(jq -c .result.serverInfo "$w/i")"
  n=$(rpc '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' | jq '.result.tools|length'); t "tools are listed ($n)" "$([ "${n:-0}" -gt 0 ] && echo yes || echo no)" yes
  if [ "$MODE" = desktop ]; then call() { rpc "$(jq -nc --arg n "$1" --argjson a "$2" '{jsonrpc:"2.0",id:9,method:"tools/call",params:{name:$n,arguments:$a}}')" | jq -r '.result.content[0].text // (.error|tostring)'; }
    call write_file '{"path":"${WORK:-/work}/hello.txt","content":"written by a web AI"}' >/dev/null
    t "a file is written and read back" "$(call read_file '{"path":"${WORK:-/work}/hello.txt"}' | grep -c 'written by a web AI')" 1
    t "a command runs, as the limited user" "$(call start_process '{"command":"echo I-am-$(id -un)","timeout_ms":5000}' | grep -c 'I-am-dcagent')" 1
    call start_process '{"command":"cat /root/.bashrc /etc/shadow; echo done","timeout_ms":5000}' > "$w/root"; t "it cannot read another user's files" "$(grep -c 'root:' "$w/root")" 0
    S1=$SID; connect two; t "a second AI connects at the same time" "$(jq -r .result.serverInfo.name "$w/i")" desktop-commander; SID=$S1
    t "the first AI still works" "$(call read_file '{"path":"${WORK:-/work}/hello.txt"}' | grep -c 'written by')" 1; fi
  t "the token can be renewed without signing in" "$(tok "grant_type=refresh_token&client_id=$CID&refresh_token=$RT" | jq 'has("access_token")')" true
fi
echo "$ok passed, $bad failed"; [ "$bad" -eq 0 ]

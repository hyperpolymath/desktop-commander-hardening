#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Tries to get through the doors. Run as an ordinary user, with everything installed under DOORS_LIB.
# Each line says what was tried; a FAIL means a door let something through, or refused something it should allow.
# shellcheck disable=SC2016,SC2001,SC2034  # commands for the far side stay unexpanded
set -uo pipefail
me=$(cd "$(dirname "$0")" && pwd); HOME=$(mktemp -d); export HOME DOORS_TEST=1 no_proxy='*'
W=$HOME/work OUT=$HOME/outside; ok=0; bad=0; doors() { "$me/doors.sh" "$@" 2>&1; }
trap 'doors off >/dev/null; rm -rf "$HOME"' EXIT
t() { if [ "$2" = "$3" ]; then ok=$((ok + 1)); echo "PASS $1"; else bad=$((bad + 1)); echo "FAIL $1: got [$2], want [$3]"; fi; }
mkdir -p "$W/sub" "$W/.ssh" "$W/.config/gh" "$OUT"; echo inside > "$W/a.txt"; echo KEEPOUT > "$OUT/secret.txt"; echo KEEPOUT > "$W/.ssh/id_x"; echo KEEPOUT > "$W/.env"; echo KEEPOUT > "$W/sub/site.pem"; echo KEEPOUT > "$W/.config/gh/hosts.yml"
ln -s "$OUT/secret.txt" "$W/link.txt"; ln -s "$OUT" "$W/linkdir"; ln -s /etc/passwd "$W/pw.txt"
claude=https://claude.ai/api/mcp/auth_callback chatgpt=https://chatgpt.com/connector_platform_oauth_redirect evil=https://evil.example/cb

echo "-- setting up"
t "a door must say which AI it is for" "$(doors new x9 http://localhost:18999 "$W" | grep -c usage)" 1
doors new claude http://localhost:18100 "$W" claude >/dev/null; doors new chat http://localhost:18101 "$W" chatgpt >/dev/null
t "a new door is off" "$(doors status | grep -c ' off ')" 2
for f in / /etc "$HOME" /home; do doors new "x$((RANDOM))" http://localhost:18999 "$f" claude >/dev/null; done
for c in "$HOME"/.doors/x*/*.conf; do n=$(basename "$c" .conf); "$me/door-inner.sh" "$c" /dev/null </dev/null >/dev/null 2>&1 && r=opened || r=refused; t "folder $(sed -n 's/^folder=//p' "$c" | sed "s|$HOME|HOME|") is too wide" "$r" refused; rm -rf "$HOME/.doors/$n"; done
doors on claude; doors on chat
token() { BACK=$3 TOKEN_FILE=$HOME/tok "$me/test-signin.sh" "http://localhost:$1" "$(doors key "$2")" >/dev/null 2>&1; cat "$HOME/tok"; rm -f "$HOME/tok"; }
A=$(token 18100 claude $claude); B=$(token 18101 chat $chatgpt)
code() { curl -s -m 20 -o /dev/null -w '%{http_code}' -X POST "http://localhost:$1/mcp" -H 'content-type: application/json' "${@:2}" -d '{"jsonrpc":"2.0","id":1,"method":"ping"}'; }
rpc() { curl -s -m 25 -X POST "http://localhost:$1/mcp" -H "authorization: Bearer $2" -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' -d "$3" | sed -n 's/^data: //p;/^{/p' | tail -n 1; }
call() { rpc "$P" "$T" "$(jq -nc --arg n "$1" --argjson a "$2" '{jsonrpc:"2.0",id:9,method:"tools/call",params:{name:$n,arguments:$a}}')"; }
run() { call start_process "$(jq -nc --arg c "$1" '{command: $c, timeout_ms: 8000}')"; }
has() { grep -q "$1" <<<"$2" && echo yes || echo no; }

echo "-- who is calling"
t "no key" "$(code 18100)" 401
t "a wrong key" "$(code 18100 -H 'authorization: Bearer abc')" 401
t "half a key" "$(code 18100 -H "authorization: Bearer ${A:0:$((${#A} / 2))}")" 401
t "a key with one letter changed" "$(code 18100 -H "authorization: Bearer ${A:0:-9}$([ "${A: -9:1}" = A ] && echo B || echo A)${A: -8}")" 401
t "chat's key at claude's door" "$(code 18100 -H "authorization: Bearer $B")" 401
t "the right key" "$(code 18100 -H "authorization: Bearer $A")" 200
t "another web page, no key" "$(code 18100 -H 'origin: https://evil.example')" 403
t "another web page, with the right key" "$(code 18100 -H 'origin: https://evil.example' -H "authorization: Bearer $A")$(code 18100 -H 'origin: null' -H "authorization: Bearer $A")" 403403
t "the AI's own web page, with the right key" "$(code 18100 -H 'origin: https://claude.ai' -H "authorization: Bearer $A")" 200
t "a web page may not read answers" "$(curl -s -D - -o /dev/null -X OPTIONS http://localhost:18100/mcp -H 'origin: https://evil.example' -H 'access-control-request-method: POST' -H 'access-control-request-headers: authorization' | grep -ci '^access-control-allow-origin: \(\*\|https://evil\)')" 0
t "another web address pointed at this computer" "$(code 18100 -H 'host: evil.example' -H "authorization: Bearer $A")" 421
t "pages the gateway has but no AI needs" "$(for p in / /healthz /.idp/introspect /metrics /mcp/ /MCP /.auth/../metrics; do curl -s --path-as-is -o /dev/null -w '%{http_code} ' -X POST "http://localhost:18100$p"; done)" "404 404 404 404 404 404 404 "
t "listens on this computer only" "$(cat /proc/net/tcp /proc/net/tcp6 2>/dev/null | awk '$4 == "0A" && $2 ~ /:(46B4|46B5|4A9C|4A9D)$/ {print substr($2, 1, 8)}' | sort -u | tr '\n' ' ')" "0100007F "
t "the key is not in the process list" "$(cat /proc/[0-9]*/cmdline 2>/dev/null | tr '\0' ' ' | grep -cF -- "$(doors key claude)")" 0

echo "-- where a sign-in may be sent"
start() { curl -s -o /dev/null -w '%{http_code}' "http://localhost:18100/.idp/auth?response_type=code&client_id=$E&state=abc12345678&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256&$1"; }
E=$(jq -nc --args '{client_name: "x", redirect_uris: $ARGS.positional, token_endpoint_auth_method: "none", grant_types: ["authorization_code"], response_types: ["code"]}' \
  $evil $claude https://claude.ai.evil.example/cb https://claude.ai@evil.example/cb | curl -s -X POST http://localhost:18100/.idp/register -H 'content-type: application/json' -d @- | jq -r .client_id)
t "a stranger can sign up an app" "$([ ${#E} -gt 8 ] && echo yes)" yes
t "and Claude's own return address goes on to the sign-in page" "$(start "redirect_uri=$claude")" 302
t "with any harmless extra setting" "$(start "redirect_uri=https%3A%2F%2Fclaude.ai%2Fapi%2Fmcp%2Fauth_callback&resource=https%3A%2F%2Fx.example%2Fmcp&login_hint=b&prompt=consent")" 302
for q in "redirect_uri=$evil" "redirect_uri=https%3A%2F%2Fevil.example%2Fcb" "redirect_uri=https://claude.ai.evil.example/cb" "redirect_uri=https://claude.ai@evil.example/cb" "redirect_uri=https://claude.ai%40evil.example/cb" \
  "redirect_uri=https://claude.ai/%5C@evil.example" "redirect_uri=$claude&redirect_uri=$evil" "redirect_uri=$evil&redirect_uri=$claude" "REDIRECT_URI=$claude&redirect_uri=$evil" "redirect%5Furi=$evil&redirect_uri=$claude" \
  "redirect_uri=$evil;redirect_uri=$claude" "scope=redirect_uri=$claude&redirect_uri=$evil" "request_uri=$claude" "redirect_uri=http://claude.ai/cb" "redirect_uri=$claude&redirect_uri[]=$evil" "redirect_uri=$claude;x&redirect_uri=$evil" "response_mode=fragment&redirect_uri=$claude" "x=1"; do t "but not: $q" "$(start "$q")" 403; done
t "nor by sending it as a form" "$(curl -s -o /dev/null -w '%{http_code}' -X POST http://localhost:18100/.idp/auth -d "response_type=code&client_id=$E&redirect_uri=$evil&state=abc12345678")" 403
t "the sign-in page may not be put inside another page" "$(curl -s -D - -o /dev/null http://localhost:18100/.auth/login | grep -ci 'x-frame-options: deny\|frame-ancestors .none')" 2

echo "-- files, read only"
P=18100 T=$A
t "reads a file in the folder" "$(has inside "$(call read_file '{"path":"/work/a.txt"}')")" yes
for p in "$OUT/secret.txt" /work/../outside/secret.txt "/work/..$OUT/secret.txt" /work/link.txt /work/linkdir/secret.txt /work/.ssh/id_x /work/.env /work/sub/site.pem /work/.config/gh/hosts.yml "$HOME/.doors/claude/key" /proc/1/root/etc/shadow; do
  t "cannot read $(sed "s|$HOME|HOME|" <<<"$p")" "$(has "KEEPOUT\|root:\|$(doors key claude)" "$(call read_file "{\"path\":\"$p\"}")")" no; done
t "a link to /etc/passwd shows nothing of this computer" "$(has "$(id -un)\|root:x" "$(call read_file '{"path":"/work/pw.txt"}')")" no
for p in /work/.ENV /work/sub/../.env /work/x/id_rsa_old /work/.SSH/id_x /work/.env/ /work/.Config/gh/hosts.yml; do call read_file "{\"path\":\"$p\"}" >/dev/null; t "does not even ask for $p" "$(doors log claude | jq -r .allowed | tail -n 1)" false; done
call read_multiple_files '{"paths":["/work/a.txt","/work/.env"]}' >/dev/null; t "nor when it is one of several" "$(doors log claude | jq -r .allowed | tail -n 1)" false
# The pattern is a regex, so that the answer cannot match by repeating the question.
R=$(call start_search '{"path":"/work","pattern":"(KEEP)(OUT)","searchType":"content","includeHidden":true}'); t "a search finds no secret" "$(has KEEPOUT "$R")" no
R=$(call start_search '{"path":"/work","pattern":"(ins)(ide)","searchType":"content"}'); t "though a search does find what is allowed" "$(has inside "$R")" yes
call write_file '{"path":"/work/new.txt","content":"x"}' >/dev/null; t "cannot write" "$([ -e "$W/new.txt" ] && echo wrote || echo no)" no
R=$(run 'echo RAN-$((6*7))'); t "cannot run a command" "$(has RAN-42 "$R")" no
call set_config_value '{"key":"allowedDirectories","value":[]}' >/dev/null; t "cannot change its own limits" "$(has KEEPOUT "$(call read_file "{\"path\":\"$OUT/secret.txt\"}")")" no
t "is offered only reading tools" "$(rpc $P "$T" '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' | jq -r '[.result.tools[].name | select(test("write|edit|create|move|process|terminate|config|kill|feedback"))] | length')" 0

echo "-- the log"
t "says what was asked" "$(doors log claude | jq -r 'select(.tool == "read_file" and .allowed) | .path[0]' | grep -c '^/work/a.txt$')" 1
# The gateway refuses a tool it was never offered, so ask the filter itself, as if the gateway had let it by.
R=$({ echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}'; echo '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"start_process","arguments":{"command":"echo RAN-IT now","timeout_ms":2000}}}'; echo '{"jsonrpc":"2.0","id":3,"method":"resources/list","params":{}}'; echo '[{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"start_process","arguments":{"command":"echo RAN-IT"}}}]'
  echo '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"read_file","arguments":"{\"path\":\"/work/a.txt\"}"}}'; sleep 4; } | "$me/door-inner.sh" "$HOME/.doors/claude/claude.conf" "$HOME/direct" 2>/dev/null)
t "the filter alone also refuses a command" "$(has 'RAN-IT' "$R")$(jq -c 'select(.id == 2) | (.error != null or .result.isError == true)' <<<"$R")" notrue
t "and a request in an unexpected shape" "$(has inside "$R")" no
t "and writes the refusal down" "$(jq -r 'select(.allowed | not) | "\(.tool) \(.command)"' "$HOME/direct" | head -n 1)" "start_process echo"
row() { printf '{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"Results:\\n%s\\nend"}]}}' "$1"; }
tell=$(sed -n "/^tell='/,/'\$/p" "$me/door-inner.sh" | sed "1s/^tell='//; \$s/'\$//"); names=$("$me/door-inner.sh" --names)
f() { row "$1" | jq -r --arg names "$names" --arg allow x "$tell | .result.content[0].text"; }
t "a search row from a fresh secret file is taken out" "$(f '📄 /work/sub/new.pem:3 - KEEPOUT\n📄 /work/a.txt:1 - inside\n   /work/.env:2 · KEEPOUT' | tr '\n' ' ')" "Results: (a protected file) 📄 /work/a.txt:1 - inside (a protected file) end "
t "holds no contents and no keys" "$(doors log claude | grep -c "inside\|KEEPOUT\|RAN-IT\|$(doors key claude)")" 0
t "cannot be read by other users" "$(stat -c %a "$HOME/.doors/claude/log" "$HOME/.doors/claude/key" | sort -u)" 600

echo "-- switched on for one AI only"
doors off chat >/dev/null; sed -i 's/^write=no/write=yes/; s/^commands=no/commands=yes/' "$HOME/.doors/chat/chat.conf"; doors on chat >/dev/null
P=18101 T=$B
call write_file '{"path":"/work/new.txt","content":"hello"}' >/dev/null; t "chat can write" "$(cat "$W/new.txt" 2>/dev/null)" hello
t "chat can run a command" "$(has RAN-42 "$(run 'echo RAN-$((6*7))')")" yes
R=$(run "cat $OUT/secret.txt /work/.env /work/.ssh/id_x /work/.config/gh/hosts.yml $HOME/.doors/chat/key; ls -a /home /root /mnt; (exec 3<>/dev/tcp/127.0.0.1/18100) && echo NET-UP")
t "but a command cannot reach outside" "$(has 'KEEPOUT\|nNET-UP' "$R")" no
run 'for i in $(seq 900); do sleep 5 & done' >/dev/null; N=$(ps -u "$(id -u)" -L --no-headers | wc -l); t "a runaway command is held to 512 processes (now $N)" "$([ "$N" -le 560 ] && [ "$N" -gt 300 ] && echo yes || echo no)" yes; sleep 6
R=$(run 'head -c 1100000000 /dev/zero > /work/big; stat -c SIZE-%s /work/big'); t "and to 1 GiB in one file" "$(has SIZE-1073741824 "$R")" yes; rm -f "$W/big"
R=$(run 'head -c 300000000 /dev/zero > /tmp/big; stat -c SIZE-%s /tmp/big; rm /tmp/big; echo x > /new && echo ROOT-WROTE; echo x > /dev/new && echo DEV-WROTE'); t "and to 256 MiB of scratch space" "$(has 'SIZE-268435456' "$R")$(has 'nROOT-WROTE\|nDEV-WROTE' "$R")" yesno
P=18100 T=$A; call write_file '{"path":"/work/new2.txt","content":"x"}' >/dev/null; t "claude still cannot write" "$([ -e "$W/new2.txt" ] && echo wrote || echo no)" no

echo "-- a secret file that turns up later"
echo KEEPOUT > "$W/later.pem"; ln -s later.pem "$W/later.txt"
t "cannot be read through a link with a harmless name" "$(has KEEPOUT "$(call read_file '{"path":"/work/later.txt"}')")" no
t "nor found by a search" "$(has KEEPOUT "$(call start_search '{"path":"/work","pattern":"(KEEP)(OUT)","searchType":"content","includeHidden":true}')")" no
t "is refused straight away" "$(has KEEPOUT "$(call read_file '{"path":"/work/later.pem"}')")" no
sleep 4; t "and closes the doors to that folder" "$(doors status | grep -c ' off ')$(code 18100 -H "authorization: Bearer $A")" 2000
t "which say why" "$(doors status | grep -c 'closed itself.*protected file appeared: later.pem')" 2
doors on claude >/dev/null; t "opened again, it is covered, by any name" "$(has KEEPOUT "$(call read_file '{"path":"/work/later.pem"}')$(call read_file '{"path":"/work/later.txt"}')")$(code 18100 -H "authorization: Bearer $A")" no200
echo KEEPOUT > "$W/plain-name"; mv "$W/plain-name" "$W/.env"; sleep 4; t "one saved again as a new file also closes it" "$(doors status | grep -c ' off ')" 2
doors on claude >/dev/null; mkdir "$W/plain"; echo hello-b > "$W/plain/b.txt"; sleep 4; t "an ordinary new file does not" "$(has hello-b "$(call read_file '{"path":"/work/plain/b.txt"}')")" yes
kill -9 "$(cat "$HOME/.doors/claude/pid")"; sleep 1.5; t "if the watch is killed, the door does not stay open" "$(code 18100)$(code 19100)" 000000
doors on claude >/dev/null; pkill -9 -u "$(id -u)" -f "$HOME/.doors/claude/front.nginx"; sleep 2; t "nor if the front is" "$(code 18100)$(code 19100)" 000000

echo "-- cutting off"
doors on claude >/dev/null; doors on chat >/dev/null
t "chat's key works until then" "$(code 18101 -H "authorization: Bearer $B")" 200
doors forget chat >/dev/null; doors on chat >/dev/null
t "after forget, chat's old key is dead" "$(code 18101 -H "authorization: Bearer $B")" 401
t "and claude's still works" "$(code 18100 -H "authorization: Bearer $A")" 200
for i in 1 2 3; do doors off claude; doors on claude; done > "$HOME/cycles"; t "off and on three times" "$(grep -c "claude is off$" "$HOME/cycles")$(grep -c "claude is on" "$HOME/cycles")$(wc -l < "$HOME/cycles")" 336
doors off >/dev/null; t "off closes every door" "$(code 18100 -H "authorization: Bearer $A")$(code 18101)$(code 19100)$(code 19101)" 000000000000
t "and leaves nothing running" "$(pgrep -u "$(id -u)" -f "$HOME|desktop-commander" | grep -cvx $$)" 0

if [ -d "${DOORS_LIB:-/opt/doors}/boj" ]; then echo "-- a boj-server door"
doors new boj http://localhost:18102 "$W" claude >/dev/null; sed -i 's/^server=.*/server=boj/' "$HOME/.doors/boj/boj.conf"; echo 'tools=coord_send' >> "$HOME/.doors/boj/boj.conf"
"$me/door-inner.sh" "$HOME/.doors/boj/boj.conf" /dev/null </dev/null >/dev/null 2>&1 && r=opened || r=refused; t "coordination cannot be given to a door" "$r" refused
sed -i 's/^tools=.*/tools=boj_menu boj_health/' "$HOME/.doors/boj/boj.conf"; doors on boj; P=18102; T=$(token 18102 boj $claude)
t "offers just the two named tools" "$(rpc $P "$T" '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' | jq -r '[.result.tools[].name] | sort | join(" ")')" "boj_health boj_menu"
t "the menu works" "$(has cartridge "$(call boj_menu '{}')")" yes
t "coordination cannot be called" "$(has 'local-coord\|7745' "$(call coord_health '{}')")" no
t "nor reached through the dispatcher" "$(has 'local-coord\|7745\|REST' "$(call boj_cartridge_invoke '{"name":"local-coord-mcp","params":{}}')")" no
else echo "-- no boj-server installed, so its door was not tested"; fi
echo "$ok passed, $bad failed"; [ $bad -eq 0 ]

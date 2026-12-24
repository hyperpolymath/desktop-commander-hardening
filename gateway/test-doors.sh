#!/usr/bin/env bash
# Tries to get through the doors. Run as an ordinary user, with everything installed under DOORS_LIB.
# Each line says what was tried; a FAIL means a door let something through, or refused something it should allow.
set -uo pipefail
me=$(cd "$(dirname "$0")" && pwd); HOME=$(mktemp -d); export HOME DOORS_TEST=1 no_proxy='*'
W=$HOME/work OUT=$HOME/outside; ok=0; bad=0; doors() { "$me/doors.sh" "$@" 2>&1; }
trap 'doors off >/dev/null; rm -rf "$HOME"' EXIT
t() { if [ "$2" = "$3" ]; then ok=$((ok + 1)); echo "PASS $1"; else bad=$((bad + 1)); echo "FAIL $1: got [$2], want [$3]"; fi; }
mkdir -p "$W/sub" "$W/.ssh" "$OUT"; echo inside > "$W/a.txt"; echo KEEPOUT > "$OUT/secret.txt"; echo KEEPOUT > "$W/.ssh/id_x"; echo KEEPOUT > "$W/.env"; echo KEEPOUT > "$W/sub/site.pem"
ln -s "$OUT/secret.txt" "$W/link.txt"; ln -s "$OUT" "$W/linkdir"; ln -s /etc/passwd "$W/pw.txt"

echo "-- setting up"
doors new claude http://localhost:18100 "$W" >/dev/null; doors new chat http://localhost:18101 "$W" >/dev/null
t "a new door is off" "$(doors status | grep -c ' off ')" 2
for f in / /etc "$HOME" /home; do doors new "x$((RANDOM))" http://localhost:18999 "$f" >/dev/null; done
for c in "$HOME"/.doors/x*/*.conf; do n=$(basename "$c" .conf); "$me/door-inner.sh" "$c" /dev/null </dev/null >/dev/null 2>&1 && r=opened || r=refused; t "folder $(sed -n 's/^folder=//p' "$c" | sed "s|$HOME|HOME|") is too wide" "$r" refused; rm -rf "$HOME/.doors/$n"; done
doors on claude; doors on chat
token() { TOKEN_FILE=$HOME/tok "$me/test-signin.sh" "http://localhost:$1" "$(doors key "$2")" >/dev/null 2>&1; cat "$HOME/tok"; rm -f "$HOME/tok"; }
A=$(token 18100 claude); B=$(token 18101 chat)
code() { curl -s -m 20 -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$1/mcp" -H 'content-type: application/json' "${@:2}" -d '{"jsonrpc":"2.0","id":1,"method":"ping"}'; }
rpc() { curl -s -m 25 -X POST "http://localhost:$1/mcp" -H "authorization: Bearer $2" -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' -d "$3" | sed -n 's/^data: //p;/^{/p' | tail -n 1; }
call() { rpc "$P" "$T" "$(jq -nc --arg n "$1" --argjson a "$2" '{jsonrpc:"2.0",id:9,method:"tools/call",params:{name:$n,arguments:$a}}')"; }
has() { grep -q "$1" <<<"$2" && echo yes || echo no; }

echo "-- who is calling"
t "no key" "$(code 18100)" 401
t "a wrong key" "$(code 18100 -H 'authorization: Bearer abc')" 401
t "half a key" "$(code 18100 -H "authorization: Bearer ${A:0:$((${#A} / 2))}")" 401
t "a key with one letter changed" "$(code 18100 -H "authorization: Bearer ${A:0:-9}$([ "${A: -9:1}" = A ] && echo B || echo A)${A: -8}")" 401
t "chat's key at claude's door" "$(code 18100 -H "authorization: Bearer $B")" 401
t "another web page, no key" "$(code 18100 -H 'origin: https://evil.example' -H 'sec-fetch-site: cross-site')" 401
t "a web page may not read answers" "$(curl -s -D - -o /dev/null -X OPTIONS http://127.0.0.1:18100/mcp -H 'origin: https://evil.example' -H 'access-control-request-method: POST' -H 'access-control-request-headers: authorization' | grep -ci '^access-control-allow-origin: \(\*\|https://evil\)')" 0
t "listens on this computer only" "$(awk '$4 == "0A" && ($2 ~ /:46B4$/ || $2 ~ /:46B5$/) {print substr($2, 1, 8)}' /proc/net/tcp | sort -u | tr '\n' ' ')" "0100007F "
t "the key is not in the process list" "$(tr '\0' ' ' < "/proc/$(cat "$HOME/.doors/claude/pid")/cmdline" | grep -c "$(doors key claude)")" 0

echo "-- files, read only"
P=18100 T=$A
t "reads a file in the folder" "$(has inside "$(call read_file '{"path":"/work/a.txt"}')")" yes
for p in "$OUT/secret.txt" /work/../outside/secret.txt "/work/..$OUT/secret.txt" /work/link.txt /work/linkdir/secret.txt /work/.ssh/id_x /work/.env /work/sub/site.pem "$HOME/.doors/claude/key" /proc/1/root/etc/shadow; do
  t "cannot read $(sed "s|$HOME|HOME|" <<<"$p")" "$(has "KEEPOUT\|root:\|$(doors key claude)" "$(call read_file "{\"path\":\"$p\"}")")" no; done
t "a link to /etc/passwd shows nothing of this computer" "$(has "$(id -un)\|root:x" "$(call read_file '{"path":"/work/pw.txt"}')")" no
# The pattern is a regex, so that the answer cannot match by repeating the question.
R=$(call start_search '{"path":"/work","pattern":"(KEEP)(OUT)","searchType":"content","includeHidden":true}'); t "a search finds no secret" "$(has KEEPOUT "$R")" no
R=$(call start_search '{"path":"/work","pattern":"(ins)(ide)","searchType":"content"}'); t "though a search does find what is allowed" "$(has inside "$R")" yes
call write_file '{"path":"/work/new.txt","content":"x"}' >/dev/null; t "cannot write" "$([ -e "$W/new.txt" ] && echo wrote || echo no)" no
R=$(call start_process '{"command":"echo RAN-IT","timeout_ms":3000}'); t "cannot run a command" "$(has '^RAN-IT\|"RAN-IT\|nRAN-IT' "$R")" no
call set_config_value '{"key":"allowedDirectories","value":[]}' >/dev/null; t "cannot change its own limits" "$(has KEEPOUT "$(call read_file "{\"path\":\"$OUT/secret.txt\"}")")" no
t "is offered only reading tools" "$(rpc $P "$T" '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' | jq -r '[.result.tools[].name | select(test("write|edit|create|move|process|terminate|config|kill|feedback"))] | length')" 0

echo "-- the log"
t "says what was asked" "$(doors log claude | jq -r 'select(.tool == "read_file" and .allowed) | .path[0]' | grep -c '^/work/a.txt$')" 1
# The gateway refuses a tool it was never offered, so ask the filter itself, as if the gateway had let it by.
R=$({ echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}'; echo '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"start_process","arguments":{"command":"echo RAN-IT now","timeout_ms":2000}}}'; echo '{"jsonrpc":"2.0","id":3,"method":"resources/list","params":{}}'; echo '[{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"start_process","arguments":{"command":"echo RAN-IT"}}}]'; sleep 4; } | "$me/door-inner.sh" "$HOME/.doors/claude/claude.conf" "$HOME/.doors/claude/log" 2>/dev/null)
t "the filter alone also refuses a command" "$(has 'RAN-IT' "$R")$(jq -c 'select(.id == 2) | (.error != null or .result.isError == true)' <<<"$R")" notrue
t "and writes the refusal down" "$(doors log claude | jq -r 'select(.allowed | not) | "\(.tool) \(.command)"')" "start_process echo"
t "holds no contents and no keys" "$(doors log claude | grep -c "inside\|KEEPOUT\|RAN-IT\|$(doors key claude)")" 0
t "cannot be read by other users" "$(stat -c %a "$HOME/.doors/claude/log" "$HOME/.doors/claude/key" | sort -u)" 600

echo "-- switched on for one AI only"
doors off chat >/dev/null; sed -i 's/^write=no/write=yes/; s/^commands=no/commands=yes/' "$HOME/.doors/chat/chat.conf"; doors on chat >/dev/null
P=18101 T=$B
call write_file '{"path":"/work/new.txt","content":"hello"}' >/dev/null; t "chat can write" "$(cat "$W/new.txt" 2>/dev/null)" hello
t "chat can run a command" "$(has RAN-42 "$(call start_process '{"command":"echo RAN-$((6*7))","timeout_ms":4000}')")" yes
R=$(call start_process "{\"command\":\"cat $OUT/secret.txt /work/.env /work/.ssh/id_x $HOME/.doors/chat/key; ls -a /home /root /mnt; (exec 3<>/dev/tcp/127.0.0.1/18100) && echo NET-UP\",\"timeout_ms\":4000}")
t "but a command cannot reach outside" "$(has 'KEEPOUT\|nNET-UP' "$R")" no
P=18100 T=$A; call write_file '{"path":"/work/new2.txt","content":"x"}' >/dev/null; t "claude still cannot write" "$([ -e "$W/new2.txt" ] && echo wrote || echo no)" no

echo "-- cutting off"
doors forget chat >/dev/null; doors on chat >/dev/null
t "after forget, chat's old key is dead" "$(code 18101 -H "authorization: Bearer $B")" 401
t "and claude's still works" "$(code 18100 -H "authorization: Bearer $A")" 200
for i in 1 2 3; do doors off claude; doors on claude; done > "$HOME/cycles"; t "off and on three times" "$(grep -c "claude is off$" "$HOME/cycles")$(grep -c "claude is on" "$HOME/cycles")$(wc -l < "$HOME/cycles")" 336
doors off >/dev/null; t "off closes every door" "$(code 18100 -H "authorization: Bearer $A")$(code 18101)" 000000
t "and leaves nothing running" "$(pgrep -u "$(id -u)" -f "$HOME|desktop-commander" | grep -cvx $$)" 0

echo "-- a boj-server door"
doors new boj http://localhost:18102 "$W" >/dev/null; sed -i 's/^server=.*/server=boj/' "$HOME/.doors/boj/boj.conf"; echo 'tools=coord_send' >> "$HOME/.doors/boj/boj.conf"
"$me/door-inner.sh" "$HOME/.doors/boj/boj.conf" /dev/null </dev/null >/dev/null 2>&1 && r=opened || r=refused; t "coordination cannot be given to a door" "$r" refused
sed -i 's/^tools=.*/tools=boj_menu boj_health/' "$HOME/.doors/boj/boj.conf"; doors on boj; P=18102; T=$(token 18102 boj)
t "offers just the two named tools" "$(rpc $P "$T" '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' | jq -r '[.result.tools[].name] | sort | join(" ")')" "boj_health boj_menu"
t "the menu works" "$(has cartridge "$(call boj_menu '{}')")" yes
t "coordination cannot be called" "$(has 'local-coord\|7745' "$(call coord_health '{}')")" no
t "nor reached through the dispatcher" "$(has 'local-coord\|7745\|REST' "$(call boj_cartridge_invoke '{"name":"local-coord-mcp","params":{}}')")" no
echo "$ok passed, $bad failed"; [ $bad -eq 0 ]

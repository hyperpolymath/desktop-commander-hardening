#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Print the nginx settings for the front of one door:  front.sh <door.conf> <folder for its files>
# It lets through only what the sign-in and the tools need, for one web address, and sends the result of a
# sign-in only to the AI the door was made for. The gateway behind it has no such setting.
set -euo pipefail
conf=$1 d=$2; get() { sed -n "s/^$1=//p" "$conf" | tail -n 1; }
address=$(get address) port=$(get port); host=${address#*://}
back=; for h in $(get return); do [[ $h =~ ^[a-z0-9.-]+$ ]] || { echo "front: odd return host $h" >&2; exit 1; }; back+="|${h//./\\.}"; done
[ -n "$back" ] || { echo "front: no return host" >&2; exit 1; }
cat <<NGINX
daemon off; master_process off; pid $d/front.pid; error_log $d/front.log warn;
events { worker_connections 128; }
http {
  access_log off; server_tokens off; client_max_body_size 8m;
  client_body_temp_path $d/tmp; proxy_temp_path $d/tmp; fastcgi_temp_path $d/tmp; uwsgi_temp_path $d/tmp; scgi_temp_path $d/tmp;
  limit_req_zone "x\$http_cf_connecting_ip" zone=signin:1m rate=30r/m; limit_req_status 429;
  map \$http_origin \$foreign { "" 0; "$address" 0; "~^https://(${back#|})\$" 0; default 1; }
  # Plain names only, one return address, and none of the settings that could replace it, so this check and the gateway read the same thing.
  map \$args \$auth_ok { default 0;
    "~redirect_uri=.*&redirect_uri=" 0; "~(^|&)(request|request_uri|response_mode)=" 0;
    "~^(?=.*(^|&)redirect_uri=https(:|%3[Aa])(/|%2[Ff])(/|%2[Ff])(${back#|})(/|%2[Ff])[^&@\\\\\\\\]*(&|\$))([A-Za-z0-9_-]+=[^&;]*(&|\$))+\$" 1; }
  server { listen 127.0.0.1:$port default_server; server_name _; return 421; }   # any other web address
  server {
    listen 127.0.0.1:$port; server_name ${host%%:*};
    if (\$foreign) { return 403; }
    proxy_pass_header Server; proxy_set_header Host \$http_host; proxy_http_version 1.1; proxy_set_header Connection "";
    proxy_buffering off; proxy_request_buffering on; proxy_read_timeout 300s;
    add_header X-Frame-Options DENY always; add_header Content-Security-Policy "frame-ancestors 'none'" always; add_header Referrer-Policy same-origin always;
    location = /mcp { proxy_pass http://127.0.0.1:$((port + 1000)); }
    location /.well-known/ { limit_except GET { deny all; } proxy_pass http://127.0.0.1:$((port + 1000)); }
    location = /.idp/auth { limit_except GET { deny all; } if (\$auth_ok = 0) { return 403; } proxy_pass http://127.0.0.1:$((port + 1000)); }
    location ~ "^/\.idp/auth/[0-9a-f-]{36}\$" { proxy_pass http://127.0.0.1:$((port + 1000)); }
    location ~ "^/\.idp/(token|register)\$" { limit_req zone=signin burst=20 nodelay; proxy_pass http://127.0.0.1:$((port + 1000)); }
    location /.auth/ { limit_req zone=signin burst=20 nodelay; proxy_pass http://127.0.0.1:$((port + 1000)); }
    location / { return 404; }
  }
}
NGINX

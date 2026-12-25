#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Runs inside a clean Debian 13 container, as root, with this repository at /kit:
#   podman run --rm --privileged -v "$PWD:/kit:ro" docker.io/library/debian:13 bash /kit/tests/doors-in-container.sh
# The container needs --privileged only because the doors build a sandbox of their own inside it.
set -euo pipefail
stage=$(mktemp -d); mkdir "$stage/gateway"
for f in /kit/sandbox/*.sh; do tr -d '\r' < "$f" > "$stage/${f##*/}"; done
for f in /kit/gateway/*.sh; do tr -d '\r' < "$f" > "$stage/gateway/${f##*/}"; done
cp -R /kit/windows/locks "$stage/locks"
cp "/kit/windows/locks/$(sed -n 's/^VERSION=//p' "$stage/start-dc.sh")/package-lock.json" "$stage/gateway/"
sh "$stage/setup-sandbox.sh"
bash "$stage/gateway/install.sh"
cd /; runuser -u dcagent -- /opt/doors/test-doors.sh

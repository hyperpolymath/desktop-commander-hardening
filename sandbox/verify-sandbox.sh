#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Acceptance test, run AS THE AGENT USER inside the sandbox distro.
# Every check must PASS before the agent is paired. Exit 1 on any FAIL.
set -u
fails=0
pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }
info() { printf 'INFO  %s\n' "$1"; }

[ "$(id -u)" -ne 0 ] && pass "running as unprivileged user $(id -un)" || fail "running as root"

if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    fail "sudo works without a password"
elif command -v sudo >/dev/null 2>&1; then
    fail "sudo is installed (it should be purged)"
else
    pass "sudo is not installed"
fi

[ -w /etc/wsl.conf ] && fail "/etc/wsl.conf is writable by the agent" || pass "/etc/wsl.conf is read-only to the agent"

# Windows drives: nothing mounted at or under /mnt/<letter>, whatever filesystem type it reports, and no
# Windows drive mounted anywhere else.
drives=$(awk '$3 == "drvfs" || $4 ~ /aname=drvfs/ || $2 ~ /^\/mnt\/[a-z](\/|$)/ {print $2}' /proc/mounts)
if [ -n "$drives" ]; then
    fail "Windows drives are mounted: $(echo "$drives" | tr '\n' ' ')"
else
    pass "no Windows drives are mounted"
fi
for d in /mnt/?; do
    [ -e "$d/Windows" ] || [ -e "$d/Users" ] && fail "$d exposes Windows files"
done

# Interop: running a Windows .exe from Linux.
# The WSLInterop binfmt handler lives in the kernel all distros share, so it shows as
# enabled whenever any other distro has interop on, and WSL creates /run/WSL/*_interop
# even when interop is off. Neither proves anything; the setting plus a real attempt do.
if awk '/^\[/{s=$0} s=="[interop]" && /^[[:space:]]*enabled[[:space:]]*=[[:space:]]*false/{f=1} END{exit !f}' /etc/wsl.conf 2>/dev/null; then
    pass "/etc/wsl.conf disables interop"
else
    fail "/etc/wsl.conf does not set [interop] enabled=false"
fi
probe=/usr/local/lib/dc-sandbox/interop-probe.exe
if [ -x "$probe" ]; then
    if timeout 30 "$probe" >/dev/null 2>&1; then
        fail "a Windows program ran from inside the sandbox (interop works)"
    else
        pass "a Windows program could not be run (interop blocked in practice)"
    fi
else
    fail "interop probe $probe missing; cannot prove Windows programs are blocked"
fi
[ -n "${WSL_INTEROP:-}" ] && info "WSL_INTEROP is set to $WSL_INTEROP"
if command -v cmd.exe >/dev/null 2>&1 || command -v powershell.exe >/dev/null 2>&1; then
    fail "Windows executables are on PATH"
else
    pass "no Windows executables on PATH"
fi

# What WSL shares between every distro: the scratch folder /mnt/wsl, where other distros leave the sockets that
# control them (Podman machine and Docker Desktop do), and WSLg's display, clipboard and sound. Two layers.
# /mnt is closed to everyone but root, which holds from the first moment.
if [ -x /mnt ] || [ -r /mnt ]; then
    fail "/mnt is open to the agent: what other distros share there is in reach"
else
    pass "/mnt is closed to the agent"
fi
# And seal-shared.sh unmounts them when this distro starts. That can take a moment, so wait before judging.
shared() {
    awk '$5 ~ /^\/mnt\/wslg?(\/|$)/ || $5 ~ /^\/tmp\/\.X11-unix(\/|$)/ {print $5}' /proc/self/mountinfo | sort -u | tr '\n' ' '
}
i=0
while [ -n "$(shared)" ] && [ "$i" -lt 20 ]; do sleep 0.5; i=$((i + 1)); done
left=$(shared)
if [ -n "$left" ]; then
    fail "folders shared with other distros and the desktop are mounted: $left"
else
    pass "nothing shared with other distros or the desktop is mounted"
fi

# Secrets that belong outside the sandbox.
for p in "$HOME/.ssh/id_ed25519" "$HOME/.ssh/id_rsa" "$HOME/.git-credentials" "$HOME/.config/gh/hosts.yml"; do
    [ -e "$p" ] && info "$p exists: make sure it is a narrowly scoped, sandbox-only credential"
done

info "network: the sandbox can still reach the internet, and services listening on localhost in Windows or in another WSL distro; keep those authenticated"

if [ "$fails" -eq 0 ]; then
    echo "RESULT: all boundary checks passed"
    exit 0
fi
echo "RESULT: $fails check(s) failed"
exit 1

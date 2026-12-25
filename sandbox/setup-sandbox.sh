#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Run once as root inside a NEW, dedicated WSL distro (never your everyday one).
# Creates an unprivileged agent user and turns off the WSL features that let
# Linux processes reach Windows: interop (running .exe files) and drive mounts.
# Takes effect after `wsl --terminate <distro>`.
set -eu

AGENT=${AGENT_USER:-dcagent}
HERE=$(dirname -- "$0")

if [ "$(id -u)" -ne 0 ]; then
    echo "setup-sandbox: run as root (wsl -d <distro> -u root ...)" >&2
    exit 1
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q --no-install-recommends ca-certificates git curl xz-utils libatomic1

# Node.js: Debian's packaged Node is older than Desktop Commander needs (>= 22.12), so
# install the official LTS build from nodejs.org, pinned by SHA-256, root-owned.
NODE_VERSION=${NODE_VERSION:-26.13.1}
case "$(uname -m)" in
    x86_64)  NODE_ARCH=x64;   NODE_SHA256=${NODE_SHA256:-5c063e46bab0fbc1c17cc445d7ff129cbdcd0471be6ed83b6ab864f8143bc864} ;;
    aarch64) NODE_ARCH=arm64; NODE_SHA256=${NODE_SHA256:-89e1853138db51e8b82d3e98ba9c0d3f2956a28e5e55ea1b7e12d25aae92d5dd} ;;
    *) echo "setup-sandbox: unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac
NODE_DIR=/opt/node-v$NODE_VERSION-linux-$NODE_ARCH
if [ ! -x "$NODE_DIR/bin/node" ]; then
    tarball=$(mktemp)
    curl -fsSL --proto '=https' "https://nodejs.org/dist/v$NODE_VERSION/node-v$NODE_VERSION-linux-$NODE_ARCH.tar.xz" -o "$tarball"
    echo "$NODE_SHA256  $tarball" | sha256sum -c - || { rm -f "$tarball"; echo "setup-sandbox: Node checksum mismatch" >&2; exit 1; }
    tar -xJf "$tarball" -C /opt --no-same-owner
    rm -f "$tarball"
fi
for b in node npm npx; do ln -sf "$NODE_DIR/bin/$b" "/usr/local/bin/$b"; done
# Remove Debian's older Node if an earlier run installed it.
if dpkg -s nodejs >/dev/null 2>&1; then
    apt-get purge -y -q nodejs npm && apt-get autoremove -y -q
fi
# Nobody in this distro may escalate. Root is reachable only from Windows
# (`wsl -u root`), which the agent cannot run once interop is off.
# Debian's sudo refuses removal when root has no password unless forced.
if dpkg -s sudo >/dev/null 2>&1; then
    SUDO_FORCE_REMOVE=yes apt-get purge -y -q sudo
fi

if ! id "$AGENT" >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash "$AGENT"
fi
passwd -l "$AGENT" >/dev/null
for group in sudo adm docker wheel; do
    gpasswd -d "$AGENT" "$group" >/dev/null 2>&1 || true
done
install -d -o "$AGENT" -g "$AGENT" -m 700 "/home/$AGENT/work"

# Root-owned copies the agent cannot edit.
install -d -o root -g root -m 755 /usr/local/lib/dc-sandbox
for f in verify-sandbox.sh start-dc.sh; do
    install -o root -g root -m 755 "$HERE/$f" "/usr/local/lib/dc-sandbox/$f"
done
rm -rf /usr/local/lib/dc-sandbox/locks
cp -r "$HERE/locks" /usr/local/lib/dc-sandbox/locks
chown -R root:root /usr/local/lib/dc-sandbox/locks
chmod -R u=rwX,go=rX /usr/local/lib/dc-sandbox/locks
# A harmless Windows program (whoami.exe, copied from this PC by New-DcSandbox.ps1)
# that verify-sandbox.sh tries to run to prove interop is blocked.
if [ -f "$HERE/interop-probe.exe" ]; then
    install -o root -g root -m 755 "$HERE/interop-probe.exe" /usr/local/lib/dc-sandbox/interop-probe.exe
fi

cat > /etc/wsl.conf <<EOF
# Desktop Commander sandbox: no Windows interop, no Windows drives.
[boot]
systemd=false

[user]
default=$AGENT

[interop]
enabled=false
appendWindowsPath=false

[automount]
enabled=false
mountFsTab=false
EOF
chmod 644 /etc/wsl.conf

echo "setup-sandbox: done. Now run: wsl --terminate <distro>"

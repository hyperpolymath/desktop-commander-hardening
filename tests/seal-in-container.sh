#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Runs sandbox/seal-shared.sh where it can do no harm: in a privileged container, on a stand-in for the folders
# that WSL shares between distros. Checks that it empties them for the distro it runs in, leaves every other
# distro's view alone, and brings the DNS file up to date.
#   docker run --rm --privileged -v "$PWD:/kit:ro" debian:13 sh /kit/tests/seal-in-container.sh
set -eu
seal=${1:-/kit/sandbox/seal-shared.sh}
bad=0
t() { if [ "$2" = "$3" ]; then echo "PASS $1"; else bad=$((bad + 1)); echo "FAIL $1: got [$2], want [$3]"; fi; }

# "Every distro" is this mount namespace: shared folders, one with something mounted inside it by another distro.
mkdir -p /mnt/wsl /mnt/wslg /tmp/.X11-unix /src
for m in /mnt/wsl /mnt/wslg /tmp/.X11-unix; do mount -t tmpfs none "$m"; mount --make-shared "$m"; done
mkdir /mnt/wsl/other-distro; echo socket > /src/s; mount --bind /src /mnt/wsl/other-distro
echo 'nameserver 192.0.2.53' > /mnt/wsl/resolv.conf; echo display > /tmp/.X11-unix/X0; echo sound > /mnt/wslg/PulseServer
umount /etc/resolv.conf 2>/dev/null || true      # a container engine mounts its own there
echo 'nameserver 198.51.100.1' > /etc/resolv.conf

# "The sandbox" is a second namespace that shares those mounts, as each WSL distro does.
look='
    echo "files:$(ls -A /mnt/wsl /mnt/wslg /tmp/.X11-unix 2>/dev/null | grep -c -v -e "^/" -e "^$")"
    echo "mounts:$(awk "\$5 ~ /^\\/mnt\\/wslg?(\\/|\$)/ || \$5 ~ /^\\/tmp\\/\\.X11-unix(\\/|\$)/" /proc/self/mountinfo | wc -l)"'
t "before, the sandbox sees what is shared (so the test can tell)" "$(unshare -m --propagation unchanged sh -c "$look" | tr '\n' ' ')" "files:4 mounts:4 "
t "after, nothing is left in those folders and nothing of them is mounted" "$(unshare -m --propagation unchanged sh -c "sh '$seal'; $look" | tr '\n' ' ')" "files:0 mounts:0 "
t "the DNS file was brought up to date" "$(cat /etc/resolv.conf)" 'nameserver 192.0.2.53'
t "every other distro still has what another distro mounted in the shared folder" "$(cat /mnt/wsl/other-distro/s 2>&1)" socket
t "and the desktop's display and sound" "$(cat /tmp/.X11-unix/X0 /mnt/wslg/PulseServer 2>&1 | tr '\n' ' ')" 'display sound '

# Negative control: the same script without its "private first" step must be seen to damage the others.
sed 's/mount --make-rprivate "\$1" && //' "$seal" > /tmp/seal-unsafe.sh
if grep -q 'make-rprivate "\$1"' /tmp/seal-unsafe.sh; then bad=$((bad + 1)); echo "FAIL the control could not take the step out"; fi
unshare -m --propagation unchanged sh /tmp/seal-unsafe.sh >/dev/null 2>&1 || true
t "without that step the others lose it (so the test can tell)" "$(cat /mnt/wsl/other-distro/s 2>/dev/null || echo gone)" gone
[ "$bad" = 0 ] || { echo "$bad failed"; exit 1; }
echo "all passed"

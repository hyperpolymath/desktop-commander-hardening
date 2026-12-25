#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# WSL runs this as root each time the sandbox distro starts ([boot] command in /etc/wsl.conf).
#
# WSL gives every distro the same scratch folder, /mnt/wsl, and other distros leave things in it: Podman machine
# and Docker Desktop keep there the sockets that control them. WSLg shares the Windows desktop's display,
# clipboard and sound the same way, at /mnt/wslg and /tmp/.X11-unix. This takes them out of this distro and
# leaves every other distro as it was.
#
# It is the second of two layers. The first is that setup-sandbox.sh closes /mnt to everyone but root, which
# holds from the first moment. This one runs a moment after the distro starts, so until it has run, a program
# started as the agent can still reach /tmp/.X11-unix. verify-sandbox.sh fails while anything here is still
# mounted, and start-dc.sh does not start the agent then.
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH

seal() {
    mountpoint -q "$1" || return 0
    # Private first. These mounts are shared with every distro, and without this step the unmount would reach
    # all of them. If it cannot be made private, leave it mounted: verify-sandbox.sh then fails, which is safe.
    mount --make-rprivate "$1" && umount -R "$1"
}
seal /tmp/.X11-unix
seal /mnt/wslg

# WSL keeps its DNS settings in the shared folder, so here /etc/resolv.conf is an ordinary file and this brings it
# up to date at each start. Wait a moment for WSL to write them. If they never come, the last copy stays.
i=0
while [ ! -s /mnt/wsl/resolv.conf ] && [ "$i" -lt 20 ]; do sleep 0.25; i=$((i + 1)); done
if [ -s /mnt/wsl/resolv.conf ]; then
    cat /mnt/wsl/resolv.conf > /etc/resolv.conf.new && chmod 644 /etc/resolv.conf.new && mv -f /etc/resolv.conf.new /etc/resolv.conf
fi
seal /mnt/wsl

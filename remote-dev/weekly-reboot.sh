#!/bin/bash
# Installed as /usr/local/bin/dorm-dev-weekly-reboot and run by
# dorm-dev-weekly-reboot.timer every 30 minutes from 04:00 to 06:30 on Sundays.
# The first run that finds the host safe to restart reboots it; later runs see
# the short uptime and do nothing. dorm-dev-boot-check repairs the session.
set -u

skip() {
    echo "Not rebooting: $*"
    exit 0
}

up=$(cut -d. -f1 /proc/uptime)
((up >= 12 * 3600)) || skip "up only $((up / 60)) minutes"

[[ -e /var/lib/pacman/db.lck ]] && skip "pacman is running"

# T3 holds this inhibitor while agents are working.
systemd-inhibit --list --no-legend | grep -q '^T3 Code ' &&
    skip "T3 agents are working"

# A half-finished kernel or NVIDIA update would leave the host unbootable or
# without its GPU; leave it running until someone looks.
for f in /boot/vmlinuz-linux /boot/initramfs-linux.img; do
    [[ -s $f ]] || skip "$f is missing"
done
kdir=
for d in /usr/lib/modules/*/; do
    # The directory whose kernel is the one /boot will boot, not just the
    # last in glob order (7.3.10 sorts before 7.3.6).
    [[ -f ${d}pkgbase && $(<"${d}pkgbase") == linux ]] &&
        cmp -s "${d}vmlinuz" /boot/vmlinuz-linux && kdir=$d
done
[[ -n $kdir ]] || skip "no linux module directory matches /boot/vmlinuz-linux"
compgen -G "${kdir}updates/dkms/nvidia.ko*" >/dev/null ||
    skip "NVIDIA DKMS module missing for $(basename "$kdir")"

echo "Rebooting for the weekly restart (up $((up / 3600)) hours)."
systemctl reboot

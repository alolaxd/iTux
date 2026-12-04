#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Build the iTux guest disk from Fedora's official ARM64 Minimal image. Runs inside a privileged Fedora 45
# container (see Scripts/build-guest.sh): /work holds fedora.raw, /guest this folder (read only).
#   build-image.sh OUT.raw SIZE_GB "PACKAGES..."
set -euo pipefail
OUT="/work/$1"; SIZE="$2"; PKGS="$3"; M=/mnt/itux
cp --sparse=always /work/fedora.raw "$OUT"; truncate -s "${SIZE}G" "$OUT"
sfdisk --relocate gpt-bak-std "$OUT" 2>/dev/null || true
echo ', +' | sfdisk --no-reread --force -N 3 "$OUT" >/dev/null
part() { sfdisk -J "$OUT" | python3 -c "import json,sys;p=json.load(sys.stdin)['partitiontable']['partitions'][$1-1];print(p['start']*512,p['size']*512)"; }
loop() { read -r off size < <(part "$1"); losetup -f --show -o "$off" --sizelimit "$size" "$OUT"; }
L3=$(loop 3); L2=$(loop 2); L1=$(loop 1)
cleanup() { umount -R "$M" 2>/dev/null || true; losetup -d "$L1" "$L2" "$L3" 2>/dev/null || true; }
trap cleanup EXIT
e2fsck -fy "$L3" >/dev/null || true; resize2fs "$L3" >/dev/null
mkdir -p "$M"; mount "$L3" "$M"; mount "$L2" "$M/boot"; mount "$L1" "$M/boot/efi"
for d in proc sys dev dev/pts; do mount --bind /$d "$M/$d"; done
rm -f "$M/etc/resolv.conf"; cp /etc/resolv.conf "$M/etc/resolv.conf"
inside() { chroot "$M" /bin/bash -c "$*"; }
mkdir -p /work/dnf-cache "$M/var/cache/libdnf5"; mount --bind /work/dnf-cache "$M/var/cache/libdnf5"
DNF="dnf -y -q --setopt=install_weak_deps=False --setopt=keepcache=True --setopt=max_parallel_downloads=12 --setopt=fastestmirror=True"
inside "$DNF install --skip-unavailable $PKGS"
cp -a /guest/rootfs/. "$M/"
inside "/usr/local/bin/itux-image-setup"
# Files written from here carry no SELinux labels; label the whole system as Fedora's installer would.
umount "$M/var/cache/libdnf5"
inside "setfiles -F -e /proc -e /sys -e /dev -e /boot/efi /etc/selinux/targeted/contexts/files/file_contexts /" 
inside "setfiles -F /etc/selinux/targeted/contexts/files/file_contexts /boot" 
rm -rf "$M"/var/cache/libdnf5/* "$M"/var/log/dnf*; ln -sf ../run/systemd/resolve/stub-resolv.conf "$M/etc/resolv.conf"
fstrim -v "$M" >/dev/null 2>&1 || true
echo "built $OUT: $(df -h "$M" | tail -1)"

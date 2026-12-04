#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Every boot: grow the root partition into the disk (the app can make the disk bigger).
# First boot: create the player account.
src=$(findmnt -no SOURCE /); src=${src%%[*}; fs=$(findmnt -no FSTYPE /)
n=$(echo "$src" | grep -o '[0-9]*$'); disk=${src%"$n"}; part=$(basename "$src")
sectors=$(cat /sys/class/block/$(basename "$disk")/size); end=$(( $(cat /sys/class/block/$part/start) + $(cat /sys/class/block/$part/size) ))
if [ $(( sectors - end )) -gt 204800 ]; then
  sfdisk --relocate gpt-bak-std "$disk" 2>/dev/null
  echo ', +' | sfdisk --no-reread --force -N "$n" "$disk" >/dev/null 2>&1; partx -u "$disk"
  case $fs in ext4) resize2fs "$src";; xfs) xfs_growfs /;; btrfs) btrfs filesystem resize max /;; esac
  echo "ITUX-GREW $fs $(df -h / | tail -1)"
fi
[ -f /var/lib/itux-ready ] && exit 0
id gamer >/dev/null 2>&1 || { useradd -m -G wheel,video,audio,input gamer; echo gamer:gamer | chpasswd 2>/dev/null; }
echo 'gamer ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/itux; chmod 440 /etc/sudoers.d/itux
touch /var/lib/itux-ready

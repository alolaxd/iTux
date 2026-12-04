#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Runs once on the first boot of the stock Fedora image the app downloads: installs the
# iTux desktop with dnf straight from Fedora's mirrors, then reboots into it.
# Scripts/make-credentials.py fills in @PACKAGES@ and @ROOTFS@ (Guest/packages.txt, Guest/rootfs).
VERSION=@VERSION@
[ "$(cat /var/lib/itux-desktop 2>/dev/null)" = "$VERSION" ] && exit 0
first=1; [ -f /var/lib/itux-desktop ] && first=0
exec > >(tee -a /var/log/itux-setup.log /dev/tty1) 2>&1
say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
chvt 1 2>/dev/null || true; clear >/dev/tty1 2>/dev/null || true
if [ $first = 1 ]; then say "setting up the iTux desktop, this only happens once"; else say "updating the iTux desktop"; fi

say "waiting for the network"
for i in $(seq 1 90); do getent hosts mirrors.fedoraproject.org >/dev/null && break; sleep 2; done
getent hosts mirrors.fedoraproject.org >/dev/null || { say "no internet, will try again next boot"; exit 1; }

say "downloading and installing packages from fedora (this can take a while)"
ok=
for try in 1 2 3; do
  if dnf -y install --setopt=install_weak_deps=False --setopt=max_parallel_downloads=10 --skip-unavailable @PACKAGES@; then ok=1; break; fi
  say "dnf failed, retrying ($try)"; sleep 5
done
[ -n "$ok" ] || { say "install failed, will try again next boot"; exit 1; }

say "adding the iTux files"
fail() { say "setup failed ($1), will try again next boot"; exit 1; }
echo '@ROOTFS@' | base64 -d | tar -xzf - -C / --no-same-owner || fail "unpacking files"
chmod 755 /usr/local/bin/steam /usr/local/bin/itux-image-setup || fail "files missing"
/usr/local/bin/itux-image-setup || fail "account and login setup"
restorecon -RF /etc/greetd /etc/skel /usr/local/bin /usr/share/applications /home/gamer /etc/sudoers.d 2>/dev/null || true
dnf clean all >/dev/null 2>&1 || true

echo "$VERSION" > /var/lib/itux-desktop
echo "ITUX-SETUP-DONE"
if [ $first = 1 ]; then
  say "done, restarting into the desktop"; sleep 3; systemctl reboot
else
  systemctl daemon-reload; systemctl restart systemd-binfmt 2>/dev/null || true
  say "done, starting the desktop"
fi

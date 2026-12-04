#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# Builds Resources/Guest/credentials.json: systemd credentials the app hands to the stock Fedora
# image. They add three services that need nothing inside the image beforehand:
#   itux-first-boot  every boot: grow the disk; first boot: create the player account (Guest/first-boot.sh)
#   itux-setup       install or update the desktop with dnf (Guest/itux-setup.sh, packages.txt, rootfs)
#   itux-up          prints the markers the app follows (ITUX-BOOTED, ITUX-DESKTOP)
import base64, gzip, hashlib, io, json, pathlib, tarfile

root = pathlib.Path(__file__).resolve().parent.parent
guest = root / "Guest"
out = root / "Resources/Guest/credentials.json"

pkgs = " ".join(l.strip() for l in (guest / "packages.txt").read_text().splitlines()
                if l.strip() and not l.lstrip().startswith("#"))

buf = io.BytesIO()
# Fixed gzip time, so the same files always give the same setup version (no needless updates).
with gzip.GzipFile(fileobj=buf, mode="wb", mtime=0) as gz, tarfile.open(fileobj=gz, mode="w", format=tarfile.PAX_FORMAT) as t:
    for p in sorted((guest / "rootfs").rglob("*")):
        if p.name == ".DS_Store" or not p.is_file():
            continue
        info = t.gettarinfo(str(p), str(p.relative_to(guest / "rootfs")))
        info.uid = info.gid = 0; info.uname = info.gname = "root"; info.mtime = 0
        info.mode = 0o755 if "/bin/" in "/" + info.name else 0o644
        with p.open("rb") as f:
            t.addfile(info, f)
rootfs = base64.b64encode(buf.getvalue()).decode()

setup = (guest / "itux-setup.sh").read_text().replace("@PACKAGES@", pkgs).replace("@ROOTFS@", rootfs)
version = hashlib.sha256(setup.encode()).hexdigest()[:12]
setup = setup.replace("@VERSION@", version)

def b64(s): return base64.b64encode(s.encode()).decode()

up = r"""#!/bin/sh
echo ITUX-BOOTED $(uname -r) pages $(getconf PAGESIZE), up $(cut -d" " -f1 /proc/uptime) s
df -h / | tail -1; free -m | sed -n 2p
for i in $(seq 1 90); do pgrep -x labwc >/dev/null && break; sleep 1; done
echo ITUX-DESKTOP $(pgrep -x labwc >/dev/null && echo labwc || echo none) up $(cut -d" " -f1 /proc/uptime) s
sleep 5
echo ITUX-INFO bar $(pgrep -x waybar >/dev/null && echo up || echo down), fex $(ls /proc/sys/fs/binfmt_misc 2>/dev/null | grep -c FEX), \
  menu $(labwc-menu-generator -p -t foot 2>/dev/null | grep -c "<item"), sound $(ls /dev/snd 2>/dev/null | grep -c pcm), $(free -m | awk '/Mem/{print "ram " $3 "/" $2 " MB"}')
"""

never = "[Unit]\nConditionPathExists=/run/itux-never\n"
c = {
    # Fedora's first-run screens and waits the app does not need.
    "systemd.unit-dropin.initial-setup.service": never,
    "systemd.unit-dropin.plymouth-start.service": never,
    "systemd.unit-dropin.NetworkManager-wait-online.service": never,
    "systemd.unit-dropin.flatpak-add-fedora-repos.service": never,
    "tmpfiles.extra": "".join(f"f~ /run/{name} 0700 root root - {b64(text)}\n" for name, text in [
        ("itux-first-boot", (guest / "first-boot.sh").read_text()),
        ("itux-setup", setup),
        ("itux-up", up),
    ]),
    "systemd.extra-unit.itux-first-boot.service": """[Unit]
Description=iTux disk and account
After=local-fs.target systemd-tmpfiles-setup.service
Before=systemd-user-sessions.service
[Service]
Type=oneshot
ExecStart=/bin/sh /run/itux-first-boot
StandardOutput=journal+console
StandardError=inherit
""",
    "systemd.extra-unit.itux-setup.service": """[Unit]
Description=iTux desktop setup
After=itux-first-boot.service systemd-tmpfiles-setup.service NetworkManager.service
Wants=NetworkManager.service
Before=getty@tty1.service systemd-user-sessions.service display-manager.service
[Service]
Type=oneshot
TimeoutStartSec=infinity
ExecStart=/bin/bash /run/itux-setup
StandardOutput=journal+console
StandardError=inherit
""",
    # DefaultDependencies=no: the targets that pull it in must not wait for it.
    "systemd.extra-unit.itux-up.service": """[Unit]
DefaultDependencies=no
Description=iTux boot marker
After=itux-setup.service graphical.target
[Service]
Type=oneshot
TimeoutStartSec=infinity
ExecStart=/bin/sh /run/itux-up
StandardOutput=journal+console
StandardError=inherit
""",
}
for t in ("multi-user.target", "graphical.target"):
    c["systemd.unit-dropin." + t] = "[Unit]\nWants=itux-first-boot.service itux-setup.service itux-up.service\n"

out.write_text(json.dumps(c, indent=1) + "\n")
print(f"{out.relative_to(root)}: setup {version}, {len(pkgs.split())} packages, rootfs {len(buf.getvalue())} bytes, "
      f"total {len(json.dumps(c))} bytes")

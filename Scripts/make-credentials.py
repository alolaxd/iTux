#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# Puts the first-boot desktop setup (Guest/itux-setup.sh, Guest/packages.txt, Guest/rootfs)
# into Resources/Guest/credentials.json, which the app hands to the stock Fedora image.
import base64, io, json, pathlib, tarfile

root = pathlib.Path(__file__).resolve().parent.parent
guest = root / "Guest"
out = root / "Resources/Guest/credentials.json"

pkgs = " ".join(l.strip() for l in (guest / "packages.txt").read_text().splitlines()
                if l.strip() and not l.lstrip().startswith("#"))

buf = io.BytesIO()
with tarfile.open(fileobj=buf, mode="w:gz", format=tarfile.PAX_FORMAT) as t:
    for p in sorted((guest / "rootfs").rglob("*")):
        if p.name == ".DS_Store" or not p.is_file():
            continue
        info = t.gettarinfo(str(p), str(p.relative_to(guest / "rootfs")))
        info.uid = info.gid = 0; info.uname = info.gname = "root"; info.mtime = 0
        info.mode = 0o755 if "/bin/" in "/" + info.name else 0o644
        with p.open("rb") as f:
            t.addfile(info, f)
rootfs = base64.b64encode(buf.getvalue()).decode()

script = (guest / "itux-setup.sh").read_text().replace("@PACKAGES@", pkgs).replace("@ROOTFS@", rootfs)

c = json.loads(out.read_text())
lines = [l for l in c["tmpfiles.extra"].splitlines() if l and "/run/itux-setup " not in l]
lines.append("f~ /run/itux-setup 0700 root root - " + base64.b64encode(script.encode()).decode())
c["tmpfiles.extra"] = "\n".join(lines) + "\n"
c["systemd.extra-unit.itux-setup.service"] = """[Unit]
Description=iTux desktop setup
ConditionPathExists=!/var/lib/itux-desktop
After=itux-first-boot.service systemd-tmpfiles-setup.service NetworkManager.service
Wants=NetworkManager.service
Before=getty@tty1.service systemd-user-sessions.service display-manager.service
[Service]
Type=oneshot
TimeoutStartSec=infinity
ExecStart=/bin/bash /run/itux-setup
StandardOutput=journal+console
StandardError=inherit
"""
for t in ("multi-user.target", "graphical.target"):
    c["systemd.unit-dropin." + t] = "[Unit]\nWants=itux-first-boot.service itux-setup.service itux-up.service\n"

out.write_text(json.dumps(c, indent=1) + "\n")
print(f"{out.relative_to(root)}: {len(pkgs.split())} packages, rootfs {len(buf.getvalue())} bytes, "
      f"total {len(json.dumps(c))} bytes")

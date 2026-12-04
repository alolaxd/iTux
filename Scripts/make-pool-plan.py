#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""make-pool-plan.py ROOT LOG [EXTRA]: write ROOT/pool.txt from a run with WINERUN_NOPLAN=1 WINEHOST_LAYOUTS=1.
EXTRA more copies are planned of every image."""
import os, re, struct, sys
root, log, extra = sys.argv[1], sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 1
peak = {}
for m in re.finditer(r"layout ([0-9a-f]{8}) (\d+) (\d+)", open(log, errors="replace").read()):
    k = (int(m[1], 16), int(m[2])); peak[k] = max(peak.get(k, 0), int(m[3]))
def layout(path):
    d = open(path, "rb").read(4096)
    if d[:2] != b"MZ": return None
    pe = struct.unpack_from("<I", d, 60)[0]
    n, opt = struct.unpack_from("<H", d, pe + 6)[0], struct.unpack_from("<H", d, pe + 20)[0]
    image = struct.unpack_from("<I", d, pe + 80)[0]
    h, code = 2166136261, 0
    for i in range(n):
        o = pe + 24 + opt + 40 * i
        vsize, va = struct.unpack_from("<II", d, o + 8)
        if not struct.unpack_from("<I", d, o + 36)[0] & 0x20000000 or d[o:o+8] == b".hexpthk": continue
        for v in (va, vsize): h = ((h ^ v) * 16777619) & 0xffffffff
        code += 1
    return ((h or 1), (image + 65535) // 65536) if code else None
files = {}
for d, _, names in os.walk(root):
    for n in names:
        p = os.path.join(d, n)
        k = layout(p) if n.lower().endswith((".dll", ".exe", ".sys", ".drv", ".cpl", ".ocx")) else None
        if k: files.setdefault(k, os.path.relpath(p, root))
missing = [k for k in peak if k not in files]
with open(os.path.join(root, "pool.txt"), "w") as f:
    for k, c in sorted(peak.items(), key=lambda x: files.get(x[0], "")):
        if k in files: f.write("%d %s\n" % (c + extra, files[k]))
print("%d images planned, %d copies, %d layouts without a file" % (len(peak) - len(missing), sum(peak.values()), len(missing)))
sys.exit(1 if missing else 0)

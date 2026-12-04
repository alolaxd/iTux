#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Refuse to ship personal data: check-private.py DIR [TEAM_ID...]
Scans every file, as bytes (ASCII/UTF-8) and as UTF-16LE/BE text. Exit 1 if anything is found, 2 if it could not check.
Emails: only the developer's own block (public ones, such as mailing lists, may ship). They are collected from this
Mac on each run and never stored or printed: signing certificates, Git, the Apple account, and the optional
~/.config/itux/private-emails.txt. Apple private relay addresses always block."""
import getpass, glob, os, re, socket, subprocess, sys

if len(sys.argv) < 2 or not os.path.isdir(sys.argv[1]):
    sys.exit(2)
root, teams = sys.argv[1], [t for t in sys.argv[2:] if t]
user = getpass.getuser()
EMAIL = re.compile(rb"[A-Za-z0-9._%+-]+@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}")

def run(*cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=20).stdout.strip()
    except Exception:
        return ""

io = run("ioreg", "-rd1", "-c", "IOPlatformExpertDevice")
names = [run("scutil", "--get", k) for k in ("ComputerName", "LocalHostName", "HostName")] + [socket.gethostname().split(".")[0]]
BAD = [("user name", user), ("home path", "/Users/")] + [("Mac name", n) for n in names if len(n) > 3]
BAD += [("serial number or hardware UUID", v) for v in re.findall(r'"IOPlatform(?:SerialNumber|UUID)" = "([^"]+)"', io)]
BAD += [("Team ID", t) for t in teams]
BAD = [(label, re.compile(re.escape(v.encode()), 0 if label == "home path" else re.I)) for label, v in BAD]

TEXT_EMAIL = re.compile(EMAIL.pattern.decode())
home = os.path.expanduser("~")
sources = [run("git", "config", "--global", "user.email"), run("defaults", "read", "MobileMeAccounts", "Accounts"),
           run("security", "find-certificate", "-a", "-c", "Apple Development"), run("security", "find-certificate", "-a", "-c", "Apple Distribution")]
for repo in glob.glob(home + "/Projects/*/.git"):
    sources.append(run("git", "-C", os.path.dirname(repo), "log", "-n", "5000", "--format=%ae %ce"))
try:
    sources.append(open(home + "/.config/itux/private-emails.txt").read())
except FileNotFoundError:
    pass
PUBLIC = re.compile(r"^(noreply@github\.com)$", re.I)
mine = {e for t in sources for e in TEXT_EMAIL.findall(t) if not PUBLIC.match(e)}
if not mine:
    print("could not find the developer's own email addresses, so this cannot be checked")
    sys.exit(2)
BAD += [("the developer's email", re.compile(re.escape(e.encode()), re.I)) for e in mine]
BAD += [("Apple private relay email", re.compile(rb"@privaterelay\.appleid\.com", re.I))]

def wide(data, start):
    """The other-byte view of data, with non-ASCII units replaced so they break matches."""
    lo, hi = data[start::2], data[start + 1::2]
    n = min(len(lo), len(hi))
    lo, hi = lo[:n], hi[:n]
    keep = bytes(1 if b == 0 else 0 for b in range(256))
    mask = hi.translate(keep)
    return bytes(a if m else 0 for a, m in zip(lo, mask))

found, files = [], 0
for d, _, names in os.walk(root):
    for name in names:
        p = os.path.join(d, name)
        if os.path.islink(p):
            data = os.readlink(p).encode()
        else:
            data = open(p, "rb").read()
        files += 1
        rel = os.path.relpath(p, root)
        views = [("text", data), ("utf16", wide(data, 0)), ("utf16", wide(data, 1)), ("name", rel.encode())]
        for kind, v in views:
            for label, rx in BAD:
                if rx.search(v):
                    found.append((rel, kind, label))
if not files:
    sys.exit(2)
for f in sorted(set(found)):
    print("%s: %s: %s" % f)
print("%d files checked, %d findings" % (files, len(set(found))))
sys.exit(1 if found else 0)

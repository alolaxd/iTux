#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Build build/fedora/itux.raw (the iTux guest) in a privileged Fedora 45 container: Scripts/build-guest.sh [SIZE_GB]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKGS="$(grep -v '^#' "$ROOT/Guest/packages.txt" | tr '\n' ' ')"
docker run --rm --privileged -v "$ROOT/build/fedora:/work" -v "$ROOT/Guest:/guest:ro" registry.fedoraproject.org/fedora:45 \
  bash -c "dnf -y -q --setopt=max_parallel_downloads=12 --setopt=fastestmirror=True install e2fsprogs util-linux python3 >/dev/null && bash /guest/build-image.sh itux.raw ${1:-12} '$PKGS'"

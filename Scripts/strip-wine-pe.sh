#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Strip debug sections from Wine's PE files into build/wine-pe: they would be mapped into the code pool.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; B="$ROOT/build"; S="$(ls -d "$B"/dl/x-llvm/*)/bin/llvm-strip"; M="$B/wine-mac"
rm -rf "$B/wine-pe"; mkdir -p "$B/wine-pe"
for f in "$M"/dlls/*/aarch64-windows/*.{dll,drv,exe,acm,ax,cpl,ocx,sys,tlb,vxd,ds,com} "$M"/programs/*/aarch64-windows/*.{exe,com}; do [ -f "$f" ] || continue
  d="$B/wine-pe/$(basename "$(dirname "$(dirname "$f")")")/aarch64-windows"; mkdir -p "$d"; "$S" --strip-debug -o "$d/$(basename "$f")" "$f" 2>/dev/null || cp "$f" "$d/" & [ $(jobs -r | wc -l) -lt 10 ] || wait -n 2>/dev/null || wait; done; wait
mkdir -p "$B/wine-pe/xtajit64/aarch64-windows"; "$S" --strip-all -o "$B/wine-pe/xtajit64/aarch64-windows/xtajit64.dll" "$B/fex-ec/Bin/libarm64ecfex.dll"
du -sh "$B/wine-pe"

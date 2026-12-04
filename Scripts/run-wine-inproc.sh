#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Run a Windows program in a single process: Scripts/run-wine-inproc.sh prog.exe [args]
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; R="${WINEROOT:-$ROOT/build/wine-root}"
export WINEPREFIX="${WINEPREFIX:-$ROOT/build/prefix-dev}" WINESERVERDIR="${WINESERVERDIR:-/tmp}" WINESERVERNLS="$R/nls" WINEDEBUG="${WINEDEBUG:--all,err+all}" USER=player HOME="${WINEPREFIX:-$ROOT/build/prefix-dev}"
[ -z "${ITUX_RULES:-}" ] || export DYLD_INSERT_LIBRARIES="$ROOT/build/iosrules.dylib"
exec "$ROOT/build/winerun" "$ROOT/build/wine-inproc/lib" "$R" "$@"

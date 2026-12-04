#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Build the single-process Wine pieces (ntdll.so and wineserver.dylib) for macOS from the configured tree in build/wine-mac.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; B="$ROOT/build"; S="$B/wine-src"; M="$B/wine-mac"; O="$B/wine-inproc"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
CC="$(xcrun -f clang)"; SDK="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p "$O/obj/ntdll" "$O/obj/server" "$O/dlls/ntdll"
F=(-std=gnu23 -O2 -g -arch arm64 -isysroot "$SDK" -fPIC -fvisibility=hidden -fno-strict-aliasing -D_REENTRANT -DWINE_INPROC -DWINE_SERVER_INPROC -w)
N=(); for f in "$S"/dlls/ntdll/unix/*.c; do o="$O/obj/ntdll/$(basename "$f" .c).o"; N+=("$o")
  "$CC" "${F[@]}" -I"$M/dlls/ntdll" -I"$S/dlls/ntdll" -I"$M/include" -I"$S/include" -D_NTSYSTEM_ -DWINE_UNIX_LIB -D__WINESRC__ -DLIBDIR='"/usr/local/lib"' -DBINDIR='"/usr/local/bin"' -DDATADIR='"/usr/local/share"' -DSYSTEMDLLPATH='""' -DSYSCONFDIR='"/usr/local/etc"' -c -o "$o" "$f" & done; wait
[ -f "$M/dlls/ntdll/unix/version.o" ] && cp "$M/dlls/ntdll/unix/version.o" "$O/obj/ntdll/version.o" && N+=("$O/obj/ntdll/version.o")
"$CC" -arch arm64 -isysroot "$SDK" -dynamiclib -install_name @rpath/ntdll.so -Wl,-rpath,@loader_path/ -o "$O/dlls/ntdll/ntdll.so" $(printf '%s\n' "${N[@]}" | sort -u) -framework IOKit -framework CoreFoundation -framework CoreServices
V=(); for f in "$S"/server/*.c; do o="$O/obj/server/$(basename "$f" .c).o"; V+=("$o")
  "$CC" "${F[@]}" -include "$S/server/inproc.h" -I"$M/server" -I"$S/server" -I"$M/include" -I"$S/include" -D__WINESRC__ -DWINE_UNIX_LIB -DBINDIR='"/usr/local/bin"' -DDATADIR='"/usr/local/share"' -c -o "$o" "$f" & done; wait
"$CC" -arch arm64 -isysroot "$SDK" -dynamiclib -install_name @rpath/wineserver.dylib -o "$O/wineserver.dylib" "${V[@]}" -framework CoreFoundation
rm -rf "$O"/p[0-9]* "$O/lib"; mkdir -p "$O/lib"; cp "$O/wineserver.dylib" "$O/lib/"
# One private copy of each Unix library per Windows process. The install names differ so dyld keeps them apart.
for p in $(seq 0 $((${PROCESSES:-8} - 1))); do for n in ntdll win32u ws2_32; do
  so="$M/dlls/$n/$n.so"; [ $n = ntdll ] && so="$O/dlls/ntdll/ntdll.so"; d="$O/lib/p$p-$n.dylib"; cp "$so" "$d"
  install_name_tool -id "@rpath/p$p-$n.dylib" -change @rpath/ntdll.so "@loader_path/p$p-ntdll.dylib" "$d" 2>/dev/null; codesign -f -s - "$d" 2>/dev/null; done; done
"$CC" -arch arm64 -isysroot "$SDK" -O1 -g -Wall -I"$S/include" -I"$ROOT/Frameworks/iTuxJIT/include" -framework CoreFoundation -o "$B/winerun" "$ROOT/Engine/wine/winehost.c" "$ROOT/Engine/wine/winerun.c" "$ROOT/Frameworks/iTuxJIT/src/iTuxJIT.c" -Wl,-export_dynamic

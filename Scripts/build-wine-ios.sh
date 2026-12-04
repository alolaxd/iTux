#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Compile Wine's Unix side for iOS: Scripts/build-wine-ios.sh. Output: build/wine-ios/{ntdll,win32u,ws2_32}.o-lists and wineserver.dylib
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; B="$ROOT/build"; S="$B/wine-src"; M="$B/wine-mac"; O="$B/wine-ios"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
CC="$(xcrun -f clang)"; SDK="$(xcrun --sdk iphoneos --show-sdk-path)"; MAC="$(xcrun --sdk macosx --show-sdk-path)"
# Headers the iOS SDK leaves out. The interfaces exist; only the declarations are missing.
rm -rf "$O/shim"; mkdir -p "$O/shim/mach"; ln -s "$MAC/System/Library/Frameworks/IOKit.framework/Headers" "$O/shim/IOKit"; ln -s "$MAC/usr/include/mach/mach_vm.h" "$O/shim/mach/mach_vm.h"
F=(-std=gnu23 -O2 -target arm64-apple-ios16.0 -isysroot "$SDK" -isystem "$O/shim" -idirafter "$MAC/usr/include" -fPIC -fvisibility=hidden -fno-strict-aliasing -D_REENTRANT -DWINE_INPROC -DWINE_SERVER_INPROC -DWINE_IOS -D__WINESRC__ -DWINE_UNIX_LIB -D_ACRTIMP= -DWINBASEAPI= -DFAR= -DZ_SOLO -w -ferror-limit=5)
DIRS='-DLIBDIR="/l" -DBINDIR="/b" -DDATADIR="/d" -DSYSTEMDLLPATH="" -DSYSCONFDIR="/e"'
comp() { local n="$1" d="$2"; shift 2; rm -rf "$O/obj/$n"; mkdir -p "$O/obj/$n"; for f in "$@"; do case "$f" in *.c) ;; *) continue;; esac
  ("$CC" "${F[@]}" ${EXTRA:-} -I"$M/$d" -I"$S/$d" -I"$M/include" -I"$S/include" -c -o "$O/obj/$n/$(echo "${f##*/$d/}" | tr / _ | sed "s/[.]c$//").o" "$f" || echo "FAILED $f") & done; wait; }
EXTRA="-D_NTSYSTEM_ $DIRS" comp ntdll dlls/ntdll "$S"/dlls/ntdll/unix/*.c "$M/dlls/ntdll/unix/version.c"
EXTRA="-include $S/server/inproc.h $DIRS" comp server server "$S"/server/*.c
comp win32u dlls/win32u $(cd "$S/dlls/win32u" && grep -lE "WINE_UNIX_LIB|#pragma makedep unix" *.c dibdrv/*.c 2>/dev/null | sed "s|^|$S/dlls/win32u/|")
comp ws2_32 dlls/ws2_32 "$S"/dlls/ws2_32/unixlib.c

L=(-target arm64-apple-ios16.0 -isysroot "$SDK" -dynamiclib -Wl,-rpath,@loader_path/)
rm -rf "$O/lib"; mkdir -p "$O/lib"
"$CC" "${L[@]}" -install_name @rpath/wineserver.dylib -o "$O/lib/wineserver.dylib" "$O"/obj/server/*.o -framework CoreFoundation || exit 1
for p in $(seq 0 $((${PROCESSES:-8} - 1))); do
  "$CC" "${L[@]}" -install_name @rpath/p$p-ntdll.dylib -o "$O/lib/p$p-ntdll.dylib" "$O"/obj/ntdll/*.o -framework CoreFoundation ${IOKIT:-} || exit 1
  "$CC" "${L[@]}" -install_name @rpath/p$p-win32u.dylib -o "$O/lib/p$p-win32u.dylib" "$O"/obj/win32u/*.o "$O/lib/p$p-ntdll.dylib" -framework CoreText -framework CoreFoundation || exit 1
  "$CC" "${L[@]}" -install_name @rpath/p$p-ws2_32.dylib -o "$O/lib/p$p-ws2_32.dylib" "$O"/obj/ws2_32/*.o "$O/lib/p$p-ntdll.dylib" || exit 1
done
for f in "$O"/lib/*.dylib; do "$(xcrun -f strip)" -x "$f" 2>/dev/null; done
ls -l "$O/lib" | head -8; du -sh "$O/lib"

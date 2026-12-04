#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Run the files that go in the IPA (build/wine-root) on the Mac under iOS's rules: test-ios-root.sh EXE STAGE [RUNS].
# CONV=dir picks DXMT's Apple library; build/dxmt-build-conv is the iOS shader converter and iOS code paths.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"; export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
CONV="${CONV:-build/dxmt-build-conv}"; T="$ROOT/build/apptest"; mkdir -p "$T"
xcrun -sdk macosx clang -arch arm64 -O1 -w -fobjc-arc -rdynamic -IEngine/wine -IEngine/wine/include -IFrameworks/iTuxJIT/include Engine/tests/apphost.m Engine/host/gfxhost.m Engine/wine/winetest_app.c Engine/wine/winehost.c Frameworks/iTuxJIT/src/iTuxJIT.c -framework Metal -framework QuartzCore -framework Foundation -o "$T/apphost" || exit 1
codesign -f -s - "$T/apphost" 2>/dev/null
for p in 0 1 2 3; do d=build/wine-inproc/lib/p$p-winemetal.dylib; cp "$CONV/src/winemetal/unix/winemetal.so" $d || exit 1; install_name_tool -id @rpath/p$p-winemetal.dylib -change @rpath/ntdll.so @loader_path/p$p-ntdll.dylib $d 2>/dev/null; codesign -f -s - $d 2>/dev/null; done
for i in $(seq 1 "${3:-1}"); do
  rm -rf "$(getconf DARWIN_USER_CACHE_DIR)dxmt/$1.exe" "$T/lib sup"; mkdir -p "$T/lib sup"   # cached shaders would hide converter changes
  (export ITUX_ADDR_LIMIT_GB=454 TMPDIR=/tmp DYLD_INSERT_LIBRARIES="$ROOT/build/iosrules.dylib:$ROOT/build/iosmetal.dylib"
   exec "$T/apphost" "$ROOT/build/wine-inproc/lib" "$ROOT/build/wine-root" "$ROOT/build/$1.exe" "$T/lib sup/windows" "$2") > "$T/out.txt" 2>&1 & W=$!
  for s in $(seq 1 100); do kill -0 $W 2>/dev/null || break; sleep 1; done; kill -9 $W 2>/dev/null; wait $W 2>/dev/null
  grep -aE "^gfx |^win .*FAIL|wine result|stage result|iosmetal|denied|no slot|failed assertion" "$T/out.txt" | cut -c1-150
done

#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Compile DXMT's Apple library (Metal calls and the shader converter) for iOS into build/dxmt-ios/*.o.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; B="$ROOT/build"; S="$B/dxmt-src"; O="$B/dxmt-ios"; L="$B/llvm15-ios"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
rm -rf "$O"; mkdir -p "$O/obj" "$O/gen"
# The shader helpers, compiled for iOS and embedded.
for m in msad samplepos tessellation; do
  # Metal records the absolute path of its source, so it is compiled from a neutral folder.
  N=/private/tmp/itux-shaders; mkdir -p "$N"; cp "$S"/src/airconv/shaders/* "$N/"
  xcrun -sdk iphoneos metal -std=metal3.1 --target=air64-apple-ios17.0 -o "$O/gen/air_$m.air" -c "$N/air_$m.metal" || exit 1
  (cd "$O/gen"; xxd -n air_$m -i air_$m.air air_$m.h)
done
C=(-target arm64-apple-ios17.0 -isysroot "$SDK" -O2 -fPIC -DITUX_IOS -DNDEBUG -w -ferror-limit=8)
I=(-I "$O/gen" -I "$S/include" -I "$S/src/airconv" -I "$S/src/winemetal" -I "$S/libs/DXBCParser" -I "$S/libs" -I "$S/include/native/windows" -I "$S/include/native/directx" -I "$B/llvm15-src/llvm/include" -I "$L/include")
X=(-std=c++20 -fno-exceptions -fno-rtti -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS -DWINEMETAL_NATIVE)
fail=0; n=0
for f in $(sed -n '/^airconv_src = files/,/^\])/p' "$S/src/airconv/meson.build" | grep -oE "'[^']+\.cpp'" | tr -d "'"); do n=$((n+1)); (xcrun clang++ "${C[@]}" "${X[@]}" "${I[@]}" -c -o "$O/obj/air_$(echo "$f" | tr / _).o" "$S/src/airconv/$f" || echo "FAILED $f") & [ $((n % 8)) = 0 ] && wait; done
for f in "$S"/libs/DXBCParser/*.cpp; do (xcrun clang++ "${C[@]}" "${X[@]}" "${I[@]}" -fexceptions -c -o "$O/obj/dxbc_$(basename "$f").o" "$f" || echo "FAILED $f") & done
for f in winemetal_unix cache; do (xcrun clang -x objective-c "${C[@]}" "${I[@]}" -c -o "$O/obj/unix_$f.o" "$S/src/winemetal/unix/$f.c" || echo "FAILED $f") & done
wait
echo "$(ls "$O/obj" | wc -l) objects"
# The converter (with LLVM) keeps no per-process state: one library for all. The rest is one thin copy per Windows process.
W="$B/wine-ios/lib"; LIBS=$(sed -n "/^llvm_deps = \[/,/^\]/p" "$S/src/airconv/meson.build" | grep -oE -- "-lLLVM[A-Za-z0-9]+")
LD=(xcrun clang++ -target arm64-apple-ios17.0 -isysroot "$SDK" -dynamiclib -Wl,-dead_strip -Wl,-rpath,@loader_path/)
xcrun nm -u "$O"/obj/unix_*.o | grep -oE '_[A-Za-z0-9_]+$' | sort -u > "$O/want.txt"
xcrun nm -gU "$O"/obj/air_*.o "$O"/obj/dxbc_*.o 2>/dev/null | awk '{print $3}' | sort -u > "$O/have.txt"
comm -12 "$O/want.txt" "$O/have.txt" > "$O/exports.txt"; echo "$(wc -l < "$O/exports.txt") converter functions"
"${LD[@]}" -install_name @rpath/airconv.dylib -Wl,-exported_symbols_list,"$O/exports.txt" -o "$W/airconv.dylib" "$O"/obj/air_*.o "$O"/obj/dxbc_*.o -L"$L/lib" $LIBS || exit 1
printf '___wine_unix_call_funcs\n___wine_unix_call_wow64_funcs\n' > "$O/unix-exports.txt"
for p in $(seq 0 $((${PROCESSES:-8} - 1))); do
  "${LD[@]}" -install_name @rpath/p$p-winemetal.dylib -Wl,-exported_symbols_list,"$O/unix-exports.txt" -o "$W/p$p-winemetal.dylib" "$O"/obj/unix_*.o "$W/airconv.dylib" "$W/p$p-ntdll.dylib" \
    -framework Foundation -framework Metal -framework MetalFX -framework QuartzCore -framework CoreGraphics -framework UIKit -lsqlite3 || exit 1
done
for f in "$W"/airconv.dylib "$W"/p*-winemetal.dylib; do xcrun strip -x "$f" 2>/dev/null; done
ls -la "$W"/airconv.dylib "$W"/p0-winemetal.dylib; du -sh "$W"

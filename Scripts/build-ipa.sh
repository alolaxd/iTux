#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Build build/iTux.ipa, ad-hoc signed with iTux.entitlements, for sideloading.
set -euo pipefail
unset T f t
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; B="$ROOT/build/fex-ios"; O="$ROOT/build/app-ios"; F="$ROOT/Engine/FEX"; PY="$ROOT/build/venv/bin"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$O"; rm -f "$O"/*.o "$O/libengine.a"
[ -f "$B/build.ninja" ] || "$ROOT/Scripts/configure-fex.sh" ios
"$PY/ninja" -C "$B" FEXCore JemallocDummy FEXCore_Base softfloat_3e cephes_128bit fmt tiny-json xxhash >"$O/ninja.log" || { grep 'error:' "$O/ninja.log"; exit 1; }
export ZIG_GLOBAL_CACHE_DIR="$ROOT/build/zig" ZIG_LOCAL_CACHE_DIR="$ROOT/build/zig"
K="-O2 -fno-math-errno -ffp-contract=off -fno-stack-protector"
"$PY/python" -m ziglang cc -target x86_64-freestanding -mcpu=x86_64_v2 $K -fPIE -ffreestanding -nostdlib -fno-sanitize=all -Wl,--build-id=none -Wl,-e,k_int -Wl,--gc-sections -Wl,--export-dynamic -Wl,--strip-debug -g0 -ffile-prefix-map="$ROOT"=. -o "$O/kernels.elf" "$ROOT/Engine/tests/kernels.c"
CC="xcrun -sdk iphoneos clang -target arm64-apple-ios16.0"
$CC $K -c "$ROOT/Engine/tests/kernels.c" -o "$O/kernels.o"
for s in tests/crashlog tests/iosprobe wine/winehost wine/winetest_app; do
  $CC -O2 -w -I "$ROOT/Engine/tests" -I "$ROOT/Engine/wine" -I "$ROOT/Frameworks/iTuxJIT/include" -I "$ROOT/Engine/wine/include" -c "$ROOT/Engine/$s.c" -o "$O/$(basename $s).o"
done
xcrun -sdk iphoneos clang -target arm64-apple-ios16.0 -fobjc-arc -O2 -w -c "$ROOT/Engine/host/gfxhost.m" -o "$O/gfxhost.o"
xcrun -sdk iphoneos clang -target arm64-apple-ios16.0 -fobjc-arc -O2 -w -I "$ROOT/Engine/vm" -I "$ROOT/Frameworks/iTuxJIT/include" -ffile-prefix-map="$ROOT"=. -c "$ROOT/Engine/vm/iTuxVM.m" -o "$O/iTuxVM.o"
for s in tests/fexrun host/FEXHost; do
  xcrun -sdk iphoneos clang++ -target arm64-apple-ios16.0 -std=c++20 -O2 -fno-exceptions -DITUX_APP -DARCHITECTURE_arm64=1 -include "$ROOT/Engine/apple-compat/apple_compat.h" \
    -I "$ROOT/Engine/apple-compat" -I "$ROOT/Engine/host" -I "$ROOT/Frameworks/iTuxJIT/include" -I "$F/FEXCore/include" -I "$B/FEXCore/include" -I "$B/include" -I "$F/FEXHeaderUtils" \
    -I "$F/External/fmt/include" -I "$F/External/unordered_dense/include" -I "$F/External/range-v3/include" -c "$ROOT/Engine/$s.cpp" -o "$O/$(basename $s).o"
done
xcrun -sdk iphoneos libtool -static -no_warning_for_no_symbols -o "$O/libengine.a" "$O"/*.o $(find "$B" -name '*.a')
cd "$ROOT"; xcodegen generate --quiet
xcodebuild -project iTux.xcodeproj -target iTux -sdk iphoneos -configuration Release SYMROOT="$O/xc" OBJROOT="$O/xcobj" CODE_SIGNING_ALLOWED=NO build >"$O/xcodebuild.log" 2>&1 || { grep -E 'error:|Undefined|referenced' "$O/xcodebuild.log" | head -30; exit 1; }
rm -rf "$O/Payload"; mkdir "$O/Payload"; cp -R "$O/xc/Release-iphoneos/iTux.app" "$O/Payload/"
# Debug symbols carry build paths, which contain the user name.
xcrun strip -S -x "$O/Payload/iTux.app/iTux"
# The kernel zeroes x18 (Wine's TEB) on every return to user mode, unless the main
# executable claims a pre-macOS 13 SDK. That does NOT help on iOS (iPadOS 27.0.1, SDK 15.5:
# still zeroed), so the real SDK is kept. CLAIM_SDK=x.y to experiment.
CLAIM_SDK="${CLAIM_SDK-}"
if [ -n "$CLAIM_SDK" ]; then
  xcrun vtool -set-build-version ios 16.0 "$CLAIM_SDK" -replace -output "$O/iTux.patched" "$O/Payload/iTux.app/iTux" 2>&1 | grep -v "invalidate the code signature" || true
  mv "$O/iTux.patched" "$O/Payload/iTux.app/iTux"; chmod 755 "$O/Payload/iTux.app/iTux"
fi
# Wine looks this up with dlsym; dead stripping used to remove it.
grep -q " _wine_main_preload_info$" <<<"$(xcrun dyld_info -exports "$O/Payload/iTux.app/iTux")" || { echo "wine_main_preload_info is not exported" >&2; exit 1; }
plutil -replace iTuxBuild -string "$(date -u +%m%d-%H%M)" "$O/Payload/iTux.app/Info.plist"
# Wine: the Unix libraries (one copy per Windows process) and the Windows files.
A="$O/Payload/iTux.app"; mkdir -p "$A/Frameworks"
cp build/wine-ios/lib/*.dylib "$A/Frameworks/"; cp -R build/wine-root "$A/wine-root"; cp build/wintest.exe build/gfxtest.exe "$A/"
cp -R build/vm-device/QEMU.framework "$A/Frameworks/"; rm -rf "$A/Frameworks/QEMU.framework/Headers"
# ANGLE (OpenGL ES on Metal) for the VirGL display; QEMU's libepoxy finds it through @executable_path/Frameworks.
for f in EGL GLESv2; do cp -R build/angle-device/$f.framework "$A/Frameworks/"; rm -rf "$A/Frameworks/$f.framework/Headers"; codesign -f -s - "$A/Frameworks/$f.framework" 2>/dev/null; done
codesign -f -s - "$A/Frameworks/QEMU.framework" 2>/dev/null
for f in "$A"/Frameworks/*.dylib; do codesign -f -s - "$f" 2>/dev/null; done
codesign -f -s - --entitlements iTux.entitlements "$O/Payload/iTux.app"
# Nothing personal may ship in the signature.
APP="$O/Payload/iTux.app"
fail() { echo "refusing to package: $1" >&2; exit 1; }
[ "$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -convert json -o - - )" = "$(plutil -convert json -o - iTux.entitlements)" ] || fail "entitlements differ from iTux.entitlements"
SIG="$(codesign -dvv "$APP" 2>&1)"
grep -q '^Signature=adhoc' <<<"$SIG" && grep -q '^TeamIdentifier=not set' <<<"$SIG" || fail "not ad-hoc signed"
[ ! -e "$APP/embedded.mobileprovision" ] || fail "contains a provisioning profile"
TEAMS="$(security find-identity -v -p codesigning 2>/dev/null | grep -oE '\([A-Z0-9]{10}\)' | tr -d '()' | sort -u; security find-certificate -a -c 'Apple Development' -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | grep -oE 'OU ?= ?[A-Z0-9]{10}' | grep -oE '[A-Z0-9]{10}$' || true)"
python3 -I Scripts/check-private.py "$APP" $TEAMS || fail "personal data found, or the check did not run"
echo "clean: ad-hoc signature, memory and debugging entitlements only, no personal data found"
rm -f build/iTux.ipa "$O/iTux.ipa"; rm -rf "$O/unzip"; (cd "$O" && zip -qryX "$O/iTux.ipa" Payload)
unzip -q "$O/iTux.ipa" -d "$O/unzip"; python3 -I Scripts/check-private.py "$O/unzip" $TEAMS || { rm -f "$O/iTux.ipa"; fail "personal data in the IPA"; }
rm -rf "$O/unzip"; mv "$O/iTux.ipa" build/iTux.ipa
ls -la build/iTux.ipa

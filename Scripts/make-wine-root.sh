#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Collect the Windows side (stripped PE files, NLS data, registry template) into build/wine-root.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; B="$ROOT/build"; R="$B/wine-root"; P="$B/wine-pe"
DLLS="ntdll kernel32 kernelbase ucrtbase msvcrt advapi32 sechost rpcrt4 user32 gdi32 win32u imm32 setupapi cfgmgr32 ws2_32 shlwapi shell32 shcore ole32 coml2 combase oleaut32 xtajit64 nsi dnsapi iphlpapi userenv psapi propsys version bcrypt bcryptprimitives cryptbase crypt32 ntoskrnl.exe apisetschema tzres msctf mpr normaliz wininet comctl32 comdlg32 windowscodecs wldap32 vcruntime140 msvcp140 ucrtbase uxtheme winmm imagehlp dbghelp netapi32 secur32 wintrust wow64 gdiplus cryptnet difxapi urlmon iertutil"
PROGS="wineboot services cmd conhost rundll32 winemenubuilder explorer start"
rm -rf "$R"; mkdir -p "$R/dlls" "$R/programs" "$R/prefix"
for d in $DLLS; do [ -d "$P/$d" ] && cp -R "$P/$d" "$R/dlls/" || echo "no $d"; done
for d in $PROGS; do [ -d "$P/$d" ] && cp -R "$P/$d" "$R/programs/" || echo "no $d"; done
# DXMT (Direct3D 11) with Metal shaders for the device; DXMT_BUILD=build/dxmt-build for a Mac root.
X="${DXMT_BUILD:-$B/dxmt-build-ios}"
for d in d3d11 dxgi winemetal; do mkdir -p "$R/dlls/$d/aarch64-windows"; cp "$X/src/$d/$d.dll" "$R/dlls/$d/aarch64-windows/"; done
mkdir -p "$R/dlls/d3d10core/aarch64-windows"; cp "$X/src/d3d10/d3d10core.dll" "$R/dlls/d3d10core/aarch64-windows/"
for d in d3d11 dxgi d3d10core winemetal; do f="$R/dlls/$d/aarch64-windows/$d.dll"; "$B"/dl/x-llvm/*/bin/llvm-strip --strip-debug "$f" 2>/dev/null || true; done
for d in d3d11 dxgi d3d10core winemetal; do "$B/wine-mac/tools/winebuild/winebuild" --builtin "$R/dlls/$d/aarch64-windows/$d.dll"; done
# Without the stamp Wine treats a DLL as native and never loads its Unix half.
for f in "$R"/dlls/*/aarch64-windows/*.dll; do [ "$(dd if="$f" bs=1 skip=64 count=16 2>/dev/null | tr -d '\0')" = "Wine builtin DLL" ] || { echo "not stamped as builtin: $f" >&2; exit 1; }; done
mkdir -p "$R/loader"; : > "$R/loader/wine.inf"
mkdir -p "$R/nls"; cp "$B"/wine-src/nls/*.nls "$R/nls/"
# Nothing but services.exe itself starts on its own, and nothing about the build machine is kept.
for f in system user userdef; do python3 -I "$ROOT/Scripts/clean-registry.py" "$B/prefix/$f.reg" "$R/prefix/$f.reg"
  sed -i '' -e "s/$(id -un)/player/g" -e "s|$HOME|/|g" "$R/prefix/$f.reg"; perl -0pi -e 's/("Start"=dword:)0000000[0-2]/${1}00000003/g' "$R/prefix/$f.reg"; done
# No Windows desktop to draw on: windows exist without a screen and games draw through Metal.
printf '\n[Software\\\\Wine\\\\Drivers] 1\n"Graphics"="null"\n' >> "$R/prefix/user.reg"
# shell32's video.ico has semi-transparent pixels that read as an email address: change two alpha values by 1/255.
LC_ALL=C perl -pi -e 's/lpl\@iolNlpl\@ioo\.mmm/lpl\x41iolNlpl\x41ioo.mmm/g' "$R/dlls/shell32/aarch64-windows/shell32.dll"
# llvm-mingw's prebuilt C++ library carries its build server's path. Same length, so nothing moves.
LC_ALL=C perl -pi -e 's|/Users/runner/work/llvm-mingw/|/build/llvm-mingw-prebuilt-cx/|g' "$R"/dlls/{xtajit64,d3d11,dxgi,d3d10core}/aarch64-windows/*.dll
cp "$ROOT/Engine/wine/pool.txt" "$R/"
printf 'disable\n' > "$R/prefix/update-timestamp"
du -sh "$R"; du -sh "$R"/*
for d in shell32 xtajit64; do f="dlls/$d/aarch64-windows/$d.dll"; [ "$(stat -f %z "$R/$f")" = "$(stat -f %z "$P/$d/aarch64-windows/$d.dll")" ] || { echo "$d changed size"; exit 1; }; done
python3 -I "$ROOT/Scripts/check-private.py" "$R"

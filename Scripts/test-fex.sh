#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Build FEXCore for macOS and run the x86-64 kernels through it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; B="$ROOT/build/fex-macos"; O="$ROOT/build/fextest"; mkdir -p "$O"
PY="$ROOT/build/venv/bin"; "$PY/python" -c 'import ziglang' 2>/dev/null || "$PY/pip" -q install ziglang
export ZIG_GLOBAL_CACHE_DIR="$ROOT/build/zig" ZIG_LOCAL_CACHE_DIR="$ROOT/build/zig"
K="-O2 -fno-math-errno -ffp-contract=off -fno-stack-protector"
"$PY/python" -m ziglang cc -target x86_64-freestanding -mcpu=x86_64_v2 $K -fPIE -ffreestanding -nostdlib -static-pie -fno-sanitize=all -Wl,--build-id=none -Wl,-e,k_int -Wl,--gc-sections -Wl,--export-dynamic -o "$O/kernels.elf" "$ROOT/Engine/tests/kernels.c"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
"$PY/ninja" -C "$B" FEXCore JemallocDummy JemallocLibs FEXCore_Base softfloat_3e cephes_128bit fmt tiny-json >"$O/ninja.log" || { grep -E 'error:' "$O/ninja.log"; exit 1; }
xcrun clang $K -c "$ROOT/Engine/tests/kernels.c" -o "$O/kernels.o"
xcrun clang -O2 -c "$ROOT/Engine/FEX/External/xxhash/xxhash.c" -o "$O/xxhash.o"
xcrun clang -O2 -I "$ROOT/Frameworks/iTuxJIT/include" -c "$ROOT/Frameworks/iTuxJIT/src/iTuxJIT.c" -o "$O/jit.o"
F="$ROOT/Engine/FEX"
xcrun clang++ -std=c++20 -O2 -fno-exceptions -DARCHITECTURE_arm64=1 -include "$ROOT/Engine/apple-compat/apple_compat.h" \
  -I "$ROOT/Engine/apple-compat" -I "$ROOT/Frameworks/iTuxJIT/include" -I "$F/FEXCore/include" -I "$B/FEXCore/include" -I "$B/include" -I "$F/FEXHeaderUtils" \
  -I "$F/External/fmt/include" -I "$F/External/unordered_dense/include" -I "$F/External/range-v3/include" \
  -I "$ROOT/Engine/host" "$ROOT/Engine/tests/fexrun.cpp" "$ROOT/Engine/host/FEXHost.cpp" "$O/kernels.o" "$O/jit.o" "$O/xxhash.o" $(find "$B" -name '*.a') -o "$O/fexrun"
"$O/fexrun" "$O/kernels.elf" "${1:-1}"

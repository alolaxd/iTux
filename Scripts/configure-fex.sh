#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Configure FEXCore: Scripts/configure-fex.sh macos|ios
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; P="${1:-macos}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
V="$ROOT/build/venv"; [ -x "$V/bin/ninja" ] || { python3 -m venv "$V"; "$V/bin/pip" -q install ninja packaging; }
case "$P" in macos) SDK=macosx; X=() ;; ios) SDK=iphoneos; X=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0) ;; *) exit 1 ;; esac
export PATH="$V/bin:$PATH"
cmake -S "$ROOT/Engine/FEX" -B "$ROOT/build/fex-$P" -G Ninja -DCMAKE_MAKE_PROGRAM="$V/bin/ninja" ${X[@]+"${X[@]}"} \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_C_COMPILER="$(xcrun -f clang)" -DCMAKE_CXX_COMPILER="$(xcrun -f clang++)" -DCMAKE_ASM_COMPILER="$(xcrun -f clang)" \
  -DCMAKE_OSX_SYSROOT="$(xcrun --sdk $SDK --show-sdk-path)" \
  -DCMAKE_DISABLE_FIND_PACKAGE_fmt=ON -DCMAKE_DISABLE_FIND_PACKAGE_range-v3=ON -DCMAKE_DISABLE_FIND_PACKAGE_xxHash=ON \
  -DBUILD_TESTING=OFF -DBUILD_FEXCONFIG=OFF -DENABLE_FEX_ALLOCATOR=OFF -DENABLE_JEMALLOC_GLIBC_ALLOC=OFF \
  -DENABLE_OFFLINE_TELEMETRY=OFF -DENABLE_LTO=OFF -DENABLE_CCACHE=OFF -DTUNE_CPU=none -DTUNE_ARCH=armv8.3-a

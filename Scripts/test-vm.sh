#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Boot a guest disk on the Mac through the app's engine, QEMU and guest settings (software CPU, as on iOS).
#   Scripts/test-vm.sh DISK.raw SECONDS [STOP_MARKER] [SIZE_GB] [GPU]      ITUXVM_* environment: see Engine/vm/vmtest.m
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; B="$ROOT/build/vm-macos"; W="$ROOT/build/vm-test"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$W"
clang -fobjc-arc -O1 -I"$ROOT/Engine/vm" -framework Foundation -framework IOSurface -framework Metal -framework CoreGraphics \
  -framework ImageIO -Wl,-rpath,"$B" -Wl,-rpath,"$ROOT/build/angle-macos" "$ROOT/Engine/vm/iTuxVM.m" "$ROOT/Engine/vm/vmtest.m" -o "$W/vmtest"
truncate -s "${4:-16}g" "$1"; [ -f "$1.vars" ] || truncate -s 64m "$1.vars"
cat > "$W/vm.json" <<J
{"efi_code":"$B/edk2-aarch64-code.fd","efi_vars":"$1.vars","disk":"$1","ram_mb":${RAM:-1536},"cpus":${CPUS:-4},"gpu":"${5:-2d}","display_width":1280,"display_height":720,"network":true,"touch_device":"pointer"}
J
cd "$W"; ITUXVM_CREDENTIALS="${CREDS:-$ROOT/Resources/Guest/credentials.json}" ITUXVM_FRAME_PNG="$W/frame.png" ITUXVM_UNTIL="${3:-}" exec ./vmtest vm.json "$2"

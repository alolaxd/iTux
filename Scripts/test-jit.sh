#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Test iTuxJIT on this Mac (plain + thread sanitizer), then compile it for iOS.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
F="$ROOT/Frameworks/iTuxJIT"; B="$ROOT/build"; mkdir -p "$B"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
W=(-Wall -Wextra -Werror -O2 "-I$F/include")
xcrun --sdk macosx clang "${W[@]}" "$F/src/iTuxJIT.c" "$F/tests/test_jit.c" -o "$B/test_jit"
"$B/test_jit"
xcrun --sdk macosx clang "${W[@]}" -g -fsanitize=thread "$F/src/iTuxJIT.c" "$F/tests/test_jit.c" -o "$B/test_jit_tsan"
"$B/test_jit_tsan"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun clang -target arm64-apple-ios16.0 -isysroot "$SDK" "${W[@]}" -c "$F/src/iTuxJIT.c" -o "$B/iTuxJIT-ios.o"
echo "iOS object: $(lipo -archs "$B/iTuxJIT-ios.o"), $(xcrun otool -tv "$B/iTuxJIT-ios.o" | grep -c 'brk.*0xf00d') StikDebug call sites"

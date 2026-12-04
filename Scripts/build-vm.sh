#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Build the Linux VM: QEMU 9.2.4 (GPL-2.0) + patches as QEMU.framework, for `ios` (default) or `macos` (test).
# Sources are copied to a neutral folder first, so no user name ends up in the binary.
#   Scripts/build-vm.sh [ios|macos]
set -euo pipefail
unset T N f t
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLATFORM="${1:-ios}"; MIN_IOS=16.0
case "$PLATFORM" in
  ios)   PLATFORM=device; SDK_NAME=iphoneos; TRIPLE="arm64-apple-ios${MIN_IOS}" ;;
  macos) SDK_NAME=macosx; TRIPLE="arm64-apple-macos13.0" ;;
  *) echo "ios or macos" >&2; exit 1 ;;
esac
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
SDK="$(xcrun --sdk "$SDK_NAME" --show-sdk-path)"
W=/private/tmp/itux-vm; SRC="$W/src"; BUILD="$W/$PLATFORM"; PREFIX="$BUILD/prefix"; OUT="$ROOT/build/vm-$PLATFORM"
VENV="$W/venv"; JOBS=$(sysctl -n hw.ncpu)
mkdir -p "$SRC" "$BUILD" "$PREFIX" "$OUT"
rsync -a --checksum "$ROOT/build/vm-src/" "$SRC/"
ANGLE_DIR="${ANGLE_DIR:-$ROOT/build/angle-$PLATFORM}"
log() { printf '==> %s\n' "$*"; }
if [ ! -x "$VENV/bin/meson" ]; then
  python3 -m venv "$VENV"; "$VENV/bin/pip" install -q 'meson>=1.5,<1.9' ninja packaging distlib pyyaml
fi
export PATH="$VENV/bin:$PATH"

# ---- toolchain --------------------------------------------------------------
CC_BIN="$(xcrun --sdk "$SDK_NAME" -f clang)"
CXX_BIN="$(xcrun --sdk "$SDK_NAME" -f clang++)"
AR_BIN="$(xcrun --sdk "$SDK_NAME" -f ar)"
STRIP_BIN="$(xcrun --sdk "$SDK_NAME" -f strip)"
NM_BIN="$(xcrun --sdk "$SDK_NAME" -f nm)"
RANLIB_BIN="$(xcrun --sdk "$SDK_NAME" -f ranlib)"
ARCH_FLAGS="-target $TRIPLE -isysroot $SDK"
CFLAGS_COMMON="$ARCH_FLAGS -O2 -fno-common"

export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
unset PKG_CONFIG_PATH

CROSS="$BUILD/ios-cross.txt"
cat > "$CROSS" <<EOF
[binaries]
c = ['$CC_BIN', '-target', '$TRIPLE', '-isysroot', '$SDK']
objc = ['$CC_BIN', '-target', '$TRIPLE', '-isysroot', '$SDK']
cpp = ['$CXX_BIN', '-target', '$TRIPLE', '-isysroot', '$SDK']
ar = '$AR_BIN'
strip = '$STRIP_BIN'
nm = '$NM_BIN'
ranlib = '$RANLIB_BIN'
pkg-config = '$(command -v pkg-config)'

[built-in options]
c_args = ['-O2', '-fno-common', '-I$PREFIX/include']
objc_args = ['-O2', '-fno-common', '-I$PREFIX/include']

[properties]
pkg_config_libdir = '$PREFIX/lib/pkgconfig'
needs_exe_wrapper = $( [ "$PLATFORM" = macos ] && echo false || echo true )

[host_machine]
system = 'darwin'
subsystem = '$(case $PLATFORM in (simulator) echo ios-simulator;; (macos) echo macos;; (*) echo ios;; esac)'
kernel = 'xnu'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
EOF

meson_dep() { # name srcdir [meson args...]
  local name="$1" src="$2"; shift 2
  if [ -f "$BUILD/.done-$name" ]; then return; fi
  log "Building $name ($PLATFORM)"
  rm -rf "$BUILD/$name"
  meson setup "$BUILD/$name" "$src" --cross-file "$CROSS" --prefix "$PREFIX" \
    --default-library=static --buildtype=release "$@"
  meson compile -C "$BUILD/$name" -j "$JOBS"
  meson install -C "$BUILD/$name" --quiet
  touch "$BUILD/.done-$name"
}


meson_dep glib "$SRC/glib-2.84.4" \
  -Dtests=false -Dintrospection=disabled -Dnls=disabled -Dlibmount=disabled \
  -Dselinux=disabled -Dxattr=false -Ddtrace=disabled -Dsystemtap=disabled \
  -Dsysprof=disabled -Dman-pages=disabled -Ddocumentation=false -Dglib_debug=disabled \
  --force-fallback-for=libffi,libpcre2-8,pcre2 -Dpcre2:test=false -Dpcre2:grep=false -Dpcre2:jit=disabled
meson_dep pixman "$SRC/pixman-0.46.4" -Dtests=disabled -Ddemos=disabled -Dgtk=disabled -Dlibpng=disabled -Dopenmp=disabled -Da64-neon=disabled
meson_dep slirp "$SRC/libslirp-v4.9.1"
mkdir -p "$PREFIX/include"; rsync -a "$ANGLE_DIR/include/" "$PREFIX/include/"
# UTM's forks (utmapp/libepoxy bf98587, utmapp/virglrenderer dd0652b): GL on ANGLE on Metal.
meson_dep epoxy-utm "$SRC/utm-libepoxy" -Dtests=false -Dglx=no -Degl=yes -Dx11=false
meson_dep virglrenderer-utm "$SRC/utm-virglrenderer" -Dtests=false -Dcheck-gl-errors=false -Dvenus=false -Dneptune=false -Dvideo=false -Ddrm-renderers=[]

QEMU_SRC="$SRC/qemu"
QB="$BUILD/qemu"
# Reconfigure whenever the configure invocation below changes.
CONF_STAMP="$(sed -n '/^: QEMU_CONFIGURE_BEGIN/,/^: QEMU_CONFIGURE_END/p' "$0" | shasum | cut -c1-12)"
if [ ! -f "$QB/build.ninja" ] || [ "$(cat "$QB/.conf-stamp" 2>/dev/null)" != "$CONF_STAMP" ]; then
  rm -rf "$QB"
: QEMU_CONFIGURE_BEGIN
  log "Configuring QEMU ($PLATFORM)"
  mkdir -p "$QB"
  # Speed: the TCG hot paths (cpu_exec loop, softmmu TLB, helpers) span many
  # files, so link-time optimization lets them inline across them; -mcpu tunes
  # scheduling for Apple cores (A13 is the oldest supported device chip).
  case "$PLATFORM" in
    device)  QEMU_TUNE="-mcpu=apple-a13" ;;
    macos)   QEMU_TUNE="-mcpu=apple-m1" ;;
    *)       QEMU_TUNE="" ;;
  esac
  (cd "$QB" && \
    CC="$CC_BIN" OBJCC="$CC_BIN" CXX="$CXX_BIN" AR="$AR_BIN" NM="$NM_BIN" \
    STRIP="$STRIP_BIN" RANLIB="$RANLIB_BIN" PKG_CONFIG="$(command -v pkg-config)" \
    "$QEMU_SRC/configure" \
      --prefix="$PREFIX" \
      --cross-prefix="" \
      --target-list=aarch64-softmmu \
      --extra-cflags="$ARCH_FLAGS $QEMU_TUNE" \
      --extra-objcflags="$ARCH_FLAGS $QEMU_TUNE" \
      --extra-ldflags="$ARCH_FLAGS" \
      --enable-lto \
      --enable-tcg \
      --disable-kvm --disable-xen --disable-hvf \
      --disable-bsd-user --disable-linux-user \
      --disable-tools --disable-docs --disable-guest-agent \
      --disable-cocoa --disable-sdl --disable-gtk --disable-vnc \
      --disable-coreaudio --disable-curses --disable-libusb --disable-usb-redir \
      --disable-capstone --disable-libssh --disable-curl --disable-gnutls \
      --disable-nettle --disable-gcrypt --disable-zstd --disable-lzo --disable-snappy \
      --disable-bzip2 --disable-vmnet --disable-plugins \
      --disable-qom-cast-debug --disable-werror \
      --enable-slirp --enable-pixman --enable-opengl --enable-virglrenderer \
      --without-default-features --enable-system \
      -Dios_library=true )
  echo "$CONF_STAMP" > "$QB/.conf-stamp"
: QEMU_CONFIGURE_END
fi
log "Building QEMU ($PLATFORM)"
ninja -C "$QB" -j "$JOBS"

# ---- package as QEMU.framework ---------------------------------------------
log "Packaging QEMU.framework"
DYLIB="$QB/libqemu-system-aarch64.dylib"
FW="$OUT/QEMU.framework"
rm -rf "$FW" && mkdir -p "$FW/Headers"
cp "$DYLIB" "$FW/QEMU"
install_name_tool -id "@rpath/QEMU.framework/QEMU" "$FW/QEMU"
cp "$QEMU_SRC/include/qemu-ios-api.h" "$FW/Headers/qemu-ios-api.h"
cat > "$FW/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>QEMU</string>
  <key>CFBundleIdentifier</key><string>org.qemu.QEMU</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>$(cat "$QEMU_SRC/VERSION")</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>MinimumOSVersion</key><string>$MIN_IOS</string>
  <key>CFBundleSupportedPlatforms</key><array><string>$(case $PLATFORM in (simulator) echo iPhoneSimulator;; (macos) echo MacOSX;; (*) echo iPhoneOS;; esac)</string></array>
</dict></plist>
EOF


cp "$QEMU_SRC/LICENSE" "$FW/" 2>/dev/null || true
xcrun strip -S -x "$FW/QEMU"
! strings -a "$FW/QEMU" | grep -m1 "/Users/" || { echo "QEMU contains a user path" >&2; exit 1; }
bunzip2 -kc "$QEMU_SRC/pc-bios/edk2-aarch64-code.fd.bz2" > "$OUT/edk2-aarch64-code.fd"
ls -la "$FW/QEMU"

#!/usr/bin/env bash
# Native 64-bit Windows/MSYS2 UCRT64 build. All guest patches are shared.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
[ "${MSYSTEM:-}" = UCRT64 ] || { echo 'Run in MSYS2 UCRT64.' >&2; exit 1; }
ENGINE="${CLASSICMAC_ENGINE:-all}"

build_main() {
  CLASSICMAC_PREPARE_ONLY=1 PYTHON_BIN=python3 bash "$ROOT_DIR/scripts/build-qemu.sh"
  local qemu_dir="$ROOT_DIR/vendor/qemu"
  python3 "$ROOT_DIR/desktop/scripts/prepare-windows-gl.py" "$qemu_dir"
  mkdir -p "$qemu_dir/build-windows"
  cd "$qemu_dir/build-windows"
  ../configure --target-list=m68k-softmmu,ppc-softmmu,i386-softmmu --python=python3 \
    --enable-tcg --enable-slirp --enable-vnc --enable-gcrypt --enable-virtfs \
    --audio-drv-list=dsound \
    --disable-gtk --disable-sdl --disable-cocoa --disable-curses --disable-docs \
    --disable-guest-agent --disable-werror --disable-debug-info \
    --extra-cflags='-O2 -ffp-contract=off' --extra-ldflags='-lgdi32 -luser32 -lwinmm'
  ninja -j "${CLASSICMAC_BUILD_JOBS:-3}" qemu-system-m68k.exe qemu-system-ppc.exe qemu-system-i386.exe qemu-img.exe
}

build_osx() {
  PYTHON_BIN=python3 bash "$ROOT_DIR/scripts/build-osx-qemu.sh"
}

build_g5() {
  PYTHON_BIN=python3 bash "$ROOT_DIR/scripts/build-g5-qemu.sh"
}

stage_runtime() {
  python3 "$ROOT_DIR/desktop/scripts/stage-runtime.py" \
    "$ROOT_DIR/vendor/qemu/build-windows" "$ROOT_DIR/output/desktop/runtime"
  "$ROOT_DIR/output/desktop/runtime/bin/qemu-system-ppc.exe" -device ati-vga,help | grep x-gl-renderer
  "$ROOT_DIR/output/desktop/runtime/bin/qemu-system-ppc.exe" -M help | grep -q '^pippin '
  "$ROOT_DIR/output/desktop/runtime/bin/qemu-system-ppc.exe" -device help 2>&1 | grep '"virtio-9p-pci"' >/dev/null
  "$ROOT_DIR/output/desktop/runtime/bin/qemu-system-ppc64.exe" -device ati-radeon9800,help | grep -q 'gl='
  "$ROOT_DIR/output/desktop/runtime/bin/qemu-system-ppc64.exe" -device help 2>&1 | grep '"virtio-9p-pci"' >/dev/null
  "$ROOT_DIR/output/desktop/runtime/bin/qemu-system-m68k.exe" -device nubus-qfb,help | grep width
  "$ROOT_DIR/output/desktop/runtime/bin/qemu-system-m68k.exe" -device help 2>&1 | grep '"virtio-9p-device"' >/dev/null
  local vnc_help
  vnc_help="$("$ROOT_DIR/output/desktop/runtime/bin/qemu-system-ppc.exe" -vnc help 2>&1 || true)"
  grep -q "vnc options" <<< "$vnc_help"
}

case "$ENGINE" in
  all)
    build_main
    build_osx
    build_g5
    stage_runtime
    ;;
  main) build_main ;;
  osx) build_osx ;;
  g5) build_g5 ;;
  stage) stage_runtime ;;
  *)
    echo "Unknown CLASSICMAC_ENGINE: $ENGINE (expected all|main|osx|g5|stage)" >&2
    exit 1
    ;;
esac

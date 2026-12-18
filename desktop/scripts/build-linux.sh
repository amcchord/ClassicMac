#!/usr/bin/env bash
# Native Linux x86-64 engine. Shared guest code and firmware, EGL ATI backend.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
ENGINE="${CLASSICMAC_ENGINE:-all}"

build_main() {
  CLASSICMAC_PREPARE_ONLY=1 PYTHON_BIN=python3 bash "$ROOT_DIR/scripts/build-qemu.sh"
  mkdir -p "$ROOT_DIR/vendor/qemu/build-linux"
  cd "$ROOT_DIR/vendor/qemu/build-linux"
  ../configure --target-list=m68k-softmmu,ppc-softmmu,i386-softmmu --python=python3 \
    --enable-tcg --enable-slirp --enable-vnc --enable-gcrypt --enable-virtfs \
    --audio-drv-list=pa,alsa --disable-gtk --disable-sdl --disable-cocoa \
    --disable-curses --disable-docs --disable-guest-agent --disable-werror \
    --disable-debug-info --extra-cflags='-O2 -ffp-contract=off'
  ninja -j "${CLASSICMAC_BUILD_JOBS:-4}" qemu-system-m68k qemu-system-ppc qemu-system-i386 qemu-img
}

build_osx() {
  PYTHON_BIN=python3 bash "$ROOT_DIR/scripts/build-osx-qemu.sh"
}

build_g5() {
  PYTHON_BIN=python3 bash "$ROOT_DIR/scripts/build-g5-qemu.sh"
}

stage_runtime() {
  python3 "$ROOT_DIR/desktop/scripts/stage-linux.py" \
    "$ROOT_DIR/vendor/qemu/build-linux" "$ROOT_DIR/output/desktop/runtime"
  "$ROOT_DIR/output/desktop/runtime/bin/qemu-system-ppc" -M help | grep -q '^pippin '
  "$ROOT_DIR/output/desktop/runtime/bin/qemu-system-ppc64" -device ati-radeon9800,help | grep -q 'gl='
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

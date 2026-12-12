#!/usr/bin/env bash
#
# Rebuild the PowerPC Mac OS X OpenBIOS firmware bundled with ClassicMac
# (osx/firmware/openbios-ppc-osx).
#
# Source: OpenBIOS e1e703ac ("macio: add awacs/screamer device") plus, in
# order (matching osx/README.md):
#   powermac/openbios-classic-macos-8.patch
#   osx/openbios/retroboot-airport-radio.patch
#   osx/openbios/openbios-sound-objects-terminator.patch
#   osx/openbios/retroboot-pmu.patch
#   osx/openbios/retroboot-native-find-wordlist.patch
#   osx/openbios/retroboot-ati-radeon.patch
#   osx/openbios/retroboot-macosx-profile.patch
#   osx/openbios/retroboot-macosx-flash.patch
#   osx/openbios/retroboot-macosx-numbers.patch
#   powermac/openbios-ptolemy-fixes.patch
#
# Built in the pinned openbios-builder container (Debian 12,
# powerpc-linux-gnu-gcc 12.2.0).

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR_DIR="$ROOT_DIR/vendor"
SOURCE_DIR="$VENDOR_DIR/openbios"
PATCH_FILES=(
  "$ROOT_DIR/powermac/openbios-classic-macos-8.patch"
  "$ROOT_DIR/osx/openbios/retroboot-airport-radio.patch"
  "$ROOT_DIR/osx/openbios/openbios-sound-objects-terminator.patch"
  "$ROOT_DIR/osx/openbios/retroboot-pmu.patch"
  "$ROOT_DIR/osx/openbios/retroboot-native-find-wordlist.patch"
  "$ROOT_DIR/osx/openbios/retroboot-ati-radeon.patch"
  "$ROOT_DIR/osx/openbios/retroboot-macosx-profile.patch"
  "$ROOT_DIR/osx/openbios/retroboot-macosx-flash.patch"
  "$ROOT_DIR/osx/openbios/retroboot-macosx-numbers.patch"
  "$ROOT_DIR/powermac/openbios-ptolemy-fixes.patch"
)
OUTPUT_FILE="${OPENBIOS_OUTPUT:-$ROOT_DIR/osx/firmware/openbios-ppc-osx}"
OPENBIOS_REPO="${OPENBIOS_REPO:-https://github.com/openbios/openbios.git}"
OPENBIOS_COMMIT="${OPENBIOS_COMMIT:-e1e703ac0ad615ab0d7edea54db600aaa629bf07}"
BUILDER_IMAGE="${OPENBIOS_BUILDER_IMAGE:-ghcr.io/openbios/openbios-builder@sha256:bf806644ccff091323dd56a853866ba09301b1a7fcb91e865fdb289499ef8b38}"
BUILD_DATE="${OPENBIOS_BUILD_DATE:-Oct 17 2026 00:00}"
EXTRACFLAGS="-Wno-array-bounds -Wno-address-of-packed-member"
MAKE_JOBS="${OPENBIOS_MAKE_JOBS:-4}"
BUILD_SOURCE=""
SHIM_DIR=""

log() { printf '\n==> %s\n' "$*"; }
die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

cleanup() {
  if [ -n "$BUILD_SOURCE" ] && [ -d "$BUILD_SOURCE" ]; then
    git -C "$SOURCE_DIR" worktree remove --force "$BUILD_SOURCE" >/dev/null 2>&1 || true
  fi
  if [ -n "$SHIM_DIR" ] && [ -d "$SHIM_DIR" ]; then
    rm -rf "$SHIM_DIR"
  fi
}
trap cleanup EXIT

command -v docker >/dev/null 2>&1 || die "Docker is required to build OpenBIOS"
for patch in "${PATCH_FILES[@]}"; do
  [ -f "$patch" ] || die "OpenBIOS patch missing: $patch"
done

mkdir -p "$VENDOR_DIR"
if [ ! -d "$SOURCE_DIR/.git" ]; then
  log "Cloning OpenBIOS"
  git clone "$OPENBIOS_REPO" "$SOURCE_DIR"
fi

if ! git -C "$SOURCE_DIR" cat-file -e "$OPENBIOS_COMMIT^{commit}" 2>/dev/null; then
  log "Fetching pinned OpenBIOS revision"
  git -C "$SOURCE_DIR" fetch origin "$OPENBIOS_COMMIT"
fi

SHIM_DIR="$(mktemp -d "$VENDOR_DIR/openbios-osx-shim.XXXXXX")"
cat > "$SHIM_DIR/date" <<'EOF'
#!/bin/sh
if [ "$*" = "+%b %e %Y %H:%M" ]; then echo "${CLASSICMAC_OPENBIOS_DATE:?}"; exit 0; fi
exec /bin/date "$@"
EOF
chmod 755 "$SHIM_DIR/date"

BUILD_SOURCE="$(mktemp -d "$VENDOR_DIR/openbios-osx-build.XXXXXX")"
rmdir "$BUILD_SOURCE"
git -C "$SOURCE_DIR" worktree add --detach "$BUILD_SOURCE" "$OPENBIOS_COMMIT" >/dev/null

for patch in "${PATCH_FILES[@]}"; do
  log "Applying $(basename "$patch")"
  git -C "$BUILD_SOURCE" apply "$patch"
done

log "Building PowerPC Mac OS X OpenBIOS (banner date: $BUILD_DATE)"
docker run --rm --platform linux/amd64 \
  -e "EXTRACFLAGS=$EXTRACFLAGS" \
  -e "CLASSICMAC_OPENBIOS_DATE=$BUILD_DATE" \
  -e "MAKE_JOBS=$MAKE_JOBS" \
  -e "PATH=/classicmac-shim:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
  -v "$SHIM_DIR:/classicmac-shim:ro" \
  -v "$BUILD_SOURCE:/src" \
  -w /src \
  "$BUILDER_IMAGE" \
  sh -c 'config/scripts/switch-arch ppc >/dev/null && make -j"$MAKE_JOBS"'

FIRMWARE="$BUILD_SOURCE/obj-ppc/openbios-qemu.elf"
[ -f "$FIRMWARE" ] || die "OpenBIOS build did not produce obj-ppc/openbios-qemu.elf"
for sym in PowerMac3,1 ATY,Rage6p screamer lba-48 altivec data-streams built-in; do
  strings "$FIRMWARE" | grep "$sym" >/dev/null || die "Built OS X OpenBIOS is missing $sym"
done

mkdir -p "$(dirname "$OUTPUT_FILE")"
cp "$FIRMWARE" "$OUTPUT_FILE"
log "Updated $OUTPUT_FILE"
printf '    OpenBIOS commit:      %s\n' "$OPENBIOS_COMMIT"
printf '    openbios-ppc-osx:     %s\n' "$(shasum -a 256 "$OUTPUT_FILE" | awk '{ print $1 }')"

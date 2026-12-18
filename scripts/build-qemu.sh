#!/usr/bin/env bash
#
# build-qemu.sh - Build qemu-system-m68k, qemu-system-ppc and qemu-img for
# Apple Silicon: the Quadra's enhanced nubus-qfb paravirtualized framebuffer
# (arbitrary resolutions + Thousands colour) and nubus-virtio-mmio transport,
# and the Power Mac G4's std-VGA extensions plus the emulated ATI Radeon R100
# (ati/, Mac OS 9's own ATI drivers with 3D rendered through host OpenGL),
# and the ClassicMac display backend (display/, -display classicmac) that
# hands the guest screen to the app through shared memory.
#
# Approach: clone mainline QEMU at a pinned tag and apply every ClassicMac
# modification kept in this repository (device files and patches).
#
# This script is idempotent: re-running it resets the tree to pristine, re-applies
# every patch, and performs an incremental rebuild. CLASSICMAC_PREPARE_ONLY=1
# stops after the sources are prepared (no configure or build).

set -euo pipefail

# Compile for macOS 15 (Sequoia) and later, not just the host OS. clang reads
# this at every compile, so a full rebuild is needed for it to take effect on
# an existing build tree.
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-15.0}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR_DIR="$ROOT_DIR/vendor"
QEMU_DIR="$VENDOR_DIR/qemu"
BUILD_DIR="$QEMU_DIR/build"
QEMU_REPO="${QEMU_REPO:-https://gitlab.com/qemu-project/qemu.git}"
QEMU_TAG="${QEMU_TAG:-v11.0.2}"
QFB_DIR="$ROOT_DIR/qfb"
POWERMAC_DIR="$ROOT_DIR/powermac"
ATI_DIR="$ROOT_DIR/ati"
CPU_DIR="$ROOT_DIR/cpu"
DISPLAY_DIR="$ROOT_DIR/display"
TIMERS_DIR="$ROOT_DIR/timers"
STARTUP_DIR="$ROOT_DIR/startup"

# Tracked files modified by the ClassicMac patches (reset before re-applying).
# Files only earlier releases patched (GXMetal's ui/input.c, bochs-vbe.h) stay
# listed so an existing vendor tree is reset correctly.
PATCHED_FILES=(
  audio/alsaaudio.c
  hw/block/Kconfig
  hw/block/meson.build
  hw/input/virtio-input.c
  hw/m68k/meson.build
  hw/pci-host/Kconfig
  hw/pci-host/meson.build
  hw/scsi/esp.c
  include/hw/audio/asc.h
  include/hw/scsi/esp.h
  target/m68k/fpu_helper.c
  target/m68k/helper.h
  target/m68k/op_helper.c
  target/m68k/translate.c
  hw/display/macfb.c
  include/hw/display/macfb.h
  hw/m68k/q800.c
  include/hw/m68k/q800.h
  hw/display/Kconfig
  hw/m68k/Kconfig
  hw/display/meson.build
  pc-bios/meson.build
  ui/cocoa.m
  ui/input.c
  hw/usb/dev-hid.c
  hw/usb/hcd-ohci-pci.c
  hw/usb/hcd-ohci.c
  hw/usb/hcd-ohci.h
  include/ui/input.h
  ui/console.c
  qapi/ui.json
  hw/audio/asc.c
  audio/coreaudio.m
  hw/audio/Kconfig
  hw/audio/meson.build
  hw/ppc/Kconfig
  hw/ppc/mac_newworld.c
  hw/ppc/mac_oldworld.c
  hw/misc/macio/macio.c
  include/hw/misc/macio/macio.h
  hw/ide/macio.c
  hw/net/rtl8139.c
  hw/ide/trace-events
  hw/misc/macio/mac_dbdma.c
  hw/audio/trace-events
  include/hw/ppc/mac_dbdma.h
  hw/misc/macio/trace-events
  pc-bios/openbios-ppc
  hw/display/vga.c
  hw/display/vga-pci.c
  hw/display/vga_int.h
  hw/display/virtio-vga.c
  include/hw/display/bochs-vbe.h
  hw/block/virtio-blk.c
  include/hw/virtio/virtio-blk.h
  pc-bios/qemu_vga.ndrv
  hw/misc/macio/cuda.c
  include/hw/misc/macio/cuda.h
  hw/nvram/mac_nvram.c
  accel/tcg/cputlb.c
  accel/tcg/cpu-exec.c
  accel/tcg/icount-common.c
  accel/tcg/tb-maint.c
  accel/tcg/tcg-accel-ops-rr.c
  accel/tcg/tcg-accel-ops.c
  accel/tcg/tcg-accel-ops.h
  accel/tcg/tcg-runtime.h
  accel/tcg/translate-all.c
  hmp-commands.hx
  hw/ppc/ppc.c
  include/exec/icount.h
  include/exec/translation-block.h
  include/hw/ppc/ppc.h
  include/monitor/hmp.h
  include/system/cpu-timers.h
  include/tcg/tcg-op-common.h
  monitor/hmp-cmds.c
  system/cpu-timers.c
  target/ppc/mmu_helper.c
  target/ppc/translate.c
  tcg/tcg-op.c
  hw/display/ati.c
  hw/display/ati_2d.c
  hw/display/ati_int.h
  hw/display/ati_regs.h
  hw/display/trace-events
  accel/tcg/tcg-runtime.c
  include/exec/cputlb.h
  target/ppc/cpu.h
  target/ppc/cpu_init.c
  target/ppc/fpu_helper.c
  target/ppc/helper.h
  target/ppc/helper_regs.c
  target/ppc/int_helper.c
  target/ppc/machine.c
  target/ppc/misc_helper.c
  target/ppc/translate/fp-impl.c.inc
  target/ppc/translate/vmx-impl.c.inc
  meson.build
  ui/meson.build
  hw/misc/mos6522.c
  include/hw/misc/mos6522.h
  hw/misc/macio/pmu.c
  hw/ide/atapi.c
  hw/ide/core.c
  include/hw/ide/ide-bus.h
  accel/tcg/internal-common.h
  accel/tcg/tb-context.h
  accel/tcg/tcg-all.c
  accel/tcg/tcg-stats.c
  hw/audio/screamer.c
  hw/display/mac_qfb.c
  hw/display/vga-helpers.h
  hw/input/adb-kbd.c
  hw/input/adb-mouse.c
  hw/input/adb.c
  hw/input/hid.c
  hw/misc/mac_via.c
  include/hw/audio/screamer.h
  include/hw/display/mac_qfb.h
  include/hw/input/adb.h
  include/hw/input/hid.h
  include/hw/misc/mac_via.h
  include/system/physmem.h
  include/tcg/startup.h
  system/physmem.c
  target/m68k/cpu.c
  target/m68k/cpu.h
  target/m68k/helper.c
  target/ppc/spr_common.h
  tcg/tcg-op-ldst.c
  hw/scsi/scsi-disk.c
  hw/input/meson.build
  hw/misc/macio/Kconfig
  hw/misc/macio/meson.build
  hw/ppc/meson.build
  hw/scsi/Kconfig
  hw/scsi/meson.build
  target/ppc/tcg-excp_helper.c
  audio/dsoundaudio.c
  fsdev/file-op-9p.h
  fsdev/meson.build
  fsdev/qemu-fsdev-opts.c
  fsdev/qemu-fsdev.c
  hw/9pfs/9p-local.c
  hw/9pfs/9p-synth.c
  hw/9pfs/9p-util.h
  hw/9pfs/9p-xattr-user.c
  hw/9pfs/9p-xattr.c
  hw/9pfs/9p-xattr.h
  hw/9pfs/9p.c
  hw/9pfs/9p.h
  hw/9pfs/meson.build
  target/ppc/excp_helper.c
  net/slirp.c
  audio/audio-hmp-cmds.c
  audio/audio-mixeng-be.c
  audio/audio_int.h
)
# Untracked files created by patches (git apply refuses to create them again)
# or copied by earlier releases; removed before the patches are applied.
UNTRACKED_PATCH_FILES=(
  include/hw/ppc/mac-via-boot.h
  ui/classicmac-display.c
  hw/display/ati_3d.c
  hw/display/ati_3d.h
  hw/display/ati_cp.c
  hw/display/ati_gl.c
  hw/display/ati_gl.h
  hw/display/ati_glr.c
  include/exec/tb-slot.h
  include/qemu/rb-stats.h
  target/ppc/ff_stats.h
  target/ppc/fpu_fast.c.inc
  target/ppc/vmx_fast.c.inc
  hw/display/gxmetal_protocol.h
  hw/display/gxmetal_decode.h
  hw/display/gxmetal_decode.c
  hw/display/gxmetal_dirty.h
  hw/display/gxmetal_dirty.c
  hw/display/gxmetal_queue.h
  hw/display/gxmetal_queue.c
  hw/display/gxmetal_metal.h
  hw/display/gxmetal_metal.m
  hw/display/gxmetal_metal_stub.c
  hw/display/gxmetal_renderer.h
  hw/display/gxmetal_renderer.c
  hw/display/gxmetal_qemu.h
  hw/display/gxmetal_qemu.c
  hw/display/pippin_taos.c
  include/hw/display/pippin_taos.h
  hw/scsi/mac_mesh.c
  include/hw/scsi/mac_mesh.h
  hw/misc/macio/grandcentral.c
  include/hw/misc/macio/grandcentral.h
  hw/ppc/mac_pippin.c
  include/hw/ppc/mac_pippin.h
  hw/input/adb-applejack.c
  hw/9pfs/9p-local-win32.c
  hw/9pfs/9p-macos-compat.c
  hw/9pfs/9p-macos-compat.h
  hw/9pfs/9p-macroman.h
  hw/9pfs/9p-util-win32.c
  hw/9pfs/9p-win32-compat.h
)
SCREAMER_DIR="$ROOT_DIR/screamer"
PPCVID_DIR="$ROOT_DIR/ppcvid"
AUDIO_DIR="$ROOT_DIR/audio"
IDE_DIR="$ROOT_DIR/ide"
VIRTIO_DIR="$ROOT_DIR/virtio"
PIPPIN_DIR="$ROOT_DIR/pippin"

log() { printf '\n==> %s\n' "$*"; }
die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 1. Toolchain + dependencies via Homebrew
# ---------------------------------------------------------------------------
# Source preparation is shared with the native Windows builder and needs
# only Git and Python. Full macOS builds keep the existing Homebrew setup.
if [ -n "${CLASSICMAC_PREPARE_ONLY:-}" ]; then
  PYTHON_BIN="${PYTHON_BIN:-python3}"
  command -v "$PYTHON_BIN" >/dev/null || die "Python 3 is required."
else
command -v brew >/dev/null 2>&1 || die "Homebrew is required. Install it from https://brew.sh"

BREW_PREFIX="$(brew --prefix)"
# python@3.12 is pinned because QEMU's build tooling (mkvenv) is not compatible
# with Homebrew's bleeding-edge Python 3.14.
DEPS=(ninja meson pkg-config glib pixman dtc jpeg-turbo libpng libslirp dylibbundler python@3.12)
MISSING=()
for dep in "${DEPS[@]}"; do
  if ! brew list --versions "$dep" >/dev/null 2>&1; then
    MISSING+=("$dep")
  fi
done
if [ "${#MISSING[@]}" -gt 0 ]; then
  log "Installing Homebrew dependencies: ${MISSING[*]}"
  brew install "${MISSING[@]}"
else
  log "All Homebrew dependencies already installed"
fi

export PKG_CONFIG_PATH="$BREW_PREFIX/lib/pkgconfig:$BREW_PREFIX/share/pkgconfig:$BREW_PREFIX/opt/jpeg-turbo/lib/pkgconfig:$BREW_PREFIX/opt/libslirp/lib/pkgconfig:${PKG_CONFIG_PATH:-}"

# QEMU's mkvenv requires the "distlib" module to be importable. Install it into a
# private directory exposed via PYTHONPATH (does not touch Homebrew site-packages).
PYTHON_BIN="$BREW_PREFIX/opt/python@3.12/bin/python3.12"
[ -x "$PYTHON_BIN" ] || die "python@3.12 not found at $PYTHON_BIN"
PYDEPS_DIR="$VENDOR_DIR/pydeps"
if [ ! -d "$PYDEPS_DIR/distlib" ]; then
  log "Installing distlib for the QEMU build tooling"
  mkdir -p "$PYDEPS_DIR"
  "$PYTHON_BIN" -m pip install --quiet --upgrade --target "$PYDEPS_DIR" distlib
fi
export PYTHONPATH="$PYDEPS_DIR:${PYTHONPATH:-}"

fi

# ---------------------------------------------------------------------------
# 2. Clone mainline QEMU at the pinned tag
# ---------------------------------------------------------------------------
mkdir -p "$VENDOR_DIR"
if git -C "$QEMU_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  log "QEMU already present; resetting tracked files to pristine $QEMU_TAG"
  # Copied device sources are untracked in upstream QEMU. Filter those out:
  # one unknown path makes checkout reject the entire list, leaving an old
  # patch stack in place and making the next preparation fail halfway through.
  git -C "$QEMU_DIR" ls-files -z -- "${PATCHED_FILES[@]}" |
    git -C "$QEMU_DIR" restore --source="$QEMU_TAG" --worktree \
      --pathspec-from-file=- --pathspec-file-nul || die "Failed to restore QEMU sources"
  for untracked in "${UNTRACKED_PATCH_FILES[@]}"; do
    rm -f "$QEMU_DIR/$untracked"
  done
else
  log "Cloning $QEMU_REPO ($QEMU_TAG)"
  git -c core.autocrlf=false clone --depth 1 --branch "$QEMU_TAG" "$QEMU_REPO" "$QEMU_DIR"
fi

# ---------------------------------------------------------------------------
# 2b. Optionally rebuild the enhanced framebuffer ROM/driver from source
# ---------------------------------------------------------------------------
# Off by default so routine QEMU builds stay fast and don't require the Retro68
# cross toolchain. Set QFB_BUILD_ROM=1 to regenerate qfb/mac_qfb.rom from the
# driver sources in qfb/driver before bundling it into the QEMU tree.
if [ -n "${QFB_BUILD_ROM:-}" ]; then
  log "QFB_BUILD_ROM set: rebuilding qfb/mac_qfb.rom from qfb/driver"
  "$ROOT_DIR/scripts/build-qfb-rom.sh"
fi

# The PowerPC video NDRV (ppcvid/qemu_vga.ndrv) is committed prebuilt; its
# source build needs Retro68 and Apple's Universal Interfaces. Set
# PPCVID_BUILD_NDRV=1 to rebuild it from ppcvid/driver.
if [ -n "${PPCVID_BUILD_NDRV:-}" ]; then
  log "PPCVID_BUILD_NDRV set: rebuilding ppcvid/qemu_vga.ndrv"
  "$ROOT_DIR/scripts/build-ppcvid-ndrv.sh"
fi
[ -f "$PPCVID_DIR/qemu_vga.ndrv" ] || \
  die "ppcvid/qemu_vga.ndrv is missing"

# Rebuild the classicvirtio declaration ROM and PowerPC NDRV loader when
# requested. This uses the same Retro68 toolchain.
if [ -n "${CLASSICVIRTIO_BUILD_ROM:-}" ]; then
  log "CLASSICVIRTIO_BUILD_ROM set: rebuilding shared classicvirtio drivers"
  "$ROOT_DIR/scripts/build-classicvirtio-floppy.sh"
fi

# Rebuild the patched PowerPC OpenBIOS firmware in its Linux cross-build
# container when requested. Routine QEMU builds use the committed binary.
if [ -n "${OPENBIOS_BUILD:-}" ]; then
  log "OPENBIOS_BUILD set: rebuilding screamer/openbios-ppc"
  "$ROOT_DIR/scripts/build-openbios.sh"
fi

# ---------------------------------------------------------------------------
# 3. Apply the nubus-qfb framebuffer port
# ---------------------------------------------------------------------------
log "Installing nubus-qfb framebuffer (device files + firmware + integration patch)"
cp "$QFB_DIR/mac_qfb.c" "$QEMU_DIR/hw/display/mac_qfb.c"
cp "$QFB_DIR/mac_qfb.h" "$QEMU_DIR/include/hw/display/mac_qfb.h"
cp "$QFB_DIR/mac_qfb.rom" "$QEMU_DIR/pc-bios/mac_qfb.rom"
git -C "$QEMU_DIR" apply "$QFB_DIR/integration.patch" || die "Failed to apply qfb integration patch"
# Built-in Quadra at 640x480 must retire QEMU's same-size startup placeholder.
git -C "$QEMU_DIR" apply "$QFB_DIR/macfb-live-surface.patch" || die "Failed to apply live Quadra display patch"
# Retina/HiDPI: size the Cocoa window at visual resolution rather than native pixels.
git -C "$QEMU_DIR" apply "$QFB_DIR/cocoa-retina.patch" || die "Failed to apply cocoa retina patch"
# Host-window-driven live resizing: make the Cocoa window resizable and feed
# window-size changes to the guest through the qfb device's ui_info hook.
git -C "$QEMU_DIR" apply "$QFB_DIR/cocoa-resize.patch" || die "Failed to apply cocoa resize patch"
# ClassicMac UI skin: machine-named window titles and menus, no QEMU
# branding/Speed menu, friendly quit dialog, Dock icon from the helper bundle.
git -C "$QEMU_DIR" apply "$ROOT_DIR/cocoaui/classicmac-ui.patch" || die "Failed to apply ClassicMac cocoa UI patch"
# Classic Mac input remapping (both opt-in via -display cocoa options):
# right-click-ctrl delivers right clicks as Control+click (contextual menus)
# and scroll-keys turns wheel motion into arrow-key taps, since classic Mac
# OS mouse drivers ignore extra buttons and the wheel.
git -C "$QEMU_DIR" apply "$ROOT_DIR/cocoaui/input-remap.patch" || die "Failed to apply ClassicMac input remap patch"
# Machine menu items to insert/eject the bundled ClassicMac Tools CD into
# the dedicated tools0 drive while the Mac is running (shown when the app
# publishes the image path via CLASSICMAC_TOOLS_CD).
git -C "$QEMU_DIR" apply "$ROOT_DIR/cocoaui/tools-cd-menu.patch" || die "Failed to apply ClassicMac tools CD menu patch"
# Mac-friendly names for the Removable Media menu items ("Change CD-ROM
# Image..." instead of "Change cd0...").
git -C "$QEMU_DIR" apply "$ROOT_DIR/cocoaui/removable-media-names.patch" || die "Failed to apply ClassicMac removable media names patch"
# View menu checkbox to toggle the classic input helpers (right-click as
# Control+click, scroll wheel as arrow keys) while the machine runs.
git -C "$QEMU_DIR" apply "$ROOT_DIR/cocoaui/input-helpers-menu.patch" || die "Failed to apply ClassicMac input helpers menu patch"
# Control-Option-F fullscreen toggle (works even while input is grabbed, so
# fullscreen is easy to leave) and Control-Option-R to re-push the window's
# resolution to the guest, with View menu and Dock icon entries.
git -C "$QEMU_DIR" apply "$ROOT_DIR/cocoaui/fullscreen-resolution-menu.patch" || die "Failed to apply ClassicMac fullscreen/resolution menu patch"
# Control-Option-T borderless-window toggle plus final-frame reporting after
# native fullscreen transitions, so the guest uses the complete drawable area.
git -C "$QEMU_DIR" apply "$ROOT_DIR/cocoaui/window-presentation.patch" || die "Failed to apply ClassicMac window presentation patch"
# Final Mac-native menu pass: a state-aware Tools command, friendly Disc
# submenu and errors, focused View controls, and no raw emulator consoles or
# removable-device identifiers in the menu bar.
git -C "$QEMU_DIR" apply "$ROOT_DIR/cocoaui/mac-native-menus.patch" || die "Failed to apply ClassicMac native menus patch"
# Host-side Command-Option-Escape recovery for classic applications that stop
# yielding and make the cooperatively scheduled guest desktop appear frozen.
git -C "$QEMU_DIR" apply "$ROOT_DIR/cocoaui/guest-force-quit-menu.patch" || die "Failed to apply ClassicMac guest Force Quit menu patch"
# Quadra-only floppy image controls for the removable classicvirtio drive.
git -C "$QEMU_DIR" apply "$ROOT_DIR/cocoaui/floppy-menu.patch" || die "Failed to apply ClassicMac floppy menu patch"
# Faster 32-bit Power Mac scanout: let Cocoa consume a big-endian framebuffer
# directly, and poll display updates at roughly the guest's 60 Hz VBL cadence.
git -C "$QEMU_DIR" apply "$ROOT_DIR/cocoaui/display-performance.patch" || die "Failed to apply Cocoa display performance patch"
# Explicit host-to-guest text entry and the shared media drawer.
git -C "$QEMU_DIR" apply "$ROOT_DIR/cocoaui/paste-text.patch" || die "Failed to apply paste text menu patch"
git -C "$QEMU_DIR" apply "$ROOT_DIR/cocoaui/media-drawer.patch" || die "Failed to apply shared media drawer menu patch"
# Allow a VirtIO block device to start empty, exchange raw media while running,
# and report capacity changes to the guest driver.
git -C "$QEMU_DIR" apply "$VIRTIO_DIR/virtio-blk-removable.patch" || die "Failed to apply removable VirtIO block patch"
# Win32 9pfs local backend (NTFS ADS / sidecar macos_compat + SFM name mapping)
# extracted from cat7/qemu G5-openbios for Windows shared folder support.
git -C "$QEMU_DIR" apply "$VIRTIO_DIR/cat7-9pfs-win32.patch" || die "Failed to apply Win32 9pfs patch"
# Apple Sound Chip: always feed the audio backend silence when idle so a live
# backend (CoreAudio) never replays stale ring-buffer content as a hum/buzz.
git -C "$QEMU_DIR" apply "$QFB_DIR/asc-silence.patch" || die "Failed to apply asc silence patch"
# CoreAudio backend: honor the channel count and sample rate the output
# device actually uses. Without this, guest stereo written to a multi-channel
# device (e.g. Studio Display speakers) is misread as N-channel frames and
# plays several times too fast (wrong pitch) with gaps (choppy).
git -C "$QEMU_DIR" apply "$AUDIO_DIR/coreaudio-device-format.patch" || die "Failed to apply coreaudio device format patch"
# DirectSound backend: reset play cursor and resync dead-zone underruns for
# Screamer idle-stop restarts, raise default latency to 50 ms, and request 1 ms
# Windows timer resolution via timeBeginPeriod/timeEndPeriod.
git -C "$QEMU_DIR" apply "$AUDIO_DIR/classicmac-dsound-stability.patch" || die "Failed to apply DirectSound stability patch"

# ---------------------------------------------------------------------------
# 3b. Apply the screamer (AWACS) PPC Mac audio port
# ---------------------------------------------------------------------------
# Sound for the mac99/g3beige machines, ported from Mark Cave-Ayland's
# out-of-tree "screamer" branch. Needs the matching screamer-aware OpenBIOS
# (the guest driver only attaches when the firmware exposes the davbus/awacs
# nodes), which replaces the stock pc-bios/openbios-ppc.
log "Installing screamer PPC audio (device files + firmware + integration patch)"
cp "$SCREAMER_DIR/screamer.c" "$QEMU_DIR/hw/audio/screamer.c"
cp "$SCREAMER_DIR/screamer.h" "$QEMU_DIR/include/hw/audio/screamer.h"
cp "$SCREAMER_DIR/openbios-ppc" "$QEMU_DIR/pc-bios/openbios-ppc"
git -C "$QEMU_DIR" apply "$SCREAMER_DIR/integration.patch" || die "Failed to apply screamer integration patch"
for patch in volume idle-stop paced-dma realtime irq-hold; do
  git -C "$QEMU_DIR" apply "$SCREAMER_DIR/patches/retroboot-screamer-$patch.patch" || die "Failed to apply screamer $patch patch"
done

# CUDA timing/one-second messages and classic New World NVRAM partitions used
# by Mac OS 8.5 and 8.6 during early startup.
log "Installing classic Mac OS 8 Power Mac compatibility fixes"
git -C "$QEMU_DIR" apply "$POWERMAC_DIR/classic-macos-8.patch" || die "Failed to apply Power Mac compatibility patch"
# Classic Mac graphics workloads write heavily around translated code. Keep a
# conservative per-page coverage summary so writes outside translated regions
# avoid walking the page's TB list, while preserving the original locked path
# for cross-page and otherwise ambiguous cases. Also keep Clang from expanding
# the small victim-TLB scan into hundreds of outlined helper calls.
log "Installing TCG graphics-workload fast path"
git -C "$QEMU_DIR" apply "$POWERMAC_DIR/tcg-graphics-fast-path.patch" || die "Failed to apply TCG graphics fast-path patch"
# PowerPC BAT remaps cover contiguous guest-address ranges. Use QEMU's
# range-aware TLB invalidation so a BAT update takes one lock and one bounded
# scan instead of invalidating hundreds of pages independently. This keeps the
# exact invalidation semantics while materially shortening Mac OS 9 startup.
log "Installing PowerPC BAT range-invalidation fast path"
git -C "$QEMU_DIR" apply "$POWERMAC_DIR/tcg-ppc-bat-range-flush.patch" || die "Failed to apply PowerPC BAT range-invalidation patch"
# Mac OS 9 reads the PowerPC timebase and returns through indirect branches
# unusually often during startup. The runtime patch accelerates those paths
# and adds ClassicMac's accounted instruction-clock to real-time handoff. The
# handoff preserves QEMU virtual time and the architectural 25 MHz timebase,
# then removes icount translation flags before Finder applications can run.
log "Installing Mac OS 9 PowerPC runtime fast paths"
git -C "$QEMU_DIR" apply "$POWERMAC_DIR/os9-boot-runtime.patch" || die "Failed to apply Mac OS 9 runtime fast paths"
# Expose the exact host-time handoff instant for repeatable cold-boot metrics,
# and use the Power Mac's exact 40 ns timebase period instead of generic
# 128-bit scaling in Mac OS 9's heavily polled timebase path.
git -C "$QEMU_DIR" apply "$POWERMAC_DIR/os9-boot-handoff-metrics.patch" || die "Failed to apply Mac OS 9 boot handoff metrics"
# MacIO IDE/DBDMA completion timing: cached host I/O can otherwise complete
# before classic Mac OS arms its synchronous wait, losing the wakeup and
# freezing Mac OS 9.2.x Installer mid-copy. This also fixes the ordinary ATA
# read path's accidental ATAPI completion callback and adds focused tracepoints
# for the MacIO/DBDMA state machine.
log "Installing MacIO IDE DMA race fix and tracepoints"
git -C "$QEMU_DIR" apply "$IDE_DIR/macio-ide-dma-race.patch" || die "Failed to apply MacIO IDE DMA race patch"

# Repaint the OpenBIOS console background from pale yellow (0xFFFFCC) to
# black. The firmware fills the whole framebuffer with that palette entry at
# video init, so even with the console routed to ttya the guest window shows
# a yellow screen until Mac OS takes over. The color exists exactly once in
# the binary (the Forth palette literal); with it black - and the firmware
# text already black - the display stays dark until the Mac OS boot screen.
# Idempotent: the pristine binary is re-copied from screamer/ above on every
# run, and the patcher accepts an already-patched file.
log "Patching OpenBIOS console background to black"
"$PYTHON_BIN" - "$QEMU_DIR/pc-bios/openbios-ppc" <<'PYEOF' || die "Failed to patch OpenBIOS background color"
import sys

path = sys.argv[1]
with open(path, "rb") as f:
    data = f.read()

yellow = bytes.fromhex("00ffffcc")
count = data.count(yellow)
if count == 1:
    with open(path, "wb") as f:
        f.write(data.replace(yellow, bytes(4)))
    print("    OK  OpenBIOS background palette entry set to black")
elif count == 0:
    # Nothing to patch: only acceptable if a previous run already did it,
    # which we cannot distinguish here; treat as an error so an OpenBIOS
    # update that changes the constant is caught instead of silently
    # shipping yellow screens again.
    sys.exit("openbios-ppc: background color constant 0x00FFFFCC not found")
else:
    sys.exit(f"openbios-ppc: expected 1 occurrence of 0x00FFFFCC, found {count}")
PYEOF

# ---------------------------------------------------------------------------
# 3c. Apply the PPC std-VGA host-resize channel + custom video driver
# ---------------------------------------------------------------------------
# Adds a host->guest window-resize request channel to the std VGA device
# (host-resize=on) and replaces the stock qemu_vga.ndrv with the ClassicMac
# build that follows the host window via the Display Manager.
log "Installing PPC VGA host-resize support (patch + qemu_vga.ndrv)"
git -C "$QEMU_DIR" apply "$PPCVID_DIR/vga-host-resize.patch" || die "Failed to apply vga host-resize patch"
# Packed linear 1/2/4-bpp indexed modes (packed-lowbpp=on) so the Mac OS
# Monitors control panel can offer Black & White, 4 and 16 colors. Applied
# on top of the host-resize patch (extends its QEXT register block with a
# feature bitmap the guest driver probes).
git -C "$QEMU_DIR" apply "$PPCVID_DIR/vga-packed-depths.patch" || die "Failed to apply vga packed-depths patch"
# QEXT host-composited cursor channel used by the bundled PowerPC NDRV. This
# keeps pointer movement out of the guest framebuffer and Cocoa scanout path.
git -C "$QEMU_DIR" apply "$PPCVID_DIR/vga-hardware-cursor.patch" || die "Failed to apply vga hardware-cursor patch"
# Share Cocoa-compatible 32-bpp VRAM directly and stop clearing VGA's dirty
# bitmap only for genuinely shared surfaces. Big-endian RGB555/RGB565 keep
# QEMU's converted shadow path because Core Graphics cannot safely consume the
# Pixman layouts directly.
git -C "$QEMU_DIR" apply "$PPCVID_DIR/vga-fast-scanout.patch" || die "Failed to apply vga fast-scanout patch"

# Recognize Finder's menu bar directly in guest VRAM so startup acceleration
# ends automatically even in headless/VNC sessions and at arbitrary supported
# resolutions. The app keeps a conservative HMP fallback for custom themes.
git -C "$QEMU_DIR" apply "$POWERMAC_DIR/classicmac-boot-handoff-display.patch" || die "Failed to apply ClassicMac Finder handoff detector"
# Read actual media state and safely change Quadra removable media without
# consuming the QMP connection reserved for shutdown/restart events.
git -C "$QEMU_DIR" apply "$ROOT_DIR/monitor/media-control.patch" || die "Failed to apply ClassicMac media control bridge"

# ---------------------------------------------------------------------------
# 3d. Faster PowerPC CPU emulation (RetroBoot; see cpu/README.md)
# ---------------------------------------------------------------------------
# 32-bit hash-MMU translation contexts, host-FPU fast paths for scalar and
# AltiVec floating point (bit-identical to softfloat), and cached branch
# destinations. Each is a CPU property that defaults on and can be turned
# off (-cpu 7400,mmu-contexts=off,fast-fpu=off,fast-branch=off). The last
# three make the fast FPU paths cheaper (inline fmadd cases, AltiVec
# multiply-adds with the host's FMA3, the exactness test only where rounding
# to single needs it) and stay under fast-fpu. They need
# -ffp-contract=off (configure flags below) so the host compiler never fuses
# a*b+c into an FMA that rounds differently.
log "Installing faster PowerPC CPU emulation (MMU contexts, FPU, branch cache)"
for patch in retroboot-ppc-mmu-contexts retroboot-ppc-fpu-fast \
             retroboot-ppc-fpu-vmx retroboot-ppc-fpu-r17 retroboot-ppc-branch-cache \
             retroboot-ppc-ff-fma-hot retroboot-ppc-vmx-fma3 retroboot-ppc-ff-lazy-exact; do
  git -C "$QEMU_DIR" apply "$CPU_DIR/$patch.patch" || die "Failed to apply $patch.patch"
done

# ---------------------------------------------------------------------------
# 3e. Host-timing races before the Mac OS gray screen (RetroBoot; see
#     startup/README.md and timers/README.md)
# ---------------------------------------------------------------------------
# Applied in RetroBoot's lock order. Each property defaults on; =off restores
# QEMU's behaviour.
#  - Cuda sync handshake ("type A", startup/): the ROM reads SR and only then
#    polls, for a few milliseconds, for the sync step's shift interrupt.
#    QEMU's main loop raises it 20 us after the TACK write at the earliest
#    and, on macOS (no ppoll, timeouts in whole milliseconds), typically
#    1.2 ms late. One that came before the read was discarded, one that came
#    after the polls was missed; either way the ROM halted.
#    cuda.sr-int-on-access delivers a due shift interrupt when the guest
#    reads the VIA; cuda.sync-sr-hold keeps the sync step's over that read.
#  - VIA timer 2 ("type B", timers/): the faster branches above make the
#    ROM's first calibration loop run out close to its 1 ms deadline, which
#    can then land in first-time code being translated. coherent-timers
#    raises VIA timer interrupts when the guest-visible counter passes zero
#    and makes timer 2 one-shot; t2-hold lets a due timer-2 interrupt wait
#    while the vCPU is translating (single vCPU, no icount; at most 4 ms).
#  - IDE soft reset ("type C", startup/): QEMU finishes SRST in a main-loop
#    bottom half; run late, it reset the hard disk in the middle of
#    OpenBIOS's probe of the absent slave. macio-ide.srst-complete-on-access
#    finishes a released reset on the guest's next access instead.
# A and B need real time (ATI and CD starts); C is a main-loop race under
# icount too.
log "Installing startup race fixes (Cuda sync, VIA timer 2, IDE soft reset)"
for patch in "$STARTUP_DIR/retroboot-cuda-shift-interrupt-timing" \
             "$TIMERS_DIR/retroboot-cuda-via-timers" \
             "$STARTUP_DIR/retroboot-macio-ide-srst-complete" \
             "$STARTUP_DIR/retroboot-ide-srst-no-irq" \
             "$TIMERS_DIR/retroboot-pmu-via-timers" \
             "$TIMERS_DIR/retroboot-via-t2-hold"; do
  git -C "$QEMU_DIR" apply "$patch.patch" || die "Failed to apply ${patch#"$ROOT_DIR"/}.patch"
done

# Retail Mac OS 8.6 with USB disabled has no periodic external interrupt to
# wake its main task after a lost wakeup. This property defaults off; only
# the legacy Virtio startup profile opts in. Ported from RetroBoot.
git -C "$QEMU_DIR" apply "$POWERMAC_DIR/mac-os-8-idle-interrupt.patch" || die "Failed to apply legacy Mac OS idle wakeup"
git -C "$QEMU_DIR" apply "$POWERMAC_DIR/mac-os-8-ethernet-timing.patch" || die "Failed to apply legacy Mac OS Ethernet timing"

# RetroBoot 2.0.1: dirty-store and SIMD fast paths, accurate Quadra reset,
# lower idle input/display work, and complete VGA damage reporting. The
# source/provenance manifest records the import and the shared-T2 adaptation.
log "Installing RetroBoot CPU, Quadra and VGA improvements"
for patch in "$CPU_DIR/retroboot-tcg-notdirty-fast" \
             "$CPU_DIR/retroboot-tcg-hot-data-pages" \
             "$CPU_DIR/retroboot-tcg-split-i128" \
             "$CPU_DIR/retroboot-ppc-msscr0-flush" \
             "$CPU_DIR/ptolemy-ppc-os9-idle-sc" \
             "$PPCVID_DIR/retroboot-vga-fast-rows" \
             "$PPCVID_DIR/retroboot-vga-flip-during-snapshot" \
             "$PPCVID_DIR/retroboot-vga-untracked-damage" \
             "$SCREAMER_DIR/patches/retroboot-screamer-lead-strict" \
             "$SCREAMER_DIR/patches/ptolemy-screamer-audio-polish" \
             "$QFB_DIR/retroboot-q800-restart-reset" \
             "$QFB_DIR/retroboot-q800-adb-idle" \
             "$QFB_DIR/retroboot-q800-t2-hold" \
             "$QFB_DIR/retroboot-qfb-lengths" \
             "$QFB_DIR/retroboot-qfb-vbl-sync" \
             "$QFB_DIR/retroboot-qfb-refresh" \
             "$QFB_DIR/retroboot-qfb-millions"; do
  git -C "$QEMU_DIR" apply "$patch.patch" || die "Failed to apply ${patch#"$ROOT_DIR"/}.patch"
done

log "Installing RetroBoot storage, USB and Quadra timing improvements"
for patch in "$STARTUP_DIR/retroboot-macio-ide-pio-status-drain" \
             "$STARTUP_DIR/retroboot-ide-atapi-bcl-abort-irq" \
             "$ROOT_DIR/usb/retroboot-ohci-idle-frames" \
             "$ROOT_DIR/usb/retroboot-ohci-idle-hid" \
             "$ROOT_DIR/usb/retroboot-hid-wheel-per-report" \
             "$QFB_DIR/retroboot-q800-t2-slow-host" \
             "$QFB_DIR/retroboot-qfb-snapshot-mode" \
             "$QFB_DIR/classicmac-q800-scsi-disk"; do
  git -C "$QEMU_DIR" apply "$patch.patch" || die "Failed to apply ${patch#"$ROOT_DIR"/}.patch"
done

# ---------------------------------------------------------------------------
# 3f. Emulated ATI Radeon R100 (ati-vga,model=r100), applied last
# ---------------------------------------------------------------------------
# RetroBoot's R100 model (PCI 1002:5144, Open Firmware ATY,Rage6p, driven by
# Mac OS 9's own ATI drivers): register file, CRTC/PLLs, command processor,
# 2D engine and the 3D engine rendered on a host GL thread. Only hw/display/
# ati* changes, so machines without the card are unaffected. ClassicMac's
# patch adds the macOS back end (CGL, OpenGL 4.1 Core, OpenGL.framework is
# dlopen()ed when the card is realized), CLASSICMAC_ATI_3D=off and the
# x-gl-renderer status property. See ati/README.md.
log "Installing the emulated ATI Radeon R100 (ati-vga,model=r100)"
git -C "$QEMU_DIR" apply "$ATI_DIR/retroboot-ati-r100.patch" || die "Failed to apply ATI Radeon R100 patch"
git -C "$QEMU_DIR" apply "$ATI_DIR/classicmac-ati-macos.patch" || die "Failed to apply ATI Radeon macOS GL patch"
git -C "$QEMU_DIR" apply "$ATI_DIR/retroboot-radeon-cursor.patch" || die "Failed to apply Radeon cursor clipping correction"
git -C "$QEMU_DIR" apply "$ROOT_DIR/input/classicmac-game-mouse.patch" || die "Failed to apply game mouse routing patch"
git -C "$QEMU_DIR" apply "$ATI_DIR/classicmac-radeon-idle.patch" || die "Failed to apply Radeon initial idle state patch"
git -C "$QEMU_DIR" apply "$ATI_DIR/classicmac-texture-swap.patch" || die "Failed to apply ATI Radeon texture swap patch"
if [ -f "$PPCVID_DIR/qemu_vga.ndrv" ]; then
  cp "$PPCVID_DIR/qemu_vga.ndrv" "$QEMU_DIR/pc-bios/qemu_vga.ndrv"
else
  log "ppcvid/qemu_vga.ndrv not present; keeping the stock driver (no PPC live resize)"
fi

# ---------------------------------------------------------------------------
# 3f. ClassicMac display backend (-display classicmac,socket=PATH)
# ---------------------------------------------------------------------------
# Ported from RetroBoot's display backend: the guest frame goes to the app in
# a shared memory buffer announced over an AF_UNIX stream socket (the app
# listens, QEMU connects), together with the std-VGA hardware cursor, and the
# app's keyboard and pointer input comes back. See display/README.md.
cp "$ATI_DIR/host_display.c" "$QEMU_DIR/hw/display/classicmac_host_display.c"
cp "$ATI_DIR/host_display.h" "$QEMU_DIR/hw/display/classicmac_host_display.h"
git -C "$QEMU_DIR" apply "$ATI_DIR/classicmac-host-resize.patch" || die "Failed to apply ATI host resize patch"
git -C "$QEMU_DIR" apply "$ATI_DIR/classicmac-texture-eviction.patch" || die "Failed to apply ATI Radeon texture cache eviction patch"
# RetroBoot #27: ALPHA_MASK_ENABLE and ALPHA_IN_MAP, so cut-out textures
# (Bugdom's leaves) are not drawn on black (ati-vga,x-tex-alpha=off: old sampling).
git -C "$QEMU_DIR" apply "$ATI_DIR/retroboot-ati-tex-alpha.patch" || die "Failed to apply ATI Radeon texture alpha patch"

# RetroBoot #28: fewer 3D readbacks. Each patch has an ati-vga switch that
# defaults on; =off restores the previous behaviour (see ati/README.md).
for patch in retroboot-ati-wait-until-idle \
             retroboot-ati-2d-sync-range \
             retroboot-ati-track-retire \
             retroboot-ati-gl-present \
             retroboot-ati-lazy-readback; do
  git -C "$QEMU_DIR" apply "$ATI_DIR/$patch.patch" || die "Failed to apply $patch.patch"
done

git -C "$QEMU_DIR" apply "$DISPLAY_DIR/host-resize-reassert.patch" || die "Failed to apply display resize retry patch"
log "Installing the ClassicMac display backend (-display classicmac)"
git -C "$QEMU_DIR" apply "$DISPLAY_DIR/classicmac-display.patch" || die "Failed to apply ClassicMac display backend patch"

# ---------------------------------------------------------------------------
# 3g. Apple / Bandai Pippin machine (-M pippin)
# ---------------------------------------------------------------------------
log "Installing Apple / Bandai Pippin machine (-M pippin)"
cp "$PIPPIN_DIR/hw_display_pippin_taos.c" "$QEMU_DIR/hw/display/pippin_taos.c"
cp "$PIPPIN_DIR/include_hw_display_pippin_taos.h" "$QEMU_DIR/include/hw/display/pippin_taos.h"
cp "$PIPPIN_DIR/hw_scsi_mac_mesh.c" "$QEMU_DIR/hw/scsi/mac_mesh.c"
cp "$PIPPIN_DIR/include_hw_scsi_mac_mesh.h" "$QEMU_DIR/include/hw/scsi/mac_mesh.h"
cp "$PIPPIN_DIR/hw_misc_macio_grandcentral.c" "$QEMU_DIR/hw/misc/macio/grandcentral.c"
cp "$PIPPIN_DIR/include_hw_misc_macio_grandcentral.h" "$QEMU_DIR/include/hw/misc/macio/grandcentral.h"
cp "$PIPPIN_DIR/hw_ppc_mac_pippin.c" "$QEMU_DIR/hw/ppc/mac_pippin.c"
cp "$PIPPIN_DIR/include_hw_ppc_mac_pippin.h" "$QEMU_DIR/include/hw/ppc/mac_pippin.h"
cp "$PIPPIN_DIR/hw_input_adb-applejack.c" "$QEMU_DIR/hw/input/adb-applejack.c"
git -C "$QEMU_DIR" apply "$PIPPIN_DIR/qemu-pippin-cuda.patch" || die "Failed to apply Pippin CUDA patch"
git -C "$QEMU_DIR" apply "$PIPPIN_DIR/qemu-pippin-ppc603-rfi.patch" || die "Failed to apply Pippin PPC603 rfi patch"
git -C "$QEMU_DIR" apply "$PIPPIN_DIR/qemu-pippin-scsi-cd.patch" || die "Failed to apply Pippin SCSI CD patch"
git -C "$QEMU_DIR" apply "$PIPPIN_DIR/qemu-pippin-build.patch" || die "Failed to apply Pippin build patch"

# ---------------------------------------------------------------------------
# RetroBoot machines share the Pippin Grand Central and MESH devices.
RB="$ROOT_DIR/retroboot"
cp "$ROOT_DIR/retroboot/compact68k/hw_block_mac_iwm.c" "$QEMU_DIR/hw/block/mac_iwm.c"
cp "$ROOT_DIR/retroboot/compact68k/hw_m68k_mac_compact.c" "$QEMU_DIR/hw/m68k/mac_compact.c"
cp "$ROOT_DIR/retroboot/compact68k/hw_scsi_ncr5380.c" "$QEMU_DIR/hw/scsi/ncr5380.c"
cp "$ROOT_DIR/retroboot/compact68k/include_hw_block_mac_iwm.h" "$QEMU_DIR/include/hw/block/mac_iwm.h"
cp "$ROOT_DIR/retroboot/compact68k/include_hw_m68k_mac_compact.h" "$QEMU_DIR/include/hw/m68k/mac_compact.h"
cp "$ROOT_DIR/retroboot/compact68k/include_hw_scsi_ncr5380.h" "$QEMU_DIR/include/hw/scsi/ncr5380.h"
cp "$ROOT_DIR/retroboot/oldworld/hw_display_mac_control.c" "$QEMU_DIR/hw/display/mac_control.c"
cp "$ROOT_DIR/retroboot/oldworld/hw_pci-host_bandit.c" "$QEMU_DIR/hw/pci-host/bandit.c"
cp "$ROOT_DIR/retroboot/oldworld/hw_ppc_mac_pmac7500.c" "$QEMU_DIR/hw/ppc/mac_pmac7500.c"
cp "$ROOT_DIR/retroboot/oldworld/include_hw_display_mac_control.h" "$QEMU_DIR/include/hw/display/mac_control.h"
cp "$ROOT_DIR/retroboot/oldworld/include_hw_pci-host_bandit.h" "$QEMU_DIR/include/hw/pci-host/bandit.h"
cp "$ROOT_DIR/retroboot/oldworld/include_hw_ppc_mac_pmac7500.h" "$QEMU_DIR/include/hw/ppc/mac_pmac7500.h"
git -C "$QEMU_DIR" apply "$RB/integration.patch" || die "Failed to apply RetroBoot machines"
git -C "$QEMU_DIR" apply "$RB/power.patch" || die "Failed to apply RetroBoot Cuda timing"

# 3h. Transparent SLIRP HTTP proxy redirect & live host audio mute
# ---------------------------------------------------------------------------
log "Installing SLIRP web proxy redirect and live audio mute HMP command"
git -C "$QEMU_DIR" apply "$ROOT_DIR/net/ptolemy-slirp-web-redirect.patch" || die "Failed to apply SLIRP web redirect patch"
git -C "$QEMU_DIR" apply "$AUDIO_DIR/classicmac-live-mute.patch" || die "Failed to apply ClassicMac live mute patch"

if [ -n "${CLASSICMAC_PREPARE_ONLY:-}" ]; then
  log "CLASSICMAC_PREPARE_ONLY set: sources prepared in $QEMU_DIR"
  exit 0
fi

# ---------------------------------------------------------------------------
# 4. Configure (out-of-tree) if not already configured
# ---------------------------------------------------------------------------
# -ffp-contract=off: clang's default on arm64 fuses a*b+c into one FMA, which
# rounds differently from the separate operations the PowerPC FPU fast paths
# and the ATI vertex decoder are written for.
QEMU_CFLAGS="-O3 -ffp-contract=off"
CONFIGURE_ARGS=(
  --python="$PYTHON_BIN"
  --target-list=m68k-softmmu,ppc-softmmu,i386-softmmu
  --enable-cocoa
  --enable-slirp
  --enable-tcg
  --audio-drv-list=coreaudio
  --disable-werror
  --disable-docs
  --disable-gtk
  --disable-sdl
  --enable-vnc
  --disable-curses
  --disable-guest-agent
  --disable-debug-info
  --enable-lto
  --extra-cflags="$QEMU_CFLAGS"
  --extra-cxxflags="$QEMU_CFLAGS"
  --extra-objcflags="$QEMU_CFLAGS"
)
if [ "$(uname -s)" = "Darwin" ]; then
  CONFIGURE_ARGS+=(
    --disable-capstone
    --disable-gnutls
    --disable-nettle
    --disable-gcrypt
    --disable-libssh
    --disable-libusb
    --disable-curl
    --disable-bzip2
    --disable-lzo
    --disable-snappy
    --disable-vnc-sasl
    --disable-vnc-jpeg
  )
fi
CONFIGURE_STAMP="$BUILD_DIR/classicmac-configure.stamp"
CONFIGURE_ID="target=$MACOSX_DEPLOYMENT_TARGET;tag=$QEMU_TAG;flags=${CONFIGURE_ARGS[*]}"
if [ -f "$BUILD_DIR/build.ninja" ] && [ -z "${FORCE_CONFIGURE:-}" ] && \
   [ "$(cat "$CONFIGURE_STAMP" 2>/dev/null || true)" = "$CONFIGURE_ID" ]; then
  log "Already configured (set FORCE_CONFIGURE=1 to reconfigure)"
else
  log "Configuring QEMU for m68k-softmmu + ppc-softmmu (cocoa, VNC, slirp, coreaudio, 9p)"
  rm -rf "$BUILD_DIR"
  mkdir -p "$BUILD_DIR"
  (
    cd "$BUILD_DIR"
    ../configure "${CONFIGURE_ARGS[@]}"
  )
  "$BUILD_DIR/pyvenv/bin/meson" configure "$BUILD_DIR" \
    -Doptimization=3 -Db_lto_mode=thin
  printf '%s\n' "$CONFIGURE_ID" > "$CONFIGURE_STAMP"
fi

# ---------------------------------------------------------------------------
# 5. Build
# ---------------------------------------------------------------------------
JOBS="$(sysctl -n hw.ncpu)"
log "Building with $JOBS jobs (this can take a while)"
ninja -C "$BUILD_DIR" qemu-system-m68k qemu-system-ppc qemu-system-i386 qemu-img

# ---------------------------------------------------------------------------
# 6. Verify required devices are present
# ---------------------------------------------------------------------------
QEMU_BIN="$BUILD_DIR/qemu-system-m68k"
[ -x "$QEMU_BIN" ] || die "qemu-system-m68k was not produced"

log "QEMU version:"
"$QEMU_BIN" --version | head -1

for dev in nubus-qfb nubus-virtio-mmio virtio-9p-device; do
  if "$QEMU_BIN" -device help 2>&1 | grep -q "\"$dev\""; then
    printf '    OK  %s\n' "$dev"
  else
    die "device $dev missing from the build"
  fi
done

if "$QEMU_BIN" -device virtio-blk-device,help 2>&1 | grep "removable" >/dev/null; then
  printf '    OK  removable virtio-blk floppy backend\n'
else
  die "removable virtio-blk property missing from the build"
fi

[ -f "$QEMU_DIR/pc-bios/mac_qfb.rom" ] || die "pc-bios/mac_qfb.rom firmware missing"

QEMU_PPC_BIN="$BUILD_DIR/qemu-system-ppc"
[ -x "$QEMU_PPC_BIN" ] || die "qemu-system-ppc was not produced"
grep -Eq '^#define CONFIG_VNC([[:space:]]|$)' \
  "$BUILD_DIR/config-host.h" || \
  die "QEMU was built without the required headless VNC display"
if "$QEMU_PPC_BIN" -machine help 2>&1 | grep -q "^mac99"; then
  printf '    OK  mac99 machine (ppc)\n'
else
  die "mac99 machine missing from the ppc build"
fi
SCREAMER_HELP="$("$QEMU_PPC_BIN" -device screamer,help 2>&1 || true)"
if [ -n "$SCREAMER_HELP" ]; then
  for property in paced-dma input-dma drift-trim; do
    printf '%s\n' "$SCREAMER_HELP" | grep -Eq "^ *$property=.*default: on" || \
      die "screamer property $property missing or not on by default"
  done
  printf '    OK  screamer audio (ppc, paced-dma + input-dma + drift-trim)\n'
else
  die "screamer audio device missing from the ppc build"
fi
if "$QEMU_PPC_BIN" -device VGA,help 2>&1 | grep -q "host-resize"; then
  printf '    OK  VGA host-resize channel (ppc)\n'
else
  die "VGA host-resize property missing from the ppc build"
fi
if "$QEMU_PPC_BIN" -device VGA,help 2>&1 | grep -q "packed-lowbpp"; then
  printf '    OK  VGA packed low-bpp modes (ppc)\n'
else
  die "VGA packed-lowbpp property missing from the ppc build"
fi
if "$QEMU_PPC_BIN" -device VGA,help 2>&1 | grep -q "hardware-cursor"; then
  printf '    OK  VGA hardware cursor channel (ppc)\n'
else
    die "VGA hardware-cursor property missing from the ppc build"
fi
if "$QEMU_PPC_BIN" -device VGA,help 2>&1 | grep -q "untracked-vram"; then
  printf '    OK  VGA untracked direct scanout (ppc)\n'
else
  die "VGA untracked-vram property missing from the ppc build"
fi
if "$QEMU_PPC_BIN" -device VGA,help 2>&1 | grep -q "classicmac-boot-handoff" && \
   strings "$QEMU_PPC_BIN" | grep "classicmac-boot-complete" >/dev/null; then
  printf '    OK  Mac OS 9 automatic Finder clock handoff (ppc)\n'
else
  die "Mac OS 9 automatic Finder clock handoff missing from the ppc build"
fi
if grep -Eq 'cntvct_el0|cpu_ppc_fast_tb|fast_tb_' \
    "$QEMU_DIR/hw/ppc/ppc.c" "$QEMU_DIR/include/hw/ppc/ppc.h"; then
  die "PowerPC timebase bypasses QEMU virtual time after the Finder handoff"
else
  printf '    OK  PowerPC timebase and decrementer share QEMU virtual time\n'
fi
if "$QEMU_PPC_BIN" -device VGA,help 2>&1 | grep -q "gxmetal"; then
  die "VGA still has the removed GXMetal transport"
else
  printf '    OK  no GXMetal transport (ppc)\n'
fi
ATI_HELP="$("$QEMU_PPC_BIN" -device ati-vga,help 2>&1 || true)"
for property in model x-accel-stats x-gl-renderer xres yres refresh_rate guest_hwcursor; do
  printf '%s\n' "$ATI_HELP" | grep -q "$property" || \
    die "ati-vga property $property missing from the ppc build"
done
printf '    OK  ATI Radeon R100 device and status properties (ppc)\n'
if otool -L "$QEMU_PPC_BIN" | grep -E "/(OpenGL|Metal)\.framework/" >/dev/null; then
  die "qemu-system-ppc must not link OpenGL/Metal (the ATI card loads OpenGL at run time)"
fi
# Realize the card on mac99 and read its status: host GL must come up on a
# Mac with a GPU (CLASSICMAC_ATI_GL_OPTIONAL=1 accepts a GL-less builder).
ATI_TEST_ARGS=()
if [ -n "${CLASSICMAC_ATI_GL_OPTIONAL:-}" ]; then
  ATI_TEST_ARGS+=(--gl-optional)
fi
"$PYTHON_BIN" "$ATI_DIR/tests/test_qemu_ati.py" "${ATI_TEST_ARGS[@]+"${ATI_TEST_ARGS[@]}"}" \
  "$QEMU_PPC_BIN" "$QEMU_DIR/pc-bios" || die "ATI Radeon realization test failed"
"$PYTHON_BIN" "$ATI_DIR/tests/test_radeon_cursor.py" \
  --qemu "$QEMU_PPC_BIN" --support "$QEMU_DIR/pc-bios" || die "Radeon cursor pixel test failed"
"$PYTHON_BIN" "$ATI_DIR/tests/test_radeon_textures.py" "${ATI_TEST_ARGS[@]+"${ATI_TEST_ARGS[@]}"}" \
  --qemu "$QEMU_PPC_BIN" --support "$QEMU_DIR/pc-bios" || die "Radeon 3D texture eviction test failed"
CPU_HELP="$("$QEMU_PPC_BIN" -device 7400_v2.9-powerpc-cpu,help 2>&1 || true)"
for property in mmu-contexts fast-fpu x-fast-fpu-mask fast-branch x-fast-branch-mask os9-idle-sc os9-idle-calls; do
  printf '%s\n' "$CPU_HELP" | grep -q "$property" || \
    die "PowerPC CPU property $property missing from the ppc build"
done
printf '%s\n' "$CPU_HELP" | grep -Eq "^ *os9-idle-sc=.*default: on" || \
  die "PowerPC CPU property os9-idle-sc is not on by default"
grep -q -- "-ffp-contract=off" "$BUILD_DIR/build.ninja" || \
  die "QEMU was not compiled with -ffp-contract=off"
printf '    OK  PowerPC MMU contexts, FPU fast paths, branch cache and OS 9 idle-sc (ppc)\n'
for bin in "$QEMU_BIN" "$QEMU_PPC_BIN"; do
  strings "$bin" | grep "classicmac-mute" >/dev/null || \
    die "classicmac-mute HMP command missing from $(basename "$bin")"
  strings "$bin" | grep "CLASSICMAC_RETRO_WEB_PROXY" >/dev/null || \
    die "SLIRP web proxy redirect missing from $(basename "$bin")"
done
printf '    OK  classicmac-mute HMP command and SLIRP web proxy redirect\n'
if "$QEMU_PPC_BIN" -display help 2>&1 | grep -qx "classicmac"; then
  printf '    OK  ClassicMac display backend listed (ppc)\n'
else
  die "-display classicmac missing from the ppc build"
fi
# Start a paused mac99 with -display classicmac,socket=PATH, then a test
# listener (QEMU keeps retrying until it appears): QEMU must connect and
# deliver HELLO, a SURFACE whose shared buffer maps, a full DAMAGE and the
# clock/pointer-mode events, and greet the listener again after it drops.
"$PYTHON_BIN" "$DISPLAY_DIR/tests/test_display_gate.py" \
  "$QEMU_PPC_BIN" "$QEMU_DIR/pc-bios" || die "ClassicMac display backend test failed"
"$PYTHON_BIN" "$DISPLAY_DIR/tests/test_quadra_frame.py" \
  "$QEMU_BIN" || die "Quadra shared display pixel test failed"
"$PYTHON_BIN" "$PIPPIN_DIR/tests/test_pippin_hw.py" \
  "$QEMU_PPC_BIN" || die "Pippin hardware test failed"
for via in mos6522-cuda mos6522-pmu; do
  VIA_HELP="$("$QEMU_PPC_BIN" -device "$via,help" 2>&1 || true)"
  for property in coherent-timers t2-hold x-t2-hold-quiet-us x-t2-hold-max-us; do
    printf '%s\n' "$VIA_HELP" | grep -Eq "^ *$property=" || \
      die "$via property $property missing from the ppc build"
  done
  for property in coherent-timers t2-hold; do
    printf '%s\n' "$VIA_HELP" | grep -Eq "^ *$property=.*default: on" || \
      die "$via property $property is not on by default"
  done
done
printf '    OK  VIA timer-2 coherent timers and calibration hold (ppc)\n'
CUDA_HELP="$("$QEMU_PPC_BIN" -device cuda,help 2>&1 || true)"
for property in sync-sr-hold sr-int-on-access; do
  printf '%s\n' "$CUDA_HELP" | grep -Eq "^ *$property=.*default: on" || \
    die "cuda property $property missing or not on by default"
done
printf '%s\n' "$CUDA_HELP" | grep -Eq "^ *adb-reply-cmd=.*default: off" || \
  die "cuda property adb-reply-cmd missing or not off by default"
GC_HELP="$("$QEMU_PPC_BIN" -device grandcentral,help 2>&1 || true)"
printf '%s\n' "$GC_HELP" | grep -Eq "^ *cuda-idle-irq-ms=.*default: 50" || \
  die "grandcentral property cuda-idle-irq-ms missing or not 50 by default"
printf '    OK  Cuda sync handshake hold and shift interrupt on access (ppc)\n'
MACIO_IDE_HELP="$("$QEMU_PPC_BIN" -device macio-ide,help 2>&1 || true)"
if printf '%s\n' "$MACIO_IDE_HELP" | grep -q "dma-completion-delay-ns"; then
  printf '    OK  MacIO IDE DMA completion delay (ppc)\n'
else
  die "MacIO IDE DMA completion delay property missing from the ppc build"
fi
printf '%s\n' "$MACIO_IDE_HELP" | grep -Eq "^ *srst-complete-on-access=.*default: on" || \
  die "macio-ide property srst-complete-on-access missing or not on by default"
printf '    OK  MacIO IDE soft reset completed on access (ppc)\n'
if "$QEMU_PPC_BIN" -device usb-mouse,help 2>&1 | grep -q "wheel-per-report"; then
  printf '    OK  USB HID scroll-wheel pacing (ppc)\n'
else
  die "usb-mouse property wheel-per-report missing from the ppc build"
fi
if grep -F 'qemu_input_queue_rel(dcl.con, INPUT_AXIS_Y, [event deltaY]);' \
    "$QEMU_DIR/ui/cocoa.m" >/dev/null; then
  printf '    OK  Cocoa raw relative mouse Y forwarding\n'
else
  die "Cocoa relative mouse Y must not be inverted before the guest bridge"
fi
if [ -f "$PPCVID_DIR/qemu_vga.ndrv" ] && cmp -s "$PPCVID_DIR/qemu_vga.ndrv" "$QEMU_DIR/pc-bios/qemu_vga.ndrv"; then
  printf '    OK  ClassicMac qemu_vga.ndrv installed\n'
else
  log "WARNING: pc-bios/qemu_vga.ndrv is not the ClassicMac build (PPC live resize inactive)"
fi
[ -f "$QEMU_DIR/pc-bios/openbios-ppc" ] || die "pc-bios/openbios-ppc firmware missing"
# Note: plain grep (not -q) so strings is read to EOF; grep -q would exit
# early and the SIGPIPE would fail the pipeline under pipefail.
if strings "$QEMU_DIR/pc-bios/openbios-ppc" | grep "screamer" >/dev/null; then
  printf '    OK  screamer-aware OpenBIOS\n'
else
  die "pc-bios/openbios-ppc is not the screamer-aware build"
fi
for sym in lba-48 altivec data-streams built-in; do
  strings "$QEMU_DIR/pc-bios/openbios-ppc" | grep "$sym" >/dev/null || \
    die "pc-bios/openbios-ppc is missing $sym"
done
printf '    OK  OpenBIOS LBA48, AltiVec and built-in Ethernet properties\n'
if strings "$QEMU_DIR/pc-bios/openbios-ppc" | grep "iMac,1" >/dev/null && \
   strings "$QEMU_DIR/pc-bios/openbios-ppc" | grep "nvram-fetch" >/dev/null; then
  printf '    OK  classic Mac OS 8 OpenBIOS profile\n'
else
  die "pc-bios/openbios-ppc is missing classic Mac OS 8 compatibility"
fi
if strings "$QEMU_DIR/pc-bios/openbios-ppc" | grep "ATY,Rage6p" >/dev/null; then
  printf '    OK  ATI Radeon-aware OpenBIOS (ATY,Rage6p)\n'
else
  die "pc-bios/openbios-ppc lacks the ATI Radeon node (scripts/build-openbios.sh)"
fi

log "Done. Binaries: $BUILD_DIR/qemu-system-m68k , $BUILD_DIR/qemu-system-ppc , $BUILD_DIR/qemu-img"

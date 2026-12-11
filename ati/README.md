# Emulated ATI Radeon R100 (`ati-vga,model=r100`)

The Power Mac G4's 3D-capable display card. Mac OS 9's own ATI software
(*ATI Driver Update*'s `ATY,Rage6p` display driver, *ATI Radeon 3D
Accelerator*, *ATI Resource Manager* and Apple's *OpenGLRendererATI*) drives
an emulated PCI Radeon (1002:5144). Its command processor, 2D engine and 3D
engine run in QEMU; 3D draws are rendered on the Mac's GPU through OpenGL.
No ClassicMac guest driver is involved. `scripts/build-qemu.sh` applies the
patches below last, after every other ClassicMac patch; only `hw/display/ati*`
(and the display `meson.build`/`trace-events`) change, so machines without the
card are unaffected.

## Files

| File | What | Source |
| --- | --- | --- |
| `retroboot-ati-r100.patch` | the R100 model: register file, PLLs/CRTC modes, EDID from `xres`/`yres`, command processor (PIO queues, ring, indirect buffers, PCI GART, scratch write-back), 2D engine, 3D engine on a host GL thread, `x-accel-stats` | verbatim from RetroBoot, see Provenance |
| `classicmac-ati-macos.patch` | ClassicMac: macOS host GL back end (CGL, OpenGL 4.1 Core profile, `OpenGL.framework` loaded with `dlopen()` when the card is realized), GLSL 4.10 shader header, `CLASSICMAC_ATI_3D=off`, the `x-gl-renderer` status property | this repository |
| `retroboot-ati-wait-until-idle.patch` | RetroBoot: `x-wait-until-idle`: while the engine is idle, `WAIT_UNTIL` reads back the 2D/3D idle-clean bits (16, 17) once the 3D output is in VRAM, whatever was last written | RetroBoot PR, rebased, see Provenance |
| `retroboot-ati-2d-sync-range.patch` | RetroBoot: `x-2d-sync-range`: a 2D blit (texture uploads included) reads back only the render targets it touches | RetroBoot PR, rebased, see Provenance |
| `retroboot-ati-track-retire.patch` | RetroBoot: `x-track-retire`: a new render target retires the tracked ones it covers | RetroBoot PR, rebased, see Provenance |
| `retroboot-ati-gl-present.patch` | RetroBoot: `x-gl-present`: a frame shown by a blit (no page flip) is copied in GL and read back asynchronously | RetroBoot PR, rebased, see Provenance |
| `retroboot-ati-lazy-readback.patch` | RetroBoot: `x-lazy-readback`: after an idle status read, a render target still on the GPU is read back when the CPU first touches its VRAM (MMIO overlay on `vga.vram`) | RetroBoot PR, rebased, see Provenance |
| `classicmac-texture-eviction.patch` | ClassicMac: device-owned 1,024-slot LRU texture table shared by slot index with `ati_glr.c` so evicted textures always re-upload instead of binding texture 0 (black), exact descriptor matching, sibling-page dirty invalidation, and reset/exit GL cleanup | this repository |
| `retroboot-ati-tex-alpha.patch` | RetroBoot: texture alpha as the R100 uses it. `ALPHA_MASK_ENABLE` (`PP_TXFORMAT` bit 28) keeps texels whose alpha is 0 from being drawn; with `ALPHA_IN_MAP` (bit 6) clear, texel alpha reads 1. Switch `x-tex-alpha` (default on) | RetroBoot PR, rebased, see Provenance |
| `openbios-ati-radeon.patch` | OpenBIOS: names the card `ATY,Rage6p`, enables bus mastering, programs the `-g` boot mode through the ATI CRTC and drops the QEMU VGA driver property, only for that device | verbatim from RetroBoot, applied by `scripts/build-openbios.sh` |
| `tests/test_qemu_ati.py` | build gate: realizes the card on `mac99` and checks GL status and the off switch, plus the standard VGA argument set | this repository |
| `tests/test_radeon_textures.py` | build gate: qtest 3D regression check verifying evicted textures re-upload after >1,024 and >4,096 textures, `vid_restart`-style reuse, async multi-texture FIFO ordering, same-page rewrites, and `system_reset` | this repository |
| `tests/run-gl-smoke.sh`, `tests/ati_gl_smoke.c` | stand-alone host GL check of the tree's `ati_gl.c` and `ati_glr.c` shaders (context, FBO, draw, readback) | this repository |
| `tests/guest_run.py` | headless guest harness (VNC socket, HMP screendump, QMP input) for both cards | this repository |

## Provenance and license

- `retroboot-ati-r100.patch`: RetroBoot `emulator/patches/retroboot-ati-r100.patch`
  at RetroBoot commit `432a43d4ba8502a7afeaa5dd25ecf959c23aed1c` (2.0.1), SHA-256
  `6276b79e4d9e4ec771c1767b53272096272abc782a94a7abaf94cf8b39b3e393`.
  The CGL overlay is rebased on the updated renderer; WGL remains local.
  See [the import record](../docs/retroboot-2.0.1-import.md) for coverage and
  the complete patch manifest.
  RetroBoot's base is ClassicMac `3e24594` + QEMU v11.0.2 `e545d8bb9d63`.
- `retroboot-ati-tex-alpha.patch`: [amcchord/RetroBoot#27](https://github.com/amcchord/RetroBoot/pull/27)
  at `df8d7d3` (under review), whose patch has SHA-256 `65874d4304fa08bd727a40f86462508bb721c10f406f466c67496fc6e132e059`.
  Rebased onto ClassicMac's ATI patches with only context changes (the same
  added and removed lines); this file's SHA-256 is `b4eba6db0031b020fcca8dfea49aa3c6831cbbd49a1090e8dfa394400848639b`.
- `openbios-ati-radeon.patch`: RetroBoot `emulator/openbios/retroboot-ati-radeon.patch`
  (last changed by `d43e582f11732c3bc38d5358093d6255f75636cf`), SHA-256
  `c6282bb965fdb742d9a5c25bfdacd2aa7c3a1b460971b99b5d64866996bd0a88`. It
  applies to OpenBIOS `e1e703ac` + `powermac/openbios-classic-macos-8.patch`
  alone; RetroBoot's AirPort, sound-objects, PMU and find-wordlist OpenBIOS
  patches are not needed.
- `retroboot-ati-{wait-until-idle,2d-sync-range,track-retire,gl-present,lazy-readback}.patch`:
  [amcchord/RetroBoot#28](https://github.com/amcchord/RetroBoot/pull/28) (under review), rebased onto
  ClassicMac's ATI patches. Three hunks needed more than context: `x-agp`
  (RetroBoot's OS X AGP patch) is not in ClassicMac, so `x-wait-until-idle`
  is declared without it; `gl-present`'s `CMD_COPY` sits beside ClassicMac's
  `CMD_TEX_RESET`; `lazy-readback` keeps ClassicMac's `gl_info` and texture
  counters and grows the stats buffer to 1,280 bytes. SHA-256 here and in the PR:

  | Patch | ClassicMac | RetroBoot PR | Commit |
  | --- | --- | --- | --- |
  | `wait-until-idle` | `04375b5875cc26e439c51fdf3d80daab1789dc3710eba2bfa39f56ac07ac2352` | `d8862e500e513ad7aa68410271737356e7f19a3a8e5f579129f6382a7d80c292` | `94fb03c` |
  | `2d-sync-range` | `70c768f341df511051959d9894df446e0e181563f8911fb6f6c810c267c3574c` | `c2302559828f7d5b7f0620fc819e0c93eccc82642a703827c090284565a7314e` | `1f056b3` |
  | `track-retire` | `b177a713c37cc70c1aad58d88ba9ecd37d369cbe00c19011e0bfcb8fb8f58adc` | `5b806902ad8caa501ca3ec99c830f70c1c4e8a0805d1103829ddf4ffa23f96cd` | `7c40ad5` |
  | `gl-present` | `b42de4a00801f36e73b2a36b9a4c85bb2865b2d509d48649efef29fcd9d4bde0` | `8fb2574be5d3844a46c8db3f32159b62a9d0b2bcdce2b35847b489c5ba6dd134` | `97ef342` |
  | `lazy-readback` | `43aa956ef2dee2273f8c9fc9962b8ff23988ae1385be4c86b75748c67869dd05` | `cd8ccd92b6eecdd645c6539846db328626e2475f29da2682bba3d8db80b9ca2b` | `46aa655` |

- License: GPL-2.0-or-later, as the QEMU and OpenBIOS files they modify
  (QEMU's `ati*.c` by BALATON Zoltan; additions "Copyright (c) 2026 RetroBoot
  contributors" and "ClassicMac contributors"). The R100 register names and
  semantics follow AMD's documentation and the MIT-licensed X.org/Mesa
  drivers; no ATI or Apple binary is part of this repository.

## RetroBoot 2.0.2 cursor correction

`retroboot-radeon-cursor.patch` ports the cursor-only hunks of RetroBoot
`emulator/patches/retroboot-macosx-agp.patch` at
`88d074a55b00af7507e9412734ee83fd988876b3`. It retains the driver's first
visible row, clips horizontal pixels within both monochrome planes and
invalidates changes to clipping/mode or cursor pixels. Color cursor modes
retain the same bounded alpha composition as upstream. It changes only
`hw/display/ati.c` and `hw/display/ati_int.h`; AGP and OS X platform changes
are excluded. The existing CGL, WGL and EGL renderer backends remain intact.
The QEMU modifications retain GPL-2.0-or-later.

`tests/test_radeon_cursor.py` adapts RetroBoot's actual-device pixel test to
loopback TCP for all three desktop hosts. It programs synthetic cursor/VRAM
through qtest and independently compares 144 edge/plane/depth cases, visible
cursor erasure, color transparency/alpha and right-edge wrapping. It requires
neither a guest OS nor a private ROM. It fails on the old qualified engine's
first clipped-left case. Full provenance is in
`docs/retroboot-2.0.2-cursor-import.json`.

## Host GL on macOS

RetroBoot's Linux back end loads `libEGL.so.1`/`libGLESv2.so.2` and needs
`EGL_MESA_platform_surfaceless`. On macOS, `ati_gl.c` instead loads
`/System/Library/Frameworks/OpenGL.framework/OpenGL`, chooses an accelerated
OpenGL 4.1 Core pixel format (any 4.1 Core renderer if no GPU renderer
exists; the info string then says "(software)"), creates a CGL context with
no drawable and makes it current on the `ati-gl` thread. Every renderer draw
targets a framebuffer object. All `ATI_GL_FUNCS` entry points are core in
both OpenGL ES 3.0 and OpenGL 4.1 and are resolved with `dlsym()`; only
`CGLTypes.h` is included, so no deprecated declaration is used and
`qemu-system-ppc` gains no link-time dependency (the build checks this).
Shaders get `#version 410 core` instead of `#version 300 es`; the fragment
output carries an explicit `layout(location = 0)`.

If no context can be created, QEMU logs `ati: no host GL (...); 3D drawing is
discarded`, `x-accel-stats` ends with `gl=off` and `x-gl-renderer` is empty:
the card keeps working as a 2D card (RetroBoot's behavior), but Mac OS's ATI
3D software then draws nothing visible, so the app should not offer the card
without host GL.

## Run-time switches and status

- `CLASSICMAC_ATI_3D=off` (or RetroBoot's `RETROBOOT_ATI_3D=off`) in QEMU's
  environment turns the 3D engine off.
- QOM `x-accel-stats` (string): `ops2d=… draws3d=… verts3d=… flips=… gl=on|off`.
- QOM `x-gl-renderer` (string): e.g. `CGL; GL 4.1 Metal - 91.7; Apple M5 Max`,
  empty when 3D is off.

## Classic Mac OpenGL idle handoff

`classicmac-radeon-idle.patch` initializes the Radeon WAIT_UNTIL mask with the
2D/3D idle-clean waits at card reset. The renderer is idle at this handoff.
The Mac driver polls this mask in `glFinish`; a zero mask leaves it retrying
for about 150 ms per finish, reducing the Quake III id intro to about 3 fps.
The mask remains writable and reads continue to return the programmed value.
Rage 128 behavior is unchanged.

On the same guest without restarting Quake or sound, changing only the mask
from zero to `0x30000` restores 30 uploads/s and clearing it restores the
slowdown. Fresh-launch, replay and game-input checks use
`input/tests/superdeluxe-quake3.py`; no game executable or preferences change.

`retroboot-ati-wait-until-idle.patch` (`x-wait-until-idle`, default on) makes
the read independent of what was last written: while the engine is idle, and
once the 3D output is in VRAM, `WAIT_UNTIL` reads back with both idle-clean
bits set. The driver's sync loop (`ARMQSSynchronize`) then stops at its first
poll even after the guest has programmed the mask without those bits. With the
switch off, reads return the programmed value and the reset value above still
applies. The bit meaning comes from the driver's code; no R100 document
describes the read.

## Fewer 3D readbacks

The 3D engine renders into host GL framebuffers and copies a target back to
VRAM when the guest might look at it. Five RetroBoot patches skip the copies
nothing looks at; each has an `ati-vga` switch that defaults on.

| Switch | What was slow | What it does now |
| --- | --- | --- |
| `x-wait-until-idle` | Syncs waited out the driver's retry limit when the mask lacked the idle bits | See above |
| `x-2d-sync-range` | Each 2D blit, texture uploads included, read back every render target | Reads back only the targets the blit touches |
| `x-track-retire` | A game's old buffer stayed tracked under its new back buffer and blocked the fast clear (Bugdom's menu) | A new target retires the ones it covers |
| `x-gl-present` | Games that show a frame by copying it read back the whole frame each time | Does the copy in GL and reads it back asynchronously |
| `x-lazy-readback` | Each idle status read brought back every render target | Waits until the CPU actually touches that memory |

`x-lazy-readback` overlays MMIO regions on `vga.vram` for the targets still
on the GPU; the first CPU access reads the target back and removes the trap.
The frame the display shows is still read back at each page flip and GL
present, in the device, so every display back end gets the same frames.

## Texel byte order

`classicmac-texture-swap.patch` makes the swap undone when reading a surface
depend on the size of its elements. VRAM holds what the big-endian CPU wrote,
and `SURFACE_CNTL` only shows the swap set for the desktop's aperture. On a
16-bit desktop (`0x400000`), a 32-bit ARGB texel took the 16-bit swap, which
reads it as (B, A, R, G): alpha landed in green, and any `GL_RGB8` or
`GL_RGBA8` texture came out green. On a 32-bit desktop (`0x800000`), 16-bit
texels took the 32-bit swap, which exchanges neighbouring texels. 8-bit formats
keep the aperture's swap, as no tested guest uses them.

## Texture cache eviction

`classicmac-texture-eviction.patch` eliminates the residency mismatch between
`ati_3d.c`'s 4,096-entry direct-mapped `texc[]` cache and `ati_glr.c`'s
1,024-entry LRU `texs[]` table. Previously, once more than 1,024 distinct
textures had been used in a boot, `glr_tex()` evicted older textures from GL
while `decode_texture()` still believed they were valid, skipping re-upload so
`glr_tex_bind()` missed and bound GL texture 0 (solid black) until reboot.

The device thread (`ati_3d.c`) now owns the 1,024-slot (`ATI_TEX_SLOTS`) LRU
table with exact descriptor matching (`mc`, `pitch`, `len`, `w`, `h`, `fmt`,
`swap`, `levels`) and monotonic residency keys, passing explicit `slot` indices
to `ati_glr_texture()` and `ATITexUnit` along the FIFO command stream so the GL
worker binds in O(1) and can never disagree with the device even under deep
async command queues. `ati_vga_reset()` and `ati_vga_exit()` clear the device
table and release GL texture objects (`CMD_TEX_RESET`). `tests/test_radeon_textures.py`
exercises these paths end-to-end through qtest.

## Texture alpha

`retroboot-ati-tex-alpha.patch` decodes two `PP_TXFORMAT` bits the card
ignored. ATI's RAVE driver draws cut-out textures such as Bugdom's clover and
flowers opaque, with Z writes, and sets `ALPHA_MASK_ENABLE` (bit 28) so that
texels whose alpha is 0 are not drawn; they used to come out as black squares.
With `ALPHA_IN_MAP` (bit 6) clear, as for x1r5g5b5 and x8r8g8b8, the texel's
alpha now reads 1 instead of the format's unused bits. Both are applied in the
fragment shader; with filtering, a texel counts as alpha 0 below half the
format's alpha step. What bit 28 does is inferred from the driver's draws and
Bugdom's picture; bit 6 follows X.org's R100 texture format table.
`ati-vga,x-tex-alpha=off` restores the old sampling.

# Third-Party Notices

Original ClassicMac source code and ClassicMac-authored patches are licensed under the MIT License (see `LICENSE`). ClassicMac also includes and dynamically links third-party open-source software, and modifies upstream components under their respective licenses as described below.
The macOS bundle keeps applicable license texts in
`Contents/Resources/Licenses`; the iPad bundle includes its UTM license and
third-party settings notices as application resources.

## RetroBoot machine support

ClassicMac 6.0.0 uses the compact Macintosh, Power Macintosh 7500, 68k CPU,
SCSI, display, audio and input code in [RetroBoot 7.5.1](https://github.com/amcchord/RetroBoot/tree/a25b6a2b/emulator).
See the retroboot directory and the matching QEMU source archives for the changes
under the QEMU licenses. PC guests use QEMU's SeaBIOS and VGA BIOS firmware.
The five additional Apple ROMs and the guest operating systems are separate
downloads. ClassicMac does not grant rights to that software.

## UTM

ClassicMac for iPad is built on the UTM SE application and its shared-framework
QEMU runtime. UTM is licensed under the Apache License 2.0. The iPad build pins
UTM commit `8e4de50817e76a83d6840212311627a78dd4f8b2`, applies the changes in
`ios/utm-classicmac.patch`, and includes UTM's complete `LICENSE` file in the
application bundle.

Upstream source: <https://github.com/utmapp/UTM/tree/8e4de50817e76a83d6840212311627a78dd4f8b2>

## QEMU

ClassicMac includes a modified build of QEMU 11.0.2 and QEMU firmware. The
QEMU emulator as a whole is licensed under the GNU General Public License,
version 2. Individual source and firmware files may carry compatible licenses,
as described by QEMU's `LICENSE` file and their source headers.

The exact corresponding source is reproducible from the ClassicMac 6.0.0
source at <https://github.com/amcchord/ClassicMac/tree/v6.0.0>. The repository's
`scripts/build-qemu.sh` retrieves the pinned upstream QEMU 11.0.2 source and
applies every ClassicMac modification stored in the repository.

For at least three years after this binary release, any third party may also
request the complete corresponding QEMU source code on a physical medium for
no more than the cost of physically performing that distribution. Submit a
request through <https://github.com/amcchord/ClassicMac/issues>.

Upstream QEMU source: <https://gitlab.com/qemu-project/qemu/-/tree/v11.0.2>

## Bundled libraries

The self-contained QEMU helper applications also bundle these dynamically
linked libraries on macOS (as applicable to the configured build):

- pixman — MIT
- libpng — libpng-2.0
- GLib (`libglib`, `libgobject`, `libgmodule`, `libgio`, `libgthread`) — LGPL-2.1-or-later
- Zstandard — BSD-3-Clause or GPL-2.0-only, plus BSD-2-Clause and MIT portions
- libslirp — BSD-3-Clause
- libusb — LGPL-2.1-or-later (when USB passthrough is enabled)
- GNU libintl/gettext runtime — LGPL-2.1-or-later and GPL-3.0-or-later portions
- PCRE2 — BSD-3-Clause
- Device Tree Compiler (`dtc` / `libfdt`, when dynamically linked) — GPL-2.0-or-later OR BSD-2-Clause

Their license texts are copied from the exact Homebrew installations used to
produce the release (and recorded in each helper's `release-libraries.json`).
Source code is available from each project's upstream site and through
Homebrew's corresponding formula source archives.

## classicvirtio

Guest Virtio drivers for shared folders (`shared/declrom`, `shared/ndrvloader`)
and Quadra removable floppy disks build from `elliotnunn/classicvirtio`
(`fc401b4c731027cb4068f3415def7fe79f6659da`, MIT) with ClassicMac and RetroBoot
patches under `classicvirtio/`.

## noVNC

ClassicMac includes the noVNC 1.7.0 browser VNC client, modified to support
QEMU's pointer-type-change extension and ClassicMac's optional secondary-click
and scrolling helpers. noVNC is licensed under the Mozilla Public License 2.0;
its JavaScript source and license text are included in the application bundle.

Upstream source: <https://github.com/novnc/noVNC/tree/v1.7.0>

noVNC includes an ES-module adaptation of pako 1.0.3 under the MIT License.
The pako license text is included with the browser source and in the
application's Licenses directory.

Upstream source: <https://github.com/nodeca/pako/tree/1.0.3>

## Copland engine: DingusPPC and SDL2

Copland uses a separate, modified DingusPPC helper, licensed under GPL-3.0-or-later.
It pins Michael Steil's `copland-boot` fork at
`8dcac6fb160adfd8860c2252fba321d412b2c8a6`, including eleven Copland hardware fixes.
The RTC patch and debugger protocol derive from his `wasm-port` work. ClassicMac's
patches, silent audio backend, build instructions and protocol tests are in
`copland/` and `scripts/build-copland.sh`. This is an independent integration and
is not an upstream DingusPPC release.

Source: <https://github.com/mist64/dingusppc/tree/8dcac6fb160adfd8860c2252fba321d412b2c8a6>
Research and working reference: <https://www.pagetable.com/300>

The helper statically links SDL2 2.32.10 (zlib license) and Capstone (BSD license,
with LLVM-derived portions under the included LLVM license), and uses CLI11
(BSD-3-Clause) for command-line parsing. Cubeb's ISC license is also included
for the pinned build dependencies. Full notices are bundled under
`Contents/Resources/Licenses`. The corresponding DingusPPC, SDL2 and pinned
submodule sources are supplied in the Copland source archive beside the release;
ClassicMac's own source and build patches are in the release's tagged repository.
Apple's guest software and ROM are separate from these open-source components.

## The Iconfactory

The bundled classic Macintosh machine icons are copyright The Iconfactory,
Inc. and are included under separate permission confirmed by Austin McChord
on October 18, 2026. The G4 Side List View is from G4 v2; the 800/8000 series
and 7200+series/G3 Desktop icons are from the Apple Desktop Collection.
The original, unmodified icns resources, collection licenses and readmes
are in `Resources/Iconfactory`. This permission does not relicense the
artwork or grant downstream redistribution rights.

Artist and collections: <https://freeware.iconfactory.com>

## Platinum appearance

PlatinumKit includes MIT-licensed fonts, icons and control tables shared
with RetroBoot. Their notices are in `platinum/fonts/LICENSE-fonts.txt`
and `platinum/icons/LICENSE-icons.txt`. The three fonts' Mac Roman strikes
are bitmap recreations measured from unsmoothed Mac OS 9.2.1 QuickDraw output;
the original Apple font programs are not included. Reference hashes and the
measurement method are in `platinum/reference/README.md`. Iconfactory artwork has its own
terms as described above.

## Windows and Linux desktop distributions

ClassicMac 4.6 and later use the native C++/Qt frontend described below.
ClassicMac 4.1–4.5 used Electron (MIT), Chromium and Node.js; their notices
and third-party inventories accompany those older releases. QEMU
corresponding-source archives accompany each platform's release. The Windows runtime stages its MSYS2 dependency license notices;
the Linux runtime includes distribution copyright notices for its copied
shared libraries. Linux glibc, graphics/audio drivers and EGL/GLES libraries
are supplied by the host distribution. Linux builds target Ubuntu 24.04's
glibc baseline; the Linux ATI backend uses EGL and OpenGL ES 3.

Upstream Electron: <https://github.com/electron/electron>
Upstream Node.js: <https://github.com/nodejs/node>
Distribution library sources are available from the matching Ubuntu/MSYS2
source-package repositories, identified by the bundled notices. Contact the
ClassicMac maintainer for the corresponding library sources under the terms
of those licenses. The application contains no additional guest OS disk.

## RetroBoot Power Mac sound timing

The original Screamer timing patches and their device-level test are from
RetroBoot commit `1860881266449ca2575061e0bd4055c1265cf217`.
The patches are GPL-2.0-or-later, matching the modified QEMU integration.
Original source notices are retained; provenance and hashes are in
`screamer/README.md`. Corresponding prepared engine sources accompany releases.

The November engine import, including the additional strict pre-roll patch,
is from RetroBoot `432a43d4ba8502a7afeaa5dd25ecf959c23aed1c` (2.0.1).
`docs/retroboot-2.0.1-import.json` records all CPU, VGA, Quadra, ATI and sound
patch hashes and video-driver adaptations. Upstream QEMU/driver copyright
and GPL notices are retained in the patches and sources.

The Radeon cursor correction is ported from RetroBoot
`88d074a55b00af7507e9412734ee83fd988876b3` (2.0.2), retaining only the cursor
composition/state hunks of its macOS X AGP patch. QEMU changes remain
GPL-2.0-or-later. The synthetic cursor test is adapted from that revision's
`research/gfx/tests/qtest_radeon_cursor.py`; provenance, hashes and scope are
in `docs/retroboot-2.0.2-cursor-import.json` and `ati/README.md`.

### RetroBoot 3.0.0 parity import

Additional engine, guest-driver, and catalog parity changes are ported from
RetroBoot `37664e17` (`v3.0.0`, <https://github.com/amcchord/RetroBoot/tree/v3.0.0>):
Power Mac IDE PIO status drain (`macio-ide.pio-status-drain`) and ATAPI zero-byte
abort IRQ (`startup/`), OHCI idle-frame batching and HID idle handling (`usb/`),
Quadra QFB snapshot-mode consistency and slow-host Timer 2 hold (`qfb/`), and
classicvirtio shared-folder date and directory-cache patches (`classicvirtio/`),
plus GNU sparse 1.0 tar archive reading (`app/Sources/CMachineArchive/sparse_tar.c`)
for the shared public RetroBoot download catalog. QEMU modifications remain
GPL-2.0-or-later, and provenance and test verification are recorded in
`docs/retroboot-3.0.0-parity.md`.

### RetroBoot 3.0.1–3.4.0 & printing parity imports

Further reliability and usability fixes are ported from RetroBoot through `v3.4.0`
(<https://github.com/amcchord/RetroBoot/tree/v3.4.0>): IDE software-reset
no-IRQ handling (`startup/retroboot-ide-srst-no-irq.patch`), USB HID
`wheel-per-report` scroll pacing (`usb/retroboot-hid-wheel-per-report.patch`),
`classicvirtio` shared-folder fixes (`retroboot-local-time.patch`,
`retroboot-folder-finfo.patch`, `retroboot-folder-move.patch`, and
`retroboot-names.patch`), virtual LPD/IPP/JetDirect printing and Mac OS 9
Desktop Printer provisioning, together with OS X NVRAM/RTC, Apple-menu
shutdown, native DPI-normalized relative pointer math, `recommendedSettings`,
and `TransferMeter` parity. QEMU modifications remain GPL-2.0-or-later.

## Original Mac OS icons

The CD, floppy, folder, clipboard, display, alert and other system artwork
identified in `platinum/macos-icons/manifest.json` is copyright Apple Computer,
Inc. Original Mac OS 9 resource members are preserved, including native
32-bit colour and 8-bit alpha masks where available. These assets are separate
from the MIT-licensed Platinum drawings and Iconfactory artwork. Provenance
and attribution accompany every desktop package in its Licenses directory.

## Native Windows/Linux frontend (4.6 and later)

Qt 6 Core, Gui, Widgets, Network and Concurrent and their platform plugins are
unmodified, dynamically linked libraries under LGPL-3.0 (or applicable Qt
module licenses). Notices are bundled in Licenses. Corresponding upstream
source: https://download.qt.io/official_releases/qt/ . The package manifest
identifies every bundled binary. Extract the portable package as documented
in native/README.md to inspect or replace compatible Qt libraries and relink.
The ClassicMac C++ frontend source and CMake build are in this repository.

OpenSSL is dynamically linked under Apache-2.0; upstream source and license:
https://www.openssl.org/source/ and https://www.openssl.org/source/license.html .
Its legacy DES operation is used only for the loopback RFB password challenge;
HTTPS uses the platform Qt TLS backend with normal certificate verification.

zlib is dynamically linked under the zlib License (<https://zlib.net/zlib_license.html>).

libwebp (`libwebp-7.dll` / `libsharpyuv-0.dll` on Windows; `libwebp.so.7` /
`libsharpyuv.so.0` on Linux) is dynamically loaded at runtime by the Retro Web
Proxy to transcode WebP images to JPEG/PNG for classic Mac browsers. libwebp is
copyright Google Inc. and licensed under the BSD-3-Clause License; upstream
source and license: <https://chromium.googlesource.com/webm/libwebp> and
<https://chromium.googlesource.com/webm/libwebp/+/refs/heads/main/COPYING>.

On Windows, per-package MSYS2 dependency license notices (covering Qt 6,
OpenSSL, zlib, libwebp, GCC runtime / winpthreads, GLib, pixman, libpng, Zstandard,
libslirp, GNU libintl/gettext, PCRE2, ICU, HarfBuzz, FreeType, Graphite2,
Brotli, bzip2, libiconv, libjpeg-turbo, libffi, dtc, double-conversion, md4c,
libb2, libgcrypt/libgpg-error, GnuTLS/Nettle/GMP/libtasn1/p11-kit/libunistring/libidn2,
cURL/libssh2/libpsl/nghttp2/nghttp3/ngtcp2, and any other bundled DLLs) are
staged in `Licenses/MSYS2` and `runtime/Licenses/MSYS2-runtime`. On Linux,
distribution copyright notices for all bundled shared libraries are staged in
`Licenses/` and `runtime/Licenses/`.

The native desktop packages contain no Electron or Chromium runtime. The
optional browser display in the macOS edition retains its existing noVNC
and pako notices above.

### PowerPC Mac OS X engine

ClassicMac includes QEMU 10.0.13 for Power Mac G4 Mac OS X, under the same QEMU
licenses described above. The corresponding QEMU 10 engine source is included in
the platform QEMU source archives. The RetroBoot patch, Windows adapter,
OpenBIOS source pins/patches and VGA driver build provenance are in
`osx/` in the matching ClassicMac source. The OS X OpenBIOS firmware is
GPL-2.0-or-later, with upstream notices retained in its source.

### Power Mac G5 engine

ClassicMac includes an isolated build of QEMU 11.1.50 (`qemu-system-ppc64`) from
`cat7/qemu` (`G5-openbios` branch, commit `8aae3e171ea1873104bd81bc438fe0c623c15780`,
GPL-2.0-or-later) together with `g5/classicmac-display-g5.patch` and OpenBIOS from
`cat7/openbios` (`G5-openbios` branch, commit `de698b8e0edc03800dfe454dc369cc4d67a97866`,
GPL-2.0-or-later). Build recipes, provenance, and firmware checksums are in
`g5/README.md`, `scripts/build-g5-qemu.sh`, and `scripts/build-g5-openbios.sh`,
and the corresponding engine source accompanies releases.

### Windows VirtIO-9p and DirectSound stability patches

ClassicMac's QEMU 11.0.2 engine applies `virtio/cat7-9pfs-win32.patch`
(GPL-2.0-or-later), extracted from `cat7/qemu` (`G5-openbios` branch, commit
`8aae3e171ea1873104bd81bc438fe0c623c15780`), providing the Windows 9p local
filesystem backend (`hw/9pfs/9p-local-win32.c`, `9p-util-win32.c`,
`9p-win32-compat.h`), macOS FinderInfo/ResourceFork and MacRoman/SFM
compatibility layer (`9p-macos-compat.c`, `9p-macos-compat.h`, `9p-macroman.h`,
with extension-to-type/creator table derived from Basilisk II under GPL-2.0-or-later),
and Windows `virtfs` build wiring. DirectSound playback stability fixes
(`audio/classicmac-dsound-stability.patch` and
`audio/classicmac-dsound-stability-qemu10.patch`) modify QEMU's `audio/dsoundaudio.c`
within the same upstream GPL-2.0 QEMU integration.

### Ptolemy engine, OpenBIOS & display driver ports

ClassicMac 5.6.0 incorporates selected emulation engine, firmware, and guest
display-driver improvements ported from [`dadanobel/ptolemy`](https://github.com/dadanobel/ptolemy)
(GPL-2.0-or-later) into ClassicMac's QEMU, OpenBIOS, and `ppcvid/driver` trees:

- **QEMU engine fixes (GPL-2.0-or-later):** Mac OS 9 PowerPC `sc` idle-loop host
  CPU reduction (`kSIGPGetTemp`), Screamer (AWACS) DBDMA input silence completion
  and host-DAC drift trimming, Power Mac G5 ATI R350/RV100 fixes (`WAIT_UNTIL`
  `0x30000`, DXT1 transparent-black alpha handling, and Metal `MTL_PROGSLOTS`
  raised from `64` to `256`), transparent SLIRP outbound port-80 and `10.0.2.5:8080` web proxy
  redirection (`net/slirp.c`), and the zero-tail HMP host-DAC `classicmac-mute`
  command across the `qemu-system-ppc`, `qemu-system-ppc-osx`, and
  `qemu-system-ppc64` engines.
- **OpenBIOS compatibility fixes (GPL-2.0-or-later):** LBA48 disk addressing
  above 137 GB, SunGEM Ethernet `"built-in"` device-tree property (enabling
  Mac OS X Time Machine), `ofmem_common.c` freelist/wrap fixes, HFS/HFS+ file
  descriptor and volume leak fixes, and Power Mac G4 `altivec` / `data-streams`
  device-tree properties.
- **Mac OS 9 Standard VGA hardware cursor fix (GPL-2.0-or-later):**
  `VSLPrepareCursorForHardwareCursor` color-encoding contract updates in
  `ppcvid/driver/src/DriverQDCalls.c` (supplying the 256-entry `colorEncodings`,
  transparent-only `specialEncodings` via `kTransparentEncodedPixel` while
  declining XOR/invert cursors, and `colorMap`).

All host frontend features added in ClassicMac 5.6.0 inside `app/` (macOS
Swift/SwiftUI) and `native/` (Windows/Linux C++/Qt6)—including the loopback
Retro Web Proxy (`RetroWebProxy.swift` / `web_proxy.cpp`), area-coverage
sharp-bilinear scaling, smart ISO/HFS+/Mach-O probing, hot-plug USB Transfer
Disk management, rotating session logs and sanitized Diagnostics export,
in-app bundle duplication, offline disk expansion, and Platinum UX controls—are
original clean-room MIT implementations authored for ClassicMac.

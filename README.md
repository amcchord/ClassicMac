<p align="center">
  <img src="Resources/AppIcon.png" width="180" alt="ClassicMac icon">
</p>

<h1 align="center">ClassicMac</h1>

<p align="center">
  Emulates compact Macs, Quadra 800, PowerPC Macs, Apple Pippin and x86 PCs.<br>
  Runs System 1.1 through Mac OS X Tiger, Copland on macOS, and Windows 3.11, 95 and 98 SE.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%20%7C%20Windows%20%7C%20Linux-black" alt="Platform">
  <img src="https://img.shields.io/badge/guests-System%201.1%20–%20Mac%20OS%20X%20Tiger-blueviolet" alt="Guest OS range">
  <img src="https://img.shields.io/badge/QEMU-11.0.2%20%7C%2010.0.13%20%7C%2011.1.50%20G5-orange" alt="QEMU">
  <img src="https://img.shields.io/badge/UI-Apple%20Platinum-lightgrey" alt="Apple Platinum interface">
  <img src="https://img.shields.io/badge/3D-ATI%20Radeon%20(emulated)-c00" alt="Emulated ATI Radeon 3D">
</p>

---

<p align="center">
  <img src="docs/screenshots/platinum/running-ati.png" width="720" alt="ClassicMac 5.6.0 in the Apple Platinum appearance, with Mac OS 9.2.2 Mega Deluxe running on the emulated ATI Radeon">
</p>

<p align="center">
  <img src="docs/screenshots/quadra800-macos81.png" width="410" alt="Mac OS 8.1 on the emulated Quadra 800">
  <img src="docs/screenshots/powermacg4-macos92.png" width="410" alt="Mac OS 9.2.2 Mega Deluxe on the emulated Power Mac G4">
</p>

## Download ClassicMac 6.0.1

| System | Download | Requirements |
| --- | --- | --- |
| Windows | [Portable EXE](https://github.com/amcchord/ClassicMac/releases/download/v6.0.1/ClassicMac-6.0.1-windows-x64.exe) | Windows 11 x64; unsigned. |
| macOS | [DMG](https://github.com/amcchord/ClassicMac/releases/download/v6.0.1/ClassicMac-6.0.1.dmg) · [ZIP](https://github.com/amcchord/ClassicMac/releases/download/v6.0.1/ClassicMac-6.0.1.zip) | Apple Silicon, macOS 15+; signed and notarized. |
| Linux | [AppImage](https://github.com/amcchord/ClassicMac/releases/download/v6.0.1/ClassicMac-6.0.1-linux-x64.AppImage) | x64, glibc 2.39+ and a desktop. |

[Release notes, checksums and engine sources](https://github.com/amcchord/ClassicMac/releases/tag/v6.0.1).
Windows runs directly. Drag the Mac app to Applications. On Linux, mark the
AppImage executable; use `--appimage-extract-and-run` if FUSE is unavailable.

## Related project: RetroBoot

ClassicMac is a sister project to **[RetroBoot](https://github.com/amcchord/RetroBoot)** — the two are very similar and share much of the same custom QEMU classic Mac emulation stack, guest drivers, Apple Platinum UI, and ready-to-run Mac OS image library.

- **Choose ClassicMac** if you want to run classic Mac OS in a window on your everyday **Apple Silicon Mac, Windows 11 PC, or Linux desktop** (or **iPad** via the beta) alongside modern apps, keep portable `.classic` machine files, or try experimental **Copland** on macOS.
- **Choose RetroBoot** if you want to turn a **spare PC, Intel Mac, Raspberry Pi, or Planet Computers Gemini PDA** into a dedicated, boot-straight-to-Mac-OS appliance with a startup chime and no host desktop — ideal for kids, families, or a standalone retro machine with gamepad support, plug-and-play USB drives, and phone/browser management over your local network.

## User Manual & Complete Documentation

See the full **[ClassicMac 6.0 User Manual](docs/manual/README.md)** (13 chapters with architecture diagrams, configuration schemas, and screenshots):

- **Getting started & requirements:** [System Requirements](docs/manual/01-system-requirements.md) · [Architecture & How It Works](docs/manual/02-architecture-how-it-works.md) · [Installation & First Run](docs/manual/03-installation-and-first-run.md)
- **Operating systems & consoles:** [Mac OS Library & Editions](docs/manual/04-mac-os-library-and-editions.md) · [Creating Custom Macs & Manual OS Installs](docs/manual/05-installing-your-own-mac-os.md) · [Everyday Use & Input](docs/manual/06-everyday-use-and-input.md) · [Apple / Bandai Pippin Support](docs/manual/13-apple-bandai-pippin.md)
- **Devices & I/O:** [Display, 3D Graphics & Sound](docs/manual/07-display-3d-graphics-and-sound.md) · [Media Drawer, Tools CD & Shared Folders](docs/manual/08-media-tools-and-sharing.md) · [Networking & Virtual Printing](docs/manual/09-networking-and-virtual-printing.md)
- **Hosting & reference:** [Creating & Serving Custom Images](docs/manual/10-creating-and-serving-images.md) · [Checkpoints, Updates & Troubleshooting](docs/manual/11-checkpoints-updates-and-troubleshooting.md) · [Configuration, Bundles & CLI Reference](docs/manual/12-configuration-and-cli-reference.md)

## New in ClassicMac 6.0.1

- The Library uses the RetroBoot 7.5 catalog with 37 images. Mac OS 9.2.2 Mega Deluxe v9 includes 158 titles across eight Launcher tabs. All eight Windows editions are available, including Mega Deluxe for Windows 3.11 and Windows 98 SE.
- On macOS, search by title and revision, such as `Mega Deluxe v9`. The Library shows the catalog highlights for newer revisions when the bundled list of applications is out of date.
- Update ClassicMac, open **Library**, then download the edition as a new machine. Existing machines keep their disks and settings. Mega Deluxe v9 starts with the Tools disc ejected to prevent a stall while loading extensions.

## New in ClassicMac 6.0.0

- **Library** supports the 35 RetroBoot images available in the original catalog. Use the System 1–6, System 7, Mac OS 8 or Windows filters to find the new compact Macs, Power Macintosh 7500 and PCs. Future machine types no longer hide supported downloads (#80).
- **Firmware** for the compact Macs and Power Macintosh 7500 downloads separately from mcchord.net after confirmation. Only download firmware and software you have the right to use.
- **Emulation** includes RetroBoot’s 68k CPU, display, SCSI, audio, input and PowerPC timing fixes. Windows guests use standard VGA. The new Library profiles have fixed device configurations without guest networking, host folder sharing or extra drives.
- **Software** on macOS adds Macintosh Garden browsing, compatibility filters and downloads (#81).
- **Networking** supports labels on port forwarding rules (#78).
- **Windows and Linux** use the host folder name for shared disks. Fixed crashes when changing shares, adding or removing disks, deleting port forwards and opening the optical drive menu (#69, #70, #71, #73, #74, #75, #76). Added the missing Linux libfdt dependency (#68).

[Library images and requirements](docs/manual/04-mac-os-library-and-editions.md)

## New in ClassicMac 5.6.0

- **Built-In Retro Web Proxy (`HTTPS → HTTP`, macOS, Windows, Linux):** Browse today's HTTPS websites directly in classic Safari, Classilla, iCab, Internet Explorer, and Netscape across Quadra 800, Power Mac G4, Mac OS X, and Power Mac G5 via an optional loopback-only TLS 1.2/1.3 downgrade proxy (**Get Info → Network**). Patched SLIRP intercepts outbound HTTP (`:80`) transparently with zero guest proxy configuration (plus explicit `10.0.2.5:8080`), while transcoding WebP/AVIF images to JPEG/PNG, unwrapping `<noscript>` and lazy `data-src` images, rewriting Apple Software Update plists, and enforcing strict direct-IP / SSRF protections.
- **Engine, OpenBIOS, Audio & Display Improvements (ported from `dadanobel/ptolemy`):** Drops idle Mac OS 9 host CPU from ~100% to ~38% via PowerPC `sc` idle-loop throttling (`kSIGPGetTemp`), fixes Screamer audio DBDMA input silence completion and host-DAC drift trimming, adds instant zero-tail host-DAC live mute (`classicmac-mute on|off`), fixes Mac OS 9 Standard VGA hardware cursors (`VSLPrepareCursorForHardwareCursor` color-encoding contract in `ppcvid/driver`), improves Power Mac G5 ATI R350/RV100 (`WAIT_UNTIL` `0x30000`, DXT1 transparent-black alpha, Metal `MTL_PROGSLOTS` bumped `64 → 256`), and updates OpenBIOS with LBA48 (>137 GB), SunGEM `"built-in"` for Time Machine, `ofmem_common.c` freelist/wrap fixes, HFS/HFS+ fd/volume leak fixes, and G4 `altivec`/`data-streams` properties.
- **Sharp-Bilinear Scaling, Full-Screen & Platinum UX Polish (macOS, Windows, Linux):** Adds area-coverage sharp-bilinear scaling for non-integer **Fit Window** display (Metal shader on macOS, 2-pass fixed-point on Windows/Linux), macOS Full-Screen top-edge ownership with Option-key menu-bar reveal and inactive ghost-cursor hiding, one-key **Take Screenshot** (`⌃⌘S` / `Ctrl+Shift+S`), **Live Mute** (`⌥⌘M` / `Ctrl+Shift+M`), Option (macOS) / Shift (Windows/Linux) **Force Shut Down** and **Force Restart**, and a macOS **Dock menu** for quick VM switching.
- **Drag-and-Drop, Smart ISO Detection, Hot-Plug USB Transfer Disk & Diagnostics (macOS, Windows, Linux):** Drop discs onto the Home window to open **New Mac** pre-filled with HFS+/Mach-O auto-detection (automatically rejecting Intel-only OS X discs); drop files or images onto a running Guest window to insert optical discs, attach a hot-plug writable **USB Transfer Disk** (`usb-storage`), or copy files into your Shared Folder; clone stopped bundles with **Duplicate Mac** (`clonefile`/`FICLONE`) and grow disks offline with **Expand Disk…** (`qemu-img resize`); and capture rotating per-VM `qemu.log` files (`5 MiB` cap) with **Export Diagnostics…** / **Report a Problem…** privacy-sanitized `.zip` archives.

## Download ClassicMac 5.5.0 (previous)

| System | Download | Requirements |
| --- | --- | --- |
| Windows | [Portable EXE](https://github.com/amcchord/ClassicMac/releases/download/v5.5.0/ClassicMac-5.5.0-windows-x64.exe) | Windows 11 x64; unsigned. |
| macOS | [DMG](https://github.com/amcchord/ClassicMac/releases/download/v5.5.0/ClassicMac-5.5.0.dmg) · [ZIP](https://github.com/amcchord/ClassicMac/releases/download/v5.5.0/ClassicMac-5.5.0.zip) | Apple Silicon, macOS 15+; signed and notarized. |
| Linux | [AppImage](https://github.com/amcchord/ClassicMac/releases/download/v5.5.0/ClassicMac-5.5.0-linux-x64.AppImage) | x64, glibc 2.39+ and a desktop. |

## New in ClassicMac 5.5.0

- **Additional Hard Drives & Physical CD/DVD Drive Passthrough (`#60`, `#61`, macOS, Windows, Linux):** Attach up to **4** extra `.img`/`.dsk`/`.raw`/`.qcow2` hard drive images in **Get Info → Sharing & Storage** while shut down (also displayed in **Media…** and **About This Mac**), and select physical host CD/DVD drives directly in **Media…** (`/dev/rdisk*` on macOS, `\\.\D:` on Windows, `/dev/sr*` / `/dev/cdrom` on Linux).
- **Windows VirtIO-9p Shared Folders, DirectSound Stability & Get Info Parity (`#57`, `#58`, `#59`, `#62`, `#63`):** Brings **VirtIO-9p folder sharing** (`cat7-9pfs-win32.patch` with `macos_compat=on`) to Windows, fixes DirectSound buffer/underrun/timer-jitter glitches (`classicmac-dsound-stability.patch`, `50 ms` default latency + `timeBeginPeriod(1)`), refactors Windows/Linux **Get Info** into the tabbed Platinum layout matching macOS (including full SLIRP **Port Forwarding** UI), and fixes `PCombo` single-tap dropdown closing.
- **ATI Radeon 3D Alpha Accuracy, Deferred Readbacks & PowerPC Fast FPU (`#65`, `#66`, `#67`):** Fixes R100 `ALPHA_MASK_ENABLE` / `ALPHA_IN_MAP` cut-out textures (such as *Bugdom* clover/flowers), defers FBO-to-VRAM readbacks until flip/present or guest CPU access, and accelerates PowerPC floating-point / VMX FMA emulation.
- **Apple / Bandai Pippin FMV, Controller & Multi-Track CD-DA Fixes (`#51`, macOS, Windows, Linux):** Fixes Taos VBL (`0x1C`) and `mos6522` VIA T1/T2 IRQ latching (unblocking QuickTime/Cinepak FMVs and Sound Manager double-buffering), restricts AppleJack `LISTEN R3` to `0x01`/`0x46` (fixing *Super Marathon* controller fallback), and adds multi-track `.cue`/`.cdda` sidecar conversion with Red Book CD-DA SCSI command handling.
- **Localtime Clock for Classic Mac Guests (`#64`):** Passes `-rtc base=localtime` for Quadra 800, Power Mac G4, and Apple Pippin so classic Mac OS matches your computer's wall-clock timezone.

## Download ClassicMac 5.4.1 (previous)

| System | Download | Requirements |
| --- | --- | --- |
| Windows | [Portable EXE](https://github.com/amcchord/ClassicMac/releases/download/v5.4.1/ClassicMac-5.4.1-windows-x64.exe) | Windows 11 x64; unsigned. |
| macOS | [DMG](https://github.com/amcchord/ClassicMac/releases/download/v5.4.1/ClassicMac-5.4.1.dmg) · [ZIP](https://github.com/amcchord/ClassicMac/releases/download/v5.4.1/ClassicMac-5.4.1.zip) | Apple Silicon, macOS 15+; signed and notarized. |
| Linux | [AppImage](https://github.com/amcchord/ClassicMac/releases/download/v5.4.1/ClassicMac-5.4.1-linux-x64.AppImage) | x64, glibc 2.39+ and a desktop. |

## New in ClassicMac 5.4.1

- **ATI Radeon 3D texture cache coherency fix (`#55`, macOS, Windows, Linux):** Fixes textures turning permanently black (across `vid_restart` until reboot) after more than 1,024 textures are used in one boot on both Power Mac G4 OS 9 (`qemu-system-ppc`) and Power Mac G4 OS X (`qemu-system-ppc-osx`) by replacing the disconnected 4,096-entry device / 1,024-entry GL caches with a device-owned 1,024-slot LRU + FIFO lockstep protocol (`ati/classicmac-texture-eviction.patch` and `osx/classicmac-texture-eviction-qemu10.patch`).

## Download ClassicMac 5.4.0 (previous)

| System | Download | Requirements |
| --- | --- | --- |
| Windows | [Portable EXE](https://github.com/amcchord/ClassicMac/releases/download/v5.4.0/ClassicMac-5.4.0-windows-x64.exe) | Windows 11 x64; unsigned. |
| macOS | [DMG](https://github.com/amcchord/ClassicMac/releases/download/v5.4.0/ClassicMac-5.4.0.dmg) · [ZIP](https://github.com/amcchord/ClassicMac/releases/download/v5.4.0/ClassicMac-5.4.0.zip) | Apple Silicon, macOS 15+; signed and notarized. |
| Linux | [AppImage](https://github.com/amcchord/ClassicMac/releases/download/v5.4.0/ClassicMac-5.4.0-linux-x64.AppImage) | x64, glibc 2.39+ and a desktop. |

## New in ClassicMac 5.4.0

- **Bridged Networking, VMnet Helper & Advanced Network Modes (macOS, Windows, Linux, `#50`, `#54`):** Connect emulated Macs to your physical LAN via **Bridged Ethernet** (`vmnet` via `ClassicMacNetHelper` on macOS, TAP/bridge on Linux/Windows), **VMnet Shared / Host-Only**, or **Virtual LAN (`socket`)** UDP multicast / TCP links, customize the guest NIC model (`sungem`, `ne2k_pci`, `rtl8139`, `dp83932`) and MAC address, and configure **SLIRP TCP/UDP port forwarding** in **Get Info → Network**.
- **Live Optical Disc Eject & Hot-Swap Without Reboot (macOS, Windows, Linux, `#49`, `#53`):** Eject, swap, and insert `.iso` / CD / DVD images on the fly via the **Media Drawer** across Power Mac G3/G4, Power Mac G4 OS X, Power Mac G5, Quadra 800, and Apple / Bandai Pippin without rebooting the guest OS.
- **Apple / Bandai Pippin Input & IRQ Stability (`#51`, `#52`):** Fixes CUDA ADB command echoing, AppleJack `LISTEN R3` handler switching vs. address relocation, GrandCentral PIC interrupt latching, and CUDA idle IRQ ticks.

## Download ClassicMac 5.3.0 (previous)

| System | Download | Requirements |
| --- | --- | --- |
| Windows | [Portable EXE](https://github.com/amcchord/ClassicMac/releases/download/v5.3.0/ClassicMac-5.3.0-windows-x64.exe) | Windows 11 x64; unsigned. |
| macOS | [DMG](https://github.com/amcchord/ClassicMac/releases/download/v5.3.0/ClassicMac-5.3.0.dmg) · [ZIP](https://github.com/amcchord/ClassicMac/releases/download/v5.3.0/ClassicMac-5.3.0.zip) | Apple Silicon, macOS 15+; signed and notarized. |
| Linux | [AppImage](https://github.com/amcchord/ClassicMac/releases/download/v5.3.0/ClassicMac-5.3.0-linux-x64.AppImage) | x64, glibc 2.39+ and a desktop. |

## New in ClassicMac 5.3.0

- **Command-line game launching & Full Screen frontend support (macOS, Windows, Linux, `#48`):** Boot Apple / Bandai Pippin and PowerPC Mac games directly in Full Screen from **LaunchBox / Big Box**, **ES-DE**, **Playnite**, **Pegasus**, or scripts using `--launch --fullscreen` with `--pippin`, `--ppc`, `--machine <name|path|uuid>`, or a `.classic/config.json` path, plus session-only `--cd` (`.iso`, `.bin`/`.cue`, `.zip` with automatic conversion & caching), `--ram`, `--video-out`, `--scale`, `--list-machines`, and clean `Alt+F4` / `Cmd+Q` / `SIGINT` exit. See [Chapter 12: CLI & Frontend Reference](docs/manual/12-configuration-and-cli-reference.md#command-line-game-launching-and-frontend-reference) for LaunchBox examples.

## Download ClassicMac 5.2.5 (previous)

| System | Download | Requirements |
| --- | --- | --- |
| Windows | [Portable EXE](https://github.com/amcchord/ClassicMac/releases/download/v5.2.5/ClassicMac-5.2.5-windows-x64.exe) | Windows 11 x64; unsigned. |
| macOS | [DMG](https://github.com/amcchord/ClassicMac/releases/download/v5.2.5/ClassicMac-5.2.5.dmg) · [ZIP](https://github.com/amcchord/ClassicMac/releases/download/v5.2.5/ClassicMac-5.2.5.zip) | Apple Silicon, macOS 15+; signed and notarized. |
| Linux | [AppImage](https://github.com/amcchord/ClassicMac/releases/download/v5.2.5/ClassicMac-5.2.5-linux-x64.AppImage) | x64, glibc 2.39+ and a desktop. |

## New in ClassicMac 5.2.5

- **Power Mac G5 & Mac OS X cursor, resize & clean shutdown improvements:** Aligned `usb-tablet` edge-to-edge tracking (`axis-inset=75` / `macosx-compat=on`), visible AGP cursors across Radeon 9800 (with ARGB channel fix) and Radeon 7000, live window-following resize on Standard VGA (`qemu_vga.ndrv` EDID hotplug) and Radeon 9800, reliable Apple-menu Shut Down & Restart, **Graphics card** moved to **Get Info → General Information** plus inline G5 Library chooser, and click-once sticky Platinum dropdown menus.

## Download ClassicMac 5.2.1 (previous)

| System | Download | Requirements |
| --- | --- | --- |
| Windows | [Portable EXE](https://github.com/amcchord/ClassicMac/releases/download/v5.2.1/ClassicMac-5.2.1-windows-x64.exe) | Windows 11 x64; unsigned. |
| macOS | [DMG](https://github.com/amcchord/ClassicMac/releases/download/v5.2.1/ClassicMac-5.2.1.dmg) · [ZIP](https://github.com/amcchord/ClassicMac/releases/download/v5.2.1/ClassicMac-5.2.1.zip) | Apple Silicon, macOS 15+; signed and notarized. |
| Linux | [AppImage](https://github.com/amcchord/ClassicMac/releases/download/v5.2.1/ClassicMac-5.2.1-linux-x64.AppImage) | x64, glibc 2.39+ and a desktop. |

## Download ClassicMac 5.2.0 (previous)

| System | Download | Requirements |
| --- | --- | --- |
| Windows | [Portable EXE](https://github.com/amcchord/ClassicMac/releases/download/v5.2.0/ClassicMac-5.2.0-windows-x64.exe) | Windows 11 x64; unsigned. |
| macOS | [DMG](https://github.com/amcchord/ClassicMac/releases/download/v5.2.0/ClassicMac-5.2.0.dmg) · [ZIP](https://github.com/amcchord/ClassicMac/releases/download/v5.2.0/ClassicMac-5.2.0.zip) | Apple Silicon, macOS 15+; signed and notarized. |
| Linux | [AppImage](https://github.com/amcchord/ClassicMac/releases/download/v5.2.0/ClassicMac-5.2.0-linux-x64.AppImage) | x64, glibc 2.39+ and a desktop. |

## New in ClassicMac 5.2

- **Guided Apple / Bandai Pippin Setup Wizard & Archive.org Game Downloader (macOS, Windows, Linux):** Click **Apple Pippin…** directly in the **Mac OS Library** window (or **File → Set Up Apple Pippin…** on macOS) for a 5-step guided wizard with explicit firmware/game copyright notices, one-click Kinka 1.3 ROM download/verification, live searchable Archive.org Pippin disc browsing (`bandai-pippin-redump` and `non-redump_apple-bandai_pippin`), resumable HTTP `Range` ZIP download with streaming 2352-byte -> 2048-byte `.iso` conversion, and interactive keyboard/controller setup before launching.
- **Cross-OS AppleJack Controller & Keyboard Mapping on Windows & Linux:** Native Windows (`XInput`) and Linux (`/dev/input/js*`) gamepad support, customizable AppleJack keyboard bindings synced via `.classic` config schema, live **Controls…** window editing, and automatic `.bin`/`.cue` -> `.iso` conversion in **Media…** and **New Mac…**.

## Download ClassicMac 5.1.0 (previous)

| System | Download | Requirements |
| --- | --- | --- |
| Windows | [Portable EXE](https://github.com/amcchord/ClassicMac/releases/download/v5.1.0/ClassicMac-5.1.0-windows-x64.exe) | Windows 11 x64; unsigned. |
| macOS | [DMG](https://github.com/amcchord/ClassicMac/releases/download/v5.1.0/ClassicMac-5.1.0.dmg) · [ZIP](https://github.com/amcchord/ClassicMac/releases/download/v5.1.0/ClassicMac-5.1.0.zip) | Apple Silicon, macOS 15+; signed and notarized. |
| Linux | [AppImage](https://github.com/amcchord/ClassicMac/releases/download/v5.1.0/ClassicMac-5.1.0-linux-x64.AppImage) | x64, glibc 2.39+ and a desktop. |

## New in ClassicMac 5.1

- **Power Mac G5 (`PowerMac7,3`, PowerPC `970FX`) support across macOS, Windows, and Linux:** Runs Mac OS X `10.3.9 Panther` and `10.4.11 Tiger` on an isolated QEMU `11.1.50` (`qemu-system-ppc64`, `cat7/qemu` `G5-openbios`) engine and `cat7/openbios` firmware with `1–16` vCPUs, `512 MB–16 GB` RAM, K2 SATA/ATA-100 storage, K2 I2S TAS3004 audio, Core99 `16 KiB` flash NVRAM, optional user-ROM ATI Radeon 9800 3D / Radeon 7000 graphics, and PCI-X `virtio-9p-pci` (`macos_compat=on`) folder sharing.
- **Library Model Chooser, Settings & Custom Platinum Artwork:** Pick **Power Mac G4** or **Power Mac G5** when installing Mac OS X 10.3/10.4 Library editions (or switch models later in **Get Info → General Information**), configure CPU count and G5 ATI card/ROM/GL modes in **Get Info**, and view dedicated `16 × 16` / `32 × 32` Platinum Power Mac G5 icons across macOS and Qt.

## Download ClassicMac 5.0.1 (previous)

| System | Download | Requirements |
| --- | --- | --- |
| Windows | [Portable EXE](https://github.com/amcchord/ClassicMac/releases/download/v5.0.1/ClassicMac-5.0.1-windows-x64.exe) | Windows 11 x64; unsigned. |
| macOS | [DMG](https://github.com/amcchord/ClassicMac/releases/download/v5.0.1/ClassicMac-5.0.1.dmg) · [ZIP](https://github.com/amcchord/ClassicMac/releases/download/v5.0.1/ClassicMac-5.0.1.zip) | Apple Silicon, macOS 15+; signed and notarized. |
| Linux | [AppImage](https://github.com/amcchord/ClassicMac/releases/download/v5.0.1/ClassicMac-5.0.1-linux-x64.AppImage) | x64, glibc 2.39+ and a desktop. |

## New in ClassicMac 5.0.1

- **Automated Archive.org Pippin Boot ROM download with copyright notice:** Instead of bundling firmware or hunting for files manually, clicking **Download…** (or starting a Pippin console with no ROM configured) presents an explicit **Copyright & Software License Notice** dialog and, once acknowledged, downloads and SHA-256-verifies the 4 MB **Pippin Kinka 1.3** boot ROM directly from the Internet Archive across macOS, Windows, and Linux.

## Download ClassicMac 5.0.0 (previous)

| System | Download | Requirements |
| --- | --- | --- |
| Windows | [Portable EXE](https://github.com/amcchord/ClassicMac/releases/download/v5.0.0/ClassicMac-5.0.0-windows-x64.exe) | Windows 11 x64; unsigned. |
| macOS | [DMG](https://github.com/amcchord/ClassicMac/releases/download/v5.0.0/ClassicMac-5.0.0.dmg) · [ZIP](https://github.com/amcchord/ClassicMac/releases/download/v5.0.0/ClassicMac-5.0.0.zip) | Apple Silicon, macOS 15+; signed and notarized. |
| Linux | [AppImage](https://github.com/amcchord/ClassicMac/releases/download/v5.0.0/ClassicMac-5.0.0-linux-x64.AppImage) | x64, glibc 2.39+ and a desktop. |

## New in ClassicMac 5.0

- **Native Apple / Bandai Pippin emulation (`-M pippin`):** Boots Pippin OS and retail/homebrew Pippin discs directly inside QEMU (`PowerPC 603 @ 66 MHz`, Aspen + GrandCentral MacIO, Screamer audio, MESH SCSI with Apple CD-ROM quirks, persistent 128 KiB Save Flash + 8 KiB NVRAM + 256 B CUDA PRAM, automatic 2352-byte `.bin`/`.cue` to `.iso` conversion, and NTSC/PAL/VGA Taos video with dirty-scanline optimization).
- **AppleJack Key Mapping & Game Controller support (macOS):** Configure custom keyboard bindings and physical game controllers (Xbox, PlayStation, Switch Pro, MFi via Apple `GameController`) for all 13 AppleJack controller buttons and analog stick-to-trackball/D-pad modes in **Get Info → Controls** (even live while running).
- **Custom Platinum Pippin Artwork:** Adds dedicated 16 px and 32 px MIT-licensed Apple / Bandai Pippin @World & AppleJack icons across macOS and Windows/Linux.

## Download ClassicMac 4.10.1 (previous)

| System | Download | Requirements |
| --- | --- | --- |
| Windows | [Portable EXE](https://github.com/amcchord/ClassicMac/releases/download/v4.10.1/ClassicMac-4.10.1-windows-x64.exe) | Windows 11 x64; unsigned. |
| macOS | [DMG](https://github.com/amcchord/ClassicMac/releases/download/v4.10.1/ClassicMac-4.10.1.dmg) · [ZIP](https://github.com/amcchord/ClassicMac/releases/download/v4.10.1/ClassicMac-4.10.1.zip) | Apple Silicon, macOS 15+; signed and notarized. |
| Linux | [AppImage](https://github.com/amcchord/ClassicMac/releases/download/v4.10.1/ClassicMac-4.10.1-linux-x64.AppImage) | x64, glibc 2.39+ and a desktop. |

## New in ClassicMac 4.10.1

- **Full-screen performance & mouse responsiveness (macOS):** Moves guest frame presentation to double-buffered `IOSurface`s with partial dirty-rectangle updates, suspends the background window view while full screen is active, pauses occluded display links, coalesces non-blocking mouse input, and prevents App Nap throttling (#46).
- **Mac OS 9 startup & desktop freeze fixes:** Moves `virtio-9p-pci` to slot `0x14` (IRQ 27) when ATI 3D, networking/printing, and folder sharing run together, adds `cuda.idle-irq-ms=50` on non-ATI Power Mac G4 boots, defaults **Mac OS 9.2.1 (Full)** (`os921-full`) to ATI 3D acceleration, and adds a `bswap32` fast path for 32-bit `classicmac-display` frames (#46).

## Download ClassicMac 4.10.0 (previous)

## New in ClassicMac 4.10.0

- **Virtual printing to host printers or PDF.** Ported from RetroBoot (off by
  default): enable per Mac in **Get Info → Printing** (macOS) or **Get Info**
  (Windows/Linux) to print via LPD (`515`), IPP (`631`), or JetDirect (`9100`)
  to your computer's **System Default** printer, a chosen host printer, or
  **Save as PDF**. On macOS, Power Mac G4 hard-disk boots automatically
  provision a `ClassicMac Printer` Desktop Printer for Mac OS 9 when enabled.
- **Easier Mac deletion.** Delete any Mac directly from the **Delete…** button
  on Home (or **⌘⌫** on macOS) with a single confirmation showing its on-disk
  size and optional stop-and-trash for running Macs.

## Download ClassicMac 4.9.0 (previous)

## New in ClassicMac 4.9.0

- **In-app software updates.** Check for updates from the app and install
  verified releases in place across macOS (Developer ID + SHA-256), Windows
  portable EXE, and Linux AppImage.
- **Zero-cost Checkpoints.** Instant APFS/reflink machine snapshots with
  automatic Fresh Install and pre-restore/pre-recovery backups.
- **Mac OS X reliability & clean shutdown.** Apple-menu verified Shut Down &
  Restart for Jaguar/Panther/Tiger, flash NVRAM & RTC sync, Screamer OS X codec
  and PMU sleep flags, plus `recommendedSettings` RAM provisioning.
- **Classic shared folders, IDE & input fixes.** Ports RetroBoot's
  `classicvirtio` folder move/name/time/Finder-flag fixes, IDE `SRST` no-IRQ
  fix, USB HID `wheel-per-report=1` scroll pacing, DPI-normalized relative
  mouse tracking, macOS `thinArchive` support, 30 s catalog timeouts, and
  sliding-window transfer speed/ETA.

## Download ClassicMac 4.8.1 (previous)

## New in ClassicMac 4.8.1

- **Radeon 32-bit texture fix.** Fixes 32-bit `ati-vga` textures rendering green
  on 16-bit desktops across QEMU 11 (PR #41) and QEMU 10 OS X.
- **Mac OS 8.6 multi-Virtio storage & folder sharing.** Fixes simultaneous
  hard disk, ClassicMac Tools, CD, Shared Folder, and tablet startup on Mac OS
  8.6 without drive collisions, Finder hangs, or OpenBIOS dictionary overflow.
- **System 7.5.x disk size & Quadra floppy startup.** Switches Quadra `scsi-hd`
  to `IBM OEM DFMSS4F` with Apple mode-page fixes so 2 GB+ drives initialize cleanly,
  and adds explicit **Floppy** startup selection (`bootFromFloppy`) via Quadra
  PRAM `DefStartRec`.
- **MIT license.** Adds a root MIT `LICENSE` covering ClassicMac's original code
  and interop patches.

## New in ClassicMac 4.8.0

- **RetroBoot 3.0.0 parity and GNU sparse downloads.** Adds RetroBoot public
  library editions (`System 7.5.5`, `Mac OS 9.2.1`, `Mac OS X 10.4.11`),
  GNU sparse 1.0 extraction (`CMachineArchive`), and engine/driver updates
  (`macio-ide.pio-status-drain`, `pci-ohci.idle-frames`, QFB snapshot
  consistency, Screamer DMA/reset fixes, and `classicvirtio` folder dates and
  directory cache).
- **Library search and clearer edition metadata.** Search and filter editions,
  pick custom save destinations with upfront sparse storage validation, and see
  accurate category breakdowns across macOS, Windows, and Linux.
- **UI, display, and reliability polish.** Hardens browser display WebSocket
  authentication and private runtime sockets, adds Mac quit force-stop for OS X
  guests, tightens modal blocking and accessibility across Platinum UI, and
  improves audio fallback and Linux/Windows runtime isolation.

## New in ClassicMac 4.7.0

- **PowerPC Mac OS X Tiger.** Choose **Power Mac G4 — Mac OS X** in
  New Mac and attach your own PowerPC installation disc image.
- The OS X profile uses its own firmware, persistent startup memory,
  native USB input, sound and standard VGA display. Use the Apple menu
  inside OS X to shut down or restart.
- Classic Macs continue to use the separate QEMU 11 engine.

[OS X setup and engine provenance](osx/README.md).

## New in ClassicMac 4.6.4

- **Radeon cursor correction.** Imports RetroBoot 2.0.2's cursor fix so the
  pointer clips correctly at screen edges and updates without stale pixels.
- **Shared graphics checks.** Mac, Windows and Linux builds exercise actual
  Radeon cursor pixels, both monochrome planes, color modes and clipping.
- **Mac startup.** Separate tablet and network interrupts when ATI graphics
  and Tools are enabled, keeping all selected devices available.

See the [4.6.4 validation report](docs/4.6.4-validation.md).

## New in ClassicMac 4.6.3

- **Library browsing on Windows and Linux.** Search and filter current
  editions, inspect hardware and sizes, name a Mac, pause/resume downloads,
  and start it directly after installation.
- **Machine management.** Remove a list entry while keeping its files, or move
  the machine folder to Recycle Bin/Trash. Compact windows keep actions visible.
- **Power and recovery.** Reach shutdown, restart and confirmed Force Stop
  from Home, the guest window and its close action. Hung engines stop without
  waiting for their control connection.
- **Linux Power Mac startup.** Separate conflicting tablet/network interrupts
  when ATI graphics and Tools are enabled, preserving the selected devices.
- **Ubuntu desktop testing.** The actual AppImage is tested in Ubuntu 24.04
  with real Library downloads, guest input and repeated performance measurements.
  See the [Ubuntu report](docs/ubuntu-validation-2026-11-15.md).

## New in ClassicMac 4.6.2

- **Updated RetroBoot engine.** Imports RetroBoot 2.0.1 CPU, display and timing
  fixes, including relative Power Mac VBL and Quadra reset behavior.
- **Measured classic controls and fonts.** Native Mac captures now verify 672
  Mac Roman glyphs/advances, popup menus, focus rings, dialogs and scrollbars.
- **Windows ATI startup fix.** Separates conflicting tablet/network interrupts
  when the Tools CD is enabled. Default configurations pass the actual five-DPI
  Windows startup, input, restart and shutdown flows.
- **Sharp oversized displays.** Scroll a large guest at whole-pixel zoom;
  choose Fit Window explicitly for fractional scaling. Guest full screen hides
  host controls, and narrow action bars wrap.
- **Whole-pixel interface zoom.** The Platinum interface snaps to 1×, 2× and
  larger whole zoom levels so title-bar stripes, text and bevels stay even at
  fractional Windows display scales.
- **ATI and Quadra change their actual resolution.** Resizing the window now
  changes the Mac desktop through its video driver, including repeated changes,
  full screen and Windows display scaling. Quadra requires Enhanced Video.
- **Safer Quadra mode switches.** A bounded gray-screen fill fixes memory
  corruption at awkward widths and color depths. Requests survive startup.
- **ATI keeps accelerated graphics.** A firmware display service programs real
  Radeon modes without installing files in the guest. Modes range from
  640 × 480 through 1920 × 1440, with widths aligned to eight pixels.

## New in ClassicMac 4.6.1

- **Windows display scaling.** Fractional scales and Per-Monitor V2 awareness
  keep the interface sized correctly. Windows and dialogs fit scaled desktops.
- **Live guest resizing.** Standard Power Macs change resolution with the
  window, including repeated changes and full screen. ATI and Quadra displays
  fit the window automatically while keeping their Mac OS video mode.
- **Sharp guest pixels.** Physical-pixel alignment avoids clipped rows at
  fractional DPI. The remembered scale menu offers sharp, 1×/2× and fit modes.
- **More reliable controls.** Mouse releases survive focus changes, capture
  guidance stays outside the guest image, and dialog actions remain accessible.

## New in ClassicMac 4.6

- **Native Windows and Linux apps.** Compiled C++ replaces Electron entirely,
  with direct guest display/input and the Mac app's measured Platinum pixels.
- **Single executable downloads.** A portable Windows EXE and a Linux AppImage
  include the native app, engines and runtime. No installation is required.
- **More classic base Macs.** The Library adds System 7.5.5, Mac OS 8.1 and
  Mac OS 8.6, including their prepared hardware and applications from PR #36.
- **Sparse virtual disks on Windows.** Empty disk space stays unallocated.
  Existing `.classic` machines and Library preferences remain compatible.

## New in ClassicMac 4.5

- **Single-file desktop downloads.** Run the portable Windows EXE directly.
  On Linux, mark the AppImage executable and run it. The optional DEB remains.
- **The Mac app’s Platinum pixels.** Shared measured control artwork and bitmap
  text replace the approximate CSS theme. The window has classic close, zoom,
  resize and WindowShade controls, with no host menu bar.
- **The same home layout.** Macs, preview, About This Mac and power controls
  follow the Mac app. New Mac, Open Mac, Library and About stay in the window.
- **Measured output.** Native framebuffer fixtures and actual app captures
  check control pixels at 1× and 2×, with zero differing pixels.

## New in ClassicMac 4.4

- **Apple's graphics drivers on emulated ATI hardware.** The clean Mac OS 9
  download now includes Apple's ATI Radeon software and starts on the emulated
  Radeon R100, like Deluxe and SuperDeluxe. RAVE and OpenGL games use the
  native Mac OS drivers.
- **A clean graphics stack.** Retired GXMetal components, catalog metadata and
  driver handoff are removed. New downloads use a freshly built image;
  existing machines keep their files and settings.

## New in ClassicMac 4.3

- **Guided first launch.** A four-step wizard covers software licenses,
  a pre-installed download or your own CD, preparation, and first startup.
- **Reliable first boot.** Windows and Linux can start without sound for the
  session when the host has no usable audio output.

## New in ClassicMac 4.2

- **Original Mac OS 9 icons.** Native Icon Services CD, floppy, folder,
  clipboard and other artwork replaces the drawn substitutes. Original
  16/32-pixel strikes and 8-bit alpha are preserved on every desktop.
- **A closer Platinum VM window.** Native Appearance Manager captures verify
  full active/inactive/WindowShade frames, held title boxes, resize corners
  and toolbar button edges at 1× and 2× with zero differing pixels. Compact
  controls keep narrow VM windows usable. [Fidelity scope](docs/platinum-fidelity-audit.md).

## New in ClassicMac 4.1.1

- **Quake III mouse controls.** Power Macs provide a USB mouse for
  InputSprocket games. Click the game screen to capture; Control–Option on
  macOS or Escape on Windows/Linux releases it. Finder keeps seamless input.
- **Smooth id intro playback.** Radeon startup initializes the synchronization
  state expected by the classic Mac OpenGL driver, avoiding repeated waits.
- **Reliable Power Mac audio.** DMA completion follows the sample clock and
  keeps the guest's sound-buffer interrupts separate.

## New in ClassicMac 4.1

- **Windows and Linux desktop editions.** Native x64 QEMU runtimes and a shared
  Platinum desktop front end, with `.classic` machine creation/import,
  settings, CD/floppy images, power controls and an authenticated local display.
- **The Library on every desktop.** Ready-to-run Mac OS 9 editions download
  with pause/resume, exact size/SHA-256 checks and bounded archive extraction.
- **Paste Text on every desktop.** Review plain text before typing it with the
  Mac US keyboard layout; unsupported characters are rejected before typing.
- **Linux folder sharing.** A selected host folder mounts through classicvirtio
  9p. Windows does not provide this QEMU backend; Copland remains Mac-only.
- **Reference-tested Platinum controls.** The Mac appearance corrects system
  font widths, raw grays, pressed/disabled controls, popup arrows and title-box
  artwork. [The audit](docs/platinum-fidelity-audit.md) documents the 32 control
  references and 95 system glyphs, and the remaining whole-app fidelity gaps.

| Download | Host | Install |
| --- | --- | --- |
| macOS DMG | Apple Silicon, macOS 15+ | Drag ClassicMac to Applications |
| Windows EXE | Windows 11, x64 | Run the single portable executable |
| Linux AppImage | Ubuntu 24.04+/Debian 13, x64 | Mark the single file executable, then run it |

The [latest release](https://github.com/amcchord/ClassicMac/releases/latest)
contains the applications, checksums and corresponding engine sources. The
macOS app is Developer ID signed and notarized. Windows binaries are unsigned.
See the [desktop build and platform support guide](desktop/README.md).

<p align="center">
  <img src="docs/screenshots/desktop/windows.png" width="410" alt="ClassicMac on Windows 11">
  <img src="docs/screenshots/desktop/linux.png" width="410" alt="ClassicMac on Linux">
</p>

## New in ClassicMac 4.0

- **Apple Platinum, top to bottom.** Every ClassicMac window is now drawn in
  the Mac OS 8/9 Platinum appearance it runs: pinstriped title bars with
  close, zoom and WindowShade boxes, a grow box, movable modal dialogs, the
  default-button ring that flashes when you press Return, beeping caution
  alerts, Platinum pop-up menus that open with the current item under the
  pointer, lavender lists and scroll bars, and the barber-pole progress bar.
  Control artwork uses one point per Mac pixel and is tested at 1× and
  2×. Some SwiftUI text and other states still need fidelity work. The look, fonts and icons are shared with RetroBoot through the
  new `PlatinumKit` module, which also builds for iPad.
- **Your Mac in a Platinum window.** Each running Mac's screen now appears
  in a ClassicMac Platinum window instead of QEMU's: sharp whole-number
  scaling, a close box that shuts Mac OS down safely, zoom and WindowShade,
  a Standard-card screen that follows the window's size, and a toolbar with
  Shut Down, Restart, Pause, Media, Paste Text and Full Screen. From
  power-on it shows the classic gray checkerboard with a startup Mac until
  Mac OS draws its own screen, so firmware black and OpenBIOS yellow never
  appear. QEMU hands its screen over through the new `-display classicmac`
  backend, ported from RetroBoot (see [`display/README.md`](display/README.md)).
- **The Mac OS Library.** **File → Mac OS Library…** (⇧⌘L) lists every
  ready-to-run Mac with what is inside it: Mac OS 9.2.2 SuperDeluxe (54
  games, ClarisWorks, Home Page), Deluxe (16 games, After Dark, music,
  benchmarks), a clean Mac OS 9.2.1 and Copland. Downloads resume, verify and
  show a classic copy-progress dialog.
- **3D through an emulated ATI Radeon, with no custom drivers.** Power Macs
  can use an emulated ATI Radeon (R100, PCI "Radeon Mac Edition") that Mac OS
  9's own ATI software drives, so QuickDraw 3D RAVE and OpenGL games render on
  your Mac's GPU. The Library's OS 9 Macs start on it.
- **Get Info** replaces Settings, with General Information, Display, Network, Sharing & Storage, and Printing panes (plus Controls on Pippin) across macOS, Windows, and Linux;
  **About This Mac** in the main window shows the GPU drawing a running Mac's
  3D.
- **Classic icons by The Iconfactory.** The Power Mac G4, Quadra 800 and
  Power Mac 7500 use Iconfactory artwork included with permission. No extra
  download is needed. **ClassicMac → Iconfactory Icons…** credits the artists
  and lets you add more collections from your own copies.

<p align="center">
  <img src="docs/screenshots/platinum/guest-window.png" width="720" alt="Mac OS 9.2.2 Mega Deluxe in ClassicMac 5.6.0's Platinum window with the toolbar along the bottom">
</p>

<p align="center">
  <img src="docs/screenshots/platinum/main-window.png" width="410" alt="ClassicMac 6.0.1 Home window with Apple Platinum chrome">
  <img src="docs/screenshots/manual/guest-osx-tiger.png" width="410" alt="Mac OS X 10.4.11 Tiger running inside ClassicMac 5.6.0">
</p>

<p align="center">
  <img src="docs/screenshots/pippin-super-marathon.png" width="410" alt="Super Marathon running on the emulated Apple / Bandai Pippin in ClassicMac 5.6.0">
  <img src="docs/screenshots/manual/pippin-get-info-controls.png" width="410" alt="Pippin Get Info Controls pane for keyboard and game controller mapping">
</p>

<p align="center">
  <img src="docs/screenshots/platinum/library.png" width="410" alt="The Mac OS Library">
  <img src="docs/screenshots/platinum/get-info-display.png" width="410" alt="Get Info, Display pane">
</p>

## Apple / Bandai Pippin

ClassicMac 5.0+ integrates native **Apple / Bandai Pippin** emulation (`-M pippin`, `PowerPC 603 @ 66 MHz`) directly into `qemu-system-ppc` across macOS, Windows, and Linux:

<p align="center">
  <img src="docs/screenshots/pippin-super-marathon.png" width="410" alt="Super Marathon running on the emulated Apple / Bandai Pippin in ClassicMac">
  <img src="docs/screenshots/manual/guest-pippin-navigator.png" width="410" alt="Pippin Navigator 1.1 running on the emulated Apple / Bandai Pippin in ClassicMac">
</p>

<p align="center">
  <img src="docs/screenshots/manual/guest-pippin-insert-cd.png" width="410" alt="Apple / Bandai Pippin Insert CD screen when no disc is attached">
  <img src="docs/screenshots/manual/pippin-get-info-controls.png" width="410" alt="Pippin Get Info Controls pane for AppleJack keyboard and game controller mapping">
</p>

- **Automated Kinka 1.3 boot ROM download:** Acknowledge the copyright notice in **Download Pippin Boot ROM** and ClassicMac downloads and SHA-256-verifies the 4 MB **Pippin Kinka 1.3** ROM directly from `archive.org` (or choose your own 4 MB ROM file).
- **Disc & Save Flash persistence:** Boots `.iso`, `.toast`, `.cdr`, `.img`, and raw 2352-byte `.bin`/`.cue` Pippin discs (auto-converted to `.iso`) on a `SONY CDU-8003A` MESH SCSI profile, with `128 KB` Save Flash (`flash.img`), `8 KB` NVRAM, `256 B` PRAM, and instant Checkpoints.
- **Taos video & AppleJack controls:** Choose **NTSC** (`640 × 480`), **PAL** (`640 × 512`), or **VGA** (`640 × 480`), and on macOS remap all 13 AppleJack buttons and thumbstick-to-trackball tracking live in **Get Info → Controls** for keyboard or Bluetooth/USB gamepads.

See **[Chapter 13: Apple / Bandai Pippin Support](docs/manual/13-apple-bandai-pippin.md)** for the full illustrated walkthrough and **[`pippin/README.md`](pippin/README.md)** for QEMU device details.

## Copland preview

ClassicMac 3.2 adds a downloadable **Copland D11E4** machine, Apple's unfinished
Mac OS 8 rewrite. Choose **File → Download a Mac**, select Copland, and start it.
A dedicated Power Mac 7500 engine boots the included disk with 32 MB RAM.

![Copland D11E4 running in ClassicMac](docs/screenshots/copland-d11e4.png)

This is experimental: some Finder actions trigger developer assertions or
crashes. Use **Continue Copland** in ClassicMac when it reports an assertion.
Sound, networking, shared folders, removable media and browser viewing are
unavailable. See [Copland setup, controls and source credits](copland/README.md).

## New in ClassicMac 3.0

- **Download a ready-to-run Mac OS 9.** Choose **File → New Machine** and
  the recommended **Download a Mac** option
  for a clean Mac OS 9.2.1 machine ready to start.
  Downloads support pause/resume, integrity checks, and a choice of name and
  save location. Each download creates its own independent machine.
- **A simpler machine home.** Start or return to your Mac from its preview;
  hardware, display, and sharing options live in a separate Settings window.
- **Paste Text into Mac.** Review and edit text before typing it into the
  guest, with progress and cancellation. Available from the app, native guest
  menu, and browser toolbar; requires the guest's US keyboard layout.
- **One media window.** Manage discs, Tools, recent images, and startup choice
  from the library or guest. Power Mac changes are saved for the next startup;
  Quadra floppy eject waits for the guest to finish its writes.

See the [3.0 validation report](docs/3.0-validation.md) for historical test results and known limits.

## iPad beta

ClassicMac now has an iPad-only beta for iPadOS 14 and newer. It can create and
run both Quadra 800 and Power Macintosh G4 machines entirely on-device, import
existing machine packages, and uses the same ClassicMac icon and focused
Classic Mac OS setup flow.

The iPad build uses UTM SE's App Store-compatible QEMU threaded-code
interpreter because iPadOS cannot launch the macOS app's bundled emulator
processes. That makes it slower than the Apple Silicon Mac build. This first
beta also uses upstream UTM display hardware, so the emulated ATI Radeon and custom `nubus-qfb` display device are unavailable. See
[`ios/README.md`](ios/README.md) for the pinned build and TestFlight workflow.

## 3D games: the emulated ATI Radeon

`Mac OS 9 game → ATI's own Mac OS 9 drivers → emulated Radeon R100 in QEMU → OpenGL on your Mac's GPU`

Choose **Get Info → Display → ATI Radeon (3D acceleration)** for a Power
Mac, or download a Deluxe Mac from the Library, which starts on it. The card
is QEMU's `ati-vga` with RetroBoot's R100 model: register file, display
modes and EDID, command processor, 2D engine and a 3D engine whose draws run
on a host OpenGL 4.1 thread (Apple's OpenGL over Metal). Mac OS 9's stock
*ATI Driver Update*, *ATI Radeon 3D Accelerator*, *ATI Resource Manager* and
*OpenGLRendererATI* do the rest; nothing is installed from ClassicMac. On an
Apple M5 Max the Quake III Arena demo runs at about 150 frames per second.

- Mac OS starts at 640 × 480 and switches to the size you chose (640 × 480
  up to 1920 × 1440, widths aligned to eight pixels) during startup through
  RetroBoot Display (in the Library's Macs) or ClassicMac Display (on the Tools
  disk), then follows host window resizes through the firmware PCI display
  service and ATI driver; colors are 256, Thousands or Millions.
- A Mac without ATI's software still starts on the card, at 640 × 480 with
  no 3D. Installer and CD starts always use the Standard card.
- The Standard card remains the default: any size, live window resizing and
  every color depth.

See the [engine report](docs/engine-4.0-ati.md) for the design, provenance,
argument sets and test evidence. Earlier graphics implementations remain
available in Git history and older releases.

## What it is

ClassicMac wraps custom QEMU builds (and DingusPPC for Copland on macOS) in a native Platinum app covering the classic Mac OS era, Apple / Bandai Pippin consoles, and PowerPC Mac OS X Tiger across six machine profiles:

| Machine | CPU / Engine | Runs | Highlights |
| --- | --- | --- | --- |
| **Macintosh Quadra 800** | Motorola 68040 (QEMU 11) | System 7.1 – Mac OS 8.1 | Enhanced paravirtualized framebuffer (`nubus-qfb`), writable removable floppy images, any resolution up to 3840×2160, all QuickDraw depths incl. Thousands |
| **Power Mac G4** | PowerPC `mac99` (QEMU 11) | Mac OS 8.5 – 9.2.2 | OpenBIOS firmware, screamer (AWACS) sound, live resizing `qemu_vga.ndrv`, emulated ATI Radeon 3D acceleration |
| **Power Mac G4 — Mac OS X** | PowerPC `mac99` (QEMU 10) | Mac OS X 10.2 – 10.4.11 Tiger | Dedicated OS X engine, persistent Core99 flash startup memory, native USB input, widescreen standard VGA |
| **Power Mac G5** | PowerPC `970fx` (`PowerMac7,3`, QEMU 11.1.50) | Mac OS X 10.3 – 10.4.11 Tiger | 64-bit SMP (`1–16` vCPUs), `512 MB–16 GB` RAM, K2 SATA/ATA-100 & I2S audio, optional Radeon 9800 3D / 7000 with user ROM, PCI-X `virtio-9p` |
| **Apple / Bandai Pippin** | PowerPC 603 (`-M pippin`, QEMU 11) | Pippin OS & retail/homebrew CDs | Taos `NTSC`/`PAL`/`VGA` video, Screamer audio, `128 KB` Save Flash + NVRAM/PRAM, AppleJack keyboard & gamepad mapping, Archive.org Kinka 1.3 ROM verification |
| **Power Mac 7500** *(macOS only, experimental)* | PowerPC 601 (DingusPPC) | Copland D11E4 | Dedicated experimental engine for Apple's unfinished Mac OS 8 rewrite |

Everything is bundled into a single self-contained download (`ClassicMac.app` on macOS, portable EXE on Windows, AppImage on Linux): the QEMU system emulators, firmware, guest video drivers, folder-sharing drivers (macOS, Linux, and Windows), and a guest-additions Tools CD. No Homebrew or separate dependencies to hunt down, and nothing required inside the guest.

You bring your own Mac OS installation media: every classic Mac OS version is available in the [WinWorld operating system library](https://winworldpc.com/library/operating-systems), and ClassicMac imports the disc image with a couple of clicks. Mac OS 8.5, 8.6, 9.2.1, and the [Mac OS 9.2.2 Universal Install CD](https://macintoshgarden.org/apps/mac-os-922-universal) all boot reliably on the Power Mac — see the note in Getting started.

## Built on the shoulders of giants

ClassicMac exists because of years of brilliant work by other engineers. The patches and drivers that make it possible deserve top billing:

- [QEMU](https://www.qemu.org/) and the m68k / q800 maintainers (incl. the `nubus-virtio-mmio` transport) — the emulation core underneath everything.
- [SolraBizna/qemu](https://github.com/SolraBizna/qemu) for the `nubus-qfb` paravirtualized framebuffer (ported here onto QEMU 11.0.2) that gives the Quadra arbitrary resolutions and rich color.
- [elliotnunn/classicvirtio](https://github.com/elliotnunn/classicvirtio) for the classic Mac OS virtio drivers used for folder sharing and Quadra floppy images (68k card firmware and the PowerPC ndrvloader), and for the ndrv link recipe used to build the Power Mac video driver.
- [QemuMacDrivers](https://github.com/qemu/QemuMacDrivers) (Benjamin Herrenschmidt, Mark Cave-Ayland) for the `qemu_vga.ndrv` Power Mac video driver that `ppcvid/driver` extends with live host-window resizing.
- [mcayland/qemu](https://github.com/mcayland/qemu/tree/screamer) for the screamer (AWACS) PPC audio device and screamer-aware OpenBIOS (ported here onto QEMU 11.0.2).
- [dadanobel/ptolemy](https://github.com/dadanobel/ptolemy) for the GPL-2.0-or-later PowerPC QEMU, OpenBIOS, Screamer audio, G5 ATI R350/RV100, and Mac OS 9 `qemu_vga.ndrv` hardware-cursor improvements ported in ClassicMac 5.6.0, as well as the inspiration behind ClassicMac's clean-room Retro Web Proxy and UX enhancements.
- [Retro68](https://github.com/autc04/Retro68) for the 68k and PPC classic Mac OS cross toolchain.
- [noVNC](https://github.com/novnc/noVNC) for the browser-native VNC client used by the private local display page.

## Features

- **Native window or optional browser viewing.** Each machine opens in its own native Platinum window by default, with resize, full-screen, input, and removable-media controls. On macOS, turn on **Show the Mac in a web browser** under **Get Info → Display** when a private loopback browser display is more convenient; Fit, Actual Size, Full Screen, modifier-key, and game-mouse controls stay close at hand there.
- **Enhanced video on the Quadra** (`-M q800,fb=none -device nubus-qfb`): arbitrary resolutions up to 3840x2160, every QuickDraw depth including Thousands (16-bit), gamma correction, and multiple monitors — far beyond what stock QEMU's macfb can do.
- **Zero guest setup on the Power Mac.** It boots through OpenBIOS firmware, and a custom `qemu_vga.ndrv` is handed to Mac OS over fw_cfg at boot, so live resizing and millions of colors work with nothing installed in the guest.
- **Host folder sharing on classic Macs (macOS, Linux, and Windows).** Pick a folder on a Quadra 800, classic Power Mac G4, or Power Mac G5 and it mounts on the emulated desktop as a read/write disk (classicvirtio + virtio-9p). Resource forks and type/creator codes round-trip via `.rdump`/`.idump` sidecars (or `macos_compat=on` on Windows/G5). (`powerMacOSX`, `pippin`, and `powerMac7500` do not provide 9p sharing.)
- **Writable floppy images on the Quadra.** Attach a raw `.img`, `.dsk`, `.ima`, or `.raw` image in Media settings before startup and it appears as a writable classic Mac disk.
- **Clean, working sound.** The Quadra's Apple Sound Chip is patched to feed silence when idle (no more idle buzz), and the Power Mac gets the screamer (AWACS) device with a screamer-aware OpenBIOS.
- **Self-contained `.classic` machine documents.** Each VM is a single Finder package holding its config, disk, and PRAM. Keep it anywhere, double-click to boot, move it between Macs.
- **Classic input helpers.** Secondary click opens contextual menus as Control+click, and the scroll wheel becomes arrow-key taps. Turn both off in machine settings for guests with real drivers (e.g. USB Overdrive).
- **A guest-additions Tools volume** (StuffIt Expander, Disk Copy, USB Overdrive, Transmit, Lido, patched HD SC Setup...) built from `guestcd/manifest.tsv`. On Power Macs it mounts automatically at startup as a read-only Virtio disk, using the same guest-driver path as folder sharing instead of unreliable OS 9 IDE hot-plug. Everything is pre-expanded and ready to run.
- **3D on the emulated ATI Radeon.** Mac OS 9's own ATI drivers drive an
  emulated Radeon R100 whose 3D engine renders through your Mac's GPU, so RAVE
  and OpenGL games such as Quake III, Nanosaur and Cro-Mag Rally run
  accelerated with nothing installed from ClassicMac.
- **An Apple Platinum interface.** Pixel-exact Mac OS 8/9 windows, controls,
  menus, dialogs and alerts, with original MIT fonts and icons shared with
  RetroBoot.
- **The Mac OS Library.** Ready-to-run Macs with games and classic software,
  described edition by edition, downloaded with resume and integrity checks.
- **Native machine control.** Pause / Resume, Restart, and Shut Down from the app, live screen previews in the library, a visible browser URL, and a "Match Display" button that chooses a screen-sized boot resolution.
- **Safe, faster shutdown cycles.** The app's Shut Down command presses the
  virtual Mac's Power key and confirms Mac OS's own dialog, allowing HFS/HFS+
  to unmount cleanly so the next boot does not pay the recovery penalty.
- **Signed, notarized, stapled DMG** for distribution — recipients get a clean Gatekeeper experience even offline.

## Getting started

1. Grab **ClassicMac.dmg** from the [latest release](https://github.com/amcchord/ClassicMac/releases/latest), drag ClassicMac to Applications, and launch it.
2. The first-run wizard starts with a reminder: this is 30-year-old software,
   and you are responsible for having the right licenses. Acknowledge it,
   then choose **Download a pre-installed Mac** or **Install my own copy of
   Mac OS**. Downloads need no OS installation; your own installer needs a
   model and CD image. The wizard uses recommended hardware settings.
3. Choose **Start Mac** or **Start Installer** on the ready screen. Its screen opens in a
   Platinum window with a toolbar for common commands; **Show Mac** brings it
   forward. Every key, Command combinations included, goes to the Mac while
   its screen has focus; Control-Command-F toggles full screen, and games
   that capture the mouse release it with Control-Option. To use your browser instead, turn on
   **Get Info → Display → Show the Mac in a web browser** before startup.
4. Use **Media…** to attach discs and **Get Info** (⌘I) for memory, display,
   graphics card and a shared folder, which appears in the guest as a
   writable disk.

You can add more Macs later through **File → Mac OS Library…** (⇧⌘L).
The current source reads the ClassicMac and [RetroBoot public image catalogs](https://mcchord.net/retroboot-downloads/#macs).
It imports standard and sparse archives for compact Macs, Quadra, PowerPC Macs and Windows PCs.
For a manual installation, choose **File → New Mac…** (⌘N): a Quadra 800
(System 7.1–8.1) or Power Mac G4 (Mac OS 8.5–9.2.2), memory, a virtual disk up
to 120 GB and your Mac OS CD image. The Mac starts from the CD; once Mac OS is
installed it starts from its hard disk by itself. To use the ATI Radeon card
on a Mac you installed yourself, install ATI's Mac OS 9 drivers from your
Mac OS 9.2 CD and ClassicMac Display from the Tools disk.

New Power Mac disks default to 32 GB. New disks use sparse storage: their
capacity is available to the classic Mac, while the file on your modern Mac
starts small and grows as data is written. The Library shows the download
size, virtual disk capacity, and free space needed separately. Existing
machines keep their current disk sizes.

> [!IMPORTANT]
> **Installing Mac OS 9?** Initialize the destination with Drive Setup from
> the CD first. In the Installer's final **Install Software** screen, open
> **Options…** and turn off **Update Apple Hard Disk Drivers**, then perform a
> regular installation. ClassicMac's QEMU build fixes the MacIO IDE/DBDMA
> completion race that made some 9.2.1 and 9.2.2 installers freeze around
> "About 4 minutes remaining," so a frozen partial System Folder is no longer
> expected or considered a successful install. During a Power Mac CD boot,
> ClassicMac leaves the Tools tray empty so the selected startup disc boots
> cleanly. Tools stays deferred for that installer boot; after installation,
> restart or shut down. ClassicMac detects the blessed System Folder and makes
> the hard disk the next startup device automatically, while leaving the disc
> inserted. The read-only **ClassicMac Tools** volume then mounts automatically.

New machines are created as `.classic` documents (default `~/Documents/ClassicMac/`). Double-click one in Finder to boot it.

Requirements:
- **macOS:** Apple Silicon Mac (M1 or later) running macOS 15 or newer.
- **Windows:** Windows 11 x64 (single portable EXE, unsigned).
- **Linux:** x64 desktop with glibc 2.39+ (Ubuntu 24.04+ / Debian 13+) on X11 or Wayland (single AppImage).

## Display & sound notes

- The resolution you pick is the *boot* resolution and the depth is the *deepest available* mode; classic Mac OS chooses the active depth at startup (a fresh system comes up in B&W until you pick Thousands/Millions once in Monitors — it's remembered per machine).
- Machines use ClassicMac's native Platinum guest window by default on every platform. On macOS, the optional **Show the Mac in a web browser** toggle is under **Get Info → Display** and takes effect on the next start.
- The browser's **Fit** mode prefers the largest whole-number scale that fits the tab and uses sharp nearest-neighbor edges when it must shrink the image. Choose **Actual Size** for one guest pixel per browser pixel, and use the page's **Fullscreen** button to enter or leave browser fullscreen.
- The browser toolbar provides sticky Command, Option, and Control modifiers plus a dedicated Escape button, which makes host-reserved key combinations practical. Games that ask for relative mouse movement reveal a **Capture game mouse** control; press Escape to leave pointer lock.
- Power Mac widths snap down to a multiple of 8 (a VGA hardware constraint).
- The Power Mac's packed low-bpp patch adds Black & White, 4 and 16 colors to the Monitors panel alongside 256/thousands/millions.
- Mac OS 9 wants **less than 1 GB of RAM** for stable sound, so the app's presets stop at 896 MB.
- On the Quadra, folder sharing arrives through the classicvirtio NuBus card firmware (new machines start from a pre-seeded PRAM so it boots reliably). On the Power Mac it arrives through `virtio-9p-pci` and the classicvirtio ndrvloader placed in guest RAM at boot; while booting from CD (e.g. an OS install) sharing is temporarily inactive.

## Building from source

```bash
# 1. Build the emulator (clones mainline QEMU 11.0.2, applies the ClassicMac
#    patch set and the ATI Radeon R100 last, compiles qemu-system-m68k +
#    qemu-system-ppc, and checks the host OpenGL path) and the Copland engine
./scripts/build-qemu.sh
./scripts/build-osx-qemu.sh
./scripts/build-g5-qemu.sh
./scripts/build-copland.sh

# 2. Build the guest-additions Tools CD (cached downloads, hfsutils/unar),
#    including ClassicMac Display for the ATI card
./scripts/build-guest-cd.sh

# 3. Build the app and bundle QEMU + firmware + dylibs into
#    dist/ClassicMac.app (code-signed). APP_VERSION, APP_BUILD_VERSION and
#    DIST_DIR override the version and output folder.
./scripts/bundle-qemu.sh

# 4. Notarize and package a distributable disk image (DIST_NAME and
#    DMG_VOLUME_NAME name the outputs)
./scripts/make-dmg.sh

# 5. Verify the exact signed/stapled artifact, including versions, Gatekeeper,
#    the bundled Tools CD and both Power Mac display cards
./scripts/verify-release.sh dist/ClassicMac.dmg 4.8.1 4.8.1
```

All scripts are idempotent and safe to re-run. Building needs the Xcode command line tools and [Homebrew](https://brew.sh).

The Platinum fonts and icons are generated from the MIT sources in
`platinum/` with `python3 platinum/tools/build_platinum_swift.py`; see
[`platinum/README.md`](platinum/README.md).

The guest-side binaries are committed, so a normal build needs no cross toolchain. If you change them, rebuild with:

```bash
# 68k qfb card firmware + driver (builds Retro68 into vendor/ on first run)
./scripts/build-qfb-rom.sh          # -> qfb/mac_qfb.rom

# PPC video driver (adds Retro68 PPC compilers + Universal Interfaces)
./scripts/build-ppcvid-ndrv.sh      # -> ppcvid/qemu_vga.ndrv

# Classicvirtio Quadra card firmware and Power Mac NDRV loader
./scripts/build-classicvirtio-floppy.sh  # -> shared/declrom + shared/ndrvloader

# Power Mac OpenBIOS firmware with the ATI Radeon node and the sound-objects
# fix (uses the OpenBIOS Linux builder container)
./scripts/build-openbios.sh               # -> screamer/openbios-ppc
```

## Repository layout

```
ClassicMac/
  VERSION                   # canonical release version shared by app, CMake and packagers
  AGENTS.md                 # contributor & AI agent workflow and doc-maintenance contract
  CLAUDE.md                 # concise agent project instructions
  app/                      # macOS SwiftUI app and PlatinumKit (SwiftPM package)
  native/                   # cross-platform C++17/Qt desktop app and Windows/Linux packagers
  desktop/                  # Windows/Linux QEMU build & runtime staging scripts and shared UI assets
  display/                  # -display classicmac: QEMU hands its screen to the app
  platinum/                 # MIT Platinum fonts, icons, Mac OS 9 icon provenance and generators
  ati/                      # emulated ATI Radeon R100: QEMU, macOS/Windows/Linux GL and OpenBIOS patches
  browser/                  # branded loopback-only noVNC display client (macOS optional browser mode)
  Resources/                # app icon, machine icon, Iconfactory artwork, Quadra ROM
  qfb/                      # nubus-qfb enhanced framebuffer device + 68k driver
    driver/                 #   68k card firmware + driver source (Retro68)
  ppcvid/                   # PPC live-resize: VGA host-resize + packed-depth patches
    driver/                 #   qemu_vga.ndrv source (QemuMacDrivers fork, Retro68)
  classicvirtio/            # removable floppy + Power Mac startup-driver + share cache patches
  powermac/                 # QEMU and OpenBIOS Mac OS 8/9 compatibility & boot fast-path patches
  virtio/                   # QEMU removable VirtIO block device patch
  screamer/                 # screamer (AWACS) PPC audio device + OpenBIOS + timing patches
  osx/                      # dedicated QEMU 10.0.13 engine, firmware and tests for PowerPC Mac OS X
  g5/                       # dedicated QEMU 11.1.50 (cat7/G5-openbios) engine, firmware and docs for Power Mac G5
  copland/                  # DingusPPC patches, silent audio backend and tests (macOS-only Copland)
  cpu/                      # PowerPC CPU/TCG fast-path patches (MMU contexts, FPU, branch cache)
  startup/                  # startup race fixes (Cuda shift interrupt, IDE SRST/PIO status drain, ATAPI)
  timers/                   # coherent VIA timers and Timer 2 calibration hold patches
  usb/                      # OHCI idle-frame batching and HID idle patches
  input/                    # relative game-mouse routing patch and resize/input tests
  monitor/                  # HMP/QMP media control bridge patch
  shared/                   # classicvirtio card firmware (declrom) + ndrvloader + PRAM seed
  cocoaui/                  # Cocoa display patches: menus, input helpers, media names
  audio/                    # CoreAudio backend patch
  ide/                      # PPC MacIO IDE/DBDMA timing fix + tracepoints
  guestcd/                  # Tools CD manifest + HFS copy tooling + ClassicMac Display guest extension
  ios/                      # iPad build patch, ExportOptions and TestFlight documentation
  docs/                     # architecture notes, User Manual (docs/manual/), screenshots and operations
  scripts/                  # build-qemu, bundle-qemu, build-guest-cd, make-dmg, notarize, verify-release...
```

> Mac OS installation media is **not** committed; download the version you want from the [WinWorld operating system library](https://winworldpc.com/library/operating-systems) (Mac OS 8.5, 8.6, 9.2.1, and the [9.2.2 Universal Install CD](https://macintoshgarden.org/apps/mac-os-922-universal) are supported) and import it through the app.

## How the interesting parts work

- **Optional browser display (macOS)** — when enabled for a machine, its run gets a loopback HTTP server and authenticated `/websockify` proxy bound only to `127.0.0.1`, bridged to QEMU's private Unix-domain VNC socket. The bundled noVNC client renders the framebuffer, sends keyboard and pointer input, scales it to the tab, reconnects across Power Mac restarts, and understands QEMU's relative-pointer extension for games. By default on macOS, Windows, and Linux, machines open directly in ClassicMac's Platinum guest window.
- **Quadra video** — `nubus-qfb`, a paravirtualized NuBus framebuffer (ported from [SolraBizna/qemu](https://github.com/SolraBizna/qemu) onto QEMU 11.0.2) with 68k card firmware and a driver built with Retro68.
- **Power Mac video** — QEMU's std VGA gains packed low-color and optimized framebuffer paths. The bundled `qemu_vga.ndrv` supplies the full classic Mac display-mode set without a guest installation.
- **ATI Radeon 3D** — `ati-vga,model=r100` (from RetroBoot) emulates the card Mac OS 9's ATI drivers expect, down to its command processor and 3D engine. 3D draws run on a separate thread through Apple's OpenGL 4.1 (loaded at run time, so QEMU never links OpenGL); finished frames return to the card's VRAM for display. OpenBIOS names the card `ATY,Rage6p` and programs its boot mode, and the emulated monitor's EDID offers exactly the screen size you chose.
- **Platinum interface** — `PlatinumKit` draws every control from measured Mac OS 8.1 pixel tables with a one-Mac-pixel-per-point painter, uses bitmap fonts compiled to pixel-square TrueType, and hosts SwiftUI content in borderless windows with their own pinstriped frames, WindowShade and modal dialog handling.
- **Restart and installer handoff** — classic Quadra and Power Mac models exit and relaunch cleanly at a reset boundary. This works around QEMU's broken in-place `mac99` reset and gives ClassicMac a safe point to recognize a newly blessed hard disk before the next boot.
- **Sound** — the ASC is patched to output silence when idle (`qfb/asc-silence.patch`); the Power Mac uses Mark Cave-Ayland's screamer device with a screamer-aware OpenBIOS build.
- **Power Mac storage** — MacIO IDE/DBDMA holds the final DMA descriptor for 1 ms before publishing completion. Real hardware cannot finish in the same scheduling window in which the driver starts an operation; without this small latency, cached host I/O can beat Mac OS 9's synchronous-wait setup and lose its wakeup, freezing Installer mid-copy. Focused MacIO/DBDMA tracepoints remain available for regression runs.
- **Mac OS 9 hard-disk startup** — hard-disk boots use a startup-only accounted instruction clock, zero-delay cached IDE completion, and PowerPC TCG fast paths so Mac OS 9's hardware and timebase polling does not sleep on the host. QEMU recognizes Finder's menu bar directly in guest VRAM—even headless and at arbitrary supported resolutions—then atomically returns the virtual clock and 25 MHz PowerPC timebase to real time before applications run. A 15-second app fallback covers unusual themes; installer-CD boots retain normal timing and the 1 ms IDE race safeguard. Six 512 MB cold boots of the 1920×1080 OS 9.2.2 test machine reached the automatic handoff in 9.92–10.22 seconds, including a reboot after verified clean shutdown, versus roughly 18.5 seconds on the former real-time-only path; exact results vary with host load and guest configuration.
- **Power Mac Mac OS 8 startup** — the machine uses a CUDA/G3 profile with an original-iMac OpenBIOS identity and classic Mac NVRAM/RTAS services. During CD startup, a read-only Virtio mirror lets the Mac OS 8.5/8.6 ROM read the selected disc before its IDE driver is active; the ordinary IDE CD stays present for Installer and Finder.
- **Quadra floppy storage** — a removable `virtio-blk-device` rides on the existing classicvirtio NuBus transport. A small extension to the 68k block driver adds writes, flushes, media-change events, and a host/guest eject handshake so Finder owns the unmount before QEMU removes the raw image.
- **Emulation speed** — all QEMU-backed machines run on QEMU's TCG JIT; an Apple Silicon Mac (and modern x64 Windows/Linux hosts) runs them comfortably faster than the original hardware.

## License

Original ClassicMac source code and ClassicMac-authored patches (including `powermac/openbios-classic-macos-8.patch` and the ClassicMac patches under `classicvirtio/`) are licensed under the [MIT License](LICENSE).

Patches and integrations targeting upstream GPL, LGPL, MPL, or Apache-licensed projects (such as QEMU, OpenBIOS, DingusPPC, UTM, noVNC, and `ppcvid/driver`) remain compatible with and subject to the respective upstream licenses when combined or distributed. Third-party components and separate artwork (such as `Resources/Iconfactory` and `platinum/macos-icons`) retain their own terms as documented in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

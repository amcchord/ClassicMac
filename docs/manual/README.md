# ClassicMac 5.6 User Manual

Welcome to the complete **ClassicMac User Manual** for **ClassicMac 5.6**. ClassicMac runs genuine 68k Macintosh (Quadra 800), PowerPC Macintosh (Power Mac G3 / G4 with optional ATI 3D OpenGL acceleration and Copland D11E4), Apple / Bandai Pippin consoles (`-M pippin`), and PowerPC Mac OS X on **Power Mac G4** (`10.2–10.4.11`) and **Power Mac G5** (`PowerMac7,3`, `970FX`, `10.3–10.4.11`) inside a classic Apple Platinum interface across **macOS**, **Windows**, **Linux**, and **iPadOS (beta)**.

<p align="center">
  <img src="../screenshots/manual/main-home-410.png" width="400" alt="ClassicMac 4.10.0 Platinum Home window showing installed classic Macs and screen preview">
  <img src="../screenshots/manual/guest-os9-mega-deluxe.png" width="400" alt="Mac OS 9.2.2 Mega Deluxe running inside ClassicMac 4.10.0">
</p>

## How ClassicMac Fits Together

```mermaid
flowchart LR
    U["User & Host OS (macOS / Windows / Linux / iPadOS)"] --> UI["Platinum Host UI (SwiftUI or Qt6)"]
    UI --> CFG["Bundle Manager (.classic config, PRAM/NVRAM, CoW Checkpoints)"]
    UI --> CAT["Mac OS Library (HTTPS Range Downloads & Sparse Extract)"]
    UI --> ENG["QEMU Orchestrator (m68k / ppc / ppc-osx / ppc64-g5 / copland)"]
    ENG --> DISP["Host Window (Sharp-Bilinear), OpenGL 3D, or Browser Display (noVNC)"]
    ENG --> MEDIA["Hot-Swap Media, USB Transfer Disk, Tools CD & Virtio 9p Shared Folder"]
    ENG --> NET["SLIRP Networking, Retro Web Proxy (HTTPS -> HTTP) & Virtual Print Server"]
```

## Start Here by Goal

| What you want to do | Go straight to |
| :--- | :--- |
| Check supported macOS/Windows/Linux hosts, RAM, GPU, and QEMU targets | [1. System Requirements & Supported Platforms](01-system-requirements.md) |
| Understand `.classic` bundles, boot clock handoff, Tiger NVRAM, and QEMU engines | [2. Architecture & How It Works](02-architecture-how-it-works.md) |
| Install ClassicMac, complete the first-run wizard, and tour the Home window | [3. Installation & First Run](03-installation-and-first-run.md) |
| Download ready-to-run System 7, Mac OS 8/9, Tiger, and Copland editions | [4. Mac OS Library & Downloadable Editions](04-mac-os-library-and-editions.md) |
| Build a blank VM, drop install ISOs, duplicate Macs, or expand disks | [5. Creating Custom Macs & Manual OS Installation](05-installing-your-own-mac-os.md) |
| Master keyboard shortcuts, full-screen, screenshots, live mute, and Paste Text | [6. Everyday Use, Controls & Input](06-everyday-use-and-input.md) |
| Enable ATI 3D OpenGL, sharp-bilinear Fit Window, Browser Display, and sound | [7. Display, 3D Graphics, Browser Display & Sound](07-display-3d-graphics-and-sound.md) |
| Hot-swap CDs/floppies, drag-and-drop, USB Transfer Disks, Tools, and Shared Folders | [8. Media Drawer, ClassicMac Tools CD & Shared Folders](08-media-tools-and-sharing.md) |
| Browse modern HTTPS sites via Retro Web Proxy, network VMs, and print to PDF/printers | [9. Networking & Virtual Printing](09-networking-and-virtual-printing.md) |
| Package sparse `.tar.gz` templates and host your own HTTPS catalog | [10. Creating, Packaging & Serving Custom Images](10-creating-and-serving-images.md) |
| Snapshot with Checkpoints, export Diagnostics, verify updates, and troubleshoot | [11. Checkpoints, Updates & Troubleshooting](11-checkpoints-updates-and-troubleshooting.md) |
| Look up every `config.json` key, bundle file, and `CLASSICMAC_*` variable | [12. Configuration, Bundles & Environment Reference](12-configuration-and-cli-reference.md) |
| Emulate Apple / Bandai Pippin consoles, Kinka ROMs, AppleJack pads & Save Flash | [13. Apple / Bandai Pippin Support](13-apple-bandai-pippin.md) |

## Complete Table of Contents

1. [System Requirements & Supported Platforms](01-system-requirements.md) — Host OS minimums, CPU/RAM/disk budgets, Quadra 800 vs. Power Mac G3/G4 hardware matrix, bundled firmware, and platform feature comparison.
2. [Architecture & How It Works](02-architecture-how-it-works.md) — Swift/Qt host architecture, four QEMU binaries, Unix socket workaround (`/tmp/ClassicMac-<uid>`), `.classic` bundle internals, Boot Clock Handoff, 16 KiB dual-bank Tiger NVRAM, Apple-menu visual shutdown detection, and APFS sparse/clone storage.
3. [Installation & First Run](03-installation-and-first-run.md) — Installing signed releases on macOS, Windows, and Linux; building from source; First-Run Welcome wizard; Platinum Home window, ScreenPreview, and WindowShade; per-OS storage paths.
4. [Mac OS Library & Downloadable Editions](04-mac-os-library-and-editions.md) — Dual HTTPS catalog browsing, HTTP `Range` resumable `.part` transfers, SHA-256 verification, APFS `F_PUNCHHOLE` sparse extraction, classic Mac OS / Mac OS X / Copland editions, **Apple Pippin…** wizard entry, and Iconfactory icon packs.
5. [Creating Custom Macs & Manual OS Installation](05-installing-your-own-mac-os.md) — Using the New Mac dialog, drop-to-create ISO/HFS+/Mach-O auto-detection (rejecting Intel-only OS X discs), importing `.img`/`.qcow2`/`.dsk` disks, in-app Duplicate Mac, offline grow-only **Expand Disk…**, full install walkthroughs, and safely archiving or deleting bundles.
6. [Everyday Use, Controls & Input](06-everyday-use-and-input.md) — Boot/Shut Down/Force Quit lifecycle, Option/Shift Force Shut Down & Force Restart, Full-Screen top-edge ownership, Take Screenshot, Live Mute, macOS Dock menu, ADB Tablet vs. legacy relative mouse, right-click & host Command/Alt swapping, and UTF-8-to-US-ADB `Paste Text`.
7. [Display, 3D Graphics, Browser Display & Sound](07-display-3d-graphics-and-sound.md) — Resolutions, color depth, area-coverage sharp-bilinear Fit Window scaling, Mac OS 9 Std-VGA hardware cursors, ATI Radeon R100 / 9800 / 7000 3D acceleration, Browser Display (`127.0.0.1` token-authenticated noVNC), and ASC / Screamer / K2 I2S audio with zero-tail live mute.
8. [Media Drawer, ClassicMac Tools CD & Shared Folders](08-media-tools-and-sharing.md) — Live QMP/HMP optical, physical CD/DVD drive, & floppy hot-swap, drag-and-drop onto running guest windows, hot-plug writable **USB Transfer Disk**, up to 4 additional hard drives (`extraDiskPaths`), every utility on `ClassicMac Tools.iso`, cross-platform QEMU Virtio 9p shared folders, and preserving Mac HFS resource forks.
9. [Networking & Virtual Printing](09-networking-and-virtual-printing.md) — QEMU SLIRP networking (`10.0.2.15`, gateway `.2`, DNS `.3`, virtual print host `.4`, explicit Retro Web Proxy `.5:8080`), built-in **Retro Web Proxy** (`HTTPS → HTTP` with transparent port-80 interception and WebP/AVIF transcoding), bridged/VMnet/socket modes, offline Mac OS 9 Desktop Printer provisioning, and LPD/IPP/JetDirect printing.
10. [Creating, Packaging & Serving Custom Images](10-creating-and-serving-images.md) — Preparing clean templates with `prepare-os9-template.py`, creating GNU sparse 1.0 PAX `.tar.gz` archives with `package-machine-template.py`, `catalog-v2.json` schema, and CDN/HTTP server requirements.
11. [Checkpoints, Updates & Troubleshooting](11-checkpoints-updates-and-troubleshooting.md) — Copy-on-write APFS `clonefile` / Linux `FICLONE` checkpoints, `Fresh install` & crash recovery backups, rotating per-VM `qemu.log` files, privacy-sanitized **Export Diagnostics…** / **Report a Problem…** `.zip` archives, signed self-updates, and symptom-by-symptom diagnostics.
12. [Configuration, Bundles & Environment Reference](12-configuration-and-cli-reference.md) — Exhaustive schema for `config.json`, `template.json`, `.session-state.json`, `library.json`, `CLASSICMAC_*` environment variables, snapshot tour automation, and helper scripts.
13. [Apple / Bandai Pippin Support](13-apple-bandai-pippin.md) — Guided 5-step Pippin Setup Wizard, automated Kinka 1.3 Archive.org ROM verification, live Archive.org game downloader & streaming `.zip`/`.bin`/`.cue` converter, NTSC/PAL/VGA Taos video, cross-OS AppleJack & gamepad mapping (macOS/Windows/Linux), Save Flash Checkpoints, and troubleshooting.

## Visual & Keyboard Conventions

- **Modifier notation:** `Command` (`⌘`) refers to the Apple Command key inside the guest Mac (mapped from Command on macOS hosts, and configurable between Alt/Windows via `swapAltCommand` on Windows/Linux).
- **Host paths:** User home folders are shown as `~` on macOS/Linux (typically `~/Documents/ClassicMac` and `~/Library/Application Support/ClassicMac`) and `%USERPROFILE%` on Windows.
- **Documentation maintenance:** Whenever code, configs, catalogs, or UI strings change, consult [Documentation Maintenance Guide](MAINTENANCE.md) and run `python3 docs/manual/scripts/check_docs.py`.

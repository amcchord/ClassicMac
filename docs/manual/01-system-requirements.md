# Chapter 1: System Requirements & Supported Platforms

ClassicMac 6.0.1 runs compact, Quadra and PowerPC Macs, Apple Pippin and x86 PCs in a desktop application with the Mac OS 8 and 9 Platinum interface.

<p align="center">
  <img src="../screenshots/manual/about-410.png" width="760" alt="About ClassicMac window showing QEMU 11.0.2, QEMU 10.0.13, emulated ATI Radeon, OpenBIOS, and classicvirtio credits">
</p>

---

## Host Platform Matrix

ClassicMac ships native applications for **macOS**, **Windows**, and **Linux**, plus a separate **iPadOS beta** built on UTM SE.

| Host Platform | Release Artifact | Minimum OS / Runtime | Frontend Stack | Signing & Packaging | Platform-Specific Capabilities & Limits |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **macOS** | `ClassicMac-6.0.1.dmg`, `ClassicMac-6.0.1.zip` | Apple Silicon (`M1` or later, `arm64`), **macOS 15+** | Native SwiftUI + `PlatinumKit` + AppKit | Developer ID signed, notarized, and stapled | Full feature set: `-display classicmac` with Metal sharp-bilinear Fit scaling, built-in Retro Web Proxy (`HTTPS → HTTP`), hot-plug USB Transfer Disk, smart ISO detection, drag-and-drop, in-app Duplicate & Expand Disk, CLI/frontend direct & fullscreen launch, Pippin Setup Wizard & Archive.org game downloader, key/gamepad mapping (`GameController`), optional loopback Browser Display (`noVNC`), `classicvirtio` folder sharing, up to 4 additional hard drives, physical CD/DVD drive passthrough, auto-provisioned OS 9 printing, APFS `F_PUNCHHOLE` & `clonefile` checkpoints, sanitized Diagnostics export, Power Mac G5 (`qemu-system-ppc64`), and experimental Copland D11E4 |
| **Windows** | `ClassicMac-6.0.1-windows-x64.exe` | **Windows 11 x64** (`_WIN32_WINNT=0x0A00`) | Compiled C++17 + Qt 6.4+ (`Widgets`, `Network`, `Concurrent`) | Unsigned single portable EXE (self-extracting via `$LOCALAPPDATA`) | Direct Qt RFB display with sharp-bilinear Fit scaling & Per-Monitor V2 DPI whole-pixel zoom, built-in Retro Web Proxy (`HTTPS → HTTP`), hot-plug USB Transfer Disk, smart ISO detection, drag-and-drop, Duplicate & Expand Disk, tabbed Platinum Get Info & Port Forwarding UI, CLI/LaunchBox direct & fullscreen launch, ATI Radeon 3D via WGL, DirectSound 50 ms low-jitter audio with live mute, Pippin (`-M pippin`) with Setup Wizard, Archive.org game downloader & `XInput` gamepad/keyboard mapping, Power Mac G5 (`qemu-system-ppc64`), `virtio-9p` folder sharing, up to 4 additional hard drives, physical CD/DVD drive passthrough (`\\.\D:`), NTFS sparse virtual disks, virtual printing (LPD/IPP/JetDirect -> WinSpool or PDF), and sanitized Diagnostics export. No Copland |
| **Linux** | `ClassicMac-6.0.1-linux-x64.AppImage` | **x86-64**, `glibc 2.39+` (Ubuntu 24.04+ / Debian 13+), X11 or Wayland | Compiled C++17 + Qt 6.4+ (`Widgets`, `Network`, `Concurrent`) | Portable AppImage (`--appimage-extract-and-run` without FUSE) | Direct Qt RFB display with sharp-bilinear Fit scaling, built-in Retro Web Proxy (`HTTPS → HTTP`), hot-plug USB Transfer Disk, smart ISO detection, drag-and-drop, Duplicate & Expand Disk, tabbed Platinum Get Info & Port Forwarding UI, CLI/frontend direct & fullscreen launch, ATI Radeon 3D via EGL/GLES (`libEGL.so.1` / `libGLESv2.so.2`), live mute, Pippin (`-M pippin`) with Setup Wizard, Archive.org game downloader & `/dev/input/js*` gamepad/keyboard mapping, Power Mac G5 (`qemu-system-ppc64`), `virtio-9p` folder sharing, up to 4 additional hard drives, physical CD/DVD drive passthrough (`/dev/sr*`), `FICLONE` / `--reflink` checkpoints, virtual printing (CUPS `lp` / PDF), and sanitized Diagnostics export. No Copland |
| **iPadOS (Beta)** | TestFlight / Xcode (`ios/README.md`) | **iPadOS 14+** (iPad-only; `PlatinumKit` targets iOS 18) | SwiftUI + UTM SE frameworks | Unsigned archive or TestFlight IPA via `upload-ipad-testflight.sh` | Runs `m68k` and `ppc` engines using QEMU's threaded-code interpreter (no JIT). Uses upstream UTM display hardware: no `nubus-qfb` or emulated ATI Radeon 3D |

<p align="center">
  <img src="../screenshots/desktop/windows.png" width="760" alt="ClassicMac running on Windows 11 in the native C++/Qt6 Platinum interface">
</p>

<p align="center">
  <img src="../screenshots/desktop/linux.png" width="760" alt="ClassicMac running on Linux desktop in the native C++/Qt6 Platinum interface">
</p>

---

## Host-to-Emulated-Machine Compatibility

Not every emulated machine family or feature is available on every host OS. The diagram below summarizes which emulated machines and subsystems each host platform supports.

```mermaid
flowchart LR
    subgraph Hosts["Host Platforms"]
        MAC["macOS 15+ (Apple Silicon arm64)"]
        LIN["Linux x86-64 (glibc 2.39+, X11 or Wayland)"]
        WIN["Windows 11 x64 (Portable EXE)"]
        IPAD["iPadOS 14+ Beta (UTM SE TCI)"]
    end

    subgraph Guests["Emulated Machine Families"]
        Q800["Quadra 800 (68040, System 7.1 - Mac OS 8.1)"]
        PMG4["Power Mac G4 (G3 / G4, Mac OS 8.5 - 9.2.2)"]
        OSX["Power Mac G4 - OS X (G4 7400, Mac OS X 10.2 - 10.4.11)"]
        PMG5["Power Mac G5 (970FX, Mac OS X 10.3 - 10.4.11)"]
        PIP["Apple / Bandai Pippin (PowerPC 603, Pippin OS)"]
        COP["Power Mac 7500 (PowerPC 601, Copland D11E4)"]
    end

    subgraph Extras["Host-Dependent Features"]
        ATI["ATI Radeon R100 / 9800 3D (OpenGL 4.1 / WGL / EGL)"]
        SH["Host Folder Sharing (virtio-9p)"]
        BR["Browser Display (127.0.0.1 noVNC)"]
    end

    MAC --> Q800
    MAC --> PMG4
    MAC --> OSX
    MAC --> PMG5
    MAC --> PIP
    MAC --> COP
    MAC --> ATI
    MAC --> SH
    MAC --> BR

    LIN --> Q800
    LIN --> PMG4
    LIN --> OSX
    LIN --> PMG5
    LIN --> PIP
    LIN --> ATI
    LIN --> SH

    WIN --> Q800
    WIN --> PMG4
    WIN --> OSX
    WIN --> PMG5
    WIN --> PIP
    WIN --> ATI
    WIN --> SH

    IPAD --> Q800
    IPAD --> PMG4
```

---

### Additional Library machines

All three desktop editions run the Macintosh 512K, Plus, SE and Classic, the Power Macintosh 7500 (604e), and x86 PCs (486, Pentium and Pentium II). Choose a prepared image from the [Library](04-mac-os-library-and-editions.md). The Apple machines in this group need separate ROM downloads. Copland uses a different 7500 engine available on macOS.

## CPU, RAM, Disk Space & GPU Requirements

### Host Resource Guidelines

All desktop builds run QEMU's TCG JIT (`-accel tcg,tb-size=512` on PowerPC), which translates 68k and PowerPC instructions at native host speeds comfortably faster than original hardware on Apple Silicon and modern x86-64 processors.

- **Host CPU**: Apple Silicon (`M1` or later) on macOS; modern 64-bit x86-64 CPU on Windows 11 and Linux.
- **Host RAM**: At least **4 GB** host RAM is recommended for running Classic Mac OS guests (which top out at 896–1000 MB), and **8 GB+** host RAM is recommended when running PowerPC Mac OS X Tiger with its 1024–2048 MB guest memory presets.
- **Host Disk Space**:
  - ClassicMac creates **sparse raw virtual disks** (`disk.img`) using `qemu-img create -f raw -o preallocation=off`, `F_PUNCHHOLE` on macOS APFS, `Model::makeSparse` on Windows NTFS, and sparse/reflink allocations on Linux.
  - A default **32 GB** Power Mac disk or **2 GB** Quadra disk only consumes host storage for blocks actually written by the guest OS (plus a 256 MB safety reserve checked during Library extraction).
  - Keep at least **2–6 GB free** for ready-to-run Library editions (especially Mac OS 9 Deluxe/SuperDeluxe or Mac OS X Tiger), and up to the configured capacity if you plan to fill large virtual drives or disable sparse storage on non-APFS volumes.
- **Host GPU & OpenGL (for ATI Radeon 3D)**:
  - **Standard graphics** (`-vga std`, `nubus-qfb`, `macfb`) require no host 3D acceleration.
  - **ATI Radeon R100 3D acceleration** renders guest RAVE and OpenGL calls on a host OpenGL thread:
    - **macOS**: Dynamically loads `/System/Library/Frameworks/OpenGL.framework/OpenGL` (OpenGL 4.1 Core over Apple Metal) via `dlopen()` at runtime.
    - **Linux**: Dynamically loads `libEGL.so.1` and `libGLESv2.so.2` (`EGL_MESA_platform_surfaceless`) from the host graphics stack.
    - **Windows**: Uses the host GPU driver's WGL OpenGL context.
  - If no host OpenGL context can be created (`gl=off` in `x-accel-stats`), the emulated Radeon continues working as a 2D card at 640×480–1920×1440, but 3D software draws nothing visible.

### Guest Machine Memory, Disk & Display Limits

Each machine family enforces specific hardware bounds in `VMConfig.swift` and `native/src/machine.cpp`:

| Machine Profile | Guest OS Range | CPU Options | RAM Presets (Default) | Virtual Disk Presets (Default) | Display Modes & Resolution Bounds |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Macintosh Quadra 800** (`quadra800`) | System 7.1 – Mac OS 8.1 | Motorola 68040 | `64`, **`128`**, `256`, `512`, `1000` MB (native clamp `16–1000` MB) | `1`, **`2`**, `4`, `8`, `16`, `32`, `64`, `120` GB | **Enhanced (`nubus-qfb`)**: `512×384` to `3840×2160` (`8`/`16`/`24`-bit). **Built-in (`macfb`)**: `640×480`, `800×600`, `1152×870` (256 colors at `1152×870`) |
| **Power Mac G4** (`powerMacG4`) | Mac OS 8.5 – 9.2.2 | PowerPC `7400` (G4, default) or `g3` (required for Mac OS 8.5–8.6) | `128`, `256`, **`512`**, `768`, `896` MB *(capped at `896` MB; Mac OS 9 sound/stability breaks at >= 1 GB)* | `2`, `4`, `8`, `16`, **`32`**, `64`, `120` GB | **Standard (`-vga std`)**: `512×384` to `3840×2160` (width multiple of `8`; `15`-bit Thousands or `32`-bit Millions, plus `1/2/4/8`-bpp). **ATI Radeon (`ati-vga`)**: `640×480` to `1920×1440` (width multiple of `8`, max pixel clock `162 MHz`) |
| **Power Mac G4 — Mac OS X** (`powerMacOSX`) | PowerPC Mac OS X (10.2–10.4.11 Tiger) | PowerPC `7400` (G4) | `256`, `512`, `768`, **`1024`**, `1536`, `2048` MB *(capped by host RAM during Library import)* | `2`, `4`, `8`, `16`, **`32`**, `64`, `120` GB | **Standard (`-vga std`)**: `512×384` to `3840×2160` (width multiple of `8`), locked to `32`-bit Millions (`64 MB` VRAM) |
| **Power Mac G5** (`powerMacG5`) | PowerPC Mac OS X (10.3–10.4.11 Tiger) | PowerPC `970fx` (G5, `1–16` vCPUs, default `2`; Mac OS X 10.3 uses at most `2` CPUs) | `512`, `1024`, **`2048`**, `4096`, `8192`, `16384` MB | `2`, `4`, `8`, `16`, **`32`**, `64`, `120` GB | **Standard (`-vga std`)**: `512×384` to `3840×2160` (`64 MB` VRAM, `32`-bit Millions). **ATI Radeon 9800 / 7000** *(requires user-supplied Mac ROM)* |
| **Apple / Bandai Pippin** (`pippin`) | Pippin OS & retail/homebrew Pippin discs | PowerPC `603` (`66 MHz`, Aspen + GrandCentral) | `5`, `6`, `8`, **`13`**, `16` MB (`5 MB` base + `8 MB` expansion) | None (`0 GB`; uses **`128 KB`** Save Flash `flash.img`) | **Taos framebuffer**: `640×480` (`ntsc` / `vga`) or `640×512` (`pal`), `16`-bit RGB555 |
| **Power Mac 7500** (`powerMac7500`, macOS-only) | Copland D11E4 (experimental) | PowerPC 601 | **`32` MB** (fixed) | **`1` GB** (fixed) | Fixed **`640×480`**, `8`-bit (`256` colors) |

---

## Emulated Hardware Matrix

ClassicMac uses five specialized emulation backends depending on the selected `MachineFamily` (`pippin` shares `qemu-system-ppc`):

| Subsystem | Quadra 800 (`quadra800`) | Power Mac G4 (`powerMacG4`) | Power Mac G4 — OS X (`powerMacOSX`) | Power Mac G5 (`powerMacG5`) | Apple / Bandai Pippin (`pippin`) | Power Mac 7500 (`powerMac7500`) |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Engine & Machine** | `qemu-system-m68k` (QEMU 11.0.2), `-M q800` | `qemu-system-ppc` (QEMU 11.0.2), `-M mac99,via=cuda` | Dedicated `qemu-system-ppc` / `qemu-system-ppc-osx` (QEMU 10.0.13), `-M mac99,via=pmu,usb=off` | Dedicated `qemu-system-ppc64` (`cat7/qemu` 11.1.50), `-M mac99,via=pmu -cpu 970fx` (`PowerMac7,3`) | `qemu-system-ppc` (QEMU 11.0.2), `-M pippin,video-out=<ntsc\|pal\|vga>` | `dingusppc`, `-m pm7500` (macOS only) |
| **Graphics Hardware** | `nubus-qfb` (Enhanced Video, default) or `macfb` (Built-in) | **Standard**: `-vga std` (`64 MB`, live host resize) · **3D**: `ati-vga,id=ati0,model=r100` (`ATY,Rage6p`, `32 MB` VRAM) | `-vga std` (`64 MB` VRAM, `VGA.romfile=` with widescreen OpenBIOS + `qemu_vga.ndrv`) | `-vga std` (`64 MB` VRAM, `qemu_vga.ndrv`), or optional **ATI Radeon 9800** (`ati-radeon9800`, `gl=fast\|on\|off`) / **Radeon 7000** (`ati-vga,model=rv100,agp=on`) with user Mac ROM | Apple Taos framebuffer (`640×480` NTSC/VGA, `640×512` PAL, dirty-scanline tracking, I2C clock/encoder hooks) | Built-in Power Mac 7500 video (`640×480`, 256 colors) |
| **Sound Device** | Apple Sound Chip (`asc`, patched with `qfb/asc-silence.patch` to silence idle buzz) | `screamer` (AWACS 44.1 kHz audio) | `screamer` (`screamer.osx-codec=on`, `screamer.dma-lead-us=0` on hard-disk boot) | K2 I2S with TAS3004 codec (`-global macio-newworld.audiodev=snd0`) | `screamer` (AWACS 44.1 kHz stereo audio via GrandCentral MacIO) | Silent DMA audio pull (`384` frames/ms, no host audio output) |
| **Networking** | Onboard SONIC (`dp83932`) via QEMU SLIRP `user` networking | Onboard `sungem` (default) or `rtl8139` (legacy 8.5/8.6 VirtIO profile) | Onboard `sungem` via QEMU SLIRP `user` networking | Onboard K2 GMAC (`sungem`) via QEMU SLIRP `user` networking | Unavailable | Unavailable |
| **Storage & Media** | `scsi-hd` (`IBM OEM DFMSS4F`) ID `0` (+ up to 4 extra `scsi-hd`); `scsi-cd` ID `3` (image or physical drive) & ID `4` (Tools CD); `virtio-blk-device` removable floppy | MacIO IDE hard disk & optical (`cd0`/`tools0`, image or physical drive), or `virtio-blk-pci` (`useVirtioDisk`), plus up to 4 extra drives; Tools mounted as read-only `virtio-blk-pci` | MacIO IDE ATA hard disk (`index=0`) & IDE CD-ROM (`index=2`, image or physical drive), plus up to 4 extra drives | K2 SATA (`ide-hd,bus=sata.0`) hard disk & K2 ATA-100 (`if=ide,index=0`) optical drive (image or physical drive), plus up to 4 extra drives | MESH SCSI `scsi-cd` (`SONY CDU-8003A 1.9a`, ID `3`) + `128 KiB` Save Flash (`flash.img`, `if=pflash`) | `disk.img` via `--hdd_img` (no removable media) |
| **Input & Sharing** | ADB keyboard/mouse; `virtio-tablet-device` & `virtio-9p-device` on `nubus-virtio-mmio` | ADB + `usb-mouse` (for InputSprocket games); `virtio-tablet-pci` & `virtio-9p-pci` via `ndrvloader` | `pci-ohci` USB (`usb-kbd` + `usb-tablet` or `usb-mouse`) | K2 OHCI USB + NEC uPD720101 EHCI (`usb-tablet` optional); PCI-X `virtio-9p-pci` (`macos_compat=on`) for `osx9p` sharing | ADB `adb-applejack` (18-bit gamepad + relative trackball) & `adb-keyboard` (no sharing) | Caps Lock boot hold gesture; `Ctrl+G` mouse capture (no sharing) |
| **Startup Memory** | `pram.img` (`if=mtd`, patched at `0x78..0x7B` for `DefStartRec`) | OpenBIOS NVRAM / RTAS services | 16 KiB dual-bank Core99 flash `nvram.img` (`macio-nvram.osx-flash=on`) | 16 KiB Core99 flash `nvram.img` (`if=mtd,index=0`, auto-formatted from `0xFF`) | `nvram.img` (`8 KiB`, `if=mtd,index=0`) + CUDA `pram.img` (`256 B`, `if=mtd,index=1`) | `nvram.bin` (`8,209` bytes) + `copland-rtc.bin` |

> [!NOTE]
> **Cross-Platform Folder Sharing:** Host folder sharing (`virtio-9p`) works across **macOS**, **Linux**, and **Windows** on Quadra 800 (`virtio-9p-device`), classic Power Mac G4 (`virtio-9p-pci`), and Power Mac G5 (`virtio-9p-pci`, `macos_compat=on` for the `osx9p` guest extension) while booted from the hard disk. Folder sharing is unavailable for `powerMacOSX`, `pippin`, and `powerMac7500`.

---

## Bundled Firmware & Guest Software

ClassicMac verifies that all required firmware files exist before launching an engine (`AppPaths.missingFirmware(for:)` on macOS, `Engine::start()` in `native/src/engine.cpp` on Windows/Linux):

| Machine Family | Bundled Firmware & Driver Files | Purpose |
| :--- | :--- | :--- |
| **Quadra 800** | `Quadra800.rom`, `qemu/pc-bios/mac_qfb.rom`, `declrom`, `pram-seed.img` | 1 MiB Apple Quadra 800 ROM; `nubus-qfb` declaration ROM; `classicvirtio` NuBus card firmware for floppy, tablet, and 9p sharing; pre-booted PRAM seed so new VMs never hang on zeroed PRAM |
| **Power Mac G4 (Classic)** | `qemu/pc-bios/openbios-ppc`, `qemu/pc-bios/vgabios-stdvga.bin`, `qemu/pc-bios/qemu_vga.ndrv`, `ndrvloader` | Screamer- & ATI-aware OpenBIOS firmware (`ATY,Rage6p` node + black boot console); VGA option ROM; live-resizing ClassicMac `qemu_vga.ndrv` Mac OS video driver; `classicvirtio` PPC NDRV loader injected at `0x4000000` (`boot-command=init-program go`) |
| **Power Mac G4 — Mac OS X** | `qemu-osx/openbios-ppc-osx`, `qemu-osx/macosx-flash-seed.img`, `qemu-osx/qemu_vga.ndrv` | Dedicated OpenBIOS for Core99 Mac OS X (`10.2–10.4.11`); 16 KiB dual-bank flash seed template; widescreen EDID `qemu_vga.ndrv` |
| **Power Mac G5** | `qemu-g5/openbios-ppc64-g5`, `qemu-g5/vgabios-stdvga.bin`, `qemu-g5/qemu_vga.ndrv` | `cat7/openbios` `G5-openbios` OpenBIOS exposing U3/K2/`PowerMac7,3` 64-bit G5 device tree; VGA option ROM and `qemu_vga.ndrv` display driver |
| **Apple / Bandai Pippin** | User-supplied or Archive.org-downloaded `ROMs/pippin.rom` (`4 MiB` Kinka 1.3, SHA-256 verified) | **Not bundled**; fetched on demand from `archive.org` after copyright acknowledgment or chosen locally ([Chapter 13](13-apple-bandai-pippin.md)) |
| **Power Mac 7500 (Copland)** | `bootrom.bin` (`4 MiB`), `nvram.bin` (`8,209 B`) | Matched ROM and NVRAM travel inside each downloaded Copland `.classic` package (SHA-256 verified at launch by `CoplandMachine`) |
| **Guest Additions** | `ClassicMacTools.iso` | Read-only HFS guest tools volume containing StuffIt Expander, Disk Copy, USB Overdrive, Transmit, Lido, patched HD SC Setup, and **ClassicMac Display** (for manual ATI resolution switching) |

---

## Next Steps

- Understand how ClassicMac orchestrates these engines, handles `.classic` bundles, and speeds up startup in [Chapter 2: Architecture & How It Works](02-architecture-how-it-works.md).
- Ready to install and start your first Macintosh? Proceed to [Chapter 3: Installation & First Run](03-installation-and-first-run.md).

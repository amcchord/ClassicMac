# Changelog

## 6.0.1 — RetroBoot 7.5 catalog (2026-12-18)

- The Library uses the RetroBoot 7.5 catalog with 37 images. Mac OS 9.2.2 Mega Deluxe v9 includes 158 titles across eight Launcher tabs. All eight Windows editions are available, including Mega Deluxe for Windows 3.11 and Windows 98 SE.
- On macOS, search by title and revision, such as `Mega Deluxe v9`. The Library shows the catalog highlights for newer revisions when the bundled list of applications is out of date.
- Update ClassicMac, open **Library**, then download the edition as a new machine. Existing machines keep their disks and settings. Mega Deluxe v9 starts with the Tools disc ejected to prevent a stall while loading extensions.

## 6.0.0 — RetroBoot images and desktop fixes (2026-12-18)

- **Library** supports all 35 current RetroBoot images. Use the System 1–6, System 7, Mac OS 8 or Windows filters to find the new compact Macs, Power Macintosh 7500 and PCs. Future machine types no longer hide supported downloads (#80).
- **Firmware** for the compact Macs and Power Macintosh 7500 downloads separately from mcchord.net after confirmation. Only download firmware and software you have the right to use.
- **Emulation** includes RetroBoot’s 68k CPU, display, SCSI, audio, input and PowerPC timing fixes. Windows guests use standard VGA. The new Library profiles have fixed device configurations without guest networking, host folder sharing or extra drives.
- **Software** on macOS adds Macintosh Garden browsing, compatibility filters and downloads (#81).
- **Networking** supports labels on port forwarding rules (#78).
- **Windows and Linux** use the host folder name for shared disks. Fixed crashes when changing shares, adding or removing disks, deleting port forwards and opening the optical drive menu (#69, #70, #71, #73, #74, #75, #76). Added the missing Linux libfdt dependency (#68).

## 5.5.0 — Storage Expansion, Physical Optical Drives, Windows Parity & 3D/Audio Fixes (2026-12-11)

### Added

- **Additional Hard Drives (`#60`, macOS, Windows, Linux):**
  - Adds `extraDiskPaths` (`[String]?`, up to `4` extra `.img`, `.dsk`, `.raw`, or `.qcow2` images) in `VMConfig.swift` and `native/src/machine.cpp` across `quadra800`, `powerMacG4`, `powerMacOSX`, and `powerMacG5` (disallowed on `pippin` and `powerMac7500`), attaching `.qcow2` images as `format=qcow2` and raw images as `format=raw` on non-colliding SCSI, IDE, Virtio, SATA, or USB storage slots.
  - Wires **Additional Hard Drives** management (**Add Disk Image…** / **Remove** while shut down) into **Get Info → Sharing & Storage** (`SettingsDialog.swift` and `native/src/app.cpp`) and displays attached extra drives in **Media…** (`MediaDrawerView.swift`) and **About This Mac** (`HomeView.swift`).
- **Physical CD/DVD Drive Passthrough (`#61`, macOS, Windows, Linux):**
  - Adds `HostOpticalDrive` (`IOKit` `/dev/rdiskN` detection in `MediaController.swift`) and `Model::detectHostOpticalDrives()` / `Model::isHostOpticalPath()` (Win32 `DRIVE_CDROM` `\\.\D:` and Linux `/dev/sr*` / `/dev/cdrom` in `native/src/machine.cpp`) with validation, CLI args, and live QMP `blockdev-change-medium` (`host_device` on macOS/Windows, `host_cdrom` on Linux).
  - Wires physical CD/DVD drive selection into **Media…** across macOS (`MediaDrawerView.swift`) and Windows/Linux (`native/src/app.cpp`).
- **Windows VirtIO-9p Shared Folders (`#59`, Windows):**
  - Ports Win32 VirtIO-9p filesystem support (`virtio/cat7-9pfs-win32.patch` from `cat7/qemu` `G5-openbios` with `macos_compat=on` SFM character mapping and `.finf`/`.rsrc` sidecars) into QEMU 11 and QEMU 11.1.50 G5, enabling `--enable-virtfs` (`virtio-9p-pci` / `virtio-9p-device`) and **Get Info → Sharing & Storage** folder sharing on Windows across `quadra800`, `powerMacG4`, and `powerMacG5` (`powerMacOSX` remains unsupported).

### Fixed & Improved

- **Windows & Linux Get Info Tabbed Parity, Port Forwarding UI & `PCombo` Dropdowns (`#57`, `#62`, `#63`, Windows, Linux):**
  - Refactors `App::showEditor()` (`native/src/app.cpp`) for Get Info into a Finder-style tabbed layout (`infoPaneCombo` switching `QStackedWidget` across **General Information**, **Display**, **Network**, **Sharing & Storage**, **Printing**, and **Controls** for Pippin) matching macOS `SettingsDialog.swift`, including the full SLIRP **Port Forwarding** rule editor (`networkPortForwards`: TCP/UDP, Host IP, Host Port, Guest Port, Add/Remove).
  - Replaces `QMenu` in `PCombo::showPopup()` (`native/src/widgets.{h,cpp}`) with `PComboMenu` so single-click / trackpad taps within `350 ms` keep dropdown menus open while press-hold-drag-release still selects immediately, plus a `150 ms` post-hide dismiss cooldown.
- **Windows DirectSound Audio Stability (`#58`, Windows):**
  - Adds `audio/classicmac-dsound-stability.patch` and `audio/classicmac-dsound-stability-qemu10.patch` resetting `ds->first_time` and DirectSound play position on `dsound_enable_out`, resyncing `hw->pos_emul` out of the `[ppos, wpos)` underrun dead zone, raising default `dsound` latency from `10 ms` to `50 ms` (`latency=50000`), and wrapping playback with `timeBeginPeriod(1)` / `timeEndPeriod(1)` to eliminate `15.6 ms` Windows timer jitter.
- **Classic Guest Localtime RTC (`#64`, macOS, Windows, Linux):**
  - Passes `-rtc base=localtime` in both `QEMURunner.swift` and `native/src/machine.cpp` for `powerMacG4`, `quadra800`, and `pippin` so classic Mac OS matches the host's wall-clock timezone (`powerMacOSX`, `powerMacG5`, and `powerMac7500` retain their existing RTC handling).
- **ATI Radeon 3D Texture Alpha, Deferred FBO Readbacks & PowerPC Fast FPU (`PRs #65–#67`, macOS, Windows, Linux):**
  - Fixes R100 `PP_TXFORMAT` `ALPHA_MASK_ENABLE` (bit 28) and `ALPHA_IN_MAP` (bit 6) shader handling (`ati/retroboot-ati-tex-alpha.patch`) so alpha-masked RAVE/OpenGL textures (such as *Bugdom* clover and flowers) render without black squares.
  - Defers FBO-to-VRAM readbacks until page flip/present or guest CPU VRAM access (`ati/retroboot-ati-{wait-until-idle,2d-sync-range,track-retire,gl-present,lazy-readback}.patch`).
  - Adds PowerPC fast `fmadd` hot paths, runtime-detected x86-64 FMA3 VMX acceleration (guarded cleanly on Apple Silicon arm64), and lazy single-precision exactness checks (`cpu/retroboot-ppc-{ff-fma-hot,vmx-fma3,ff-lazy-exact}.patch`).
- **Apple / Bandai Pippin Taos VBL, VIA T2, AppleJack & Multi-Track CD-DA Fixes (`#51`, macOS, Windows, Linux):**
  - Fixes `TAOS_INT_VBL_BIT` (`GPIO_VSYNC` bit 21 on GrandCentral `GC_IRQ_PLANB` `0x1C`) and `mos6522_read()` VIA T1/T2 IRQ latching (`pippin/hw_display_pippin_taos.c`, `pippin/hw_ppc_mac_pippin.c`, `pippin/qemu-pippin-cuda.patch`), unblocking QuickTime/Cinepak FMV playback and Sound Manager double-buffering (*SD Ultraman*, *Tropic Island*).
  - Restricts `adb-applejack` `LISTEN R3` negotiation to `0x01`/`0x46` (`pippin/hw_input_adb-applejack.c`) so games omitting `INITaj95` (such as *Super Marathon*) fall back cleanly to native AppleJack controller input.
  - Adds multi-track `.cue` -> `.iso` + `.iso.cdda` + `.iso.cue` sidecar conversion (`PippinMachine.swift`, `PippinGameCatalog.swift`, `native/src/pippin.cpp`) and QEMU Red Book CD-DA SCSI commands (`READ_TOC` formats `0`/`1`/`2`, `READ_SUB_CHANNEL`, `READ_HEADER`, `PLAY_AUDIO_10`/`12`/`MSF`/`TRACK_INDEX`, `PAUSE_RESUME`, `STOP_PLAY_SCAN`, Mode Page `0x0E` in `pippin/qemu-pippin-scsi-cd.patch`).
- **User Manual & Screenshots:** Updates all manual chapters (`01`–`13`, `docs/manual/README.md`), `README.md`, and `VERSION` (`5.5.0`), and refreshes isolated Platinum screenshots for `About ClassicMac`, `Get Info → Sharing & Storage`, `Media`, and `Paste Text`.

## 5.4.1 — ATI Radeon 3D Texture Cache Coherency Fix (2026-12-08)

### Fixed

- **ATI Radeon 3D texture blackout after >1,024 textures (`#55`, macOS, Windows, Linux):**
  - Replaces the disconnected 4,096-entry direct-mapped device cache (`TEXC_BITS 12`) and 1,024-entry GL renderer LRU cache (`MAX_TEXTURES 1024`) across both the QEMU 11 main engine (`ati/classicmac-texture-eviction.patch`) and QEMU 10 PowerPC OS X engine (`osx/classicmac-texture-eviction-qemu10.patch`) with a single-authority, device-owned 1,024-slot LRU + 4,096-bucket chained hash table passing explicit `(slot, tex_seq)` tokens in strict FIFO order over `GLRCmd`.
  - Fixes `swp << 30` / `levels << 28` key-bit overlap and NPOT pitch aliasing via full descriptor matching, separates `resident` from `vram_clean` (preserving OS X page invalidation and fixing same-4 KiB-page sibling dirty-bit invalidation on R100), resets GL textures cleanly via `CMD_TEX_RESET` on `ati_vga_reset()` / `ati_vga_exit()`, removes dead `ati_glr_texture_known()`, and adds automated >1,024 / >4,096 texture regression qtests (`ati/tests/test_radeon_textures.py` and `osx/tests/qtest_radeon_texture_eviction.py`).

## 5.4.0 — Bridged Networking, Live Optical Disc Eject & Pippin Stability (2026-12-08)

### Added & Improved

- **Bridged Networking, VMnet Helper & Advanced Network Modes (`#50`, `#54`, macOS, Windows, Linux):**
  - Adds **Bridged Ethernet** (`vmnet` on macOS via bundled `ClassicMacNetHelper` LaunchDaemon helper + `CVMNetInfo`, TAP/bridge on Linux and Windows), **VMnet Shared / Host-Only**, **Virtual LAN (`socket`)** UDP multicast and TCP listen/connect, customizable guest NIC model (`sungem`, `ne2k_pci`, `rtl8139`, `dp83932`) and MAC address, and **SLIRP TCP/UDP host port forwarding** rules.
  - Adds cross-platform **Get Info → Network** configuration UI (`NetworkConfig.swift`, `SettingsDialog.swift`, `native/src/app.cpp`, `native/src/machine.cpp`) plus unit and qualification checks (`NetworkTests.swift`, `native/src/qualification.cpp`).
- **Live Optical Disc Eject & Hot-Swap Without Reboot (`#49`, `#53`, macOS, Windows, Linux):**
  - Adds live QMP `blockdev-open-tray` / `blockdev-remove-medium` / `blockdev-insert-medium` / `blockdev-close-tray` (`monitor/media-control.patch`) and `DEVICE_TRAY_MOVED` event tracking (`MediaController.swift`, `QMPEventMonitor.swift`, `MediaDrawerView.swift`, `native/src/engine.cpp`, `native/src/app.cpp`) for CD-ROM and DVD-ROM drives across Power Mac G3/G4, Power Mac G4 OS X, Power Mac G5, Quadra 800, and Apple / Bandai Pippin without restarting the guest.
- **Apple / Bandai Pippin Input & IRQ Stability (`#51`, `#52`, macOS, Windows, Linux):**
  - Fixes CUDA ADB reply command-byte echoing (`adb-reply-cmd`), separates AppleJack `LISTEN R3` handler switches from device-address relocation (`hw_input_adb-applejack.c`), adds Extended Mouse `0x04` and 8-byte `TALK R1` support, fixes GrandCentral PIC interrupt latching in native/68k modes (`hw_misc_macio_grandcentral.c`), and enables `cuda-idle-irq-ms=50` idle timer ticks (`pippin/tests/test_pippin_hw.py`).

## 5.3.0 — Command-Line Game Launching & Frontend Support (2026-11-29)

### Added

- **Cross-platform command-line & frontend launching (`#48`, macOS, Windows, Linux):**
  - Adds unified CLI launching (`CLILauncher` / `CLILaunchController` on macOS, `CLI` in `native/src/cli.{h,cpp}` on Windows & Linux) for frontends such as **LaunchBox / Big Box**, **ES-DE**, **Playnite**, and **Pegasus**:
    - `--launch` (`-l`) starts directly into the guest screen without opening the Home window, first-run wizard, or software update prompts, and exits ClassicMac cleanly when the VM stops (unless `--keep-open`).
    - `--fullscreen` (`-f`) launches directly into Full Screen mode (`GuestWindows.show(..., fullScreen: true)` on macOS; `PWindow::showFullScreen()` with hidden toolbar on Windows/Linux).
    - Target any `.classic` bundle directory, `.classic/config.json` file (for Windows LaunchBox file-based ROM import), machine UUID, case-insensitive machine name, or `--family` / shorthand (`--pippin`, `--ppc` / `--powermac` / `--g4`, `--osx`, `--g5`, `--quadra`, `--copland`).
    - `--pippin` automatically creates and registers a ready-to-use `Apple Pippin.classic` bundle (`flash.img`, `nvram.img`, `pram.img`, default AppleJack controls) if none exists in `library.json` yet.
    - Session-only overrides (`--cd` / `--disc`, `--boot-cd` / `--no-boot-cd`, `--rom`, `--video-out`, `--ram`, `--shared-folder`, `--scale`, `--windowed`, `--force-exit`) apply ephemerally across guest restarts without mutating saved `config.json` or display preferences, and default `bootFromCD` to `true` for Pippin and `false` for hard-disk Macs so PowerPC Mac games mount directly on the Mac OS 9 desktop.
    - Accepts `.iso`, `.img`, `.toast`, `.cdr`, `.bin`, `.cue`, `.raw`, and `.zip` disc images via `--cd` or positional argument: standard 2048-byte images mount directly in place, while `.zip` archives and raw 2352-byte `.bin`/`.cue` images are automatically converted via `CMachineArchive` into a SHA-256-keyed `CLIDiscs` cache for instant repeat launches.
    - Adds `--help` (`-h`), `--version`, and `--list-machines` informational CLI commands (with parent-console attachment on Windows) and `Alt+F4` window close handling in `native/src/vnc.cpp`.
- **Clean Pippin shutdown & direct-launch exit handling (macOS, Windows, Linux):**
  - Implements clean QMP/HMP `quit` and `system_reset` shutdown for `pippin` in `QEMURunner.swift` and `native/src/engine.cpp` (flushing `flash.img`, `nvram.img`, and `pram.img` without confirmation prompts) and clean `SIGINT`/`SIGTERM`/`SetConsoleCtrlHandler`/window-close termination in direct-launch mode.
- **Unit & self-test coverage:** Adds `CLILauncherTests` in `app/Tests/ClassicMacTests/CLILauncherTests.swift` and matching C++ CLI parser, machine resolution, ephemeral override, and disc caching checks in `native/src/qualification.cpp`.

## 5.2.5 — Power Mac G5 / Mac OS X Polish & Sticky-Click Platinum Menus (2026-11-28)

### Fixed & Improved

- **Power Mac G5 / Mac OS X cursor alignment & AGP cursor visibility:**
  - Enables `,axis-inset=75` on `usb-tablet` for Power Mac G5 Mac OS X 10.4–10.5 guests (and `macosx-compat=on` on Power Mac G4 OS X) so pointer coordinates match the desktop edge-to-edge without an offset band.
  - Composites QEMU hardware cursor bitmaps onto a dedicated scaled `cursorLayer` in `GuestScreenView` synchronized with guest pointer coordinates (`GuestDisplaySession`), keeping the host cursor hidden (`invisibleCursor`) over both software and AGP VRAM cursors (Radeon 7000) and fixing 32-bit ARGB Radeon 9800 cursor red/blue channel swapping (`ati_r350.c`).
- **Live host window resizing on Mac OS X & Power Mac G5:**
  - Adds PCI resize interrupts (`QEMU_EXT_REG_RESIZE_IRQ`) and dynamic single-DTD `cscGetDDCBlock` EDID synthesis in `ppcvid/qemu_vga.ndrv` (`vga-pci`), plus Radeon 9800 (`ati_r350.c`) EDID hotplug resize, wiring `-global VGA.host-resize=on` and `followsWindow` (`8`-pixel width alignment) across macOS (`GuestWindow`, `QEMURunner`) and Windows/Linux (`native/src/machine.cpp`, `native/src/app.cpp`).
- **Reliable Mac OS X Shut Down & Restart:**
  - Fixes Linux keycode translation in `g5/classicmac-display-g5.patch` (`qemu_input_key_value_to_linux`), switches `OSXShutdownController` / `Engine::shutdown` to staggered `Ctrl+F2 -> Down` over the Display socket with `(22, 10)` Apple-icon click fallback, adds `'s','h','u'` / `'r','e','s'` menu type-ahead (with `End`+`Up` localized fallback, including the second `Up` for Restart on Windows/Linux), and compares confirmation dialogs strictly against the clean pre-menu frame.
- **Graphics card settings in General Information & Library G5 selector:**
  - Moves **Graphics card** configuration (plus G5 Radeon ROM / GL controls) into **Get Info → General Information** and adds an inline **Graphics:** chooser when selecting Power Mac G5 for Library OS X editions.
- **Sticky-click Platinum dropdown menus:**
  - Clicking a `PlatinumMenu` once now keeps the dropdown open so you can move and click an item without holding the mouse button down (`PlatinumQualityTests` regression coverage added).

## 5.2.1 — Power Mac G5 ATI Radeon 9800 / 7000 ROM Downloads & Pippin Release (2026-11-28)

### Added

- **Power Mac G5 ATI Radeon 9800 & 7000 opt-in ROM downloader (macOS, Windows, Linux):**
  - Hosts qualified Mac FCode ROMs for **ATI Radeon 9800** (`ati-radeon-9800-g5-v1.rom`, Apple OEM 9800 XT 1.23) and **ATI Radeon 7000** (`ati-radeon-7000-g5-v1.rom`, Retail 7000 2.26) on `mcchord.net` so Power Mac G5 machines can enable emulated Radeon 9800 3D acceleration or Radeon 7000 graphics without hunting for card ROM files manually.
  - Adds a mandatory **Copyright & Software License Notice** confirmation dialog (`G5GraphicsROMDownloadDialog` on macOS, matching Platinum dialog in `native/src/app.cpp` on Windows/Linux) before downloading, with HTTPS verification, exact `131,072`-byte size and SHA-256 verification, atomic installation into `ROMs/`, and `CLASSICMAC_G5_RADEON_9800_ROM_URL` / `CLASSICMAC_G5_RADEON_7000_ROM_URL` overrides.
  - Automatically prompts to download or choose a local ROM when starting a G5 configured for Radeon 9800 or 7000 with no ROM present, and adds **Download…** buttons in **Get Info → Display** (macOS) and **Get Info** (Windows/Linux).
- **Includes all ClassicMac 5.2.0 Apple / Bandai Pippin enhancements:** Guided 5-step **Apple Pippin Setup Wizard**, searchable Archive.org Pippin game disc downloader with resumable HTTP `Range` + streaming ZIP/BIN->ISO extraction (`pippin_zip.c`), and cross-OS AppleJack keyboard + physical gamepad support (`GameController` on macOS, `XInput` on Windows, `/dev/input/js*` on Linux).

## 5.2.0 — Guided Apple / Bandai Pippin Setup Wizard, Archive.org Game Downloader & Cross-OS Controller Support (2026-11-28)

### Added

- **Apple / Bandai Pippin Setup Wizard & Library Integration (macOS, Windows, Linux):**
  - Adds an **`Apple Pippin…`** button directly in the **Mac OS Library** window (`LibraryView.swift` on macOS, `library_ui.cpp` on Windows/Linux) and **File → Set Up Apple Pippin…** on macOS launching a guided 5-step Platinum wizard (`PippinSetupWizardView.swift` / `pippin_wizard.cpp`):
    1. **Welcome & Copyright Notice:** Displays explicit copyright notices covering both the 4 MB Kinka 1.3 boot ROM and Archive.org game/software discs with mandatory acknowledgment.
    2. **Boot ROM:** Automatically detects an existing verified 4 MB `pippin.rom`, or downloads Kinka 1.3 inline from `archive.org` (SHA-256 verified), or lets users pick a local 4 MB ROM.
    3. **Game Disc & Console Settings:** Lets users browse/search/filter public Archive.org Pippin collections (`bandai-pippin-redump` and `non-redump_apple-bandai_pippin`), select a local disc (`.iso`, `.img`, `.toast`, `.cdr`, `.bin`, `.cue`), or start without a disc, alongside Name, RAM (`5–16 MB`), Video (`NTSC`/`PAL`/`VGA`), and Save Folder selection.
    4. **Keyboard & Controller Mapping:** Embeds the interactive AppleJack controller & keyboard editor (`PippinControlsEditorView.swift` / `Pippin::ControlsWidget`) directly in the wizard before creating the console.
    5. **Download, Extract & Start:** Streams Archive.org downloads with HTTP `Range` resume, `TransferMeter` speed/ETA, SHA-1 + CRC-32 verification, creates the `.classic` console bundle, and offers **Start Pippin** to launch immediately.
- **Shared C Streaming ZIP Extractor & Raw CD Converter (`CMachineArchive/pippin_zip.c`):**
  - Adds `cm_extract_pippin_zip_to_iso()` and `cm_convert_raw_bin_to_iso()` shared by SwiftPM (`app/`) and CMake (`native/`). Streams Stored and Deflate `.zip` archives (including `.cue` Track 1 `MODE1/2352` / `MODE2/2352` selection, ZIP64, path traversal rejection, and CRC-32 checks) straight into 2048-byte `.iso` images without writing giant intermediate `.bin` files.
  - Brings automatic raw `.bin`/`.cue` -> `.iso` conversion to Windows and Linux in **Media…** and **New Mac…**.
- **Cross-OS AppleJack Controller & Keyboard Support on Windows & Linux (`native/src/pippin.{h,cpp}`):**
  - Implements keyboard-to-AppleJack mapping (`Qt::Key` ↔ Carbon virtual keycodes for full `.classic` cross-OS portability) and real-time physical gamepad polling via Windows XInput (`xinput1_4.dll` / `xinput9_1_0.dll`) and Linux `/dev/input/js*` (`<linux/joystick.h>`), routing active-high bitmasks (`0x3FF07`) over QMP `/machine/applejack` and translating thumbsticks into VNC relative trackball deltas.
  - Adds **Configure Keyboard & Controller Mapping…** in **Get Info** and a live **Controls…** button on running Pippin guest windows on Windows and Linux.

## 5.1.0 — Power Mac G5 Support (2026-11-28)

### Added

- **Power Mac G5 (`PowerMac7,3`, PowerPC 970FX) emulation across macOS, Windows, and Linux:**
  - Adds an isolated QEMU `11.1.50` engine (`qemu-system-ppc64`) derived from `cat7/qemu` (`G5-openbios`) with `g5/classicmac-display-g5.patch` (`-display classicmac` shared-memory Platinum window integration on macOS and Linux) and OpenBIOS (`cat7/openbios` `G5-openbios`, `g5/firmware/openbios-ppc64-g5`).
  - Emulates Apple U3/K2 `PowerMac7,3` hardware (`-M mac99,via=pmu -cpu 970fx`): `1–16` virtual CPUs (default `2`), `512 MB–16 GB` RAM (default `2048 MB`), K2 SATA (`bus=sata.0`) hard disk, K2 ATA-100 (`if=ide`) optical drive, K2 I2S TAS3004 audio, K2 GMAC (`sungem`), Core99 `16 KiB` dual-bank flash `nvram.img`, K2 OHCI + NEC uPD720101 EHCI USB input (`usb-tablet` with optional `,axis-inset=75`), and PCI-X `virtio-9p-pci` (`macos_compat=on`) for `osx9p` guest folder sharing on macOS and Linux.
  - Supports **Standard** VGA (`-vga std`, `64 MB` VRAM) and optional **ATI Radeon 9800 (3D acceleration)** (`ati-radeon9800` with configurable `gl=fast|on|off` mode) or **ATI Radeon 7000** (`ati-vga,model=rv100,agp=on`) with a user-supplied Mac FCode card ROM.
  - Adds **Power Mac G5** creation and settings in **New Mac…**, **Get Info…** (CPU count, G4/G5 model switching, Radeon 9800/7000 + ROM + GL mode, PCI-X sharing note), and **Library** (**Model: Power Mac G4** / **Power Mac G5** chooser for Mac OS X 10.3 Panther and 10.4 Tiger editions), plus custom Platinum `powermac_g5` (`16 × 16` / `32 × 32`) icons across macOS and native Qt builds.
  - Adds `PowerMacG5Tests` in SwiftPM (`app/Tests/ClassicMacTests/PowerMacG5Tests.swift`), three `powerMacG5` cases in `native/tests/argument-golden.json`, and updated documentation across `README.md`, `g5/README.md`, `THIRD_PARTY_NOTICES.md`, and the User Manual.

## 5.0.1 — Automated Pippin Boot ROM Download & Copyright Notice (2026-11-27)

### Added

- **Automated Archive.org Pippin Kinka 1.3 Boot ROM downloader:**
  - Adds `PippinROMDownloader` (`app/`) and `Library::downloadPippinROM()` (`native/`) fetching the verified 4 MB **Pippin Kinka 1.3** boot ROM directly from the Internet Archive (`archive.org`) with HTTPS redirect enforcement, exact `4,194,304`-byte size enforcement, SHA-256 verification (`4e13dbbc5d9cc3e2169e52257a876bc60788fba262b7462347b3e7340b527365`), atomic installation into `ROMs/pippin.rom`, and `CLASSICMAC_PIPPIN_ROM_URL` override support without bundling firmware inside ClassicMac.
  - Adds a **Download Pippin Boot ROM** dialog (`PippinROMDownloadDialog.swift` on macOS, matching Platinum dialog in `native/src/app.cpp` on Windows/Linux) presenting an explicit **Copyright & Software License Notice** and requiring user acknowledgment before downloading.
  - Prompts automatically when launching a Pippin machine without a configured ROM (offering **Download ROM** or **Choose File…**), and adds **Download…** buttons next to **Boot ROM** in macOS **New Mac…** and **Get Info… → General Information**.
  - Adds Kinka 1.0 and Kinka Dev labels to `PippinMachine.knownROMSHA1` for local ROM recognition.

## 5.0.0 — Apple / Bandai Pippin Emulation, Controller Mapping & Performance (2026-11-27)

### Added

- **Native Apple / Bandai Pippin emulation (`qemu-system-ppc -M pippin`):**
  - Implements full Pippin console hardware directly inside QEMU 11.0.2 (`pippin/`): PowerPC 603 @ 66 MHz (`CONFIG_PPC603` + `qemu-pippin-ppc603-rfi.patch`), Aspen memory/PCI bridge, GrandCentral I/O controller, CUDA VIA with 256-byte PRAM + I2C clock/encoder/audio hooks (`0x29`/`0x44`/`0x45`), Screamer/AWACS 44.1 kHz audio, MESH SCSI controller with Apple Sony CDU-8003A quirks (`qemu-pippin-scsi-cd.patch`), Apple Taos framebuffer (`640 × 480` NTSC/VGA and `640 × 512` PAL), 128 KiB Save Flash (`if=pflash`), 8 KiB board NVRAM, and `adb-applejack` controller/trackball emulation across macOS, Windows, and Linux.
  - Adds `.pippin` (`"machineFamily": "pippin"`) creation, Kinka 4 MB ROM validation/resolution, automatic 2352-byte Mode 1/2 `.bin`/`.cue` -> 2048-byte `.iso` disc conversion (`PippinMachine`), Get Info settings, live Media Drawer CD switching, and Pippin boot screen reveal detection.
- **Pippin key mapping & physical game controller support (macOS):**
  - Adds `-display classicmac` protocol message `CMD_MSG_GAMEPAD = 23` routing 18-bit hardware-accurate AppleJack button bitmasks to QOM `/machine/applejack`.
  - Adds `PippinControllerManager` using Apple's `GameController` framework (`GCController`) for automatic discovery of Xbox, PlayStation, Switch, and MFi gamepads with configurable button mapping across all 13 AppleJack buttons and analog stick-to-trackball/D-pad modes with sensitivity and deadzone tuning.
  - Adds per-VM `pippinControls` configuration, interactive keyboard/gamepad capture in **Get Info → Controls** (editable live while the Pippin is running via the toolbar **Controls…** button), and coexisting keyboard-to-controller mapping alongside `adb-keyboard`.
- **Custom Platinum Pippin artwork:** Adds custom MIT-licensed `16 × 16` and `32 × 32` Apple / Bandai Pippin console + AppleJack icons in `platinum/tools/draw_machine_icons.py`, `PlatinumAssets.swift`, and desktop Qt resources (`desktop/ui/apple_pippin-*.png`).

### Improved

- **Pippin emulation performance:** Removes unconditional 120 Hz `graphic_hw_update()` polling from `taos_vbl_tick()`, adds `DIRTY_MEMORY_VGA` scanline tracking and RGB555 LUT decoding in `pippin_taos.c`, and configures `-accel tcg,tb-size=512` for smooth gameplay across Pippin games.

## 4.10.1 — Full-Screen Performance & Mac OS 9 Stability Fixes (2026-11-27)

### Fixed

- **macOS full-screen rendering, input responsiveness & App Nap:**
  - Replace full-frame per-tick `CGImage` allocation and synchronous main-thread `vImage` conversion in `GuestDisplaySession` with double-buffered `'BGRA'` `IOSurface`s, partial dirty-rectangle copies (forcing opaque `0xFF` alpha for XRGB guest buffers via `cds_copy_xrgb_opaque`), and non-destructive `snapshotImage()` captures (#46).
  - Pause the background windowed `GuestScreenNSView` while full screen is active (and pause `CADisplayLink` when occluded) so it no longer steals frames from the full-screen window, cache scaled cursor images across layout ticks, remove redundant `needsLayout` passes, and opt `FullScreenWindow` into `acceptsMouseMovedEvents` (#46).
  - Replace blocking display socket writes with a non-blocking `DispatchSourceWrite` outbox that coalesces pointer motion ahead of button/key events, and prevent macOS App Nap throttling during active VMs via `NSAppSleepDisabled` and `.userInitiated`/`.latencyCritical` `ProcessInfo` activity (#46).
  - Cap display refresh intervals at `16 ms` (`60 Hz`) for non-ATI backends while tracking the active `FullScreenWindow` screen for ATI Radeon (#46).
- **Mac OS 9 startup & desktop freeze prevention:**
  - Avoid PCI IRQ 29 sharing between `sungem` and `virtio-9p-pci` when ATI 3D, networking/printing, and shared folders are enabled together by pinning `virtio-9p-pci` to slot `0x14` (IRQ 27) (#46).
  - Pass `-global cuda.idle-irq-ms=50` on non-ATI Power Mac G4 configs to guard against Mac OS 9 CUDA idle lost-wakeup stalls (#46).
  - Include `os921-full` (`Mac OS 9.2.1 (Full)`) in the ATI 3D default edition set (`atiFamilies` and `catalog.cpp`) (#46).
- **QEMU `classicmac-display` 32-bit scanout fast path:**
  - Add a little-endian `bswap32` per-tile comparison/copy path for `PIXMAN_b8g8r8x8`/`a8` guest surfaces (`display/classicmac-display.patch`), bypassing `pixman_image_composite32` on 32-bit Standard VGA desktops.

## 4.10.0 — Streamlined Mac Deletion & RetroBoot Virtual Printing (2026-11-25)

### Added

- **RetroBoot virtual printing (off by default):** Ported RetroBoot's virtual
  printer server (LPD on port 515, IPP on port 631, and AppSocket/JetDirect on
  port 9100) across macOS, Windows, and Linux. Turn it on per Mac in **Get Info
  → Printing** (macOS) or **Get Info** (Windows/Linux) and choose **System
  Default**, any installed host printer, or **Save as PDF** (`Printed PDFs`),
  with a **Print Test Page** button for instant verification.
- **Mac OS 9 automatic Desktop Printer setup (macOS):** When virtual printing
  is enabled for a Power Mac G4 booting from its hard disk, ClassicMac
  automatically ensures `ClassicMac Printer` is configured in Mac OS 9 (while
  preserving any existing user-created Desktop Printer).
- **Streamlined Mac deletion:** Added a direct **Delete…** button in the main
  window (plus **⌘⌫** / **Delete Mac…** on macOS and **Delete…** on
  Windows/Linux) with a single clear confirmation dialog showing the `.classic`
  folder's on-disk size and allowing running Macs to be shut down or stopped and
  moved to Trash / Recycle Bin in one step.

## 4.9.0 — RetroBoot 3.4 Parity, OS X Reliability, Checkpoints & In-App Updates (2026-11-25)

### Added

- **In-app update checker and verified in-place updater:** Check for new
  ClassicMac releases from **ClassicMac → Check for Updates…** / **About**
  (macOS) or **Check for Updates…** (Windows portable EXE & Linux AppImage)
  with 24-hour automatic checks, release notes, SHA-256 verification against
  `SHA256SUMS`, Developer ID signature verification on macOS, and atomic
  in-place replacement and relaunch.
- **Zero-cost Copy-on-Write Checkpoints:** Instant `clonefile` (APFS) /
  `FICLONE` & `--reflink` (Linux) / sparse (Windows) machine checkpoints with
  automatic **Fresh install** snapshots on Library import, **Pre-restore** and
  **Pre-recovery** backups, and a Platinum **Checkpoints…** manager.
- **Verified Mac OS X clean shutdown & restart:** Apple-menu keyboard shutdown
  with visual menu/selection/confirmation verification across Jaguar 10.2.8,
  Panther 10.3.9, and Tiger 10.4.11 (`Shut Down…` / `Restart` enabled for OS X
  across macOS, Windows, and Linux).
- **OS X NVRAM validation, RTC sync, and QEMU 10 flags:** Validates 8 KB flash
  banks with Adler-32 before launch, derives `-rtc base=...` from `XPRAM[0xEC]`,
  and enables `screamer.osx-codec=on`, `screamer.dma-lead-us=0`, and
  `via-pmu.osx-sleep=on` (Panther/Tiger).
- **Native DPI-normalized relative mouse tracking:** Adds `legacyMouseTracking`
  and `mouseDPI` (`Auto` or `100–100000`) matching RetroBoot's 200-DPI
  unaccelerated sensor model, plus `wheel-per-report=1` USB HID scroll pacing
  (`usb/retroboot-hid-wheel-per-report.patch`) when USB Overdrive is used on
  Mac OS 8.5–9.2.2.
- **Library catalog & transfer upgrades:** Supports `retroboot-thin-1` archives
  on macOS, 30 s bounded catalog fetch timeouts across macOS/Windows/Linux,
  catalog/template `recommendedSettings` (including Tiger/Panther RAM),
  sliding-window `TransferMeter` speed & ETA across download/verify/extract
  phases, and updated RetroBoot 3.2.0 curated edition notes.

### Fixed

- **Shared folders (`classicvirtio`):** Port `retroboot-folder-move.patch`
  (folder rename & Trash moves), `retroboot-names.patch` (`MAXNAME` NUL-byte
  bounds & Mac-name lookup), `retroboot-local-time.patch` (UTC timestamp
  preservation), and `retroboot-folder-finfo.patch` (folder Finder flags) into
  `shared/declrom` and `shared/ndrvloader`.
- **IDE software-reset spurious IRQ:** Port `startup/retroboot-ide-srst-no-irq.patch`
  so ATA `SRST` sets diagnostic registers without asserting `INTRQ` and lowers
  `bus->irq`.

## 4.8.1 — Classic Mac Compatibility, Radeon 32-bit Textures & MIT License (2026-11-25)

### Added

- Add root MIT `LICENSE` and document MIT licensing for original ClassicMac
  code and interop patches in `README.md` and `THIRD_PARTY_NOTICES.md` (#19).
- Add Quadra 800 startup floppy selection (`bootFromFloppy`) and write
  explicit Quadra PRAM `DefStartRec` bytes (`0x78..0x7B`) before launch so CD,
  NuBus Virtio floppy, and SCSI hard disk startup selection work reliably (#45).

### Fixed

- Fix Radeon 3D 32-bit textures rendering green on 16-bit desktops across QEMU
  11 and QEMU 10 OS X (`ati/classicmac-texture-swap.patch` by John-Michael
  Mulesa via PR #41, plus `osx/classicmac-texture-swap-qemu10.patch`) (#40).
- Fix Mac OS 8.6 multi-Virtio mounting and Finder hangs
  (`classicvirtio/macos86-multi-virtio-and-9p.patch`): preserve per-drive
  `dQDrive`, disambiguate `mtej` block driver names, prevent `device-9p`
  double-initialization and event flooding, stay within OpenBIOS's Forth
  dictionary budget, and wire user-CD Virtio mirroring with non-colliding PCI
  slots (`0xf`/`0x10`/`0x11`/`0x13`/`0x14`) (#42).
- Fix Quadra 800 System 7.5.x 20 MB drive limit and initialization/Sad Mac
  errors (`qfb/classicmac-q800-scsi-disk.patch`): switch default `scsi-hd`
  identity from Seagate `ST225N` to `IBM OEM DFMSS4F`, expose
  `MODE_PAGE_APPLE_VENDOR` on `TYPE_DISK`, and accept CCS length-6
  `MODE_PAGE_R_W_ERROR` in `MODE SELECT` (#45).
- Clarify the PowerPC G4 CPU setting label and comments to note disabling for
  Mac OS 8.5–8.6 (#11).

## 4.8.0 — RetroBoot 3.0 Parity & Quality Pass (2026-11-24)

### Added

- Port RetroBoot 3.0.0 parity updates: public RetroBoot download catalog
  (`System 7.5.5`, `Mac OS 9.2.1`, and `Mac OS X 10.4.11` editions) and GNU
  sparse 1.0 archive extraction (`CMachineArchive` / `sparse_tar.c`).
- Port RetroBoot 3.0.0 engine and guest-driver optimizations:
  `macio-ide.pio-status-drain`, ATAPI zero-byte abort IRQ, OHCI idle-frame
  batching (`pci-ohci.idle-frames`) and HID idle handling, QFB snapshot-mode
  consistency and slow-host Timer 2 hold, and classicvirtio folder-date and
  directory-cache patches (`shared/declrom`, `shared/ndrvloader`).
- Centralize release version in `VERSION` across CMake, macOS/Windows/Linux
  packagers, NSIS installer metadata, and CI workflows.

### Fixed

- Harden macOS, Windows, and Linux packaging and release verification: isolate
  Linux AppImage `DT_RUNPATH` and expand host-library exclusions; replace solid
  LZMA NSIS packing with fast `zlib` + `$LOCALAPPDATA` cached extraction, trim
  MSYS2 licenses to actually bundled DLLs, and deduplicate common DLLs; copy
  `shared/declrom` in `finish_runtime()`, strip AppleDouble metadata in macOS
  packaging, check all four helper bundles and `ClassicMac` `minos` in
  `verify-release.sh`, and preserve `notarytool` log output on failure.
- Harden browser VNC WebSocket authentication (`/websockify`), runtime socket
  directory permissions, QFB/Screamer/OHCI/Radeon/OS X engine fixes, native and
  PlatinumKit UI/input/accessibility/scaling behavior, and CI/doc hygiene.

## 4.7.0 — PowerPC Mac OS X Tiger (2026-11-17)

- Add a Power Mac G4 for OS X on macOS, Windows and Linux.
- Port the dedicated RetroBoot engine, Open Firmware, flash startup memory,
  native USB input and widescreen standard VGA driver.
- Install from your PowerPC Mac OS X installation disc. Shut down and restart
  through the guest’s Apple menu.

## 4.6.4 — Radeon cursor and Mac startup (2026-11-15)

- Import RetroBoot 2.0.2's Radeon cursor composition and clipping fix across
  macOS, Windows, and Linux engines, verified with synthetic cursor pixel tests.
- Separate tablet and Sungem network PCI slots/interrupts in the Mac launcher
  when ATI graphics and Tools are enabled.

## 4.6.3 — Windows and Linux desktop usability (2026-11-15)

- Browse the Library with search, system filters, current editions, hardware
  and download sizes. Name each Mac before downloading, pause and resume with
  visible progress, then start the installed Mac directly.
- Keep New Mac, Open Mac and Library in a consistent home toolbar. Compact
  windows stack the machine list and preview while keeping controls usable.
- Manage Macs with explicit choices to remove the list entry while keeping
  files, or move the machine folder to Recycle Bin/Trash.
- Reach shutdown, restart and confirmed Force Stop from Home, the guest window
  and its close action. Hung engines stop without waiting on their control pipe;
  quitting also handles multiple running Macs.
- Refresh media state immediately, improve accessible control names, and handle
  errors and guest shutdown safely across open dialogs.
- Add isolated UI regression flows, narrow-window checks, real download and
  guest validation, and before/after screenshots.

## 4.6.2 — RetroBoot 2.0.1 and live ATI/Quadra resize (2026-11-14)

- Import RetroBoot 2.0.1 CPU, VGA, Quadra, and Screamer timing fixes, including
  relative Power Mac VBL and Quadra reset improvements.
- Enable live guest desktop resizing on ATI Power Macs (640×480–1920×1440 via a
  firmware PCI display service) and Enhanced Video Quadras (with bounded
  gray-screen fill across widths and depths).
- Snap the native Platinum interface to whole-pixel physical zoom (`1×`/`2×`),
  respect work-area resize bounds, and hold the ADB shutdown chord longer for
  busy guests.
- Separate conflicting Windows ATI tablet/network interrupts when Tools is
  enabled.

## 4.6.1 — Windows DPI and live display reliability (2026-10-24)

- Track real Windows Per-Monitor V2 DPI scales (`100%`–`200%`), handle live
  DPI changes, and keep windows and dialogs within constrained work areas.
- Fix repeated live resizing on Standard Power Macs by invalidating prior
  dynamic modes in `qemu_vga.ndrv`, and fix physical-pixel clipping and
  fractional-origin rounding in the native guest viewport.
- Add persisted per-VM guest scale selection (`Sharp Pixels`, `1×`, `2×`,
  `Fit Window`) and remove the timed Return race from classic ADB shutdown.

## 4.6.0 — Native Windows and Linux desktops (2026-10-24)

- Replace Electron with the compiled C++17/Qt Widgets native desktop frontend
  on Windows and Linux, packaged as a single portable Windows EXE and Linux
  AppImage with embedded QEMU engines and runtime.
- Match 84 independent Mac control/window/font pixel comparisons at 1×/2× and
  672 glyph/advance checks, with sparse NTFS disks on Windows.
- Add System 7.5.5, Mac OS 8.1, and Mac OS 8.6 base editions to the Library.

## 4.5.0 — Portable Platinum desktop (2026-10-23)

- Windows ships as one portable EXE; Linux ships as one AppImage, with an
  optional DEB. Machine folders and preferences persist outside the executable.
- Ported the native Mac app’s measured Platinum control/window drawing and
  BDF bitmap glyphs. Added semantic bitmap labels, classic title widgets,
  zoom, resize and WindowShade; removed the host title/menu bars.
- Matched the Mac home’s machine list, preview, information and power layout.
  Open Mac and About are reachable alongside New Mac and Library. Media keeps
  disc, floppy, sharing and confirmed Force Off accessible in the window.
- Added deterministic source exports, independent native fixture checks and
  actual captured DOM control comparisons at 1× and 2×.
- macOS receives matching version metadata and keeps the qualified 4.4
  frontend/engines. Existing machines and Library images are unchanged.

## 4.4.0 — 2026-10-22

- Retire the remaining GXMetal catalog/provenance fields and dormant PowerPC
  video-driver transport. The emulated ATI Radeon uses Apple's Mac OS drivers.
- Replace the clean OS 9 Library image with an ATI-ready image containing no
  GXMetal extensions, startup items or diagnostics. Existing machines and
  immutable historical archives are preserved.
- Update current documentation and packaging instructions; remove obsolete
  GXMetal installation/status/compatibility guides.

## 4.3.0 — 2026-10-22

- A guided first-run wizard on macOS, Windows and Linux, from an empty library
  to your first Mac. It begins with a 30-year-old software and licensing
  responsibility acknowledgment, then offers pre-installed downloads or your
  own Mac OS CD image, and finishes with Start Mac or Start Installer.
- Recommended hardware defaults, saved installation media, inline download
  progress and recovery, and clear installation instructions reduce setup.
  Existing libraries open directly, and existing Macs can be imported.
- Hosts without usable Windows/Linux audio can still boot, using a silent
  backend for the session and a clear status message. Sound preferences stay
  saved for the next startup. Windows disk creation uses supported options.
- Windows/Linux retry a pre-boot display-port collision with fresh ports,
  avoiding a failed first boot or restart when another process claims a port.
- Newer Deluxe/SuperDeluxe catalog revisions retain ATI Radeon graphics
  without displaying an older edition's software descriptions.

## 4.2.0 — Original Mac OS 9 icons and Platinum VM windows (2026-10-19)

- Replace drawn icons with original Mac OS 9 Icon Services 16/32-pixel color
  and alpha artwork with full provenance manifests.
- Expand Platinum reference verification to active/inactive/WindowShade document
  frames, held title boxes, resize corners, and toolbar buttons at 1× and 2×.

## 4.1.1 — Quake III mouse capture, Radeon idle state and Screamer timing (2026-10-19)

- Route Power Mac USB mouse input for InputSprocket games with host pointer
  capture and release shortcuts while keeping Finder tablet input seamless.
- Initialize Radeon `WAIT_UNTIL` idle-clean state to prevent 150 ms `glFinish`
  stalls during Quake III intro playback, and pace Screamer DMA and queued
  codec volume updates.

## 4.1.0 — Windows and Linux desktop editions (2026-10-18)

- Introduce cross-platform Windows and Linux x64 desktop editions with native
  QEMU runtimes, Library downloads, Paste Text, authenticated local display,
  and Linux `virtio-9p` host folder sharing.
- Add reference-tested Platinum control artwork, system font metrics, and
  updated desktop documentation.

## 4.0.0 — 2026-10-18

- Stable release of the Platinum interface, native guest windows, Mac OS
  Library and emulated ATI Radeon introduced in the 4.0 previews below.
- Includes the startup timer, Cuda handshake and IDE reset fixes from Preview 3.
- Bundles The Iconfactory’s G4, Quadra 800 and Power Mac 7500 icons with
  permission, including both native sizes, original notices and readmes.
  Removing imported icon collections restores these built-in defaults.
- The macOS package defaults to version 4.0.0 and verifies bundled artwork.

## 4.0.0 Preview 3 — 2026-10-18 (local test build)

### Fixed

- Startup hangs RetroBoot found on slower or busy hosts, now safe to pair
  with the faster CPU: coherent VIA timers with the timer-2 calibration hold
  (Mac OS ROM timer calibration), the Cuda sync handshake hold and shift
  interrupt on access, and MacIO IDE soft reset completed on access. Twelve
  cold boots each of Deluxe v6 (ATI, including 36 busy host processes on 18
  cores) and Mac OS 9.2.1 (Standard) reached a responsive Finder with no
  hangs. See `docs/engine-4.0-via-timers.md` and
  `docs/engine-4.0-startup-races.md`.
- A guest screen draws its latest frame as soon as its window is visible
  again (the display link pauses while hidden or asleep).

## 4.0.0 Preview 2 — 2026-10-17 (local test build, unpublished)

### Added

- Each Mac's screen in a ClassicMac Platinum window instead of QEMU's Cocoa
  window: whole-number sharp scaling, safe-shutdown close box, zoom,
  WindowShade, Standard-card screens that follow the window, full screen,
  and a toolbar with Shut Down, Restart, Pause, Media, Paste Text and the
  graphics status. A classic checkerboard startup screen covers firmware
  until Mac OS draws, so black and OpenBIOS yellow never show.
- `-display classicmac`, RetroBoot's presenter backend ported to macOS
  (stream socket, shared-memory framebuffer, damage tiles, cursor messages,
  60 fps or the display's rate). QEMU's window stays available with
  `defaults write com.classicmac.emulator ClassicMacUseQEMUWindow -bool YES`.
- Quit offers to shut running Macs down safely first.

### Fixed

- Std-VGA hardware cursor pixels are delivered as ARGB.

## 4.0.0 Preview 1 — 2026-10-17 (local test build, unpublished)

### Added

- An Apple Platinum interface for every window, built on the new
  `PlatinumKit` (also builds for iPad): RetroBoot's MIT bitmap fonts compiled
  to pixel-square TrueType, measured Mac OS 8.1 control tables, Platinum
  menus with Mac OS menu tracking and MenuFlash, borderless windows with
  pinstriped title bars, close/zoom/WindowShade boxes, grow box and movable
  modal dialogs, default-button flashing and caution-alert beeps.
- The Mac OS Library: the catalog with curated SuperDeluxe, Deluxe, Mac OS
  9.2.1 and Copland editions, contents by category, older-version hiding and
  a classic download progress dialog.
- An emulated ATI Radeon R100 (from RetroBoot) as a per-Mac graphics card,
  driven by Mac OS 9's own ATI drivers with 3D on the host GPU through
  OpenGL 4.1. About This Mac reports the GPU drawing a running Mac's 3D.
  ClassicMac Display on the Tools disk applies the chosen size.
- Faster PowerPC emulation (RetroBoot's MMU-context, FPU and branch-cache
  patches): Quake III's demo rose from about 104 to 154 fps on an M5 Max.
- Get Info (⌘I) with General, Display and Sharing panes; New Mac; original
  machine icons; and optional use of The Iconfactory's classic icons from
  the person's own downloaded copy.

### Changed

- GXMetal, its Tools CD folder, status menu and release gates are removed.
- OpenBIOS keeps the screamer `sound-objects` list terminated, fixing an
  intermittent "Apple Audio Extension illegal instruction" at startup.
- Installer and CD starts always use the Standard card.

## Unreleased

### Added

- Added an iPad-only ClassicMac beta built on UTM SE's App Store-compatible
  QEMU threaded-code interpreter, with focused Quadra 800 and Power Macintosh
  G4 creation, branded app metadata and icons, and only the required m68k and
  PowerPC emulator frameworks.
- Added reproducible iPad archive and TestFlight upload scripts. The upload
  flow retrieves the configured App Store Connect Team API key into a
  protected temporary file, signs and validates the IPA, then uploads it.

### Changed

- Removed UTM's unused DXMT framework from the iPad bundle after App Store
  Connect flagged its private symbols during processing.
- The first iPad beta uses upstream UTM Classic Mac display devices and does
  not yet include GXMetal or the custom `nubus-qfb` device. It runs without JIT
  to remain compatible with TestFlight distribution.

## 3.0.1 — Unreleased

- Start New Machine with a recommended, ready-to-run Mac OS 9 download;
  return to the setup choice from either the download or manual install path.
- Default new Power Mac disks to 32 GB, using sparse storage that grows as
  files are written. Existing machines retain their disk capacity.
- Separate virtual disk capacity from download size and initial host storage
  when importing configured machines.
- Preserve empty APFS disk space explicitly and scan large empty regions
  faster while enforcing both expanded-size and initial-allocation bounds.

## 3.0.0 — 2026-09-10

### Added

- Download a configured Mac OS 9.2.1 machine with GXMetal 2.3.0 from
  mcchord.net, including resumable transfers, checksum/free-space checks,
  safe import, and a fresh machine identity.
- A simpler machine home with preview, Start/Show/Resume, known OS provenance,
  quick actions, and separate General, Display, and Sharing settings.
- A compact GXMetal status menu backed by real rendering activity, with
  native guest menu access and test/repair guidance.
- Explicit reviewed text paste from app, native guest, and browser controls,
  with paced keyboard entry, progress, cancellation, and common accented text.
- A shared media window for discs, Tools, Quadra floppies, recent images, and
  startup choice, with clear next-startup staging and safe floppy eject.

### Fixed

- Preserve settings and media changes staged while a machine is running across
  shutdown/restart, including explicit installer-disc and startup selections.
- Bundle verified exact-version macOS 15 runtime libraries instead of newer
  Homebrew builds that require a later macOS release.

### Validation

- 97 app tests, 13 native GXMetal tests, 83 Python graphics tests, and
  18 final media checks passed, along with packaging/template helper tests.
- Actual public download/import, OS 9 boot/input/clean shutdown, full guest
  GXMetal conformance, and native/browser UI checks passed.
- 13 bounded game scenarios across 10 titles completed with accelerated
  frames and zero fallback, queue, or transport faults. Scenario limits and
  retained historical quirks are detailed in `docs/3.0-validation.md`.
- App and DMG are Developer ID signed, Apple-notarized, stapled, and accepted
  by Gatekeeper. The release targets Apple Silicon and macOS 15 or newer;
  execution on a physical macOS 15 host was not part of qualification.

## 2.3.2 — 2026-08-28

### Added

- Added thin-provisioned raw hard disks with capacities through 120 GB. New
  images reserve their virtual capacity without consuming it on the host until
  the guest writes data.
- Installer-CD startup is now one-shot once the destination HFS/HFS+ System
  Folder is blessed. ClassicMac inspects Apple partition maps and volume Finder
  metadata after a clean restart or shutdown, saves hard disk as the next boot
  device, and leaves the installer disc inserted.
- Added a standalone GXMetal 2.3.0 package for upstream QEMU 11.0.2 and
  custom UTM builds. It includes a mountable HFS guest image, prebuilt
  MacBinary components, the matching Power Mac video NDRV, source, checksums,
  and a focused patch-and-copy helper.
- Promoted GXMetal to the top of the repository README with evidence-backed
  Quake III Arena, Cro-Mag Rally, Oni, Dark Vengeance, and conformance-test
  screenshots plus a concise guest-driver-to-Metal architecture overview.

### Changed

- Made GXMetal's QEMU transport test explicitly use a null audio backend and
  cover the portable non-ClassicMac relative-input path. GXMetal-enabled VGA
  devices now fail realization when QEMU extended registers are disabled,
  because the matching guest NDRV depends on that interface.

## 2.3.1 — 2026-08-28

### Fixed

- Preserved the accelerated Mac OS 9 hard-disk boot while making its Finder
  clock handoff stable for long-running and idle VMs. After QEMU atomically
  rebases instruction-counted startup time onto its real-time virtual clock,
  PowerPC `TB` reads and the decrementer now remain on that same clock source;
  the independent Apple-Silicon hardware-counter path that could drift into an
  interrupt storm has been removed.

### Changed

- Extended the disposable Mac OS 9 boot benchmark with an idle-soak gate. It
  verifies the architectural 25 MHz timebase across the idle interval, proves
  Finder still accepts input afterward, and retains the existing pause/resume
  continuity checks.
- The QEMU build now rejects any PowerPC runtime patch that reintroduces a
  direct host-counter timebase alongside QEMU's virtual-clock decrementer.

### Validation

- A fresh accelerated Mac OS 9.2 boot reached Finder in 26.321 seconds and had
  already completed the automatic real-time handoff. After 180.005 seconds
  idle, the measured timebase was 24,999,152 Hz and the Apple menu responded to
  input; a three-second pause advanced zero ticks, followed by 25,089,127 ticks
  during the first resumed second.
- A matched 2.3.0 boot reached Finder in 26.470 seconds. The corrected 2.3.1
  clock path therefore shows no measurable startup regression.
- The rebuilt QEMU patch stack and transport realization tests pass, along with
  all 39 Swift app tests.

## 2.3.0 — 2026-08-28

### Added

- Added a transactional enhanced Mac OS 9.2.1 installer-image builder. Starting
  from the verified stock Apple CD, it preserves the partition map, boot
  drivers, blessing, and pre-HFS blocks while integrating GXMetal 2.3.0, USB
  Overdrive, StuffIt Expander, DropStuff, Transmit, and the GXMetal test and
  renderer-selection tools into Apple's normal Installer package graph.
- Added **Force Quit Frontmost App…** to the running Mac and library Machine
  menus. It sends the classic Command-Option-Escape recovery chord from the
  host, so one application that stops yielding no longer requires powering off
  the whole virtual Mac.
- Added **GXMetal RAVE Selection**, a non-mutating guest probe that records the
  installed RAVE inventory and the engines selected by untouched and explicit
  QuickDraw 3D interactive renderers.

### Fixed

- Fixed Carmageddon II's race-start black screen. ATI-private UV vertex
  coordinates no longer incorrectly require the texture itself to use ATI's
  ARGB4444 storage format; valid ordinary RAVE textures now reach Metal.
- Fixed HAVOC's hardware-renderer restart. RAVE permits textures and bitmaps
  to be created before the first draw context; GXMetal now establishes the
  process generation before publishing those resources, so first-context
  setup no longer resets and erases HAVOC's 48 pre-created textures.
- Isolated non-finite clipped geometry in unflagged public-RAVE triangle lists.
  GXMetal drops only the affected independent triangle instead of permanently
  faulting the shared queue; explicitly flagged/homogeneous draws, strips,
  fans, lines, points, and malformed wire layouts retain strict validation.
- Aligned Gouraud Perspective-Z validation with textured draws: a finite value
  in the unused normalized-Z slot is accepted when reciprocal W supplies
  depth. Resource teardown is idempotent after a generation reset.
- Made game-sweep profile aggregation generation-aware, so a still-running
  renderer is combined with completed lifecycle generations instead of being
  overwritten by an earlier zero-draw reset summary.

### Changed

- Promoted the complete post-2.2.3 GXMetal, recovery, testing, and installer
  work as 2.3.0. All seven classic Mac components now carry matching numeric
  and display version resources.
- Hardened the Carmageddon II regression around the canonical media route:
  launch Virtual CD/DVD Utility first, use Open inside the utility, and select
  the Toast image in that dialog. Stable mounted-disc, main-menu, and six-point
  race-HUD gates replace Finder-open and fixed-delay assumptions.
- Added a saved-hardware HAVOC lifecycle route with semantic help/main/vehicle
  gates, a three-pixel in-scene HUD gate, scripted input, timed captures, and a
  separate short input proof so a loading transition cannot qualify as motion.

### Validation

- The exact signed-host Carmageddon II route reaches the race and remains
  coherent across six reviewed frames, with 4,289 direct frames, zero
  fallback, 1,015,895 accelerated draws, and no queue or transport fault.
- A separate end-to-end run with the packaged 2.2.4 guest driver and signed
  host completes the canonical Toast mount and race route with 3,926 direct
  frames, zero fallback, 969,630 accelerated draws, no queue or transport
  fault, a clean QEMU exit, and an unchanged source image.
- The new engine-selection probe records GXMetal first and Apple Software
  second; both an untouched interactive renderer and explicit best-choice
  renderer select GXMetal without changing global engine enablement.
- HAVOC's saved-hardware route repeatedly reaches a coherent cockpit and
  records millions of accelerated draws with zero fallback or queue/transport
  fault. The strict five-minute/lifecycle audit remains intentionally open:
  the demo can return to its promotion screen during a timed sortie, and that
  automation failure is not counted as a qualifying pass.
- The complete native GXMetal suite passes, including 47 VNC harness tests,
  7 Unreal Tournament input tests, 22 diagnostic decoder tests, and focused
  Metal coverage for ATI-private UV vertices, pre-context resource generations,
  Perspective-Z Gouraud vertices, idempotent teardown, and invalid-triangle
  isolation.

## 2.2.3 — 2026-08-27

### Fixed

- Prevented Carmageddon II from permanently faulting the GXMetal queue when a
  public RAVE Gouraud draw leaves its unused reciprocal-W field at zero while
  depth testing is active. The bounded old-guest OpenGL heuristic now requires
  usable reciprocal-W data before inferring homogeneous coordinates; explicit
  protocol-1.25 OpenGL draws remain strict, and mixed-sign legacy draws retain
  their compatibility path.

### Changed

- Added a silent Carmageddon II race regression that mounts the original Toast
  image through Virtual DVD-ROM/CD Utility, disables cutscenes, launches the
  installed RAVE application, and applies two delayed non-black gameplay gates.
- Clamped the game-sweep harness's final wait slice to the remaining deadline,
  avoiding a timing race when an evidence capture lands at the end of a wait.

### Validation

- The exact packaged 2.2.3 Carmageddon II regression reaches a coherent
  640×480 race from a fresh immutable clone. Both race gates report a 0.015029
  near-black fraction, twenty seconds apart, with no GXMetal queue or
  transport fault.
- The complete five-view Quake III regression and the parallel Bugdom, Future
  Cop, Combat Mission, and Weekend Warrior smokes all complete on the patched
  host with no queue/transport fault and unchanged source images.
- The complete native GXMetal suite, all 43 game-harness tests, and all 39
  Swift app tests pass. The signed app and DMG are notarized, stapled,
  Gatekeeper-approved, and pass mounted-image release verification.

## 2.2.2 — 2026-08-27

### Fixed

- Implemented the classic video-driver gamma contract used by Dark Vengeance
  and HAVOC. `cscGetGamma` now returns a persistent normalized 3×256×8 table,
  initialized to identity and refreshed by `SetGamma`, instead of reporting
  success with a null table that both games misread as a signed `-49`
  allocation.
- Corrected the period-RAVE notice contract exposed by Dark Vengeance.
  `QAGetNoticeMethod` accepts its callback and refCon outputs independently,
  and the selector-4 buffer notice is delivered synchronously from
  `RenderEnd` without advertising the broader unsupported composite feature.
- Hardened renderer and InputSprocket process ownership across clean exits,
  Force Quit, and same-boot relaunch. Retired CFM connections, timers,
  elements, and devices are released safely while non-rendering clients remain
  unable to reset an unpublished rendering packet.

### Changed

- Replaced the GXMetal artwork with the supplied cleaned 32×32 RGBA master.
  The deterministic resource generator applies the same complete 32/16-pixel,
  color/monochrome icon family to GXMetal, GXMetal Input, GXMetal Startup, the
  installer, GXMetal Test, and the AGL probe, with byte-for-byte build checks.
- Expanded the silent parallel game harness with persistent host/QEMU/input
  traces, read-only UT live-code probes, reusable Reality Bytes runtime
  tracing, pointer rehoming, and same-frame multi-pixel semantic waits.
- Added focused, reusable Dark Vengeance, HAVOC, Oni, Unreal Tournament, and
  five-view Quake III regressions plus a disk-composition helper for parallel
  immutable game bases.

### Validation

- Replayed the ten installed games on one immutable post-2.2.1 candidate and
  repeated five human-reviewed Q3DM1 views covering the arches, courtyards,
  statue, floor, walls, passage, lighting, and HUD.
- Dark Vengeance and HAVOC now reach coherent accelerated gameplay. Combat
  Mission completes a full mounted/disembark/GO turn and a separate
  recovery/relaunch route. Bugdom cleanly quits and relaunches; Future Cop and
  Weekend Warrior have separate recovery/relaunch evidence.
- The complete GXMetal native suite, 42 game-harness tests, 6 UT-probe tests,
  4 Reality Bytes trace tests, 22 diagnostic decoder tests, 3 PEF tests, both
  PPC video-driver contract tests, the warning-as-error guest build, and all
  39 Swift app tests pass.

## 2.2.1 — 2026-08-27

### Changed

- Promoted the complete 2.2 beta series to a stable release after rebuilding
  the app, QEMU transport, Tools CD, and every GXMetal guest component with
  final 2.2.1 version metadata.
- The native Cocoa VM window remains the default. Browser/VNC viewing remains
  an optional per-machine setting and is never required for ordinary use.
- GXMetal protocol 1.25 explicitly identifies complete ATI/OpenGL homogeneous
  draws while retaining bounded old-guest compatibility and strict public-RAVE
  validation. The ten-game ledger records the different qualification depths
  and remaining lifecycle/audio gaps instead of making a universal game claim.

### Validation

- The stable candidate retains the five-view Quake III regression, Myth II
  terrain/effects correction, Oni gameplay/input and first-process quit route,
  Unreal Tournament live Tempest route, and the public-RAVE gameplay evidence
  for Bugdom, Future Cop, Combat Mission, Weekend Warrior, and Cro-Mag Rally.
- Release gates cover the complete native GXMetal suite, warning-as-error
  PowerPC guest build and CFM-layout audit, QEMU transport checks, 39 Swift app
  tests, Developer ID signing, Apple notarization/stapling, mounted-DMG
  verification, and Gatekeeper assessment.

## 2.2.0 beta 3 — 2026-08-27

### Fixed

- Replaced per-vertex ATI/OpenGL coordinate guessing with a negotiated,
  whole-draw provenance flag. New guests explicitly identify transformed
  private OpenGL geometry, so Metal preserves signed reciprocal-W and
  clip-space Z consistently across every vertex while public RAVE draws retain
  their legacy depth rules. Older guests keep a bounded whole-draw fallback.
- Added Gouraud and textured Metal regressions for explicit and legacy
  homogeneous draws, mixed-sign eye-plane geometry, Myth II's no-Z terrain
  coordinates, clipped far-out geometry, and zero/nonfinite reciprocal-W.
  Protocol validation accepts the new flag only on triangle packets and
  rejects unknown flags and unsupported primitive combinations.
- Force Quit and same-boot relaunch now start a fresh GXMetal context/resource
  generation from the rendering owner's first context. The host atomically
  clears rendering and queue state while preserving cursor and InputSprocket
  state; generic input/probe connections remain read-only so they cannot
  overwrite an unpublished RAVE packet.
- Restored valid ATI OpenGL pointer-fan draws whose clip marker is zero. Quake
  III uses that form for ordinary world geometry; treating the marker as an
  enable bit caused missing floors, walls, pedestals, and other polygon-shaped
  gaps in the 2.2.0 betas.
- Kept Myth II's ATI-private, screen-space terrain vertices on the legacy RAVE
  depth path when depth and fog are disabled. The broader OpenGL homogeneous
  clipping path could otherwise clip the entire battlefield while leaving its
  units, HUD, foliage, and effects visible.

### Changed

- The muted game-sweep harness can now compare a current frame with any earlier
  named screenshot, optionally inside a crop, and fail when a game misses an
  expected visible transition. Built-in Bugdom, Future Cop, Weekend Warrior,
  Cro-Mag Rally, Quake III, and Unreal Tournament routes retain calibrated
  before/after gates.
- VNC automation now supports `F1` through `F12`, enabling game-native pause
  and menu controls such as Oni's F1 binding.
- Exact-beta-3 qualification now includes Combat Mission's visibly completed
  unit move, longer Future Cop gameplay/action and soak evidence, Oni's
  176-second coherent rendering route, and distinct Dark Vengeance/HAVOC media
  and application-memory controls that stop before creating a RAVE context.
- The Quake III gate keeps five human-reviewed Q3DM1 geometry views and adds
  named-frame transition plus cropped missing-surface assertions. Weekend
  Warrior now passes title → OS Force Quit → Finder → same-boot relaunch and a
  second-title soak on the exact signed candidate.
- The final protocol-1.25 candidate repeats all five Q3DM1 views with the exact
  packaged guest driver and signed QEMU. The spawn arches, courtyards, statue,
  pedestals, walls, floor, and forward passage are complete in every retained
  frame; all visual thresholds pass with direct presentation and zero fallback.
- Added reusable silent Cro-Mag Rally gameplay and Myth II transition routes.
  The current ten-game ledger now records Cro-Mag's accelerated race/input
  pass, Combat Mission's independently repeated Setup-to-Orders rendering
  pass, Unreal Tournament's current-driver menu gate, Dark Vengeance 1.2's
  retail-media blocker, and the isolated Myth II software/GXMetal comparison
  that localizes its black gameplay transition after blank texture-pool setup.

## 2.2.0 beta 2 — 2026-08-26

### Fixed

- Restored QEMU's native Cocoa machine window as the default viewer for both
  the Quadra 800 and Power Mac G4. Existing machine packages without an
  explicit viewer preference migrate to the native window automatically.
- Browser/VNC viewing is now an opt-in per-machine setting instead of the only
  display path. The **View in browser (VNC)** toggle appears during machine
  creation and under Viewer in machine settings, and takes effect on the next
  start.
- Start, restart, toolbar activation, screen-preview activation, and browser
  server cleanup now follow the selected viewer. Native machines do not start
  a VNC server; browser machines retain their private loopback-only noVNC URL
  across Power Mac restarts.

### Changed

- Release verification now requires both bundled emulators to contain the
  Cocoa backend, optional VNC/WebSocket support, and ClassicMac's native-window
  Command-key, secondary-click, and scrolling options.

## 2.2.0 beta 1 — 2026-08-26

### Changed

- The parallel game-sweep harness can now select either its silent null audio
  backend or the same buffered CoreAudio backend used by ClassicMac. The exact
  choice is recorded in session, run, result, event, and QEMU-command evidence
  so sound-sensitive startup failures can be tested as reproducible A/B pairs.
- GXMetal game-base preparation now reads the persisted General Controls
  resource while the cloned disk is already mounted. A verified disabled
  startup disk-check preference skips two redundant VM boots; release testing
  can force the full reboot verification with
  `GXMETAL_FORCE_DISK_CHECK_VERIFY=1`.
- Game smokes now close inherited Finder windows before coordinate-driven
  launches. Oni's two post-load corruption milestones share one scripted VM
  session, avoiding a duplicate boot, intro, and menu traversal.
- GXMetal now preserves independent OpenGL MIN, MAG, and mip filtering for
  both texture units. All six legal MIN modes select their exact nearest,
  bilinear, or trilinear Metal sampler behavior, MAG changes no longer erase
  mip state, and legacy RAVE Fast/Mid/Best presets retain their prior mapping.
  Temporary `QADrawBitmap` sampler changes restore the exact asymmetric
  primary-unit state afterward. Native Metal render/readback coverage uses
  distinct mip colors to verify base-only minification, trilinear blending,
  and asymmetric magnification through the real sampler bindings. The Mac OS
  9 AGL Probe now repeats those checks through accelerated Apple OpenGL and
  conditionally validates the advertised ARB unit-1 binding/state path, with
  explicit machine-readable coverage and pixel fields.
- GXMetal protocol 1.24 adds a separately negotiated draw-buffer-writeback
  command. `QAAccessDrawBufferEnd` now uploads only the validated dirty
  rectangle from the shared readback aperture, fences before that staging
  memory can be reused, and preserves the active target outside the rectangle.
- GXMetal Test now clears the draw buffer blue, writes a red 8-by-8 region
  through the public RAVE access API, and verifies the mutation through a
  second access, presentation, and framebuffer readback in both supported
  display pixel layouts.
- Draw-buffer reads now expose the pre-display-gamma render target so an
  unchanged read/modify/write round trip receives the gamma ramp exactly once
  at presentation. The portable renderer also invalidates the precise written
  VGA range so software fallback displays cannot retain stale pixels.

### Fixed

- Unreal Tournament preparation now makes only its copy-on-write clone
  writable while editing and locks the resulting sweep base again afterward.
  Immutable source images remain protected throughout preparation.

## 2.1.4 — 2026-08-26

### Added

- Diagnostic schema 1.0.28 records geometry-callback counts for the current
  private frame, each method's maximum per-frame count and frame number, and
  the first converted triangle to cross a generic 256-callback burst threshold.
  This preserves the exact transition primitive and viewport even when later
  submissions would overwrite the ordinary last-vertex snapshot.

### Changed

- The shortened Oni transition pair, accelerated AGL/conformance pair, and
  four public-RAVE game smokes now run from independent clones of one
  reboot-verified immutable base. rc23 completes Oni's formerly corrupt
  transition plus Bugdom, Future Cop, Combat Mission, and Weekend Warrior;
  its RAVE comparison workload is 10.34 times Apple Software RAVE.

### Fixed

- Corrected Apple's ATI/OpenGL private primitive-family mapping: slots 49/50
  are center-plus-contiguous-rim triangle fans, while slots 51/52 are triangle
  strips. Split-center and direct-flush fan layouts are normalized without
  reading residual PPC registers as callback arguments. Oni's four-vertex fan
  now emits `(v0,v1,v2)` and `(v0,v2,v3)` instead of connecting `v0,v1` to an
  unrelated residual pointer, the direct cause of repeated giant wedges.
- ATI triangle-list, fan, and strip callbacks reject unsupported OpenGL point
  and line polygon modes instead of silently rasterizing them as filled
  triangles.

## 2.1.3 — 2026-08-26

### Added

- Added public RAVE draw-buffer access and a synchronized host readback command
  with guest pixel packing, plus color-channel and depth-write masks.
- Added verified Apple ATI private-driver clear-state, synchronization, clear,
  and contiguous triangle-list entry points used by classic OpenGL.
- Added GXMetal AGL Probe, which requires an accelerated Apple OpenGL pixel
  format and verifies renderer identity, clear, every common filled OpenGL
  primitive (`GL_TRIANGLES`, strips, fans, quads, quad strips, and polygons),
  RGBA texture upload/sampling, source-alpha blending, depth ordering,
  `glReadPixels`, texture deletion, display preservation, and context teardown.
  A disjoint-triangle guard sample rejects the list-as-strip topology error
  that a single center sample would miss.
- Added a two-VM driver smoke manifest, a four-game semantic smoke manifest,
  read-only guest-result/trace extraction, exact pixel waits, held keys, paced
  drags, deterministic Virtio tablet input, dominant-color and inclusive RGB-
  range corruption assertions, parallel jobs, and per-game replay.
- Added signed-candidate base preparation and a General Controls automation
  that persistently disables the improper-shutdown disk check and verifies the
  resulting preference resource after reboot.
- Diagnostic schema 1.0.27 now captures public RAVE entry points, ATI private
  slot calls and arguments, per-callback OpenGL primitive masks and batch
  sizes, readback, transport state, context lifecycle, and bounded vertex/
  pointer snapshots for ATI contiguous/reduced triangles and the redundant
  geometry registers observed at its finish path, plus zero/nonzero clip-
  marker counts, method-48 count histograms, method-50 ABI branches,
  renderer-context resolution, private swap sequence, per-method triangle
  outcomes, and a first-suspicious-geometry record.

### Changed

- GXMetal protocol 1.23 retains the 8 MiB framebuffer-readback aperture, adds
  a bounded exact-rectangle command for disjoint QuickDraw regions and holes,
  and carries public RAVE `kQAPixel_RGB24` textures as tightly packed RGB
  bytes. Deep-Z contexts now use the host depth path instead of falling back,
  ATI's private RGBA byte layout is carried without channel rotation, and an
  explicit alpha-test-false value preserves OpenGL `GL_NEVER`.
- GXMetal Test exercises the expanded RAVE capability contract and persists a
  machine-readable result. AGL Probe and GXMetal Test can run concurrently on
  isolated clones before any slower game regressions.
- App bundling now signs and verifies a staged candidate before atomically
  promoting it. Release verification checks the bundled NDRV and its recorded
  GXMetal protocol-header hash in addition to QEMU and the Tools CD.
- The exact signed candidate completes Bugdom, Future Cop, Combat Mission, and
  Weekend Warrior smoke routes with direct presentation and zero fallback
  frames; Cro-Mag Rally and Oni render through the ATI/OpenGL path, and Unreal
  Tournament reaches its accelerated RAVE main menu with sound disabled in
  either windowed or fullscreen startup. The accelerated AGL core probe and
  in-guest conformance gate pass.

### Fixed

- Power Mac builds now automatically rebuild the committed video NDRV when the
  GXMetal protocol layout changes. This prevents a stale BAR contract from
  silently withholding the guest transport and forcing both RAVE and AGL to
  software.
- Legacy QuickDraw 3D applications that accidentally pass the RAVE linear-fog
  value through the QD3D fog API no longer render as nearly solid white. The
  compatibility path is restricted to the observed perspective-Z,
  normalized-depth, high-density signature; normal exponential-squared fog is
  unchanged.
- Fog now modifies RGB while preserving the fragment's source alpha, avoiding
  unintended changes to later alpha blending.
- ATI/OpenGL private state synchronization now translates the vendor block's
  alpha test, blend factors, depth test and write mask, fog parameters, color
  mask/dither, clear color/depth, and primary/secondary texture wrap, filter,
  and border state. The first private state call forces a complete supported
  snapshot instead of assuming Apple's defaults match GXMetal's. This retains
  the earlier Oni coplanar-menu fix and preserves `GL_NEVER` alpha rejection.
- Apple's ATI/OpenGL acquire/release, clear, and swap callbacks now follow
  their actual division of responsibility: slots 23/24 begin and end host
  work without implicit clears or presentation, slot 28 clears depth, and
  slot 29 presents the optional damage rectangle. Geometry callbacks resolve
  the public RAVE context from the ATI renderer object rather than relying on
  a process-global last context.
- ATI private dispatch slot 59 no longer treats its internal four-float state
  values as geometry. Slot 60 reconstructs a clipped pointer fan only when the
  GLD supplies a nonzero clip marker, then flushes the pending batch; ordinary
  zero-marker finish calls no longer redraw redundant register values.
- ATI multitexture stage discovery treats the vendor renderer's `Current=-1`
  convention as its primary texture binding, restoring Cro-Mag Rally's
  textured title and loading path.
- Apple's ATI/OpenGL filled-geometry callback families now use their exact
  ABIs and topology. Contiguous batches and GLD-reduced pointer triangles,
  triangle strips, triangle fans, quads, quad strips, and polygons are
  decomposed with correct winding. The paired dispatch+0x48 slots preserve
  the GLD's staged-polygon and finish distinction instead of unconditionally
  redrawing the redundant geometry arguments Apple leaves in registers. Each draw callback also
  honors the GLD's actual loaded-primary-texture parity so an untextured draw
  cannot sample a stale binding.
- Exact complex QuickDraw regions are rasterized into vertically merged,
  bounded rect lists and used consistently by Metal draw, clear, and present.

## 2.1.2 — 2026-08-25

### Added

- Expanded the Mac OS 9 GXMetal conformance app with real 256-triangle indexed
  Gouraud and textured batches plus pixel verification. The native Metal suite
  now also covers Perspective-Z above one, ATI source-color blending, and both
  observed ATI private-texture V-coordinate conventions under clamp sampling.
- Added an isolated ten-game compatibility campaign with immutable source
  images, independent writable clones, deterministic VNC interaction and
  screenshots, rolling GXMetal profiles, matched software controls, and source
  integrity checks. The harness now validates display-resize negotiation,
  sanitizes game names before passing them to QEMU, and can synchronize recipes
  on a material framebuffer change with recorded baseline/detected evidence.
- Rolling GXMetal profiles now report per-blend-mode draw distribution and
  translucent/zero-alpha vertex percentages for diagnosing composition faults
  in unfamiliar engines.
- Added a schema-derived Driver Trace decoder that emits persisted guest
  diagnostic snapshots as JSON and rejects layout/size mismatches.

### Changed

- The current ten-game sweep fully qualifies Future Cop on GXMetal, verifies
  accelerated 3D progress in Bugdom, Cro-Mag Rally, Weekend Warrior, and Combat
  Mission, and records reproducible pre-driver or matched-control blockers for
  Dark Vengeance, Myth II, Unreal Tournament, Havoc, and Oni. Combat Mission's
  full Chance Encounter setup rendering and sustained stability pass, while
  its input and turn execution remain under qualification.

### Fixed

- Large Gouraud and textured meshes no longer exceed Metal's inline vertex
  upload limit. Oversized batches use command-buffer-retained buffers while
  smaller draws keep the low-overhead inline path.
- Perspective-Z now maps the complete positive finite reciprocal-W range
  monotonically instead of collapsing values at and above one onto the same
  depth, preserving near/far ordering while keeping reciprocal-distance fog.
- ATI's classic OpenGL/RAVE compatibility path now accepts `SRC_COLOR` and
  `ONE_MINUS_SRC_COLOR` as source blend factors, preventing valid vendor draws
  from faulting the guest command stream.
- ATI private textures now distinguish the observed negative top-origin and
  nonnegative RAVE V-coordinate conventions per primitive. This removes
  clamp-induced texture stripes in Future Cop without regressing the negative-V
  path used by previously qualified software.
- RAVE Alpha1 bitmaps now use their packed one-bit, MSB-first row contract,
  including odd widths, row padding, and dirty subregions. They are expanded to
  host Alpha8 without changing the byte-per-texel layout of Alpha1 textures;
  this restores Combat Mission's complete 3D setup scene.

## 2.1.1 — 2026-08-24

### Changed

- Simplified the browser display with a compact toolbar, quieter status
  presentation, and sharper classic Mac pixels. Enlarged displays use
  whole-number scaling, while downscaled displays keep exact aspect ratios
  wherever the viewport permits.

### Fixed

- Reconnecting browser tabs now hold one stable waiting screen across retry
  attempts instead of alternating status copy and flashing transient noVNC
  display nodes.
- The waiting screen explains that the virtual machine may be shut down or
  restarting, points users back to ClassicMac to start it when needed, and
  reconnects automatically when the display returns.

## 2.1.0 — 2026-08-24

### Added

- Starting a virtual Mac now opens its display in the user's preferred web
  browser instead of creating a separate QEMU window. ClassicMac shows the
  private local URL with Open and Copy actions while the machine is running.
- Added a bundled, branded noVNC 1.7.0 client with Fit, Actual Size, Full
  Screen, sticky Command/Option/Control, and Escape controls.
- Browser input supports ClassicMac's secondary-click and scrolling helpers
  plus QEMU relative pointer capture for GXMetal/InputSprocket games.

### Changed

- Each VM now exposes its framebuffer through isolated HTTP and VNC WebSocket
  listeners bound exclusively to loopback. Browser tabs reconnect
  automatically while a Power Mac restart relaunches QEMU.
- Removable media and display configuration are changed while the machine is
  shut down; the SwiftUI app remains the control center for power, settings,
  live previews, and the browser address.

## 2.0.8 — 2026-08-24

### Fixed

- Corrected Quake III Arena Demo's reversed vertical mouse movement. ClassicMac
  2.0.7 negated Cocoa relative Y before GXMetal Input performed the existing
  QEMU-to-InputSprocket conversion, producing two inversions.
- Cocoa now forwards raw relative mouse Y unchanged, and GXMetal Input remains
  the single coordinate-system boundary. The normal seamless absolute pointer
  used by Mac OS is unchanged.
- QEMU build validation and GXMetal protocol tests now lock both sides of that
  contract: raw host forwarding and positive-down to positive-up guest mapping.

## 2.0.7 — 2026-08-24

### Fixed

- Quake III Arena Demo once again completes Q3DM1 loading and enters live
  play. The 2.0.3 dynamic-resource change retained a second guest-memory copy
  of every texture and bitmap, exhausting Quake's fixed classic-Mac
  application heap and ultimately faulting GXMetal on an unbound draw.
- Direct-color resources now upload without permanent guest shadow copies.
  Writable backing is allocated only when an application actually requests
  dynamic access with `kQANoCopyNeeded`, preserving dirty-region updates
  without making ordinary games pay twice for all texture data.
- Cocoa relative mouse Y is normalized from AppKit's bottom-left coordinate
  convention to QEMU's positive-down convention before GXMetal Input consumes
  it. Physical up/down motion now pitches Quake III in the matching direction.

## 2.0.6 — 2026-08-24

### Fixed

- Restored GXMetal Input's real InputSprocket movement and button elements.
  The coordinator-only 2.0.5 device could move Quake III's menu pointer but
  could not activate menu items, making a normal match impossible to start.
- Captured motion now travels as direct host-relative deltas instead of moving
  and recentering Mac OS's shared cursor. Quake III receives the device layout
  its Mac input loop expects, and vertical movement observes InputSprocket's
  positive-up coordinate contract.
- Host-side button edge latches preserve complete clicks that begin and end
  between guest polls. Short clicks now activate menus and fire reliably while
  held-button state remains coherent across release and reacquisition.
- Deleting a texture now flushes and invalidates every draw-context binding
  that references it before the host resource is destroyed. This prevents an
  ATI private draw from submitting an unbound textured packet and freezing
  Quake III at `AWAITING SNAPSHOT...` while Q3DM1 starts.

## 2.0.5 — 2026-08-24

### Fixed

- InputSprocket games now negotiate captured relative input through a
  coordinator-only GXMetal Input device. Mac OS's system mouse remains the
  sole source of movement and button events, eliminating the competing guest
  cursor streams that caused Quake III's host and guest positions to diverge.
- Relative motion is capability-routed to the ADB mouse while button
  transitions are mirrored coherently to both installed Mac mouse drivers.
  The seamless Virtio tablet remains selected for normal absolute input.
- Games that hide the guest cursor while a GXMetal context is active now enter
  relative capture automatically, including older titles that do not call the
  explicit GXMetal input handoff. Context teardown restores absolute input
  even after an abnormal game exit.
- ClassicMac hides its hardware-cursor layer throughout relative capture and
  restores it with the seamless pointer afterward, preventing a second cursor
  from appearing during play.

## 2.0.4 — 2026-08-24

### Added

- GXMetal now implements and advertises the QuickDraw 3D RAVE chromakey
  contract. Primary texture texels matching the configured 8-bit RGB key are
  rejected before texture operations, fog, blending, and depth writes, with
  native Metal and guest conformance coverage for both matching and
  non-matching colors.

## 2.0.3 — 2026-08-22

### Added

- Expanded GXMetal's public RAVE contract for games that have not been tested
  explicitly: one accelerated multitexture stage, dynamic texture and bitmap
  access, independent mip-level updates, perspective-Z, and positive X/Y
  bitmap scaling with nearest or linear filtering.
- Added deterministic support for Alpha1, RGB8_332, packed CL4, ACL16_88, I8,
  and AI16_88 resources, including odd widths, padded rows, alpha palettes,
  transparent indices, and dirty-rectangle uploads.
- Added an executable compatibility contract. GXMetal Test now checks every
  advertised capability while unsupported complex regions, offscreen/scaled
  contexts, deep Z, CSG, antialiasing, chromakey, channel masks, and Z sorting
  continue to fall back to Apple Software RAVE.

### Changed

- The GXMetal extension, InputSprocket bridge, startup companion, installer,
  and conformance app now share the exact supplied red-accented puzzle-piece
  M artwork at every classic icon depth and size.
- The original 32-pixel GIF is the canonical tracked artwork. The GXMetal
  package build verifies its SHA-256 and compares every generated icon-family
  payload across all five guest components, preventing future visual drift.
- Fresh Power Mac setup now includes an in-app four-step Mac OS installation
  guide and points directly to the GXMetal folder on ClassicMac Tools after
  the first hard-disk start. Default G4/Mac OS 9 starts keep the selected image
  on one native IDE path, eliminating duplicate installer-disc icons while
  preserving Installer's reliable source I/O. G3/Mac OS 8 compatibility starts
  retain their read-only Virtio startup mirror alongside the IDE source.
- GXMetal's installer now reports the exact driver, startup companion, and
  InputSprocket bridge it installed and gives an explicit restart/test path.

### Fixed

- Games can temporarily hand ClassicMac's seamless absolute pointer to
  captured relative input and restore it afterward. Display resizing updates
  the tablet bounds live so host and guest coordinates do not drift.
- Public multitexture now keeps each stage's reciprocal-W and texture
  coordinates independent, and perspective depth no longer changes ordinary
  RAVE Z-comparison semantics.
- Resource replacement, detach/delete, mip updates, palette alpha, Alpha1 bit
  order, packed CL4 nibbles, RGB8_332 channel expansion, and scaled bitmap
  clipping now match the documented RAVE behavior and tested software oracle.
- Tools CD builds reject stale GXMetal component bundles before packaging.
- A clean Mac OS 9.2.1 installation now completes from the selected startup
  image instead of stalling during its file copy. The verified path continued
  through first boot, the automatic Tools mount, GXMetal installation and
  restart, and a successful GXMetal Test run.

## 2.0.2 — 2026-08-19

### Changed

- ClassicMac's Shut Down command now uses the emulated ADB Power key and
  confirms Mac OS's native shutdown dialog. HFS/HFS+ volumes are cleanly
  unmounted, avoiding the recovery work that added roughly 5–6 seconds to the
  next tested Mac OS 9 startup. A 15-second forced-off fallback remains for an
  unresponsive guest.

### Performance

- PowerPC BAT updates now use QEMU's range-aware TLB invalidation instead of
  flushing hundreds of pages one at a time. On a clean controlled Mac OS 9.2
  image this reduced mean time to Finder from 28.82 to 26.78 seconds (-7.1%).
- Added a disposable-disk boot benchmark and documented an optional
  emulator-specific Extension Manager profile. The full profile saved another
  0.67 seconds in the tested universal Mac OS 9.2 install, so it is not applied
  automatically.

## 2.0.1 — 2026-08-19

### Added

- Added `GXMetal Input`, an InputSprocket bridge that exposes ClassicMac's
  seamless Virtio pointer to classic games as a standard relative mouse.
  Quake III's menu cursor now renders, tracks the host pointer one-for-one,
  and accepts clicks without requiring a separate USB mouse device.
- The GXMetal installer and Tools CD now install the RAVE driver, startup
  companion, and InputSprocket bridge as one versioned, rollback-safe set.

### Fixed

- Suppressed clear-only ATI private frames so Quake III's intro no longer
  alternates between the rendered movie and a solid orange frame.
- Implemented ATI private convex-fan draw method 54, restoring transparent
  overlays and other screen-space polygons instead of exposing the orange
  clear color through their missing geometry.
- Relaxed the GXMetal Test fog sample tolerance to account for the measured
  host gamma ramp while continuing to reject incorrect fog colors.

## 2.0.0 — 2026-08-19

### Added

- **Quake III Arena Demo now runs through GXMetal on Mac OS 9.** The RAVE
  compatibility layer implements the ATI private draw paths used by the game,
  including multitextured world geometry and lightmaps, while retaining the
  general QuickDraw 3D RAVE interface used by existing titles.
- Added opt-in host profiling for draw encoding, presentation, primitive mix,
  and ATI texture-coordinate work so future games can be optimized from
  measured bottlenecks instead of game-specific guesses.

### Changed

- The GXMetal guest library is now compiled with `-O2`, and its transport
  batches up to 32 packets or 256 KiB while preserving immediate flushes at
  synchronization boundaries. Quake III retains cross-call triangle batching
  at roughly 176 host draws per heavy frame.
- The Power Mac launcher gives QEMU's translated-code cache 512 MiB for large
  PowerPC games. Metal presentation is coalesced to a trailing 60 Hz console
  refresh without dropping the final completed frame.
- Completed Metal frames are copied into QEMU VGA memory, marked dirty, and
  published through the normal QEMU console. VNC captures, the ClassicMac
  manager preview, and the Cocoa machine window therefore receive the same
  framebuffer rather than separate renderer-specific overlays.

### Fixed

- Corrected Quake III blend modes, texture filtering, scissoring, gamma,
  multitexture coordinates, lightmap composition, and synchronization across
  its menu and in-game rendering paths.
- Moved the legacy ATI ARGB4444 texture-coordinate transform to the host behind
  a negotiated protocol feature, preserving compatibility with older GXMetal
  hosts while reducing work in supported Carmageddon II draws.
- Coalesced guest-to-host command traffic and QEMU display refreshes without
  weakening validation, queue bounds, dirty tracking, or software fallback.

### Performance

- A release-style `-O2` QEMU and GXMetal build sustained approximately 64–65
  FPS in the validated heavy `q3dm1` scene, with the observed long-run low
  remaining above 60 FPS. The same scene rendered correctly through VNC, and
  the production ClassicMac Cocoa path was separately validated through the
  Quake III main menu.

## 1.9.3 — 2026-08-18

### Changed

- GXMetal and its installer, startup companion, and conformance application
  now report version 1.9.3 throughout the bundled Tools volume.

### Fixed

- **Power Mac hard-drive starts no longer pause at a question-mark disk while
  ClassicMac Tools is mounted.** The PowerPC NDRV loader now redirects Mac
  OS's startup path to a Virtio block device only when the user explicitly
  selected a Virtio startup CD. A normal launch keeps the IDE hard drive as
  the startup disk while still mounting ClassicMac Tools through Virtio.
- Corrected combined Mac OS 9 resolution and color-depth switches by
  validating framebuffer pages against the requested display mode rather
  than the previous desktop mode. Games can enter their supported GXMetal
  mode from any supported ClassicMac launcher resolution.
- Corrected ATI-compatible 320x200 bitmap overlay scaling. Carmageddon II's
  minimap now appears at the software renderer's expected lower-right
  position and size while full-screen menu backgrounds remain unchanged.

## 1.9.0 — 2026-08-18

### Added

- **GXMetal Test now reports the installed GXMetal driver version.** The test
  reads version 1.9.0 from the RAVE engine that Mac OS actually loaded, includes
  it in both the PASS dialog and machine-readable result, and rejects a
  mismatched driver with explicit reinstall-and-restart instructions.
- Added a dependency-free headless VNC control and screenshot path for
  repeatable Mac OS 9 game validation without keeping the ClassicMac window in
  the foreground.

### Changed

- **Carmageddon II gameplay now remains above 60 FPS in the validated OS 9
  scenes.** Active-driving samples measured 73–81 FPS; a sustained 20-sample
  window measured 78.54 FPS minimum, 84.35 FPS average, and 100.75 FPS maximum.
- Adjacent compatible RAVE triangles are submitted in order-preserving batches
  that flush at every state, texture, orientation, ATI coordinate-mode, and
  synchronization boundary. Carmageddon II draw traffic fell from roughly
  1,300–2,500 packets per frame to 220–380.
- Metal texture resources now use a collision-safe hash table instead of a
  linear scan, reducing measured lookup work from roughly 170–195 probes to
  one in dense gameplay. Small host vertex arrays use stack storage rather
  than thousands of short-lived heap allocations.

### Fixed

- Added the ATI-compatible RAVE identity, private clear methods, texture
  formats, per-primitive coordinate handling, unbound-texture lighting, and
  dynamic `NoCopy` texture refresh behavior required by Carmageddon II.
- Corrected texture lifetime and resource reuse under long-running games,
  preventing stale textures and resource-table exhaustion.
- Preserved Carmageddon II menus, HUDs, videos, transparent geometry, and
  in-game texture orientation through the accelerated path.

## 1.8.1 — 2026-08-17

### Changed

- **ClassicMac Tools now mounts automatically and reliably on Mac OS 9.**
  Power Macs receive the bundled HFS image as a read-only Virtio block volume
  at cold start, using the proven classicvirtio loader instead of depending on
  an IDE tray media-change notification that Mac OS 9 accepted but never
  surfaced to Finder.
- Existing Power Mac configurations are migrated once to enable the new Tools
  volume, including 1.8.0 machines whose switch remained off after a failed
  live insertion. A later explicit off choice remains respected.
- The Power Mac machine window no longer offers the misleading live Tools CD
  action. Its settings explain that Tools mounts at startup and that installer
  CD boots defer it until the next normal hard-disk start. Quadra SCSI Tools CD
  behavior is unchanged.

### Fixed

- The PowerPC Virtio block NDRV now retries its bounded `diskEvt` notification
  until File Manager has mounted an auxiliary read-only volume. Previously its
  single early event could arrive before Finder was ready, leaving an otherwise
  valid Tools disk invisible.

## 1.8.0 — 2026-08-17

### Added

- **GXMetal brings host-accelerated QuickDraw 3D RAVE to Mac OS 9.** Its
  PowerPC CFM `tnsl` engine batches validated, versioned drawing commands to a
  paravirtual QEMU device, which renders them with Metal. The matching driver,
  one-click installer, and conformance/benchmark application ship together on
  the ClassicMac Tools CD.
- GXMetal now has a simple classic extension puzzle-piece icon with a metal M.
  A small 68K startup companion shows it in Mac OS 9's extension row while the
  RAVE driver retains the `shlb`/`tnsl` identity required for discovery.
- GXMetal accelerates Gouraud and textured geometry, Z buffering, alpha test
  and blending, depth fog, rectangular clipping/scissoring, bitmap uploads,
  double buffering, and the texture formats and sampling modes used by the
  initial Nanosaur validation target. Unsupported contexts remain available to
  Apple's software RAVE engine instead of being partially claimed.

### Changed

- GXMetal presents Metal output directly into page-aligned QEMU VRAM with a
  compute conversion for RGB555, ARGB8888, and RGB8888. A bounded CPU readback
  path remains automatic for embeddings that cannot share the framebuffer.
- A full 640x480 RGB555 present now marks 614,400 bytes of VRAM dirty instead
  of the complete 64 MiB aperture, a 109.23x reduction. Partial presents mark
  only their clipped contiguous span.
- Six runs of the 120-frame Mac OS 9 mixed texture/Gouraud conformance
  workload from exact Developer ID-signed applications measured 8.19x–14.95x
  versus Apple Software RAVE. The stable 1.8.0 candidate completed in 54,144
  microseconds through GXMetal versus 709,314 microseconds through software,
  a 13.10x speedup.

### Fixed

- Corrected the guest-framebuffer stride and visible-mode relationship that
  produced horizontal bands from Happy Mac through early startup after the
  1.7 graphics fast path.
- Preserved RAVE's submitted per-triangle orientation flag as metadata rather
  than incorrectly discarding flagged triangles, which had removed most of
  Nanosaur's submitted geometry.
- Reconstructed RAVE fog distance from `1 / invW` instead of using the
  normalized Z-buffer coordinate. This fixes Nanosaur scenes that were blended
  almost entirely to the pale fog color even though their HUD rendered
  correctly.
- Made GXMetal updates safe when the previous RAVE library is still open. The
  installer stages both files, converts old copies to hidden inert rollback
  files, and the new startup companion removes them on restart, preventing a
  duplicate engine from remaining in the active Extensions folder.

## 1.7.0 beta 3 — 2026-08-16

### Changed

- **QuickDraw graphics are 56% faster in the controlled MacBench 5
  comparison.** The signed-beta Graphics baseline of 9,078 increased to a
  two-run mean of 14,125, with the warm validation run reaching 14,765. The
  exact notarized release bundle scored 14,457, a 59% gain over the baseline.
- Power Mac graphics workloads now avoid unnecessary translated-code page
  walks when framebuffer writes cannot overlap generated code. Ambiguous and
  cross-page writes continue through QEMU's original locked invalidation path.
- The small victim-TLB scan retains its existing order and behavior while
  avoiding a compiler expansion that produced hundreds of outlined helper
  calls on Apple Silicon.

## 1.7.0 beta 2 — 2026-08-16

### Added

- **PowerPC G4 acceleration for Mac OS 8.6 and 9.** New Power Mac machines use
  QEMU's 7400 CPU model by default, while a per-machine compatibility switch
  retains the G3 model required by Mac OS 8.5.
- **Faster Power Mac display modes.** Power Macs can now start in Thousands or
  Millions of colors; Thousands is the recommended high-performance mode.

### Changed

- **QuickDraw graphics are 52% faster in the controlled MacBench 5 comparison.**
  The paired Graphics mean increased from 9,054 on the G3 control to 13,768
  with the beta's G4 and display acceleration enabled.
- Power Mac framebuffers scan out directly to the native macOS display path,
  avoiding repeated TCG dirty-page traps and redundant pixel conversion.
- The classic Mac cursor is composited by the host instead of being redrawn
  into guest video memory on every pointer movement.

## 1.6.1 — 2026-08-15

### Fixed

- **Mac OS 8.5 and 8.6 installation discs now boot on Power Macs instead of
  stopping at a black screen.** The Power Mac profile now matches the
  CUDA-based original iMac hardware those releases support, corrects CUDA
  timer and one-second-message behavior, and supplies the classic NVRAM and
  RTAS firmware interfaces expected by their Mac OS ROMs.
- **Older installation discs can reach their startup volume before Mac OS has
  initialized IDE.** ClassicMac exposes the selected CD through a read-only
  Virtio startup mirror, with fixes for OpenBIOS HFS loading, Apple partition
  maps on CD media, and Mac OS 8.5's PCI capability reads. The same disc
  remains available through the normal CD drive after Finder starts.

## 1.6.0 — 2026-08-05

### Added

- **A guided new-machine setup.** Creating a Mac is now a focused three-step
  flow for the model and file location, hardware and display, then installation
  media and folder sharing. A final summary makes the important choices easy to
  verify before the machine is created.
- **Safer immediate shutdown.** ClassicMac now warns that forcing off a running
  machine can lose unsaved guest work and recommends shutting down from inside
  Mac OS when possible.

### Changed

- **The machine library opens directly to an existing Mac.** ClassicMac selects
  the first available machine at launch and keeps a nearby machine selected
  after one is removed, instead of falling back to first-run messaging.
- **Machine details are easier to scan.** The header now summarizes memory,
  disk size, and display resolution, while the saved-screen preview is more
  compact so display settings remain visible in a standard-size window.
- **Display and configuration validation is consistent.** Names, resolutions,
  color depths, and model-specific limits are normalized in one place for both
  newly created and older machine files.

### Fixed

- Copying an installation disc whose filename matches existing media now
  creates a unique copy instead of silently reusing the older file.
- Turning off custom or enhanced video now keeps the stored resolution and the
  visible preset in sync.
- The new-machine window remains open when disk creation fails so the selected
  settings are not lost.

## 1.5.0 — 2026-07-18

### Added

- **Writable floppy disk images on the Quadra 800.** Attach a raw `.img`,
  `.dsk`, `.ima`, or `.raw` image in a machine's Media settings, or insert one
  while the Mac is running from **Mac → Floppy**. The bundled classicvirtio
  driver mounts the image as a removable disk and writes guest changes back to
  the host file.
- **Guest-coordinated floppy ejection.** Ejecting from the Mac menu asks classic
  Mac OS to flush and unmount the disk before QEMU detaches its image. Ejecting
  the floppy from Finder follows the same path, avoiding stale desktop volumes
  and lost writes.

## 1.4.0 — 2026-07-11

### Added

- **Mac-native menus for running machines.** The Mac menu now provides Pause,
  Resume, Restart, Shut Down, a state-aware ClassicMac Tools command, a Disc
  submenu, and Secondary Click and Scrolling. The View menu focuses on Full
  Screen, title-bar presentation, matching the Mac screen to the window, and
  smooth scaling. Raw QEMU consoles, backend identifiers, developer speed
  controls, and QEMU documentation are no longer exposed.
- **A permanent user-facing disc tray.** Both machine families keep a Disc
  drive available even when it starts empty, so a disc image can be inserted
  or ejected from the Mac menu without restarting the machine.

### Fixed

- **ClassicMac Tools now inserts and ejects reliably while a Mac is running.**
  The Power Mac's Tools drive previously landed beside the hard disk instead
  of on its optical IDE channel, so QEMU accepted a media change but Mac OS 9
  never saw the disc. Power Macs now use dedicated optical positions, while
  Quadras keep separate fixed SCSI positions for the Disc and Tools trays.
- **Power Macs still start correctly from a selected installation disc.**
  OpenBIOS probes only the primary optical position for CD startup. During a
  disc startup, ClassicMac temporarily gives that position to the selected
  disc and leaves Tools empty in the secondary position; normal hard-disk
  startups continue to put Tools first.
- **Disc errors are clearer and safer.** Menu actions target the exact Disc
  tray, keep implementation details in the log, and distinguish a busy drive
  from an image that cannot be opened or read.

## 1.3.0 — 2026-07-10

### Added

- **Borderless machine windows.** Choose View → Hide Title Bar or press
  Control-Option-T to remove the title, traffic-light controls, and titlebar
  separator for a clean guest-only window. The command becomes Show Title Bar
  while active and is also available from the machine's Dock menu.

### Fixed

- **Fullscreen now uses the complete drawable resolution.** The Cocoa display
  previously subtracted the screen's safe-area inset and could request a guest
  mode one titlebar-height shorter than the actual fullscreen content. It now
  reports the final content frame after the transition, opts the machine helper
  out of camera-housing compatibility mode, and leaves fullscreen sizing to
  AppKit.

## 1.2.1 — 2026-07-10

### Fixed

- **The Mac OS 9.2.1 install CD no longer stops at an Apple Audio Extension
  address error.** The failure requires a loaded second Tools CD and Sungem
  networking at the same time; either device alone boots normally. Networked
  Power Mac CD boots now leave the dedicated Tools tray empty at startup while
  keeping the drive available for manual insertion from the Machine menu after
  Finder appears.
- **Turning networking off now removes the emulated NIC.** QEMU creates each
  machine's default network adapter when no `-nic` option is supplied, so the
  old off path silently left networking enabled. ClassicMac now passes
  `-nic none` explicitly.
- **Power Mac tablet input now stays seamless while booting installer CDs.**
  The CD path used to ignore the enabled tablet setting, omit the classicvirtio
  driver loader, and fall back to a relative USB mouse that captured the host
  pointer. The loader installs the tablet NDRV and then resumes Open Firmware's
  selected boot device, so it can safely remain active while `-boot d` starts
  Mac OS 9.2.1 or 9.2.2 from CD.

## 1.2.0 — 2026-07-10

### Fixed

- **Mac OS 9.2.1 and 9.2.2 installations no longer freeze during file
  copy.** QEMU's MacIO IDE model could complete cached DBDMA I/O before
  classic Mac OS armed the synchronous wait for it, losing the wakeup and
  leaving Installer stuck forever around “About 4 minutes remaining.” The
  custom QEMU build now keeps the final DMA descriptor active for 1 ms before
  publishing IDE and DBDMA completion, matching the non-zero latency of real
  hardware. The same patch fixes a long-standing QEMU typo that sent ordinary
  hard-disk DMA reads through the ATAPI completion callback, latches the
  originating IDE unit for asynchronous completion, and adds focused trace
  events plus a headless install regression harness.

## 1.1.1 — 2026-07-09

### Fixed

- **Power Mac G4: tablet input no longer falls back to capturing the
  mouse.** QEMU treats whichever pointing device the guest touched last as
  "the mouse", and the `via=pmu` machine configuration includes a built-in
  USB mouse that steals pointer priority back from the virtio tablet as
  soon as Mac OS starts polling USB — so the window quietly returned to
  capture mode moments into every boot. With tablet input on, the Power
  Mac now runs as `via=pmu-adb` instead: the ADB mouse never re-asserts
  itself, so the tablet keeps priority once its driver loads, and ADB
  remains a working (captured) fallback for guests that can't run the
  classicvirtio driver, such as OS X or CD boots. With tablet input off,
  the machine keeps `via=pmu` and its USB mouse exactly as before.
- **No more "Press ⌃⌥G to release the mouse" window title in tablet
  mode.** With an absolute pointer nothing is captured, so the machine
  window now keeps its plain title while the mouse is inside it.

## 1.1 — 2026-07-05

### Added

- **Tablet input: the mouse moves seamlessly in and out of the machine
  window, no capture needed.** Both machines now present an absolute
  pointing device — classicvirtio's `virtio-tablet-device` on the Quadra
  800 and `virtio-tablet-pci` on the Power Mac G4 — so the host cursor maps
  directly onto the guest screen instead of being grabbed by the window.
  The bundled `declrom` and `ndrvloader` already carry the tablet driver,
  so nothing needs to be installed in the guest. Tablet input is on by
  default; a per-VM "Tablet input" toggle in the Hardware section falls
  back to traditional mouse capture if needed.

## 1.0.5 — 2026-07-04

### Added

- **Experimental macOS 15 (Sequoia) support.** The app no longer requires
  macOS 26 Tahoe: the Swift package targets macOS 15, the two Tahoe-only
  SwiftUI APIs are behind availability checks (the Start button falls back
  from Liquid Glass to `.borderedProminent`, and the toolbar spacer is
  skipped), `LSMinimumSystemVersion` is 15.0 for the app and helper bundles,
  and `build-qemu.sh` compiles QEMU with `MACOSX_DEPLOYMENT_TARGET=15.0`.
  Tahoe is unaffected — it keeps the same glass UI and the deployment target
  only lowers the minimum OS stamp. Support is experimental because the
  bundled Homebrew libraries (glib, pixman, libslirp, ...) are bottles built
  for the host OS; a bundle built on Tahoe is stamped for 15.0 but is only
  guaranteed Sequoia-clean when built on a macOS 15 machine.

## 1.0.4 — 2026-07-04

### Fixed

- **App icon out of "icon jail" on macOS 26 Tahoe.** macOS 26 draws any app
  that ships only a legacy `.icns` shrunken on a synthesized squircle
  backdrop, no matter how the icon artwork is shaped — 1.0.3's full-bleed
  `.icns` alone could not escape that. The app now also ships the icon in
  the Liquid Glass format: an Icon Composer document
  (`Resources/AppIcon.icon`, with the artwork extended to a full square
  layer) that `bundle-qemu.sh` compiles with `actool` into `Assets.car`,
  referenced from `CFBundleIconName`. macOS 26 renders that natively —
  single squircle, edge to edge — while older macOS keeps using the legacy
  `.icns`. Building the Liquid Glass icon needs Xcode 26; without it the
  bundle still builds and just falls back to the legacy icon.

## 1.0.3 — 2026-07-03

### Fixed

- **App icon no longer shrinks inside a grey border.** The checked-in
  `AppIcon.icns` had drifted to a version whose artwork only covered ~87% of
  the canvas; macOS renders undersized icon art on its own synthesized
  backdrop, producing a growing grey border around the icon with each
  regeneration. The original full-bleed master `AppIcon.png` is restored, the
  separate `.icns` copy is gone from the repo, and `bundle-qemu.sh` now
  generates the `.icns` fresh from the master PNG on every build so the two
  can never drift apart again.

## 1.0.2 — 2026-07-03

### Fixed

- **Power Mac drag-to-resize works again once a resolution has been saved in
  the guest.** Live window resizing on the Power Mac G4 stopped working as
  soon as a resolution was ever picked in the Monitors control panel: the
  Display Manager's re-probe (which the video driver triggers through a
  connect-change interrupt when the window is dragged) would revalidate the
  guest's *saved* display preference and stop, never adopting the
  window-sized mode. The bundled `qemu_vga.ndrv` now reports every other
  mode as invalid while a host window resize is pending, so the re-probe
  falls through to the driver's preferred configuration and the switch
  lands. Mode reporting returns to normal the moment the switch completes
  (or after ~10 seconds if no Display Manager is running), so the Monitors
  panel and boot-time resolution restore behave exactly as before. This
  also makes Resend Screen Resolution (Control-Option-R) reliable on the
  Power Mac.

## 1.0.1 — 2026-07-03

Quality-of-life update for the machine window: fullscreen is easy to leave and
the guest resolution can be re-requested on demand.

### Added

- **Fullscreen keyboard shortcut: Control-Option-F.** Toggles fullscreen from
  anywhere — including while the emulator has grabbed the keyboard and mouse,
  which is exactly what happens when a machine enters fullscreen. Previously
  the only shortcut was Command-F, which the guest swallowed in fullscreen,
  making it hard to get back out.
- **Resend Screen Resolution: Control-Option-R.** Pushes the current window
  size to the guest a second time, for the occasional case where the Mac
  misses the resolution-change request that accompanies a window resize (for
  example while the Display Manager is still starting up). Works on both the
  Quadra 800 and the Power Mac G4.
- **Both commands in the View menu** with their keyboard shortcuts shown, so
  they are easy to discover. The fullscreen item now reads "Enter Fullscreen"
  or "Exit Fullscreen" to match the window's current state.
- **Dock icon menu.** Right-click the running machine's Dock icon for
  Enter/Exit Fullscreen and Resend Screen Resolution — an always-reachable
  escape hatch even when the emulator window has captured all input.

### Changed

- The View menu's fullscreen shortcut changed from Command-F to
  Control-Option-F so that one combo works in every situation (Command
  shortcuts are delivered to the guest while input is grabbed).

## 1.0 — 2026-07-03

The first release of ClassicMac — the whole classic Mac OS era on Apple
Silicon.

- Emulates a **Macintosh Quadra 800** (68040) for System 7.1 – Mac OS 8.1 and
  a **Power Mac G4** (`mac99`) for Mac OS 8.5 – 9.2.2, on a custom QEMU 11.0.2
  build.
- Live window resizing on both machines: drag the window and the guest
  switches to that exact resolution.
- Enhanced Quadra framebuffer: any resolution up to 3840x2160, all QuickDraw
  depths including Thousands.
- Host folder sharing on both machines (classicvirtio + virtio-9p), with
  resource forks preserved.
- Working, clean sound: patched Apple Sound Chip (no idle buzz) and screamer
  (AWACS) on the Power Mac.
- Self-contained `.classic` machine documents — double-click to boot.
- Bundled guest-additions **Tools CD** (StuffIt Expander, Disk Copy, USB
  Overdrive, Transmit, ...), insertable at runtime.

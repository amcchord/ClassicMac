# Chapter 4: Mac OS Library & Downloadable Editions

The **Mac OS Library** installs prepared systems from System 1.1 through Mac OS X Tiger, plus Copland on macOS and Windows 3.11, 95 and 98 SE.

<p align="center">
  <img src="../screenshots/manual/library-410.png" width="760" alt="ClassicMac Mac OS Library window showing the Apple Pippin wizard button, search, category filter, edition details, and download controls">
</p>

> [!TIP]
> **Looking to play Apple / Bandai Pippin games?** Click the **`Apple Pippin…`** button in the top-right corner of the **Mac OS Library** window on macOS, Windows, or Linux to launch the guided 5-step Pippin Setup Wizard (copyright notices, Kinka 1.3 ROM download, live Archive.org Pippin game browser, keyboard/controller mapping, and automatic `.zip` -> `.iso` extraction). See [Chapter 13: Apple / Bandai Pippin Support](13-apple-bandai-pippin.md#guided-apple-pippin-setup-wizard).

---

## How the Mac OS Library Works

### Dual HTTPS Catalogs

When you open **Mac OS Library…** (`Command-Shift-L` on macOS, or **Library…** from the Home window), ClassicMac fetches two `schemaVersion: 1` JSON catalogs over HTTPS:

| Catalog | URL | Role |
| :--- | :--- | :--- |
| **ClassicMac Core Catalog** | `https://mcchord.net/classicmac/catalog-v2.json` | Core clean templates (`System 7.5.5`, `Mac OS 8.1`, `Mac OS 8.6 Base`, `Mac OS 9.2.1`), `Mac OS 9.2.2 Deluxe` / `SuperDeluxe`, and `Copland D11E4 Activities` |
| **RetroBoot Downloads Catalog** | `https://mcchord.net/retroboot-downloads/catalog-7.5.json` | Compact and Quadra Macs, Power Macintosh 7500, Power Mac G4, Mac OS X and Windows editions |

ClassicMac enforces a strict `1 MiB` (`1,048,576` bytes) cap per catalog, deduplicates entries by `id`, and warns you with a banner if one catalog is temporarily unreachable while still displaying editions from the other. Whenever a catalog entry includes a `thinArchive` object (`format: "retroboot-thin-1"`), ClassicMac automatically selects the smaller sparse-friendly thin archive instead of the legacy full-disk archive.

An unknown machine family is skipped. ClassicMac still validates recognized entries and any archive before installing it. If one catalog is unavailable, the other can still load. The **Show older versions** option reveals earlier revisions with the same base ID.

### Searching, Filtering & Version Visibility

- **OS Category Filter:** Narrow the list using the category menu: **All Systems**, **System 1–6**, **Windows**, **System 7**, **Mac OS 8**, **Mac OS 9**, **Mac OS X**, or **Copland**.
- **Search Bar:** Filter live by OS version, edition title, machine model (`Quadra 800`, `Power Mac G4`), tagline/summary, tags, highlights, or bundled apps and games (for example, searching `"Quake"` or `"ClarisWorks"`).
- **Latest Revisions First:** Older `-vN` revisions of the same edition family are hidden by default so you see only the newest release of each Mac. On macOS, check **Show older versions** beneath the list if you specifically need an earlier revision.
- **Name & Destination:** Before clicking **Download**, you can edit the **Name:** field (up to 100 characters) and pick any **Save in:** folder (defaulting to `~/Documents/ClassicMac` on macOS/Linux or `%USERPROFILE%\Documents\ClassicMac` on Windows).

---

## Resumable Downloads, SHA-256 Verification & Sparse Extraction

Large editions such as **Mac OS 9.2.2 Mega Deluxe** (`~4.22 GiB`) or **Mac OS X 10.4.11 Tiger Deluxe** (`~8.03 GiB`) are protected by a multi-stage transfer and extraction pipeline designed for reliability and minimal disk usage.

```mermaid
flowchart LR
    CAT["Fetch Dual HTTPS Catalogs (catalog-v2.json + retroboot-downloads/catalog-7.5.json)"] --> SPACE["Check Free Space (Cache + Sparse Required Bytes + 256 MiB Reserve)"]
    SPACE --> DL["HTTP Range Transfer to .tar.gz.part (Advisory .lock File)"]
    DL -->|Cancel or Pause| PART["Saved .tar.gz.part Ready to Resume"]
    PART -->|Resume| DL
    DL -->|100% Received| SHA["Streaming SHA-256 Verification (1 MiB Chunks)"]
    SHA -->|Mismatch| PURGE["Delete Corrupt .part & Report Error"]
    SHA -->|Verified| TAR["Strict Narrow Tar Extractor (GNU Sparse 1.0 + Zero-Block Skipping)"]
    TAR -->|macOS APFS| APFS["F_PUNCHHOLE Hole Punching"]
    TAR -->|Windows NTFS| NTFS["FSCTL_SET_SPARSE Allocation"]
    TAR -->|Linux Sparse FS| LINUX["Zero-Region Seek Allocation"]
    APFS --> BUNDLE["Write Clean config.json + template-info.json & Atomic Rename to .classic"]
    NTFS --> BUNDLE
    LINUX --> BUNDLE
    BUNDLE --> CP["Create Automatic Fresh install Checkpoint"]
```

### Partial Resume (`.tar.gz.part`) & Concurrency Lock

1. **Download Cache:** Archives stream into `<sha256>.tar.gz.part` inside ClassicMac's Downloads cache (`~/Library/Application Support/ClassicMac/Downloads/` on macOS, or the platform Qt cache directory on Windows/Linux). An advisory lock file (`<sha256>.lock` via `flock` / `LockFileEx`) prevents two windows from writing the same partial file simultaneously.
2. **Pause & Resume:** Clicking **Stop** / **Pause Download** keeps the `.tar.gz.part` file intact and switches the edition's button to **Resume** (or **Create Mac** once 100% downloaded). On resume, ClassicMac sends `Accept-Encoding: identity` and `Range: bytes=<offset>-`, verifying an `HTTP 206` status and an exact `Content-Range` header before appending. If a server ignores `Range` and replies with `HTTP 200`, ClassicMac restarts cleanly from byte `0`.
3. **Discard:** If you want to reclaim cache space before finishing a paused download, select the edition and click **Discard** (or **Discard Download**).

### Cryptographic Verification & Narrow Tar Security

Once the archive reaches `archiveBytes`, ClassicMac hashes the entire `.tar.gz.part` file in `1 MiB` chunks and compares the digest against the catalog's `sha256`. If verification fails, the corrupt cache file is deleted automatically so the next attempt downloads cleanly.

ClassicMac's archive extractor does not invoke shell `tar` and refuses path traversal, symlinks, device nodes, and unrecognized files:
- Compact Macs also accept `pram.img`, `floppy.img` and `floppy2.img`. The 7500 profile uses `nvram.img` and `pram.img`. Other allowed regular files include `config.json`, `disk.img`, `preview.png`, plus family-specific firmware (`Quadra800.rom` and `pram.img` for Quadra 800; `nvram.img` for Mac OS X; `bootrom.bin` and `nvram.bin` for Copland).
- Extracted `Quadra800.rom` and Copland `bootrom.bin`/`nvram.bin` files undergo additional SHA-256 and header validation.
- Template `config.json` files are rebuilt from supported hardware fields and `recommendedSettings` (for example, clamping `osx_ram_mb` to half or less of host physical memory where required), then atomically published as `<Name>.classic`.

### How a 32 GB Virtual Disk Uses Only Actual Used Blocks

Hard disk entries can declare both its logical `diskCapacityBytes` (for example, `2 GB` for 68k systems or `32 GB` for Power Mac G4 / Tiger) and its `requiredStorageBytes` on sparse-capable filesystems. ClassicMac supports **GNU sparse 1.0 PAX** extents (`cm_sparse_read_map` in `sparse_tar.c`) as well as scanning `1 MiB` chunks for all-zero blocks:

| Host Filesystem | Sparse Mechanism | Free-Space Budget Checked |
| :--- | :--- | :--- |
| **macOS (APFS)** | `fcntl(fd, F_PUNCHHOLE, ...)` releases zero extents and inter-extent preallocations | `requiredStorageBytes` + `256 MiB` reserve (+ remaining download if same volume) |
| **Windows (NTFS / ReFS)** | `DeviceIoControl(..., FSCTL_SET_SPARSE, ...)` + seeking past zero blocks | `requiredStorageBytes` + `256 MiB` reserve |
| **Linux (ext4, Btrfs, XFS, etc.)** | File seek past zero extents (disabled on `msdos`/`vfat` and `exfat`) | `requiredStorageBytes` + `256 MiB` reserve |
| **Non-sparse volumes (e.g., exFAT / FAT32 / HFS+)** | Full logical write | Full `installedBytes` + `256 MiB` reserve |

As a result, a clean **Mac OS 9.2.1** download with a `32 GB` logical startup disk occupies roughly `120 MiB` on APFS, growing only as you install software inside the guest Mac. Immediately upon installation, ClassicMac removes the cached `.tar.gz.part` and creates a **Fresh install** checkpoint (using instant copy-on-write cloning where supported; see [Chapter 11](11-checkpoints-updates-and-troubleshooting.md)).

---

## Complete Guide to Available Editions

ClassicMac 6.0.1 includes all 37 images from the December 18, 2026 RetroBoot 7.5 catalog alongside the ClassicMac catalog. To get Mac OS 9.2.2 Mega Deluxe v9, update ClassicMac, open **Library** and search for **Mega Deluxe v9**. Downloading a new edition creates a separate machine and leaves existing disks unchanged. Download sizes reflect the compressed archive. The Library calculates the required free space for your destination.

### Compact Macs, Power Macintosh 7500 and Windows

Choose **Library**, select the system and edition, choose a name and location, then select **Download**. These profiles use the supplied hardware settings. They do not offer guest networking, host folder sharing, removable media controls, printing or additional disks. Windows uses standard VGA, Sound Blaster 16 for 3.11 and 95, and ES1370 for 98 SE.

Compact Macs and the Power Macintosh 7500 need a model-specific Apple ROM. If you have the right to use it, choose **Download ROM** when prompted. ClassicMac downloads it separately from mcchord.net, verifies its size and SHA-256 digest, and saves it in the application support folder under `ROMs`. The ROM can be reused by other installations of that model. Canceling leaves the machine uninstalled. System 6.0.3 starts from the Classic’s built-in ROM disk. System 1.1 and the base System 3.2 edition start from floppies.

| Machine | Edition | Catalog ID | Download |
| --- | --- | --- | ---: |
| Macintosh 512K | System 1.1 (Macintosh 512K) | `system-1-1-v2` | 271.8 KiB |
| Macintosh Plus | System 3.2 (Macintosh Plus) | `system-3-2-v1` | 221.3 KiB |
| Macintosh Plus | System 3.2 Deluxe (Macintosh Plus) | `system-3-2-deluxe-v1` | 1.3 MiB |
| Macintosh SE | System 5.0 (Macintosh SE) | `system-5-0-v1` | 692.1 KiB |
| Macintosh SE | System 5.0 Deluxe (Macintosh SE) | `system-5-0-deluxe-v1` | 6.5 MiB |
| Macintosh Classic | System 6.0.3 (Classic Built-In) | `system-6-0-3-classic-v1` | 2.2 KiB |
| Macintosh Classic | System 6.0.8 (Macintosh Classic) | `system-6-0-8-v1` | 9.7 MiB |
| Macintosh Classic | System 6.0.8 Deluxe (Macintosh Classic) | `system-6-0-8-deluxe-v1` | 25.6 MiB |
| Macintosh Classic | System 7.1 (Macintosh Classic) | `system-7-1-v2` | 2.7 MiB |
| Power Macintosh 7500 | System 7.5.5 (Power Mac 7500) | `mac-os-7-5-5-ppc-v2` | 19.5 MiB |
| Power Macintosh 7500 | Mac OS 7.6.1 (Power Mac 7500) | `mac-os-7-6-1-ppc-v1` | 5.9 MiB |
| Power Macintosh 7500 | Mac OS 8.1 (Power Mac 7500) | `mac-os-8-1-ppc-v1` | 35.7 MiB |
| Power Macintosh 7500 | Mac OS 8.6 (Power Mac 7500) | `mac-os-8-6-ppc-v1` | 60.6 MiB |
| Power Macintosh 7500 | Mac OS 8.6 Deluxe (Power Mac 7500) | `mac-os-8-6-deluxe-v1` | 654.2 MiB |
| Windows PC | Windows 98 SE Deluxe with Encarta 98 | `win-98-deluxe-v9` | 2419.8 MiB |
| Windows PC | Windows 98 SE Mega Deluxe | `win-98-mega-deluxe-v5` | 2529.1 MiB |
| Windows PC | Windows 98 SE | `win-98-base-v4` | 309.1 MiB |
| Windows PC | Windows 95 OSR2.5 Deluxe with Encarta 97 | `win-95-deluxe-v5` | 1255.9 MiB |
| Windows PC | Windows 95 OSR2.5 | `win-95-base-v4` | 273.5 MiB |
| Windows PC | Windows 3.11 for Workgroups Deluxe | `win-311-deluxe-v4` | 181.2 MiB |
| Windows PC | Windows 3.11 for Workgroups Mega Deluxe | `win-311-mega-deluxe-v3` | 180.5 MiB |
| Windows PC | Windows 3.11 for Workgroups | `win-311-base-v3` | 38.6 MiB |

### System 7 (Quadra 800 · Motorola 68040)

These Quadra editions emulate a **Macintosh Quadra 800** (`68040` CPU, `2 GB` HFS disk, Ethernet networking with DHCP, and `128 MB` RAM).

<p align="center">
  <img src="../screenshots/manual/guest-sys755-quadra800.png" width="760" alt="System 7.5.5 running on an emulated Quadra 800 inside ClassicMac">
</p>

| Edition | Catalog ID | Download | Free Space Needed (Sparse) | What's Inside |
| :--- | :--- | :--- | :--- | :--- |
| **System 7.5.5 (Clean)** | `system-7.5.5-base-v1` | 19.6 MiB | 64 MiB + reserve | Clean System 7.5.5 with StuffIt Expander 5.5, Transmit 1.2, and Netscape Navigator 3.04 on a 2 GB disk. |
| **System 7.5.5 (RetroBoot)** | `mac-os-7.5.5-v2` | 10.5 MiB | 40 MiB + reserve | Fast-booting clean System 7.5.5 on a 2 GB disk with Ethernet & DHCP preconfigured. |
| **Mac OS 7.5.5 Deluxe** | `mac-os-7-5-5-deluxe-v4` | 316.6 MiB | 681 MiB + reserve | 23 classic 1990s 68k games, ClarisWorks 5, After Dark screensavers, retro web browsers, and utilities. |
| **System 7.1 Deluxe (Quadra 800)** | `system-7-1-deluxe-v1` | 216.7 MiB | 456 MiB + reserve | System 7.1 with software for the Quadra 800. |

### Mac OS 8 (Quadra 800 & Power Mac G4)

Mac OS 8.1 runs on the 68040 **Quadra 800** (introducing HFS+ support and the classic Platinum desktop look), while Mac OS 8.6 runs on the PowerPC **Power Mac G4** (`mac99`) with G3 CPU compatibility.

<p align="center">
  <img src="../screenshots/manual/guest-os81-quadra800.png" width="760" alt="Mac OS 8.1 running on an emulated Quadra 800 inside ClassicMac">
</p>

| Edition | Model | Catalog ID | Download | Free Space Needed (Sparse) | What's Inside |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Mac OS 8.1 (Clean)** | Quadra 800 | `mac-os-8.1-base-v1` | 34.7 MiB | 125 MiB + reserve | Clean Mac OS 8.1 with StuffIt Expander 5.5, Transmit 1.2, and Netscape Navigator 3.04 on a 2 GB disk. |
| **Mac OS 8.1 (Full)** | Quadra 800 | `mac-os-8.1-v3` | 43.5 MiB | 174 MiB + reserve | Clean Mac OS 8.1 with Platinum desktop, Ethernet & DHCP, Java, OpenDoc, and MacLink Plus on a 2 GB HFS disk. |
| **Mac OS 8.1 Deluxe** | Quadra 800 | `mac-os-8-1-deluxe-v3` | 209.1 MiB | 656 MiB + reserve | 23 classic Mac games (with automatic color mode switching from Thousands of colors), ClarisWorks 5, After Dark, and retro browsers. |
| **Mac OS 8.6 Base** | Power Mac G4 (G3 mode) | `mac-os-8.6-base-v1` | 54.1 MiB | 183 MiB + reserve | Clean Mac OS 8.6 with StuffIt Expander 5.5, Transmit 1.2, and Netscape Communicator 4.5 on a 2 GB disk. |
| **Mac OS 8.1 Mega Deluxe** | Quadra 800 | `mac-os-8-1-mega-deluxe-v1` | 579.1 MiB | 1348 MiB + reserve | Mac OS 8.1 with applications and games for 68k Macs. |

### Mac OS 9 (Power Mac G4 · PowerPC)

All Mac OS 9 editions use a `32 GB` sparse virtual disk on the **Power Mac G4** (`mac99`). Editions marked **ATI Radeon** arrive preconfigured with Apple's ATI Radeon 3D drivers (for accelerated QuickDraw 3D RAVE and OpenGL games) and **RetroBoot Display** for live window resizing up to `1920 × 1440`.

<p align="center">
  <img src="../screenshots/manual/guest-os9-mega-deluxe.png" width="760" alt="Mac OS 9.2.2 Mega Deluxe v9 running in ClassicMac 6.0.1 with the Launcher open">
</p>

| Edition | Graphics | Catalog ID | Download | Free Space Needed (Sparse) | Highlights & Bundled Software |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Mac OS 9.2.1 (Clean)** | ATI Radeon | `mac-os-9.2.1-ati-32gb-v4` | 79.1 MiB | 120 MiB + reserve | Fresh Mac OS 9.2.1 with Apple's ATI drivers on a 32 GB sparse disk—ideal as a blank slate for your own software. |
| **Mac OS 9.2.1 (Full)** | ATI Radeon | `os921-full-v5` | 197.4 MiB | 499 MiB + reserve | Clean Mac OS 9.2.1 with QuickTime 5, AirPort 2.0.4, USB Overdrive, RetroBoot Display, ATI Radeon 3D acceleration, and classic internet browsers. |
| **Mac OS 9.2.2** | ATI Radeon | `os922-full-v6` | 197.5 MiB | 509 MiB + reserve | Clean Mac OS 9.2.2 with QuickTime 6, AirPort, Classilla & iCab browsers, Acrobat 5, ATI 3D acceleration, and RetroBoot Display. |
| **Mac OS 9.2.2 Deluxe** | ATI Radeon | `os922-deluxe-v11` | 969.2 MiB | 1579 MiB + reserve | 16 classic games (including *Quake*, *Quake III Arena Demo*, *Marathon 2*, *Myst*, *SimCity 2000*, *Escape Velocity*, *Glider PRO*, *Crystal Quest*), **ACTION GoMac** (2s bar delay), **After Dark 4.94** (*Flying Toasters*), **Audion 3** (with faces, visualizers & Groove Salad preset), **SoundJam MP**, **Transmit**, **Speedometer 4.02**, **MacBench 5.0**, **Gauge PRO**, **USB Overdrive**, **IE 5.1.7**, sample QuickTime movies, and on-demand *Myst* disc mounting. |
| **Mac OS 9.2.2 SuperDeluxe** | ATI Radeon | `os922-superdeluxe-v8` | 1321.2 MiB | 2145 MiB + reserve | 59 classic games (including *Harry the Handsome Executive*, *Mighty Mike*, *Bub & Bob*, *Wolfenstein 3D*, *Angband*, *Nanosaur*, *Cro-Mag Rally*, *King's Quest VI*, *Civilization*, *SimTower*), **ClarisWorks 5.0**, **Claris Home Page 3**, **SoundEdit 16 2.0.7**, complete **After Dark** collection, **Audion 3**, **ACTION GoMac**, and classic utilities. |
| **Mac OS 9.2.2 Mega Deluxe** | ATI Radeon | `os922-mega-deluxe-v9` | 4319.0 MiB | 6939 MiB + reserve | 158 titles in eight Launcher tabs, including Battle Chess Enhanced, BBEdit Lite, Kid Pix Studio Deluxe and RoboWar. |

> [!TIP]
**Mega Deluxe v9 startup.** New downloads keep the PowerPC G4 and ATI Radeon and start with **ClassicMac Tools** ejected. Starting this edition with Tools mounted can stop Mac OS 9 while it loads extensions. If needed, insert Tools from **Media** after Finder opens and eject it before the next startup.

> In **Deluxe**, **SuperDeluxe**, and **Mega Deluxe**, a few older 2D games require 256 colors. Deluxe/SuperDeluxe game launchers switch color depth automatically when needed; in Deluxe, switch **Monitors** to 256 colors before launching *Prince of Persia*. Original shareware and demo limits in included classic titles remain intact.

### Mac OS X (Power Mac G4 or Power Mac G5)

PowerPC Mac OS X editions support both the **Power Mac G4** (`powerMacOSX`, **QEMU 10.0.13** `mac99,via=pmu` with OpenBIOS, `16 KiB` Core99 flash `nvram.img`, Screamer audio, Sungem Ethernet, and live-resizing `-vga std`) and the **Power Mac G5** (`powerMacG5`, **QEMU 11.1.50** `qemu-system-ppc64` with PowerPC `970fx` SMP, K2 SATA/ATA-100, up to `16 GB` RAM, live-resizing Standard VGA, and optional Radeon 9800 3D / Radeon 7000 graphics). For **10.3 Panther** and **10.4 Tiger** editions, choose **Model: Power Mac G4** or **Power Mac G5** right in the Library—and when **Power Mac G5** is selected, pick **Graphics: Standard**, **ATI Radeon 9800 (3D acceleration)**, or **ATI Radeon 7000** inline (ClassicMac automatically verifies or offers to download the matching Mac FCode card ROM after copyright confirmation, or you can change cards later in **Get Info → General Information**; Mac OS X 10.3 uses at most `2` virtual CPUs on G5).

<p align="center">
  <img src="../screenshots/manual/guest-osx-tiger.png" width="760" alt="Mac OS X 10.4.11 Tiger running inside ClassicMac 4.10.0">
</p>

| Edition | Catalog ID | Download | Disk | Recommended RAM | What's Inside |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Mac OS X 10.2.8 Jaguar · Period Edition** | `mac-os-x-10-2-8-jaguar-period-v1` | 535.6 MiB | 16 GB | 1024 MB (default) | Early Aqua 10.2.8 with Camino 0.7, VLC 0.6.2, BBEdit Lite 6.1.2, GLtron 0.70, and OnyX 1.3.1. |
| **Mac OS X 10.3.9 Panther · Period Edition** | `mac-os-x-10-3-9-panther-period-v1` | 1216.6 MiB | 16 GB | 1024 MB | Brushed-metal 10.3.9 Panther with Exposé, Camino 0.8.4, Smultron 1.1, VLC 0.7.2, Fugu 1.1.3, Maelstrom 3.0.6, and GLtron 0.70. |
| **Mac OS X 10.4.11 Tiger · Period Edition** | `mac-os-x-10-4-11-tiger-period-v1` | 1101.6 MiB | 32 GB | 1024 MB | Clean 10.4.11 Tiger with Spotlight, Dashboard, Camino 1.0, Audacity 1.2.6a, Smultron 1.2.5, VLC 0.8.4a, and GLtron 0.70. |
| **Mac OS X 10.4.11 Tiger Deluxe** | `mac-os-x-10-4-11-tiger-deluxe-v1` | 8029.4 MiB | 32 GB | 2048 MB (auto-capped to host RAM) | Loaded 10.4.11 Tiger with **iLife ’06**, **Quake III Arena**, period PowerPC games, creative tools, and screensavers. |

> [!IMPORTANT]
> Always shut down Mac OS X cleanly from the **Apple menu → Shut Down** inside the guest OS so its Mac OS Extended (Journaled) filesystem stays healthy.

### Copland D11E4 (macOS Only · Power Mac 7500)

**Copland D11E4** (`copland-d11e4-activities-v3`, ~35.5 MiB download, `512 MB` / `0.5 GiB` disk) boots Apple's unfinished 1996 Mac OS 8 rewrite on ClassicMac's dedicated DingusPPC **Power Mac 7500** (`PowerPC 601`, `32 MB` RAM, `640 × 480` at 256 colors) helper.

<p align="center">
  <img src="../screenshots/copland-d11e4.png" width="640" alt="Copland D11E4 desktop running on ClassicMac's Power Mac 7500 engine">
</p>

- **Included software:** Anarcho text editing, MineSweeper, Solitaire, GXSlidemaster, QuickDraw GX graphics demos, experiment guides, and a notebook (alongside System 7.5.3 on disk for Copland virtual memory).
- **Platform & feature notes:** Available on **ClassicMac for macOS** only (marked **macOS only** on Windows/Linux). Sound, networking, shared folders, removable media, ATI acceleration, Paste Text, and Browser Display are unavailable. If a Finder action hits an Apple developer assertion, ClassicMac displays **Continue Copland** in the Home window; use **Spaz → Shut Down** inside Copland for a graceful shutdown.

---

## Personalizing Mac Icons with The Iconfactory Packs

On macOS, ClassicMac includes classic Macintosh hardware artwork by **The Iconfactory**, used with permission, to draw the **Quadra 800**, **Power Mac G4**, and **Power Mac 7500** icons across the Home window, Library, and dialogs.

<p align="center">
  <img src="../screenshots/manual/icon-packs.png" width="600" alt="Iconfactory Icons dialog showing active Power Mac G4, Quadra 800, and Power Mac 7500 artwork">
</p>

Open **ClassicMac → Iconfactory Icons…** from the menu bar to inspect or customize icons:
- **Included artwork:** ClassicMac ships `.icns` assets extracted from Iconfactory collections (`G4 Side List View`, `800/8000 series`, and `7200+series/G3 Desktop`) inside the app's `Resources/Iconfactory` folder. Click **Show Licenses…** to open that folder in Finder and read the original collection readmes and licenses.
- **Add custom collections:** Click **Visit The Iconfactory** to download classic icon sets, then click **Add Icons…** and select the downloaded `.dmg` disk images or folders. ClassicMac mounts `.dmg` images read-only, preserves classic Macintosh resource forks using `ditto --rsrc --extattr` into `~/Library/Application Support/ClassicMac/Icons/`, decodes the `icns` resources (`il32`/`l8mk`, `is32`/`s8mk`, `icl8`/`icl4`/`ICN#`) from each folder's `Icon\r` file, and updates the icons live.
- **Restore defaults:** Click **Remove Added** to delete imported collections from Application Support and revert immediately to the bundled Iconfactory icons.

---

**Next:** [Chapter 5: Creating Custom Macs & Manual OS Installation](05-installing-your-own-mac-os.md) · **Previous:** [Chapter 3: Installation & First Run](03-installation-and-first-run.md) · **Contents:** [Manual Home](README.md)

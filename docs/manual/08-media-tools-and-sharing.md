# 8. Media Drawer, ClassicMac Tools CD & Shared Folders

Moving software, games, and documents into and out of a classic Mac works through six complementary systems in ClassicMac: the **Media** window (for optical disc images, physical CD/DVD drives, and floppy images), **Drag-and-Drop** onto the running guest window, a **Hot-Plug Writable USB Transfer Disk** (`usb-storage`), **Additional Hard Drives** (up to 4 extra `.img`/`.qcow2` drives in **Get Info → Sharing & Storage**), the bundled **ClassicMac Tools** disc (`ClassicMacTools.iso`), and **Shared Folders** (for live folder sharing between your host computer and the guest desktop across macOS, Linux, and Windows).

---

Compact Mac, Power Macintosh 7500 and Windows Library images use fixed startup media. The Media window and additional disks are unavailable on these profiles.

## The Media Window & Drive Differences

You can open a machine's **Media** window from:
- The **Media…** button (or right-click context menu) in the Home window
- **Machine → Media…** in the ClassicMac menu bar (or **Mac → Media…** in the native guest menu)
- The **Media…** button on the guest window toolbar or in Browser Display

Accepted image formats are **uncompressed raw** images: `.iso`, `.toast`, `.cdr`, `.img`, and `.raw` for CDs (plus `.bin`/`.cue` on Apple Pippin), and writable `.img`, `.dsk`, `.ima`, or `.raw` files for floppies. You can also attach a **physical host CD/DVD drive** directly via the **Use Physical Drive** / **Physical CD/DVD Drive** selector in **Media…** (`/dev/rdisk*` on macOS, `\\.\D:` on Windows, `/dev/sr*` or `/dev/cdrom` on Linux). ClassicMac keeps a list of up to **12 recent images** (`ClassicMac.RecentMedia.v1`), marking missing files with **Locate…**.

<p align="center">
  <img src="../screenshots/manual/media-quadra.png" width="400" alt="Media window for a Quadra 800 showing CD, ClassicMac Tools, Floppy Disk, and three startup choices">
  <img src="../screenshots/manual/media-powermac.png" width="400" alt="Media window for a Power Mac G4 showing CD, ClassicMac Tools, and Hard disk or CD startup choices">
</p>

### Quadra 800 vs. Power Mac G4 vs. Mac OS X vs. Pippin

Because real New World Power Macs dropped the floppy drive, Mac OS 9 handles IDE hot-plugging differently from 68k SCSI, and the Pippin is a diskless CD console, the **Media** window adapts to each machine family:

| Feature | Quadra 800 | Power Mac G4 (Mac OS 8.5–9.2.2) | Power Mac G4 (Mac OS X) | Apple / Bandai Pippin |
| :--- | :--- | :--- | :--- | :--- |
| **User CD-ROM (`cd0`)** | SCSI CD-ROM (`scsi-cd,scsi-id=3`, image or physical drive) | IDE CD-ROM (`if=ide,index=3` on disk boot; `index=2` on CD boot; Virtio-mirrored on G3 legacy profile; image or physical drive) | IDE CD-ROM (`if=ide,index=2`, image or physical drive) | MESH SCSI `scsi-cd` (`SONY CDU-8003A 1.9a`, ID `3`); auto-converts `.bin`/`.cue` -> `.iso` ([Ch. 13](13-apple-bandai-pippin.md)) |
| **ClassicMac Tools (`tools0`)** | Dedicated second SCSI CD-ROM (`scsi-id=4`) | Read-only Virtio block disk (`virtio-blk-pci`, node `classicmac-tools`) via `ndrvloader` (IDE `tools0` tray kept empty) | Not available | Not available |
| **Floppy Drive (`fd0`)** | Removable writable Virtio floppy (`nubus-virtio-mmio` + `virtio-blk-device,removable=on`) | Not available (New World Power Macs have no floppy controller) | Not available | Not available |
| **Startup Options** | **Hard disk**, **CD**, or **Floppy** (written to Quadra PRAM `DefStartRec` bytes `0x78..0x7B`) | **Hard disk** or **CD** | **Hard disk** or **CD** | Always boots from ROM / CD (`bootFromCD` toggled automatically when inserting/ejecting) |
| **Changes While Running** | **Live hot-swap** via QMP (`query-block` / `eject` / `blockdev-change-medium`) | **CD (`cd0`) live hot-swap** via QMP; **ClassicMac Tools (`tools0`) staged for next startup** | **CD (`cd0`) live hot-swap** via QMP | **CD (`cd0`) live hot-swap** via QMP (`DEVICE_TRAY_MOVED` + `blockdev-change-medium`) |

### Boot from CD / Floppy & Installer Auto-Switch

- Selecting **CD** (`bootFromCD: true`) or **Floppy** (`bootFromFloppy: true`) under **Start up from:** boots the Mac from that medium on the next startup. On Quadra 800, `applyQuadraBootPRAM` writes the selected device record (`0xffffffdc` for CD, `0x00000ca0` for Virtio floppy, `0xffffffdf` for SCSI hard disk) directly into `pram.img` before QEMU starts.
- Ejecting the currently selected startup disc automatically switches **Start up from:** back to **Hard disk** so the machine is never left pointing at an empty tray.
- After installing Mac OS onto a blank hard disk from a CD, ClassicMac inspects the hard disk on clean shutdown (`MacDiskImage.hasBlessedSystemFolder`) and automatically switches `bootFromCD` back to `false` once a blessed `System Folder` is present—leaving the CD inserted while booting from your new hard disk next time.

### Live Eject & Hot-Swap Without Rebooting

When any QEMU-backed machine (**Quadra 800**, **Power Mac G4**, **Mac OS X**, **Power Mac G5**, or **Apple Pippin**) is running and not paused, the **Media** window communicates directly with QEMU over QMP (`query-block`, `blockdev-open-tray`, `eject`, `blockdev-change-medium`) and watches `DEVICE_TRAY_MOVED` tray notifications:

- **Clean Eject & Mount Flow (Mac OS 8/9 & Mac OS X):** Inserting an ISO (or selecting a detected physical CD/DVD drive) into an empty or open optical tray (`cd0`) mounts it immediately inside Mac OS 9 and Mac OS X Finder without rebooting. When Mac OS has a disc mounted, the guest locks the ATAPI/SCSI tray (`locked: true`); ejecting the disc from the guest desktop (drag to Trash, **`⌘Y`** in Mac OS 9, or **`⌘E`** / **`⏏`** in Mac OS X) unlocks and opens the virtual tray so you can click **Eject** or **Replace…** cleanly.
- **Polite Lock Check & Force Eject / Replace:** If you click **Eject** or **Replace…** while Mac OS still holds the tray locked, ClassicMac first sends a polite `blockdev-open-tray(force: false)` request. If the guest keeps the disc mounted, ClassicMac warns you and offers **Force Eject** or **Force Replace** rather than yanking a mounted volume silently.
- **Power Mac G4 ClassicMac Tools & G3 Virtio Profile:** On Power Mac G4, `ClassicMac Tools` is attached as a read-only Virtio volume (`classicmac-tools`), so toggling **ClassicMac Tools** saves for the next startup (showing both the currently attached disc and **Next startup:**). On legacy Mac OS 8.5/8.6 Virtio-only boots started with no IDE `cd0`, CD changes also save for the next startup.
- **Safe Writable Floppy Eject (Quadra 800):** You cannot replace a mounted floppy directly—**Choose… / Replace…** stays disabled until you click **Eject**. Clicking **Eject** sends `blockdev-open-tray(force: false)` and polls `query-block` every `250 ms` for up to **12 seconds** while waiting for the `classicvirtio` guest driver to flush buffered writes and release the volume. ClassicMac **never** force-ejects a busy floppy; if Mac OS is still writing to it, eject the floppy icon from the guest Finder desktop (drag to Trash or `Command-Y`) first.
- **Paused Guard:** Live media changes are blocked while a machine is paused so the guest can complete pending disk flushes safely.

---

## Drag-and-Drop onto a Running Guest Window

While any QEMU-backed Mac is running, you can drag files, folders, or disk images directly from Finder, Windows Explorer, or your Linux file manager onto the guest screen window:

- **Optical disc images (`.iso`, `.toast`, `.cdr`, `.bin`/`.cue`):** Inserts or replaces the optical disc (`cd0`) live via QMP (respecting the same polite tray-lock check as the **Media** window).
- **Raw disk images (`.img`, `.dsk`, `.raw`):** On USB-capable Power Macs (**Power Mac G4** non-legacy, **Power Mac G4 — Mac OS X**, and **Power Mac G5**), ClassicMac lets you choose between inserting the image as a CD (`cd0`) or attaching it live as a writable **USB Transfer Disk** (`usb-storage`). On Quadra 800, `.img`/`.dsk`/`.raw` images can mount as CD or floppy media via **Media…**.
- **Regular files & folders:** If a **Shared Folder** (`sharedFolderPath`) is configured for the machine, ClassicMac copies the dropped files/folders directly into your Shared Folder (skipping symbolic links for safety) so they appear immediately on the guest desktop volume. If no Shared Folder is configured—or on **Power Mac G4 — Mac OS X**, which does not use Virtio 9p—ClassicMac displays a helpful prompt guiding you to configure a Shared Folder or attach a **USB Transfer Disk**.

---

## Hot-Plug Writable USB Transfer Disk (`usb-storage`)

On **Power Mac G4** (standard non-legacy mode), **Power Mac G4 — Mac OS X**, and **Power Mac G5**, you can hot-plug a writable virtual USB disk while the Mac is running—ideal for moving files into or out of **Mac OS X Tiger** (where Virtio 9p Shared Folders are unavailable) or Mac OS 9 without shutting down or burning ISO images:

1. While the Mac is running, open **Media… → USB Transfer Disk** (or **Mac → USB Transfer Disk…** on macOS).
2. Choose **Attach Disk Image…** to select an existing raw writable image (`.img`, `.dsk`, `.raw`), or click **Create Blank USB Disk…** to create a fresh writable transfer disk image (such as a `256 MB` sparse raw image).
3. ClassicMac attaches the drive live over QMP (`blockdev-add` node `cm-xfer-disk` + `device_add usb-storage` id `cm-xfer-usb`, `removable: true`, read/write) on a dedicated non-colliding USB bus (`usb-bus.0` on Power Mac G4, `osx-usb.0` / `osx-hub` port `3.3` on Power Mac G4 OS X, or `usb-bus.2` on Power Mac G5).
4. Initialize the blank disk once inside the guest if needed (HFS+ or MS-DOS FAT in **Disk Utility** or **Drive Setup**), copy your files, and **eject the volume inside the guest Finder first** before clicking **Eject USB Transfer Disk** in ClassicMac so all writes flush cleanly before QMP executes `device_del` / `blockdev-del`.

*(Hot-plug USB Transfer Disks are session-only and are not persisted in `config.json`; they detach cleanly when the machine shuts down. Unavailable on Quadra 800, legacy `useVirtioDisk` Power Mac G4, Apple Pippin, and Copland.)*

---

## Additional Hard Drives (`extraDiskPaths`)

In addition to your Mac's primary startup `disk.img`, you can attach up to **4 extra hard drive images** (`.img`, `.dsk`, `.raw`, or `.qcow2`) on **Quadra 800**, **Power Mac G4**, **Power Mac G4 — Mac OS X**, and **Power Mac G5** (unavailable on Apple Pippin and Copland D11E4):

- **Where to configure:** While the Mac is shut down, open **Get Info… → Sharing & Storage** and click **Add Disk Image…** (or **Remove** beside an attached drive). Attached extra drives are also displayed cleanly inside **Media…** and counted in **About This Mac**.
- **Supported formats:** ClassicMac detects `.qcow2` automatically (`format=qcow2`) and attaches all other extensions as `format=raw`, rejecting duplicates, empty/control-character paths, and collisions with the primary startup disk.
- **Device attachment:** Extra drives attach on non-colliding controller slots alongside your startup disk:
  - **Quadra 800:** `scsi-id` `1`, `2`, `5`, `6` (`0` = boot disk, `3` = CD, `4` = Tools).
  - **Power Mac G4:** IDE `index=1` + `virtio-blk-pci` (`addr=0x15..0x17`) in standard mode, or `virtio-blk-pci` (`addr=0x15..0x18`) in legacy `useVirtioDisk` mode.
  - **Power Mac G4 — Mac OS X:** IDE `index=1` & `index=3` plus `usb-storage` on `osx-usb.0` (`osx-hub`) for drives 3 and 4.
  - **Power Mac G5:** K2 SATA (`bus=sata.1`), K2 ATA (`ide.2,unit=1`), and `usb-storage` on `usb-bus.2` for drives 3 and 4.

---

## The `ClassicMac Tools` Volume (`ClassicMacTools.iso`)

ClassicMac bundles a custom **32 MiB Apple Partition Map + standard HFS** disc image (`ClassicMacTools.iso`), built reproducibly by `scripts/build-guest-cd.sh` from `guestcd/manifest.tsv`. Using an Apple Partition Map ensures both 68k Quadra ROMs and PowerPC Macs mount it natively. Every archive on the disc is **pre-expanded on the host** using `unar` and written with `hfsutils` (`hcopy -m`) so classic Mac resource forks and Type/Creator codes are already intact—meaning every utility is ready to run without needing an archiver first.

### Auto-Insertion & Behavior

- **Power Mac G4:** Enabled by default (`toolsCDInserted: true`, governed by one-time migration marker `toolsDeliveryVersion: 1`). **Mac OS 9.2.2 Mega Deluxe v9** starts with Tools ejected to prevent a stall while loading extensions. For that edition, insert Tools after startup and eject it before restarting. On hard-disk boots, `ClassicMacTools.iso` mounts automatically as a read-only Virtio disk (`classicmac-tools`) alongside your desktop volumes. While booting from a **user CD or installer CD** (`bootFromCD: true`), ClassicMac automatically defers Tools until your next hard-disk boot so installers never confuse the Tools volume with an install disc.
- **Quadra 800:** Off by default on new VMs, or toggleable anytime in **Media → ClassicMac Tools** (`Insert` / `Reinsert` / `Eject`), mounting on dedicated SCSI ID 4 (`tools0`).

### Complete Tools Inventory

Every item included on `ClassicMacTools.iso` (`guestcd/manifest.tsv` and `scripts/build-guest-cd.sh`):

| Item on `ClassicMac Tools` | Target Guest OS / Arch | What It Does & How to Use It |
| :--- | :--- | :--- |
| **Read Me** | All (SimpleText `TEXT`/`ttxt`) | Quick-reference instructions for every tool on the disc. |
| **ClassicMac Display** | Power Mac G4 (Mac OS 9 + ATI Radeon) | Contains ` ClassicMac Display Startup` (`INIT`/`CMds`) and `ClassicMac Display` (`appe`/`CMds`). Drag both onto your closed `System Folder` so Mac OS 9 switches from ATI's `640 × 480` default to your chosen resolution at startup. |
| **Apple HD SC Setup (patched)** | 68k (System 7.0 – 7.6) | Apple's formatter patched to remove the Apple-OEM drive check so you can initialize blank QEMU SCSI hard disks on System 7.x. *(Use Drive Setup on Mac OS 8.1+ for HFS+.)* |
| **Lido 7.56** | 68k + PPC (System 6 – Mac OS 9) | Universal third-party SCSI/IDE disk formatter—reliable fallback if Apple's formatter refuses a disk. |
| **StuffIt Expander 5.5.sea** | 68k + PPC (System 7.1.1+) | Self-extracting installer for **StuffIt Expander 5.5**, essential for unpacking `.sit`, `.hqx`, and `.bin` software downloads. |
| **DropStuff 5.5 Installer** | 68k + PPC | Installs DropStuff and **Expander Enhancer**, adding `.zip` and extra archive support to StuffIt Expander. |
| **Disk Copy 6.3.3.smi** | 68k + PPC | Self-mounting image containing Apple's **Disk Copy 6.3.3** for mounting `.img`, `.dsk`, and `.smi` disk images inside Mac OS. |
| **Virtual CD-DVD Utility** | PPC / 68k | Mounts `.iso` and `.toast` CD images directly from inside Mac OS. Launch the app and use **File → Open** rather than double-clicking `.iso` files in Finder. Pairs cleanly with Shared Folders. |
| **USB Overdrive 1.4** | Power Mac (Mac OS 8.5 – 9.2.2) | Adds native USB scroll-wheel and multi-button mouse support. **Important:** After installing it, uncheck **Right-click and scroll wheel in classic apps** (`classicInputHelpers`) in **Get Info → General Information** to prevent doubled input. *(Skip on Quadra 800.)* |
| **Transmit 1.6 PPC** | Power Mac (PPC) | Panic's classic FTP client for PowerPC Macs. Drag the folder to your hard disk. |
| **Transmit 1.6 68k** | Quadra 800 (68k) | Panic's classic FTP client compiled for Motorola 68k Macs. |

---

## Host-Guest Shared Folders (`sharedFolderPath`)

To transfer files smoothly between your modern computer and your classic Mac without creating disk images every time, enable a **Shared Folder** in **Get Info → Sharing & Storage** (while the Mac is shut down).

<p align="center">
  <img src="../screenshots/manual/get-info-sharing.png" width="540" alt="Get Info Sharing & Storage pane showing Shared Mac Files and Additional Hard Drives">
</p>

### Setting Up & Platform Support

- **Where it works:** Supported on **Quadra 800**, **Power Mac G4**, and **Power Mac G5** (PCI-X `virtio-9p-pci` with `macos_compat=on`, for use with the `osx9p` guest extension inside Mac OS X) across **macOS**, **Linux**, and **Windows** (`virtio/cat7-9pfs-win32.patch` with `macos_compat=on` SFM character mapping and `.finf`/`.rsrc` sidecars on Windows). Unavailable for **Power Mac G4 — Mac OS X** (use HTTP/FTP/SMB or CD images instead), **Apple / Bandai Pippin** (boots optical discs with 128 KB Save Flash), and **Copland D11E4**.
- **Default state:** Off by default (`sharedFolderPath: nil`) until you click **Choose Folder…** and select a folder (such as `~/Documents/ClassicMac/Shared Mac Files` or any folder you create). Click **Stop Sharing** to detach it.
- **How it works:** ClassicMac passes `-fsdev local,id=share0,security_model=none,path=...` through **Virtio 9p** (`virtio-9p-pci` + `ndrvloader` on Power Mac; `virtio-9p-device` + `nubus-virtio-mmio` + `declrom` on Quadra 800). On boot, the folder appears directly on your classic Mac's desktop as a shared volume.
- On Windows and Linux, the shared disk uses the selected folder’s name, up to 27 characters. ClassicMac removes colons and replaces commas with hyphens. An explicit `sharedVolumeName` overrides it. The old default `Shared Files` follows the folder name.
- **Booting from CD:** Shared folders are automatically hidden whenever **Start up from: CD** is active so OS installers never treat the shared folder as an install target.
- **Virtual Printing Integration:** When **Printing** is set to **Save as PDF** and a Shared Folder is configured, ClassicMac saves printed PDFs straight into **`<Shared Folder>/Printed PDFs/`** so both your host Mac and your classic Mac can access them immediately (see [Chapter 9](09-networking-and-virtual-printing.md)).

### Preserving Classic Mac Resource Forks & Filenames

Classic Mac applications and fonts store essential code, icons, and metadata in a **resource fork** alongside the **data fork**, plus 4-byte Finder **Type** and **Creator** codes. Even though ClassicMac's `classicvirtio` 9p driver preserves directory timestamps, Finder flags, and basic files cleanly on macOS, Linux, and Windows, transferring loose unzipped Mac applications across modern host tools, browsers, or Windows/FAT USB sticks will often strip resource forks and Type/Creator codes—turning an application into an unlaunchable blank document icon.

Follow this workflow for reliable file exchange:

1. **Always transfer archives or disk images, not loose apps:** Download or place `.sit` (StuffIt), `.hqx` (BinHex), `.bin` (MacBinary), `.img`/`.smi` (Disk Copy), or `.iso`/`.toast` files into your Shared Folder on the host.
2. **Unpack inside the classic Mac:** Open the shared volume on the classic Mac desktop and expand `.sit`/`.hqx`/`.bin` archives using **StuffIt Expander 5.5**, or mount `.img`/`.iso` images with **Disk Copy 6.3.3** / **Virtual CD-DVD Utility** (all included on `ClassicMac Tools`).
3. **Copy to your HFS/HFS+ hard disk:** Drag the unpacked application or files onto your Mac's virtual hard disk so all forks and Finder metadata live natively on HFS/HFS+.
4. **Watch filename limits:** Keep filenames at **31 characters or fewer** and avoid `:` (which Classic Mac uses as the path separator) and `/`.

```mermaid
flowchart LR
    HOST["Host Folder (e.g. Shared Mac Files)"] -->|"Archive (.sit / .hqx / .bin / .img / .iso)"| V9P["QEMU Virtio 9p (-fsdev local + classicvirtio)"]
    V9P -->|"Appears on Classic Mac Desktop"| GUEST["Shared Volume (<= 27-char Volume Name)"]
    GUEST -->|"Expand with StuffIt Expander / Disk Copy / Virtual CD-DVD Utility"| HFS["Guest HFS/HFS+ Hard Disk (Resource Forks and Type/Creator Intact)"]
    MEDIA["Media Window (QMP Live Swap on All QEMU Families)"] -->|"cd0 / tools0 / fd0 (12s Safe Floppy Handshake)"| GUEST
```

---

## Software Tab & Garden Downloads (macOS)

![Software tab showing Macintosh Garden](../screenshots/manual/software.png)

The main window has two tabs: **Macs**, the list of machines, and **Software** (also **File → Find Software…**), which searches the Macintosh Garden website and downloads titles into one folder that any number of your Macs can share.

1. **Link your Macs once.** Click **Link Macs…**, then **Link** beside each Mac. This sets its Shared Folder to `~/Documents/ClassicMac/Garden Downloads`, which ClassicMac creates. A Mac that is running gets the disk at its next startup. A Mac that already shares another folder keeps that folder.
2. **Find a title.** Type in the search field and press Return to see the site's own results, or browse its pages. Choose a Mac in **Runs on**, and the bar below a title's page says whether its downloads should run there, judged from the systems and processors the page lists.
3. **Click a download link** on the title's page (**www** or a mirror; FTP links don't work here). The file goes to Garden Downloads instead of your Downloads folder. Links to other sites open in your usual browser.
   Files are moved into the folder whole, then appear on every linked Mac that is running.
4. **Open it on the classic Mac** with StuffIt Expander or Disk Copy, then copy the program to the Mac's hard disk. An `.iso`, `.toast`, or `.cdr` download can go straight into a running Mac's CD drive with **Insert CD**.

Names longer than 31 characters are shortened to fit classic Mac OS, keeping the extension. ClassicMac also writes a small `.idump` file beside a download to give it a Finder type and creator; the shared-folder driver hides these files from Mac OS 7–9.

The Software tab shows the website itself and loads only the pages you open. ClassicMac never crawls the site or fetches pages ahead.

---

**Previous:** [7. Display, 3D Graphics, Browser Display & Sound](07-display-3d-graphics-and-sound.md) · **Next:** [9. Networking & Virtual Printing](09-networking-and-virtual-printing.md)

# 13. Apple / Bandai Pippin Support

ClassicMac 5.4.1 includes native **Apple / Bandai Pippin** console emulation (`-M pippin`) built directly into `qemu-system-ppc` across **macOS**, **Windows**, and **Linux**—no external DingusPPC binary or helper runtime required. You can set up a complete Pippin console in minutes using the guided **Apple Pippin Setup Wizard** (accessible from the **Mac OS Library** window), download verified discs directly from Archive.org, play with full AppleJack keyboard and physical game controller mapping, or launch games directly in Full Screen from **LaunchBox** and other game frontends.

<p align="center">
  <img src="../screenshots/manual/guest-pippin-marathon.png" width="400" alt="Super Marathon running on the emulated Apple / Bandai Pippin inside ClassicMac">
  <img src="../screenshots/manual/guest-pippin-navigator.png" width="400" alt="Pippin Navigator 1.1 running on the emulated Apple / Bandai Pippin inside ClassicMac">
</p>

---

## Platform Support Matrix

The `-M pippin` emulation engine (`qemu-system-ppc`) ships on **macOS**, **Windows**, and **Linux** (Pippin is unavailable on the iPadOS beta):

| Capability | macOS (`ClassicMac.app`) | Windows & Linux (`classicmac` Qt6) |
| :--- | :--- | :--- |
| **Emulation Engine** | `qemu-system-ppc -M pippin` (PowerPC 603, Taos, Screamer, MESH SCSI) | `qemu-system-ppc -M pippin` (same QEMU 11.0.2 machine & device stack) |
| **Guided Pippin Setup Wizard** | **Apple Pippin…** in **Mac OS Library** and **File → Set Up Apple Pippin…** | **Apple Pippin…** in **Mac OS Library** (`libraryPippinButton`) |
| **Archive.org Pippin Game Downloader** | Live searchable Redump & Non-Redump Archive.org browser with HTTP `Range` resume, SHA-1/CRC-32 checks, and streaming `.zip` / `.bin` / `.cue` -> `.iso` conversion | Same Archive.org catalog & shared C streaming ZIP/CD sector extractor (`CMachineArchive/pippin_zip.c`) |
| **Automated Kinka 1.3 ROM Download** | Inline inside Pippin Setup Wizard, **New Mac…**, **Get Info…**, or automatic **Start Up** prompt | Inline inside Pippin Setup Wizard or automatic **Start Up** prompt |
| **Controller Remapping (`adb-applejack`)** | Live **Controls…** / **Get Info → Controls** (`GameController` gamepads + keyboard bindings + stick-to-trackball) | Live **Controls…** / **Get Info** (`XInput` on Windows, `/dev/input/js*` on Linux + Carbon-compatible keyboard bindings + stick-to-trackball via QMP) |
| **Video Output (`ntsc` / `pal` / `vga`)** | Configurable in Setup Wizard, **New Mac…**, and **Get Info → Display** + optional **Browser Display** | Configurable in Setup Wizard and **Get Info** (`pippinVideoOut` & resolution preset) |
| **Checkpoints & Media** | Save Flash (`128 KB`) APFS `clonefile` Checkpoints & live **Media…** CD hot-swap (with auto `.bin`/`.cue` -> `.iso`) | Save Flash (`128 KB`) sparse/reflink Checkpoints & live **Media…** CD hot-swap (with auto `.bin`/`.cue` -> `.iso`) |

---

## Guided Apple Pippin Setup Wizard

The fastest way to create and start an Apple / Bandai Pippin console is the **Apple Pippin Setup Wizard**, available directly from the **`Apple Pippin…`** button in the top-right corner of the **Mac OS Library** window on **macOS**, **Windows**, and **Linux** (or **File → Set Up Apple Pippin…** on macOS):

1. **Step 1 — Copyright & Software License Notice:** Displays explicit copyright notices covering both the 4 MB **Kinka 1.3** boot ROM (Apple Inc. / Bandai Co., Ltd.) and downloadable Pippin game/software discs (respective publishers), confirming that ClassicMac does not bundle or host either asset and that downloads stream directly from `archive.org` with cryptographic verification. Check the acknowledgment box to enable **Continue →**.

<p align="center">
  <img src="../screenshots/manual/pippin-wizard-welcome.png" width="600" alt="Apple / Bandai Pippin Setup Wizard Step 1 showing firmware and game disc copyright notice">
</p>

2. **Step 2 — Pippin Boot ROM (4 MB):** Automatically detects an existing verified `pippin.rom` in ClassicMac's `ROMs/` folder. If missing, click **Download Kinka 1.3 ROM (Archive.org)** to download and SHA-256-verify it inline, or **Choose Local ROM…** to pick a 4 MB dump on disk.

<p align="center">
  <img src="../screenshots/manual/pippin-wizard-rom.png" width="600" alt="Apple / Bandai Pippin Setup Wizard Step 2 verifying an installed 4 MB Pippin Kinka 1.3 ROM">
</p>

3. **Step 3 — Choose a Pippin Game & Console Settings:** Select **Download from Archive.org**, **Use Local Disc Image (.iso / .bin / .cue)**, or **Start Without a Disc**:
   - In **Download from Archive.org**, ClassicMac fetches public metadata from `https://archive.org/metadata/bandai-pippin-redump/files` and `https://archive.org/metadata/non-redump_apple-bandai_pippin/files`, filters out `[BIOS]` and floppy images under `1 MiB`, prefers Redump-verified dumps when titles overlap, and sorts popular starter discs (*Super Marathon*, *Pippin Navigator CD Ver. 1.1*, *@World Basics*, *Macintosh on Pippin*, *Mr. Potato Head*, *Power Rangers Zeo*, *Tamagotchi*, *Tunin' Glue*, *TV Works*) to the top with live search and region filters (`USA`, `Japan`, `Europe`).
   - Selecting a game automatically populates the console **Name** and switches **Video** to **`PAL (640 × 512)`** for European releases (while keeping **Memory** customizable between `5–16 MB`, default `13 MB`).

<p align="center">
  <img src="../screenshots/manual/pippin-wizard-game.png" width="600" alt="Apple / Bandai Pippin Setup Wizard Step 3 showing the searchable Archive.org Pippin game catalog and console settings">
</p>

4. **Step 4 — Keyboard & Controller Mapping:** Review or customize your 13-button AppleJack keyboard keys and USB/Bluetooth game controller bindings (plus analog stick-to-trackball mode and sensitivity) before creating the console.

<p align="center">
  <img src="../screenshots/manual/pippin-wizard-controls.png" width="600" alt="Apple / Bandai Pippin Setup Wizard Step 4 showing interactive keyboard and game controller mapping">
</p>

5. **Step 5 — Streaming Download, Conversion & Start:** Clicking **Download & Create** resumes or streams the `.zip` archive over HTTPS into `Caches/ClassicMac/PippinDownloads/`, verifies its catalog **SHA-1** digest, streams Deflate/Stored data through `CMachineArchive`'s `cm_extract_pippin_zip_to_iso()` (selecting Track 1 `MODE1/2352` or `MODE2/2352` from any `.cue` sheet and stripping 2352-byte headers to 2048-byte `.iso` on the fly without writing a giant intermediate `.bin`), deletes the temporary `.zip.part` cache, creates your `.classic` console bundle, and offers **Start Pippin** to boot straight into the game.

<p align="center">
  <img src="../screenshots/manual/pippin-wizard-ready.png" width="600" alt="Apple / Bandai Pippin Setup Wizard Step 5 ready summary with Done and Start Pippin buttons">
</p>

---

## Creating a Custom Pippin Manually (`New Mac…`)

Open **File → New Mac…** (`Command-N` on macOS) and set **Model:** to **Apple / Bandai Pippin — Pippin OS**:

<p align="center">
  <img src="../screenshots/manual/pippin-new-mac-dialog.png" width="500" alt="New Mac dialog configured for Apple / Bandai Pippin with 13 MB RAM, NTSC video output, and pippin.rom">
</p>

1. **Name:** Enter a console or game title (for example `Apple Pippin` or `Super Marathon (Pippin)`). ClassicMac creates `<Name>.classic` inside your chosen **Save in:** folder (default `~/Documents/ClassicMac`).
2. **Memory:** Choose **`5`**, **`6`**, **`8`**, **`13`** *(default)*, or **`16` MB**. Real Pippin consoles shipped with **5 MB** on the motherboard plus an optional **8 MB** RAM expansion module (**13 MB** total).
3. **Video:** Pick **`NTSC`** (`640 × 480`, default), **`PAL`** (`640 × 512`), or **`VGA`** (`640 × 480`).
4. **Boot ROM:** Click **Choose…** to select an existing 4 MB Pippin boot ROM, or click **Download…** to fetch and verify **Pippin Kinka 1.3** from the Internet Archive. *(If `pippin.rom` is already installed in ClassicMac's shared `ROMs/` folder, it is detected automatically.)*
5. **Pippin CD (optional):** Attach a Pippin disc image (`.iso`, `.bin`, `.cue`, `.toast`, `.cdr`, or `.img`). Leave **Copy the CD image into ClassicMac** checked to store a self-contained copy inside `~/Library/Application Support/ClassicMac/Media/`—raw 2352-byte `.bin`/`.cue` images are automatically converted to standard 2048-byte `.iso` files during creation.
6. Click **Create**. Your console appears in the Home sidebar with its dedicated Platinum @World + AppleJack icon, alongside any classic Macs you already have:

<p align="center">
  <img src="../screenshots/manual/main-home-pippin.png" width="680" alt="ClassicMac Home window showing Power Mac G4, Quadra 800, and Apple Pippin in the sidebar with Pippin hardware summary">
</p>

---

## Pippin Boot ROM Setup & Archive.org Verification

ClassicMac does **not** bundle or redistribute copyrighted Pippin firmware inside its installer. If no 4 MB Pippin ROM is found when you select a Pippin bundle in the Home window, ClassicMac displays a caution banner below **About This Mac**:

<p align="center">
  <img src="../screenshots/manual/pippin-home-no-rom.png" width="400" alt="ClassicMac Home window showing the missing Pippin Kinka boot ROM caution banner">
  <img src="../screenshots/manual/pippin-rom-download.png" width="400" alt="Download Pippin Boot ROM dialog with Copyright and Software License Notice checkbox">
</p>

Clicking **Download…** (in **New Mac…** or **Get Info… → General Information**) or clicking **Start Up** when no ROM is configured opens the **Download Pippin Boot ROM** dialog:

1. Review the **Copyright & Software License Notice** explaining that the Apple / Bandai Pippin boot ROM (*Kinka 1.3*, 1996) is copyrighted firmware owned by Apple Inc. and Bandai Co., Ltd.
2. Check **I understand the copyright notice and confirm I am responsible for my right to use this ROM.**
3. Click **Download ROM** (or **Choose File…** if you already dumped/own a 4 MB ROM locally).

### Integrity Checks & Mirror Behavior

`PippinROMDownloader` (macOS) and `Library::downloadPippinROM` (Windows/Linux) enforce strict validation before installing `pippin.rom`:

- **HTTPS-only transfer:** Downloads directly from `archive.org` mirrors (with an HTTPS-only redirect guard) and refuses files whose `Content-Length` or received byte count differs from **`4,194,304` bytes** (`4 MiB`).
- **SHA-256 verification:** Streams the download through SHA-256 and verifies the exact **Kinka 1.3** digest (`4e13dbbc5d9cc3e2169e52257a876bc60788fba262b7462347b3e7340b527365`) in a `.part` temporary file before atomically replacing `ROMs/pippin.rom`.
- **Custom HTTPS mirror override:** Set `CLASSICMAC_PIPPIN_ROM_URL` to an alternate `https://` mirror URL if needed; it must still satisfy the exact 4 MiB size and Kinka 1.3 SHA-256 checksum.

### Recognized Boot ROMs & Search Order

When validating any 4 MB (`4,194,304`-byte) ROM file, ClassicMac identifies known Kinka revisions by SHA-1 digest in **Get Info… → General Information**:

| Recognized ROM | SHA-1 Digest | Notes |
| :--- | :--- | :--- |
| **Pippin Kinka 1.3 (4 MB)** | `8e512af6e34dd823f3defec77d43ecbff1ecad54` | Recommended retail/universal Pippin ROM (fetched by **Download ROM**). |
| **Pippin Kinka 1.0 (4 MB)** | `6478ee9e8d5cfe3b00f699f7072482210e00c5cc` | Early Atmark retail ROM. |
| **Pippin Kinka Dev (4 MB)** | `eb8739cab1807c6c7c51acc7f4a3afc1f9c6ddbb` | Developer/prototype Pippin ROM. |

ClassicMac searches for a Pippin ROM in this exact order (`PippinMachine.resolveROMURL` / `Model::resolvePippinROM`):

1. Explicit `pippinROMPath` in `config.json` (set when you use **Choose…**).
2. Bundle-local files inside `<Machine>.classic/`: `pippin.rom`, `kinka13.rom`, or `bootrom.bin`.
3. Shared application `ROMs/` folder (where **Download ROM** saves `pippin.rom`):
   - **macOS:** `~/Library/Application Support/ClassicMac/ROMs/pippin.rom`
   - **Windows:** `%APPDATA%\classicmac-desktop\ROMs\pippin.rom`
   - **Linux:** `~/.config/classicmac-desktop/ROMs/pippin.rom`
4. Bundled `runtime/pippin.rom` fallback (Windows/Linux if placed manually alongside the runtime).

<p align="center">
  <img src="../screenshots/manual/pippin-get-info-general.png" width="520" alt="Get Info General Information pane for Super Marathon (Pippin) showing Memory, Save Flash, sound checkbox, and verified Pippin Kinka 1.3 Boot ROM">
</p>

In **Get Info… → General Information**, you can adjust **Memory** (`5–16 MB`), toggle **Play the Pippin's sound** (`sound`), inspect **Save Flash: 128 KB**, or **Choose…** / **Download…** / **Clear** your **Boot ROM**.

---

## Booting, Disc Images & Media Management

Because the Apple / Bandai Pippin has no internal hard drive, every Pippin boots directly from its ROM and CD-ROM drive:

- **Starting without a disc:** If no disc is inserted, Pippin boots into its animated **Insert CD** prompt so you can confirm your ROM and video pipeline are working:

<p align="center">
  <img src="../screenshots/manual/guest-pippin-insert-cd.png" width="640" alt="Apple / Bandai Pippin booted with no disc inserted, displaying the animated Insert CD screen">
</p>

- **Starting with a Pippin CD:** Attach a self-booting disc image and click **Start Up**. While running, the Home sidebar lights up with a green status LED, and once shut down, `preview.png` preserves your last screen in **ScreenPreview**:

<p align="center">
  <img src="../screenshots/manual/pippin-home-running.png" width="400" alt="ClassicMac Home window while Super Marathon (Pippin) is running with green LED and lifecycle controls">
  <img src="../screenshots/manual/pippin-home-preview.png" width="400" alt="ClassicMac Home window after shutting down Super Marathon (Pippin), showing the saved screen preview">
</p>

### Supported Disc Formats & `.bin` / `.cue` Auto-Conversion

In **New Mac…** and **Media…**, ClassicMac accepts **`.iso`**, **`.bin`**, **`.cue`**, **`.toast`**, **`.cdr`**, **`.img`**, and **`.raw`** Pippin disc images:

- **Automatic `.bin`/`.cue` -> `.iso` + `.cdda` sidecar conversion (`PippinMachine.convertRawBinToISO` / `Pippin::convertLocalDisc`):** Many archival Pippin dumps use raw 2352-byte CD-ROM sectors (`.bin`/`.cue`). For single-track data images (`2,352` bytes/sector with `00 FF FF FF FF FF FF FF FF FF FF 00` sync header), ClassicMac strips sector headers (offset `16` for Mode 1 or offset `24` for Mode 2) into a standard 2048-byte `.iso`. For multi-track mixed-mode `.cue` sheets (such as *Racing Days*), ClassicMac splits Track 1 data into `<name>.iso` and writes the full multi-track layout plus raw Red Book CD-DA audio tracks into `<name>.iso.cdda` and `<name>.iso.cue` sidecar files alongside it.
  - From **New Mac…**, the converted `.iso` (and `.iso.cdda` / `.iso.cue` sidecars when multi-track) is written into `~/Library/Application Support/ClassicMac/Media/`.
  - From **Media…**, the converted `.iso` (and sidecars when multi-track) is written inside `<Machine>.classic/Discs/` so your original `.bin`/`.cue` remains untouched.
- **Sony / Apple SCSI CD-ROM + Red Book CD-DA profile:** QEMU attaches the disc to `mesh-scsi.0,scsi-id=3` using a `SONY CD-ROM CDU-8003A` (`ver=1.9a`) identity with Apple `READ_TOC` (formats `0`/`1`/`2` LBA & MSF), `READ_SUB_CHANNEL` (Q-channel track/index/MSF + virtual playback status), `READ_HEADER`, `PLAY_AUDIO_10`/`12`/`MSF`/`TRACK_INDEX`, `PAUSE_RESUME`, `STOP_PLAY_SCAN`, Mode Page `0x0E` (Audio Control), Features Page `0x31` (`.App`), `MODE_SELECT`, and `SET_CD_SPEED` quirks (`qemu-pippin-scsi-cd.patch`) required by Pippin's boot ROM, CD driver, and mixed-mode games. Keep `.iso.cue` and `.iso.cdda` beside `<name>.iso` when moving converted mixed-mode discs.

### Using the Pippin `Media…` Window

<p align="center">
  <img src="../screenshots/manual/pippin-media.png" width="520" alt="Media window for Super Marathon (Pippin) showing the inserted CD image, Replace, and Eject controls">
</p>

- Unlike Quadra 800 or Power Mac G4, the Pippin **Media…** window shows only the **CD** drive (`cd0`) and recent Pippin disc images—**ClassicMac Tools**, **Floppy Disk**, and **Start up from:** selectors are hidden.
- Changing or ejecting a disc while a Pippin is running applies live over QMP (`eject` / `blockdev-change-medium`) and saves the new choice in `config.json`. If you are booting a different title from cold startup, click **Restart** (or **Shut Down…** and **Start Up**).
- Always use **Eject** before deleting a disc file you no longer need; inserting a CD automatically sets `bootFromCD = true`, and ejecting it sets `bootFromCD = false`.

---

## Video Output (`NTSC`, `PAL`, `VGA`) & Browser Display

Open **Get Info… → Display** (while shut down) to configure Pippin video output:

<p align="center">
  <img src="../screenshots/manual/pippin-get-info-display.png" width="520" alt="Get Info Display pane for Super Marathon (Pippin) showing NTSC Video output and Browser Display toggle">
</p>

| Mode (`pippinVideoOut`) | Dimensions | Color Depth | QEMU Hardware Behavior (`hw_display_pippin_taos.c`) |
| :--- | :--- | :--- | :--- |
| **`ntsc`** *(Default)* | `640 × 480` | `16`-bit (Thousands / RGB555) | Standard North American/Japanese Atmark/@World composite/S-Video timing (`-M pippin,video-out=ntsc`). |
| **`pal`** | `640 × 512` | `16`-bit (Thousands / RGB555) | European PAL vertical height (`512` lines, `-M pippin,video-out=pal`). |
| **`vga`** | `640 × 480` | `16`-bit (Thousands / RGB555) | Progressive VGA monitor timing (`-M pippin,video-out=vga`). |

Under the hood, QEMU emulates the Apple **Taos** display & VBL interrupt controller with `DIRTY_MEMORY_VGA` scanline tracking, RGB555 and 8-bit CLUT fast paths, and I2C hooks for the **Athens Q233** (`0x29`) pixel clock, **Bt856** (`0x44`) video encoder, and **TDA7433** (`0x45`) audio/volume processor.

- **Window Scaling:** Pippin runs at a fixed console resolution (`640 × 480` or `640 × 512`) and defaults to **Fit Window** mode; switch to **1×**, **2×**, or **Full Screen** (`Control-Command-F` on macOS, `Alt+Enter` / `Ctrl+Alt+F` on Windows/Linux) from the guest window toolbar, or launch straight into full screen from a frontend using `--launch --fullscreen`.
- **Browser Display (macOS):** Checking **Show the Pippin in a web browser** (`useBrowserDisplay`) launches the local token-authenticated noVNC viewer on `127.0.0.1` instead of the native Platinum window.

---

## Launching Pippin Games from LaunchBox & Other Frontends

ClassicMac supports direct, headless-launcher-friendly command-line launching across **macOS**, **Windows**, and **Linux** so frontends like **LaunchBox / Big Box**, **ES-DE**, **Playnite**, and **Pegasus** can boot straight into a Pippin game in Full Screen without showing the ClassicMac Home window:

```bash
# Windows (LaunchBox emulator command-line parameters: --launch --fullscreen --pippin --cd)
ClassicMac-5.4.1-windows-x64.exe --launch --fullscreen --pippin --cd "C:\Games\Pippin\Super Marathon.zip"

# Linux AppImage
./ClassicMac-5.4.1-linux-x64.AppImage --launch --fullscreen --pippin --cd "/path/to/Super Marathon.zip"

# macOS
/Applications/ClassicMac.app/Contents/MacOS/ClassicMac --launch --fullscreen --pippin --cd "/path/to/Super Marathon.zip"
```

- **Zero-setup target:** If you do not already have a Pippin console in your ClassicMac library, passing `--pippin` automatically creates and registers `Apple Pippin.classic` in your ClassicMac documents folder (`flash.img`, `nvram.img`, `pram.img`, and default AppleJack controls).
- **Direct `.zip`, `.bin`/`.cue`, and `.iso` support:** Standard 2048-byte `.iso`/`.toast`/`.cdr`/`.img` discs mount directly in place. Raw 2352-byte `.bin`/`.cue` sets and `.zip` archives are automatically converted to `.iso` on first launch and cached for instant subsequent starts without modifying your saved `.classic` configuration.
- **Clean exit for frontends:** Closing the fullscreen window (`Alt+F4` on Windows/Linux, `Cmd+Q` on macOS, or `SIGINT`/`SIGTERM`) cleanly flushes Save Flash (`128 KB`) via QMP/HMP `quit` and exits ClassicMac so LaunchBox returns immediately.

See **[Chapter 12: Configuration, Bundles & Environment Reference](12-configuration-and-cli-reference.md#command-line-game-launching-and-frontend-reference)** for the full flag reference, per-game `.classic/config.json` setup, and PowerPC Mac examples.

---

## AppleJack Controller, Keyboard Mapping & Gamepads

Real Pippin consoles used the **AppleJack** ADB controller—combining a D-Pad, four colored diamond action buttons, three system buttons, two ear triggers, and a built-in optical trackball. Across **macOS**, **Windows**, and **Linux**, ClassicMac provides a live **Controls** editor so you can play with your keyboard, mouse, or a modern Bluetooth/USB controller (configured upfront in the Setup Wizard or later anytime via **Controls…**).

<p align="center">
  <img src="../screenshots/manual/pippin-get-info-controls.png" width="540" alt="Get Info Controls pane for Apple / Bandai Pippin showing AppleJack buttons, keyboard bindings, game controller dropdowns, and thumbstick mode">
</p>

Open **Controls** anytime from **Get Info… → Controls** (`Configure Keyboard & Controller Mapping…` on Windows/Linux)—or click **Controls…** right on the running Pippin window's bottom toolbar. Changes take effect **live while the Pippin is running**! Because `config.json` stores portable Carbon keycodes translated cleanly on Qt hosts, your `.classic` controller mappings move seamlessly between macOS, Windows, and Linux.

### How Input Flows from Host to AppleJack

```mermaid
flowchart LR
    KBD["Keyboard Keys (Unmapped keys pass to adb-keyboard)"] --> MGR["PippinControllerManager (macOS) / Pippin::ControlsWidget & GuestView (Win/Linux)"]
    PAD["Physical Gamepad (GCController / XInput / Linux js*)"] --> MGR
    MGR -->|"macOS: CMD_MSG_GAMEPAD = 23"| DISP["-display classicmac Stream"]
    MGR -->|"Windows / Linux: Fire-and-Forget QMP qom-set"| QOM["QEMU QOM /machine/applejack (adb-applejack.c)"]
    MGR -->|"Stick Quadratic Curve (Relative Pointer)"| DISP
    MOUSE["Captured Mouse Motion (Ctrl+Opt / Esc / Ctrl+Alt releases)"] --> DISP
    DISP --> QOM
    QOM --> GUEST["Guest Pippin OS (ADB Talk Register 0)"]
```

### Complete 13-Button AppleJack Mapping Reference

| AppleJack Button | Group | Bitmask (`0x3FF07`) | Default Keyboard Key | Default Game Controller Input |
| :--- | :--- | :--- | :--- | :--- |
| **D-Pad Up** | D-Pad | `1 << 10` (`0x00400`) | `Up ↑` | `D-Pad Up` |
| **D-Pad Down** | D-Pad | `1 << 13` (`0x02000`) | `Down ↓` | `D-Pad Down` |
| **D-Pad Left** | D-Pad | `1 << 11` (`0x00800`) | `Left ←` | `D-Pad Left` |
| **D-Pad Right** | D-Pad | `1 << 12` (`0x01000`) | `Right →` | `D-Pad Right` |
| **Blue (Top)** | Action | `1 << 8` (`0x00100`) | `W` | `Y / Triangle` |
| **Yellow (Left)** | Action | `1 << 9` (`0x00200`) | `A` | `X / Square` |
| **Green (Right)** | Action | `1 << 15` (`0x08000`) | `D` | `B / Circle` |
| **Red (Bottom)** | Action | `1 << 14` (`0x04000`) | `S` | `A / Cross` |
| **Square (Left)** | System | `1 << 0` (`0x00001`) | `Z` | `View / Options` |
| **Circle (Center)** | System | `1 << 1` (`0x00002`) | `X` | `LB / L1` |
| **Triangle (Right)** | System | `1 << 2` (`0x00004`) | `C` | `Menu / Start` |
| **Left Trigger** | Triggers | `1 << 17` (`0x20000`) | `Q` | `LT / L2` |
| **Right Trigger** | Triggers | `1 << 16` (`0x10000`) | `E` | `RT / R2` |

- **Keyboard bindings:** Click any button's key pill and press a new key to rebind (`Esc` cancels; `×` clears the binding). Any key **not** assigned to an AppleJack button continues typing normally through `adb-keyboard`.
- **Automatic deduplication:** Binding a key or gamepad input that is already assigned to another AppleJack button automatically clears the previous assignment so two buttons never collide.
- **Trackball / relative mouse:** Because AppleJack exposes a relative trackball rather than an absolute tablet, click inside the Pippin screen to capture the mouse pointer, and press **`Control-Option`** on macOS (**`Escape`** or **`Ctrl+Alt`** on Windows/Linux) to release it.

### Physical Game Controllers & Analog Stick Modes

- **macOS (`GCController`):** Discovers **Xbox**, **PlayStation DualSense / DualShock**, **Nintendo Switch Pro**, and **MFi** controllers connected via Bluetooth or USB.
- **Windows (`XInput`):** Polls up to 4 connected Xbox-compatible / XInput controllers dynamically (`xinput1_4.dll` / `xinput9_1_0.dll`) at `60 Hz`.
- **Linux (`/dev/input/js0`–`js3`):** Reads non-blocking `<linux/joystick.h>` gamepad devices at `60 Hz` with automatic hot-plug rescanning.

- **Live status & capture:** When one or more controllers are connected, their names appear at the top of **Controls**, and a **Set** button appears beside every AppleJack row so you can press any physical button to bind it.
- **Available gamepad inputs:** `D-Pad Up/Down/Left/Right`, `Y / Triangle`, `X / Square`, `B / Circle`, `A / Cross`, `LB / L1`, `RB / R1`, `LT / L2` (trigger threshold `> 0.25`), `RT / R2`, `L3 (Left Stick)`, `R3 (Right Stick)`, `View / Options`, `Menu / Start`, and `Home / Guide`.
- **Thumbstick-to-Trackball modes (`stickMode`):**
  - **`Both Sticks → Trackball`** *(default)*: Either stick moves the AppleJack trackball smoothly.
  - **`Left Stick → Trackball`** or **`Right Stick → Trackball`**: Restricts trackball motion to one stick.
  - **`Left Stick → D-Pad, Right → Trackball`**: Maps the left stick past `max(0.35, deadzone)` to the AppleJack D-Pad while using the right stick for trackball aiming (ideal for *Super Marathon*).
  - **`Sticks Disabled`**: Ignores analog thumbsticks.
- **Speed & Deadzone:** Choose **Speed** presets from **`0.5× (Slow)`** to **`2.5×`** (schema accepts `0.25–3.0`, default `1.0×`). Thumbstick deflection passes through a radial deadzone (`stickDeadzone`, default `0.15`, range `0.05–0.50`) and a quadratic precision curve (`14 px/tick` max at `1.0×` polled at `60 Hz`) for fine aiming without drift.

---

## Save Flash (`128 KB`), NVRAM, PRAM & Checkpoints

Even without a hard disk, Pippin consoles persist system preferences, network setups, and game save files inside three small flash/memory images stored in your `.classic` bundle:

| File | Emulated Hardware | Size | Purpose |
| :--- | :--- | :--- | :--- |
| **`flash.img`** | AMD Am29F010 Save Flash (`if=pflash`) | `128 KB` (`131,072` bytes, `0xFF`-erased) | Stores game saves and Pippin user data across sessions. |
| **`nvram.img`** | Board NVRAM (`if=mtd,index=0`) | `8 KB` (`8,192` bytes) | Stores Pippin system firmware settings. |
| **`pram.img`** | CUDA RTC/PRAM (`if=mtd,index=1`) | `256 B` | Stores clock and CUDA parameter state. |

You can view and manage saved blocks inside Pippin OS using a Pippin Navigator disc's **Data Management** (`データの管理`) screen, and protect your Save Flash on the host using **Checkpoints…**:

<p align="center">
  <img src="../screenshots/manual/pippin-checkpoints.png" width="540" alt="Checkpoints dialog for Super Marathon (Pippin) showing 131 KB APFS Clone snapshots of Save Flash and startup memory">
</p>

When you create or restore a Checkpoint for a stopped Pippin console, ClassicMac clones **`flash.img`**, **`nvram.img`**, and **`pram.img`** together (`APFS Clone` on macOS, `FICLONE` / sparse copy on Linux/Windows) and creates automatic **Pre-restore backup** and **Pre-recovery backup** snapshots just like disk-based Macs.

---

## Hardware Architecture, Bundle Layout & `config.json`

```mermaid
flowchart LR
    CPU["PowerPC 603 @ 66 MHz (TCG 512 MB TB + ppc603-rfi)"] --> ASPEN["Aspen Memory Controller (5-16 MB RAM + 4 MB Kinka ROM)"]
    ASPEN --> GC["GrandCentral MacIO (Edge PIC, DMA, CUDA 50 ms Idle IRQ + ADB Cmd Echo)"]
    GC --> SND["Screamer / AWACS 44.1 kHz Stereo Audio"]
    GC --> MESH["MESH SCSI Controller -> SONY CDU-8003A (ID 3, Apple + CD-DA Quirks)"]
    GC --> ADB["ADB Bus -> adb-applejack (Default 0x01 / Native 0x46 + Trackball) & adb-keyboard"]
    ASPEN --> TAOS["Apple Taos Video (NTSC / PAL / VGA, VBL IRQ 0x1C, Dirty-Scanline, I2C Hooks)"]
    ASPEN --> MEM["Persistence: flash.img (128 KB), nvram.img (8 KB), pram.img (256 B)"]
```

### Pippin `.classic` Bundle Layout

A Pippin `.classic` bundle omits `disk.img` (`diskSizeGB: 0`) and stores only its firmware/memory state, screenshots, checkpoints, and optional converted discs:

```text
Super Marathon (Pippin).classic/
├── config.json              # machineFamily: "pippin", ramMB, pippinVideoOut, pippinControls, cdImagePath
├── flash.img                # 128 KiB Save Flash (if=pflash)
├── nvram.img                # 8 KiB NVRAM (if=mtd,index=0)
├── pram.img                 # 256 B CUDA PRAM (if=mtd,index=1)
├── preview.png              # Last captured Pippin frame for ScreenPreview
├── .session-state.json      # Clean/unclean exit tracking for crash recovery
├── pippin.rom               # Optional bundle-local 4 MB Kinka ROM
├── Discs/                   # Auto-converted .iso images created when attaching .bin/.cue in Media...
└── Checkpoints/             # Snapshot folders cloning flash.img + nvram.img + pram.img
```

### Example Pippin `config.json`

```json
{
  "id": "33333333-3333-4333-8333-000000000002",
  "name": "Super Marathon (Pippin)",
  "machineFamily": "pippin",
  "ramMB": 13,
  "diskSizeGB": 0,
  "diskImageName": "disk.img",
  "pramImageName": "pram.img",
  "flashImageName": "flash.img",
  "pippinVideoOut": "ntsc",
  "width": 640,
  "height": 480,
  "depth": 16,
  "cdImagePath": "/path/to/Super Marathon (Pippin).iso",
  "bootFromCD": true,
  "networking": false,
  "sound": true,
  "useG4CPU": false,
  "classicInputHelpers": false,
  "legacyMouseTracking": true,
  "tabletInput": false
}
```

> [!NOTE]
> **Intentionally disabled on Pippin:** Hard disk creation (`disk.img`), SLIRP **Networking**, **Shared Folders** (`virtio-9p`), **Virtual Printing**, **ClassicMac Tools CD**, **Floppy Disk**, **Seamless mouse** (`tabletInput`), and **Classic input helpers** (`classicInputHelpers`) are disabled and sanitized off for `machineFamily == "pippin"` to match real Pippin console hardware.

---

## Troubleshooting Apple / Bandai Pippin

| Symptom | Cause | Solution |
| :--- | :--- | :--- |
| **Caution banner or ROM prompt on Start Up** | No valid 4 MB Pippin Kinka ROM was found in `pippinROMPath`, the bundle, or `ROMs/pippin.rom`. | Click **Start Up** -> **Download ROM** (after acknowledging the copyright notice) or choose a local `4,194,304`-byte Kinka ROM in **Get Info… → General Information**. |
| **"Pippin boot ROMs must be exactly 4 MB"** | Selected file is compressed (`.zip`), truncated, or not a flat 4 MiB ROM dump. | Extract any `.zip` archive first or use the built-in **Download…** button to fetch and SHA-256-verify Kinka 1.3 automatically. |
| **Archive.org ROM download fails** | Offline host, temporary `archive.org` HTTP 5xx, or corporate proxy interference. | Retry **Download ROM** (ClassicMac automatically tries its second Archive.org mirror), set `CLASSICMAC_PIPPIN_ROM_URL` to an alternate HTTPS mirror matching Kinka 1.3's SHA-256, or choose a local 4 MB ROM file. |
| **Console shows animated *Insert CD* screen** | No `cdImagePath` is attached, or a disc was ejected. | Open **Media…** to attach a Pippin `.iso`/`.bin`/`.cue`/`.toast`/`.cdr` disc image live or for the next startup, and click **Restart** if the title requires a cold ROM boot. |
| **Raw `.bin`/`.cue` fails to load or locate track** | `.cue` references a renamed or missing `.bin` file in its `FILE "..."` line. | Keep the `.cue` and `.bin` files in the same folder with matching filenames, or select the `.bin` directly so `PippinMachine.convertRawBinToISO` can extract the 2048-byte ISO sectors. |
| **Disc changes in `Media…` didn't take effect** | The guest ROM or game only reads the disc during cold startup or locked the drive tray. | Use **Force Replace** in **Media…** if prompted, or click **Restart** in the toolbar to cold-boot the new disc. |
| **PAL game crops or clips at bottom** | Console is set to `ntsc` (`640 × 480`) while a European PAL title expects `640 × 512`. | Shut down, open **Get Info… → Display**, switch **Video output** to **`PAL (640 × 512)`**, and start again. |
| **Pointer won't move or game spin is erratic** | AppleJack uses relative trackball deltas (`pointerRelative`); window must capture cursor. | Click inside the Pippin screen to capture the cursor (`Control-Option` releases on macOS; `Escape` / `Ctrl+Alt` on Windows/Linux). When using a gamepad thumbstick, adjust **Speed** or **Sticks** mode in **Controls…**. |
| **Keyboard keys aren't typing text** | Keys like `W`, `A`, `S`, `D`, `Q`, `E`, `Z`, `X`, `C`, and arrows default to AppleJack buttons. | Click **Controls…** in the running toolbar and uncheck **Map keyboard keys** (or clear individual bindings with `×`) whenever you need full alphanumeric typing inside Pippin OS. |
| **Corrupted Save Flash or NVRAM state** | A crash or bad save left `flash.img`, `nvram.img`, or `pram.img` in an unwanted state. | Shut down and restore a Checkpoint in **Checkpoints…**, or delete `flash.img` / `nvram.img` / `pram.img` inside the bundle while stopped so ClassicMac recreates clean blank images on next boot. |
| **Game reports "insert CD-ROM" after booting** | Mixed-mode disc checks for secondary Red Book CD-DA tracks beyond Track 1 data, or sidecar files were separated from `.iso`. | Import or convert from the original `.cue` file so `<name>.iso.cue` and `<name>.iso.cdda` stay next to `<name>.iso`, or mount the `.bin`/`.cue` directly. |

---

**Previous:** [12. Configuration, Bundles & Environment Reference](12-configuration-and-cli-reference.md) · **Contents:** [Manual Table of Contents](README.md)

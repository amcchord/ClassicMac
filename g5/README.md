# Power Mac G5 (`PowerMac7,3`) runtime

ClassicMac runs Power Mac G5 guests (`PowerMac7,3`, PowerPC 970FX) on an isolated QEMU 11.1.50 engine (`qemu-system-ppc64`) derived from Cat_7's `G5-openbios` branch together with OpenBIOS (`cat7/openbios` `G5-openbios`).

## Hardware profile

- **Machine**: `mac99,via=pmu` with `-cpu 970fx` (`PowerMac7,3`), U3 host bridge / AGP / HyperTransport / DART / MPIC, K2 I/O controller.
- **Processors & Memory**: 1–16 virtual CPUs (`-smp`, default 2; Mac OS X 10.3 uses at most 2 CPUs) and 512 MB–16 GB RAM (default 2048 MB; memory above 2 GB maps at 4 GB as on real G5 hardware).
- **Storage**: K2 SATA (`bus=sata.0`) for the startup hard disk (`disk.img`) and K2 ATA-100 (`if=ide`) for optical discs.
- **NVRAM**: Two 8 KB Core99 flash banks (`nvram.img`, 16 KB, auto-formatted from blank `0xFF` on first boot).
- **Audio & Networking**: K2 I2S with TAS3004 codec (`-global macio-newworld.audiodev=snd0`, supporting zero-tail HMP `classicmac-mute on|off`) and K2 GMAC (`sungem`, with optional transparent SLIRP Retro Web Proxy port-80 / `10.0.2.5:8080` interception).
- **Input & Hot-Plug USB**: K2 OHCI USB keyboard and mouse, plus `usb-tablet` (with `axis-inset=75` on Mac OS X 10.4–10.5 for aligned edge-to-edge tracking) for seamless pointer integration and NEC uPD720101 USB 2.0 EHCI (`usb-bus.2`, also used for hot-plug writable USB Transfer Disks via QMP `cm-xfer-disk` / `cm-xfer-usb`).
- **Graphics**:
  - **Standard** (`-vga std` + `qemu_vga.ndrv`, `-global VGA.host-resize=on`, 64 MB VRAM, live window-following resize and preset/custom resolutions at 32-bit Millions of colors).
  - **ATI Radeon 9800** (`ati-radeon9800` on `pci.0,addr=0x10`, with host OpenGL/Metal acceleration via `gl=fast|on|off`, 32-bit ARGB hardware cursor, live EDID hotplug window resize, and a 128 KB Apple OEM Radeon 9800 XT Mac FCode ROM downloadable after copyright confirmation from `https://mcchord.net/classicmac/roms/ati-radeon-9800-g5-v1.rom` into ClassicMac's `ROMs/ati-radeon-9800.rom` or user-supplied).
  - **ATI Radeon 7000** (`ati-vga,model=rv100,agp=on` on `pci.0,addr=0x10`, visible VRAM cursor, and a 128 KB ATI Radeon 7000 Mac FCode ROM downloadable after copyright confirmation from `https://mcchord.net/classicmac/roms/ati-radeon-7000-g5-v1.rom` into ClassicMac's `ROMs/ati-radeon-7000.rom` or user-supplied).
- **Shared folder**: `virtio-9p-pci` in PCI-X slot (`bus=pcix1,addr=0x2`) with `macos_compat=on` (requires the `osx9p` guest extension inside Mac OS X).

## Pinned source & firmware

- **Engine**: `https://github.com/cat7/qemu.git` commit `8aae3e171ea1873104bd81bc438fe0c623c15780` (`G5-openbios` branch, QEMU `11.1.50`) with `g5/classicmac-display-g5.patch` (`-display classicmac` shared-memory Platinum window integration and Linux QKeyCode translation), `g5/classicmac-g5-vga-resize.patch` (PCI resize interrupt + hot-resize registers on `vga-pci`), `g5/classicmac-g5-ati-fixes.patch` (Radeon 9800 32-bit ARGB cursor R/B ordering and EDID hotplug resize), `g5/ptolemy-g5-ati-fixes.patch` (ATI R350/RV100 `WAIT_UNTIL` `0x30000` wait bits, DXT1 transparent-black alpha handling, and Metal `MTL_PROGSLOTS` bumped `64 -> 256`), `net/ptolemy-slirp-web-redirect.patch` (transparent SLIRP Retro Web Proxy redirection), and `audio/classicmac-live-mute-g5.patch` (zero-tail HMP `classicmac-mute`). Built by `scripts/build-g5-qemu.sh`.
- **OpenBIOS**: `https://github.com/cat7/openbios.git` commit `de698b8e0edc03800dfe454dc369cc4d67a97866` (`G5-openbios` branch) with `g5/openbios-ptolemy-fixes.patch` (LBA48 addressing above 137 GB, SunGEM Ethernet `"built-in"` device-tree property for Time Machine, `ofmem_common.c` freelist/wrap fixes, and HFS/HFS+ fd/volume leak fixes), stored at `g5/firmware/openbios-ppc64-g5` (`701,784` bytes, SHA-256 `585b04af478632ef9dbcc3ba61b37ba27245b4eaeb4ba4a881fb9102d1e06cdc`, built by `scripts/build-g5-openbios.sh`).
- **VGA driver & BIOS**:
  - `g5/firmware/qemu_vga.ndrv` (SHA-256 `7a8a6599d8d1622a5a3e9a35472bcd5e16a1f38839251f081dd5aeeb3a468ee2`)
  - `g5/firmware/vgabios-stdvga.bin` (SHA-256 `e8fc9e55790dbe3cb31f019a3deb57206ba6c54f5e581adb2ab2677a9d391472`)

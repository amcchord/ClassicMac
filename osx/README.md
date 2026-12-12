# PowerPC Mac OS X runtime

ClassicMac keeps the OS X machine on its own QEMU 10.0.13 engine and
Open Firmware. The profile uses the G4 7400, PMU, persistent Core99 flash,
native USB keyboard and mouse or tablet, ATA disks, Sungem, Screamer and
standard VGA with the RetroBoot widescreen driver. The default video
configuration supplies a software framebuffer. macOS presents it in a
Cocoa window or the optional browser view. Windows and Linux use the
existing native ClassicMac display.

Create a **Power Mac G4 — Mac OS X** and attach your PowerPC installation
disc image. In the installer, partition the disk with Apple Partition
Map and format as Mac OS Extended. If it restarts into the installer,
select the hard disk in ClassicMac's settings and start again. Apple
installation media is supplied by the user.

## Source and firmware

- The RetroBoot engine patch has SHA-256 `46f87c4a24260c5d9684e5cd296ede3ad8ddf52109fdbbde4a7cc458a69fdadf`.
  ClassicMac applies it to upstream QEMU at
  `98f88efe8f07067667b8d9b1a5ce9551d34036c1` (v10.0.13), together with
  ClassicMac's OS X engine patches (`osx/ptolemy-screamer-drift-trim-qemu10.patch`,
  `net/ptolemy-slirp-web-redirect.patch`, and `audio/classicmac-live-mute-qemu10.patch`).
  Native host display and audio are selected at build time. Windows supplies a stub
  for RetroBoot's optional Linux EGL loader. [RetroBoot ead6d3b8](https://github.com/amcchord/RetroBoot/tree/ead6d3b89b8db21e263d1e19de6ffea8b0253200/emulator/osx).
- The firmware uses OpenBIOS `e1e703ac0ad615ab0d7edea54db600aaa629bf07`.
  `scripts/build-osx-openbios.sh` applies `powermac/openbios-classic-macos-8.patch`,
  the patches under `osx/openbios` (airport-radio, sound-objects-terminator,
  pmu, native-find-wordlist, ati-radeon, macosx-profile, macosx-flash,
  macosx-numbers), and `powermac/openbios-ptolemy-fixes.patch` (LBA48,
  SunGEM `"built-in"` for Time Machine, `ofmem_common.c`, HFS/HFS+, and G4
  `altivec` / `data-streams` fixes). The pinned builder and timestamp are
  specified in [RetroBoot's OpenBIOS source lock](https://github.com/amcchord/RetroBoot/blob/ead6d3b89b8db21e263d1e19de6ffea8b0253200/emulator/manifests/sources.lock.json).
  The rebuilt firmware `osx/firmware/openbios-ppc-osx` is `713,644` bytes
  (SHA-256 `dfb2f087a75412d8703b642ddec94129eb89a3faecbab90d39b42bd887909ad9`).
- The GPL VGA driver is built from `ppcvid/driver` (`RetroBoot` base plus DDC EDID hotplug and PCI resize interrupt support for Mac OS X live window resizing) using the existing Retro68 PowerPC toolchain (`osx/firmware/qemu_vga.ndrv`, SHA-256 `7a8a6599d8d1622a5a3e9a35472bcd5e16a1f38839251f081dd5aeeb3a468ee2`), paired with `osx/classicmac-osx-vga-resize.patch` (`-global VGA.host-resize=on`).
- `make_macosx_flash_seed.py` generates the 16 KiB flash template.
  Flash tests exercise the actual device, including erase/program,
  persistence, interrupted-bank recovery and invalid-bank rejection.

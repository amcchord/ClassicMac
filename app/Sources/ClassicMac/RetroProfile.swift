import CryptoKit
import Foundation

/// Fixed firmware identifiers from RetroBoot 7.5.1. Catalogs never supply ROM URLs.
struct RetroROM {
    let label: String
    let filename: String
    let bytes: Int64
    let digest: String

    static let all: [String: RetroROM] = [
        "mac512k": .init(label: "Macintosh 512K", filename: "mac-512k-v1.rom", bytes: 65536,
                          digest: "fe6a1ceff5b3eefe32f20efea967cdf8cd4cada291ede040600e7f6c9e2dfc0e"),
        "macplus": .init(label: "Macintosh Plus", filename: "mac-plus-v3.rom", bytes: 131072,
                          digest: "dd908e2b65772a6b1f0c859c24e9a0d3dcde17b1c6a24f4abd8955846d7895e7"),
        "macse": .init(label: "Macintosh SE", filename: "mac-se-fdhd-v1.rom", bytes: 262144,
                        digest: "bb0cb4786e2e004b701dda9bec475598bc82a4f27eb7b11e6b78dfcee1434f71"),
        "macclassic": .init(label: "Macintosh Classic", filename: "mac-classic-v1.rom", bytes: 524288,
                             digest: "c1c47260bacac2473e21849925fbfdf48e5ab584aaef7c6d54569d0cb6b41cce"),
        "pmac7500": .init(label: "Power Macintosh 7500", filename: "pmac-7500-v2.rom", bytes: 4194304,
                           digest: "098b588dbe12fdfa3d388636e431ccae69cd1c6e984801267b9b2602babbfd22")
    ]

    static func required(_ family: MachineFamily, _ model: String?) -> Self? {
        if family == .oldworldPpc { return all["pmac7500"] }
        guard family == .compact68k, let model, model != "pmac7500" else { return nil }
        return all[model]
    }

    var url: URL { AppPaths.supportDir.appendingPathComponent("ROMs").appendingPathComponent(filename) }
    var installed: Bool { verified(url) }

    private func verified(_ file: URL) -> Bool {
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false, info.fileSize == Int(bytes),
              let data = try? Data(contentsOf: file) else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == digest
    }

    func download() async throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let source = URL(string: "https://mcchord.net/classicmac/roms/")!.appendingPathComponent(filename)
        _ = try await MachineDownloadTransfer(source: source, destination: temp,
                                              expectedBytes: bytes, maximumBytes: bytes).run()
        guard verified(temp) else { throw MachineDownloadError.integrity }
        try Task.checkCancellation()
        try Data(contentsOf: temp).write(to: url, options: .atomic)
    }
}

enum RetroProfile {
    static func prepare(_ vm: VMConfig) throws {
        if vm.machineFamily == .windowsPC {
            guard ["win311", "win95", "win98"].contains(vm.guestOS) else {
                throw MachineDownloadError.unsafeArchive("The Windows profile is missing.")
            }
            return
        }
        guard let rom = RetroROM.required(vm.machineFamily, vm.compactModel), rom.installed else {
            throw MachineDownloadError.unsafeArchive("The Apple ROM is missing or has changed. Download it again from the Library.")
        }
        if vm.machineFamily == .oldworldPpc {
            let url = vm.folder.appendingPathComponent("nvram.img")
            guard try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]).isRegularFile == true,
                  try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == 8192 else {
                throw MachineDownloadError.unsafeArchive("The Power Mac needs 8 KB of NVRAM.")
            }
            // Clear warm-start vectors left by Mac OS 8.6 before a cold boot.
            // Keep XPRAM, display properties and Open Firmware settings.
            var data = try Data(contentsOf: url)
            guard data.count == 8192 else { throw MachineDownloadError.integrity }
            if data[0x1044..<0x1300].contains(where: { $0 != 0 }) {
                data.resetBytes(in: 0x1044..<0x1300)
                try data.write(to: url, options: .atomic)
            }
        } else if !FileManager.default.fileExists(atPath: vm.diskImageURL.path),
                  !FileManager.default.fileExists(atPath: vm.folder.appendingPathComponent("floppy.img").path),
                  !(vm.compactModel == "macclassic" && vm.romDisk == true) {
            throw MachineDownloadError.unsafeArchive("The startup disk is missing.")
        }
    }

    static func arguments(_ vm: VMConfig) -> [String] {
        func path(_ name: String) -> String { QEMUManager.qemuEscape(vm.folder.appendingPathComponent(name).path) }
        let disk = QEMUManager.qemuEscape(vm.diskImageURL.path)
        var args = ["-L", AppPaths.pcBiosDir.path, "-name", QEMUManager.qemuEscape(vm.name),
                    "-rtc", "base=localtime", "-audiodev", vm.sound ? "coreaudio,id=snd0" : "none,id=snd0"]
        if vm.machineFamily == .windowsPC {
            let dos = vm.guestOS == "win311", win98 = vm.guestOS == "win98"
            args += ["-M", win98 ? "pc,acpi=on,vmport=off" : "pc,acpi=off",
                     "-cpu", dos ? "486" : win98 ? "pentium2" : "pentium",
                     "-m", String(vm.ramMB), "-accel", "tcg", "-vga", "std",
                     "-global", "VGA.vgamem_mb=32", "-nic", "none",
                     "-drive", "file=\(disk),format=raw,if=ide,index=0,media=disk",
                     "-device", win98 ? "ES1370,audiodev=snd0,addr=0x4" : "sb16,audiodev=snd0"]
            if win98 { args += ["-global", "PIIX4_PM.disable_s3=1"] }
            return args
        }
        guard let rom = RetroROM.required(vm.machineFamily, vm.compactModel) else { return [] }
        args += ["-bios", rom.url.path, "-action", "reboot=shutdown"]
        if vm.machineFamily == .oldworldPpc {
            args += ["-M", "pmac7500,audiodev=snd0", "-m", String(vm.ramMB), "-accel", "tcg,tb-size=256",
                     "-drive", "file=\(path("nvram.img")),if=mtd,index=0,format=raw",
                     "-drive", "file=\(path("pram.img")),if=mtd,index=1,format=raw",
                     "-drive", "file=\(disk),if=none,id=hd0,format=raw",
                     "-device", "scsi-hd,bus=mesh-scsi.0,scsi-id=0,drive=hd0",
                     "-drive", "if=none,id=cd0,media=cdrom,readonly=on",
                     "-device", "scsi-cd,bus=mesh-scsi.0,scsi-id=3,drive=cd0,vendor=SONY    ,product=CD-ROM CDU-8003A,ver=1.9a,quirk_mode_page_apple_vendor=on,quirk_mode_sense_rom_use_dbd=on,quirk_mode_page_vendor_specific_apple=on,quirk_mode_page_truncated=on"]
        } else if let model = vm.compactModel {
            let romBoot = model == "macclassic" && vm.romDisk == true
            let shift = model == "mac512k" ? 10 : model == "macplus" ? 8 : romBoot ? 9 : 6
            args += ["-accel", "tcg,tb-size=64,thread=single", "-icount", "shift=\(shift),align=on",
                     "-M", model + (romBoot ? ",rom-disk=on" : "") + ",audiodev=snd0",
                     "-m", model == "mac512k" ? "512K" : "4",
                     "-drive", "file=\(path("pram.img")),if=mtd,format=raw"]
            for (index, name) in ["floppy.img", "floppy2.img"].enumerated()
                where FileManager.default.fileExists(atPath: vm.folder.appendingPathComponent(name).path) {
                args += ["-drive", "file=\(path(name)),if=floppy,index=\(index),format=raw"]
            }
            if FileManager.default.fileExists(atPath: vm.diskImageURL.path) {
                args += ["-drive", "file=\(disk),if=none,id=hd0,format=raw",
                         "-device", "scsi-hd,scsi-id=0,drive=hd0"]
            }
        }
        return args
    }
}

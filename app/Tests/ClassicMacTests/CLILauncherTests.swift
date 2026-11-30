import CMachineArchive
import XCTest
@testable import ClassicMac

final class CLILauncherTests: XCTestCase {
    private func makeTempDir(_ name: String = "cli-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeMachineBundle(
        in parent: URL,
        folderName: String,
        config: VMConfig
    ) throws -> URL {
        let bundle = parent.appendingPathComponent("\(folderName).classic", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        var saved = config
        saved.bundleURL = bundle
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(saved).write(to: bundle.appendingPathComponent("config.json"))
        if saved.machineFamily == .pippin {
            try Data(repeating: 0xFF, count: PippinMachine.flashByteCount).write(to: saved.flashImageURL)
            try Data(repeating: 0x00, count: PippinMachine.nvramByteCount).write(to: saved.nvramImageURL)
            try Data(repeating: 0x00, count: PippinMachine.pramByteCount).write(to: saved.pramImageURL)
        } else {
            try Data(count: 4096).write(to: saved.diskImageURL)
        }
        return bundle
    }

    @MainActor
    private func makeStore(tmp: URL, machines: [VMConfig]) throws -> VMStore {
        let indexURL = tmp.appendingPathComponent("library.json")
        let mediaDir = tmp.appendingPathComponent("Media", isDirectory: true)
        var paths: [String] = []
        for vm in machines {
            paths.append(vm.folder.standardizedFileURL.path)
        }
        let data = try JSONEncoder().encode(paths)
        try data.write(to: indexURL)
        return VMStore(indexURL: indexURL, mediaDir: mediaDir, migrateLegacy: false)
    }

    func testParseInfoFlagsAndBareGUI() throws {
        XCTAssertEqual(try CLILauncher.parse(arguments: ["ClassicMac"]), .gui(openBundleURL: nil))
        XCTAssertEqual(try CLILauncher.parse(arguments: ["ClassicMac", "--help"]), .help)
        XCTAssertEqual(try CLILauncher.parse(arguments: ["ClassicMac", "-h"]), .help)
        XCTAssertEqual(try CLILauncher.parse(arguments: ["ClassicMac", "--version"]), .version)
        XCTAssertEqual(try CLILauncher.parse(arguments: ["ClassicMac", "--list-machines"]), .listMachines)

        // Bare .classic opens GUI without direct launch
        XCTAssertEqual(
            try CLILauncher.parse(arguments: ["ClassicMac", "/tmp/Test.classic"]),
            .gui(openBundleURL: URL(fileURLWithPath: "/tmp/Test.classic"))
        )
        // LaunchServices args are ignored
        XCTAssertEqual(
            try CLILauncher.parse(arguments: [
                "ClassicMac", "-psn_0_12345", "-NSDocumentRevisionsDebugMode", "YES",
                "-ApplePersistenceIgnoreState", "YES", "--fullscreen", "--pippin", "/tmp/Game.iso"
            ]),
            .launch(CLILaunchRequest(
                family: .pippin,
                rawDiscPath: "/tmp/Game.iso",
                fullScreen: true
            ))
        )
    }

    func testParseConfigJsonAndFlagsAndErrors() throws {
        let parsedConfig = try CLILauncher.parse(arguments: [
            "ClassicMac", "-l", "-f", "/tmp/Super Marathon.classic/config.json"
        ])
        XCTAssertEqual(
            parsedConfig,
            .launch(CLILaunchRequest(
                machineSelector: "/tmp/Super Marathon.classic",
                fullScreen: true
            ))
        )

        let parsedAll = try CLILauncher.parse(arguments: [
            "ClassicMac", "--launch", "--fullscreen", "--machine=Mac OS 9.2",
            "--ppc", "--cd=/tmp/Game.toast", "--boot-cd", "--ram", "768",
            "--shared-folder=/tmp/Share", "--scale=fit", "--keep-open", "--force-exit"
        ])
        XCTAssertEqual(
            parsedAll,
            .launch(CLILaunchRequest(
                machineSelector: "Mac OS 9.2",
                family: .powerMacG4,
                rawDiscPath: "/tmp/Game.toast",
                bootFromCD: true,
                ramMB: 768,
                sharedFolderPath: "/tmp/Share",
                scaleMode: .fit,
                fullScreen: true,
                keepOpen: true,
                forceExit: true
            ))
        )

        XCTAssertThrowsError(try CLILauncher.parse(arguments: ["ClassicMac", "--fullscreen", "--windowed"]))
        XCTAssertThrowsError(try CLILauncher.parse(arguments: ["ClassicMac", "--boot-cd", "--no-boot-cd"]))
        XCTAssertThrowsError(try CLILauncher.parse(arguments: ["ClassicMac", "--unknown-flag"]))
        XCTAssertThrowsError(try CLILauncher.parse(arguments: ["ClassicMac", "--ram", "abc"]))
        XCTAssertThrowsError(try CLILauncher.parse(arguments: ["ClassicMac", "--scale", "huge"]))
        XCTAssertThrowsError(try CLILauncher.parse(arguments: ["ClassicMac", "--video-out", "secam"]))
        XCTAssertThrowsError(try CLILauncher.parse(arguments: ["ClassicMac", "a.iso", "b.iso"]))
    }

    @MainActor
    func testResolveTargetMachineAndAutoCreatePippin() throws {
        let tmp = try makeTempDir("cli-resolve")
        defer { try? FileManager.default.removeItem(at: tmp) }

        var g4 = VMConfig(name: "Mac OS 9.2", machineFamily: .powerMacG4, ramMB: 512)
        let g4Bundle = try writeMachineBundle(in: tmp, folderName: "Mac OS 9.2", config: g4)
        g4.bundleURL = g4Bundle

        var g4Dup = VMConfig(name: "Mac OS 9.2", machineFamily: .powerMacG4, ramMB: 256)
        let g4DupBundle = try writeMachineBundle(in: tmp, folderName: "Mac OS 9.2 Alt", config: g4Dup)
        g4Dup.bundleURL = g4DupBundle

        var extPippin = VMConfig(name: "External Pippin", machineFamily: .pippin, ramMB: 13)
        let extBundle = try writeMachineBundle(in: tmp, folderName: "External Pippin", config: extPippin)
        extPippin.bundleURL = extBundle

        let store = try makeStore(tmp: tmp, machines: [g4, g4Dup])
        let docsDir = tmp.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        // Duplicate name errors cleanly; UUID succeeds.
        XCTAssertThrowsError(try CLILauncher.resolveTargetMachine(
            for: CLILaunchRequest(machineSelector: "Mac OS 9.2"),
            store: store,
            defaultLibraryDir: docsDir
        ))
        let byUUID = try CLILauncher.resolveTargetMachine(
            for: CLILaunchRequest(machineSelector: g4Dup.id.uuidString.lowercased()),
            store: store,
            defaultLibraryDir: docsDir
        )
        XCTAssertEqual(byUUID.config.id, g4Dup.id)
        XCTAssertTrue(byUUID.isInLibrary)

        // External .classic/config.json is loaded without mutating library.json.
        let byExternal = try CLILauncher.resolveTargetMachine(
            for: CLILaunchRequest(machineSelector: extBundle.appendingPathComponent("config.json").path),
            store: store,
            defaultLibraryDir: docsDir
        )
        XCTAssertEqual(byExternal.config.id, extPippin.id)
        XCTAssertFalse(byExternal.isInLibrary)
        XCTAssertEqual(store.vms.count, 2)

        // Family mismatch fails.
        XCTAssertThrowsError(try CLILauncher.resolveTargetMachine(
            for: CLILaunchRequest(machineSelector: g4.id.uuidString, family: .pippin),
            store: store,
            defaultLibraryDir: docsDir
        ))

        // --pippin with no Pippin in library auto-creates Apple Pippin.classic.
        let autoPippin = try CLILauncher.resolveTargetMachine(
            for: CLILaunchRequest(family: .pippin),
            store: store,
            defaultLibraryDir: docsDir
        )
        XCTAssertEqual(autoPippin.config.machineFamily, .pippin)
        XCTAssertTrue(autoPippin.isInLibrary)
        XCTAssertTrue(FileManager.default.fileExists(atPath: autoPippin.config.flashImageURL.path))
        XCTAssertTrue(store.vms.contains(where: { $0.id == autoPippin.config.id }))

        // --ppc missing in a Pippin-only library throws actionable error.
        let pippinOnlyStore = try makeStore(tmp: tmp, machines: [autoPippin.config])
        XCTAssertThrowsError(try CLILauncher.resolveTargetMachine(
            for: CLILaunchRequest(family: .powerMacG4),
            store: pippinOnlyStore,
            defaultLibraryDir: docsDir
        ))
    }

    @MainActor
    func testEphemeralOverridesAndDiscBootDefaults() throws {
        let tmp = try makeTempDir("cli-overrides")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let shareDir = tmp.appendingPathComponent("Shared", isDirectory: true)
        try FileManager.default.createDirectory(at: shareDir, withIntermediateDirectories: true)

        let fakeROM = tmp.appendingPathComponent("kinka.rom")
        try Data(repeating: 0xAA, count: PippinMachine.romByteCount).write(to: fakeROM)

        var g4 = VMConfig(
            name: "Mac OS 9.2",
            machineFamily: .powerMacG4,
            ramMB: 512,
            useBrowserDisplay: true,
            cdImagePath: nil,
            bootFromCD: false,
            graphicsCard: .atiRadeon
        )
        let g4Bundle = try writeMachineBundle(in: tmp, folderName: "Mac OS 9.2", config: g4)
        g4.bundleURL = g4Bundle
        let originalJSON = try Data(contentsOf: g4.configURL)

        let g4Overrides = CLISessionOverrides(
            cdImagePath: "/tmp/Game.iso",
            bootFromCD: nil,
            ramMB: 768,
            sharedFolderPath: shareDir.path,
            forceBrowserDisplayOff: true
        )
        let effectiveG4 = try g4Overrides.applying(to: g4)
        XCTAssertEqual(effectiveG4.cdImagePath, "/tmp/Game.iso")
        XCTAssertFalse(effectiveG4.bootFromCD) // Hard-disk Mac boots HD and mounts game CD!
        XCTAssertEqual(effectiveG4.ramMB, 768)
        XCTAssertEqual(effectiveG4.sharedFolderPath, shareDir.path)
        XCTAssertFalse(effectiveG4.useBrowserDisplay)
        XCTAssertEqual(QEMUManager.effectiveGraphicsCard(for: effectiveG4), .atiRadeon)
        // Disk config.json must remain untouched.
        XCTAssertEqual(try Data(contentsOf: g4.configURL), originalJSON)

        let pippin = VMConfig(
            name: "Apple Pippin",
            machineFamily: .pippin,
            ramMB: 13,
            cdImagePath: nil,
            bootFromCD: false,
            pippinVideoOut: .ntsc
        )
        let pippinOverrides = CLISessionOverrides(
            cdImagePath: "/tmp/PippinGame.iso",
            bootFromCD: nil,
            pippinROMPath: fakeROM.path,
            pippinVideoOut: .pal,
            ramMB: 16
        )
        let effectivePippin = try pippinOverrides.applying(to: pippin)
        XCTAssertTrue(effectivePippin.bootFromCD) // Pippin boots CD by default
        XCTAssertEqual(effectivePippin.pippinVideoOut, .pal)
        XCTAssertEqual(effectivePippin.width, 640)
        XCTAssertEqual(effectivePippin.height, 512)
        XCTAssertEqual(effectivePippin.ramMB, 16)
        XCTAssertEqual(effectivePippin.pippinROMPath, fakeROM.path)
    }

    func testPrepareDiscImageDirectMountAndRawBinConversionCache() throws {
        let tmp = try makeTempDir("cli-disc-cache")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let cacheDir = tmp.appendingPathComponent("Cache", isDirectory: true)

        // Standard 2048-byte ISO mounts directly in place without copying to cache.
        let standardISO = tmp.appendingPathComponent("Standard.iso")
        try Data(repeating: 0x11, count: 2048 * 2).write(to: standardISO)
        let directResult = try CLILauncher.prepareDiscImage(at: standardISO, cacheDir: cacheDir)
        XCTAssertEqual(directResult.path, standardISO.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheDir.path))

        // Raw 2352-byte .bin + .cue converts to cached 2048-byte .iso and reuses cache.
        var rawSector = Data([0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00])
        rawSector.append(Data([0x00, 0x02, 0x00, 0x01])) // Mode 1
        rawSector.append(Data(repeating: 0x5A, count: 2048))
        rawSector.append(Data(repeating: 0x00, count: 288))
        XCTAssertEqual(rawSector.count, 2352)

        let binURL = tmp.appendingPathComponent("Game (USA).bin")
        try rawSector.write(to: binURL)
        let cueURL = tmp.appendingPathComponent("Game (USA).cue")
        try "FILE \"Game (USA).bin\" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n"
            .write(to: cueURL, atomically: true, encoding: .utf8)

        let firstCached = try CLILauncher.prepareDiscImage(at: cueURL, cacheDir: cacheDir)
        XCTAssertEqual(firstCached.pathExtension, "iso")
        XCTAssertTrue(firstCached.path.hasPrefix(cacheDir.path))
        let payload = try Data(contentsOf: firstCached)
        XCTAssertEqual(payload, Data(repeating: 0x5A, count: 2048))

        // Subsequent lookup hits the exact cached ISO.
        let mtimeBefore = try FileManager.default.attributesOfItem(atPath: firstCached.path)[.modificationDate] as? Date
        let secondCached = try CLILauncher.prepareDiscImage(at: cueURL, cacheDir: cacheDir)
        let mtimeAfter = try FileManager.default.attributesOfItem(atPath: secondCached.path)[.modificationDate] as? Date
        XCTAssertEqual(firstCached, secondCached)
        XCTAssertEqual(mtimeBefore, mtimeAfter)

        // Synthetic Stored ZIP containing .cue + 2352-byte .bin extracts and caches ISO.
        let zipURL = tmp.appendingPathComponent("Game (USA).zip")
        let cueData = Data("FILE \"Track01.bin\" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n".utf8)
        let zipData = makeStoredZip(entries: [("Game.cue", cueData), ("Track01.bin", rawSector)])
        try zipData.write(to: zipURL)

        let zipCached = try CLILauncher.prepareDiscImage(at: zipURL, cacheDir: cacheDir)
        XCTAssertEqual(zipCached.pathExtension, "iso")
        XCTAssertTrue(zipCached.path.hasPrefix(cacheDir.path))
        XCTAssertEqual(try Data(contentsOf: zipCached), Data(repeating: 0x5A, count: 2048))

        let zipCachedAgain = try CLILauncher.prepareDiscImage(at: zipURL, cacheDir: cacheDir)
        XCTAssertEqual(zipCached, zipCachedAgain)
    }

    private func makeStoredZip(entries: [(String, Data)]) -> Data {
        func appendLE16(_ buf: inout Data, _ v: UInt16) {
            buf.append(UInt8(v & 0xff))
            buf.append(UInt8((v >> 8) & 0xff))
        }
        func appendLE32(_ buf: inout Data, _ v: UInt32) {
            buf.append(UInt8(v & 0xff))
            buf.append(UInt8((v >> 8) & 0xff))
            buf.append(UInt8((v >> 16) & 0xff))
            buf.append(UInt8((v >> 24) & 0xff))
        }
        func crc32(_ data: Data) -> UInt32 {
            var crc: UInt32 = 0xffffffff
            for byte in data {
                crc ^= UInt32(byte)
                for _ in 0..<8 {
                    crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb88320 : (crc >> 1)
                }
            }
            return crc ^ 0xffffffff
        }

        var zip = Data()
        var cd = Data()
        for (name, payload) in entries {
            let nameData = Data(name.utf8)
            let off = UInt32(zip.count)
            let crc = crc32(payload)
            appendLE32(&zip, 0x04034B50)
            appendLE16(&zip, 20)
            appendLE16(&zip, 0)
            appendLE16(&zip, 0)
            appendLE16(&zip, 0)
            appendLE16(&zip, 0)
            appendLE32(&zip, crc)
            appendLE32(&zip, UInt32(payload.count))
            appendLE32(&zip, UInt32(payload.count))
            appendLE16(&zip, UInt16(nameData.count))
            appendLE16(&zip, 0)
            zip.append(nameData)
            zip.append(payload)

            appendLE32(&cd, 0x02014B50)
            appendLE16(&cd, 20)
            appendLE16(&cd, 20)
            appendLE16(&cd, 0)
            appendLE16(&cd, 0)
            appendLE16(&cd, 0)
            appendLE16(&cd, 0)
            appendLE32(&cd, crc)
            appendLE32(&cd, UInt32(payload.count))
            appendLE32(&cd, UInt32(payload.count))
            appendLE16(&cd, UInt16(nameData.count))
            appendLE16(&cd, 0)
            appendLE16(&cd, 0)
            appendLE16(&cd, 0)
            appendLE16(&cd, 0)
            appendLE32(&cd, 0)
            appendLE32(&cd, off)
            cd.append(nameData)
        }
        let cdOffset = UInt32(zip.count)
        zip.append(cd)
        appendLE32(&zip, 0x06054B50)
        appendLE16(&zip, 0)
        appendLE16(&zip, 0)
        appendLE16(&zip, UInt16(entries.count))
        appendLE16(&zip, UInt16(entries.count))
        appendLE32(&zip, UInt32(cd.count))
        appendLE32(&zip, cdOffset)
        appendLE16(&zip, 0)
        return zip
    }
}

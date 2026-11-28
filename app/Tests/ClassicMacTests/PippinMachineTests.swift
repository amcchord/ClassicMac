import Carbon.HIToolbox
import CMachineArchive
import CryptoKit
import XCTest
@testable import ClassicMac

final class PippinMachineTests: XCTestCase {
    func testPippinConfigSanitizeAndEncodeDecodeRoundTrip() throws {
        var config = VMConfig(
            name: "  Pippin Test  ",
            machineFamily: .pippin,
            ramMB: 99,
            diskSizeGB: 32,
            cdImagePath: "/tmp/game.iso",
            networking: true,
            sound: true,
            printingEnabled: true,
            tabletInput: true,
            classicInputHelpers: true,
            sharedFolderPath: "/tmp/share",
            pippinVideoOut: .pal,
            flashImageName: "save.img",
            pippinROMPath: " /tmp/kinka13.rom "
        )
        XCTAssertEqual(config.name, "Pippin Test")
        XCTAssertEqual(config.ramMB, PippinMachine.maxRAMMB)
        XCTAssertEqual(config.width, 640)
        XCTAssertEqual(config.height, 512)
        XCTAssertEqual(config.effectivePippinVideoOut, .pal)
        XCTAssertEqual(config.flashImageName, "save.img")
        XCTAssertEqual(config.pippinROMPath, "/tmp/kinka13.rom")
        XCTAssertFalse(config.networking)
        XCTAssertFalse(config.printingEnabled)
        XCTAssertFalse(config.tabletInput)
        XCTAssertNil(config.sharedFolderPath)
        XCTAssertTrue(config.bootFromCD)

        config.ramMB = 5
        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(VMConfig.self, from: encoded)
        XCTAssertEqual(decoded.machineFamily, .pippin)
        XCTAssertEqual(decoded.ramMB, 5)
        XCTAssertEqual(decoded.pippinVideoOut, .pal)
        XCTAssertEqual(decoded.flashImageName, "save.img")
        XCTAssertEqual(decoded.pippinROMPath, "/tmp/kinka13.rom")
    }

    func testLegacyConfigWithoutPippinKeysDecodesCleanly() throws {
        let legacyJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "Old G4",
          "machineFamily": "powerMacG4",
          "ramMB": 256,
          "diskImageName": "disk.img",
          "pramImageName": "pram.img",
          "diskSizeGB": 16,
          "width": 1024,
          "height": 768,
          "depth": 16,
          "useEnhancedFramebuffer": false,
          "customResolution": false,
          "useBrowserDisplay": false,
          "bootFromCD": false,
          "bootFromFloppy": false,
          "networking": true,
          "sound": true,
          "printingEnabled": false,
          "useG4CPU": true,
          "useVirtioDisk": false
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(VMConfig.self, from: legacyJSON)
        XCTAssertEqual(decoded.machineFamily, .powerMacG4)
        XCTAssertNil(decoded.pippinVideoOut)
        XCTAssertNil(decoded.flashImageName)
        XCTAssertNil(decoded.pippinROMPath)
    }

    func testROMValidationAndPersistenceImages() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("pippin-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        let badROM = tmp.appendingPathComponent("short.rom")
        try Data(repeating: 0x00, count: 1024).write(to: badROM)
        XCTAssertThrowsError(try PippinMachine.validateROM(at: badROM))

        let goodROM = tmp.appendingPathComponent("pippin.rom")
        try Data(repeating: 0xAA, count: PippinMachine.romByteCount).write(to: goodROM)
        let label = try PippinMachine.validateROM(at: goodROM)
        XCTAssertEqual(label, "Pippin Boot ROM (4 MB)")

        let bundle = tmp.appendingPathComponent("Test.classic", isDirectory: true)
        let cfg = VMConfig(
            name: "Pippin",
            machineFamily: .pippin,
            ramMB: 13,
            pippinVideoOut: .ntsc,
            bundleURL: bundle
        )
        try PippinMachine.ensurePersistenceImages(for: cfg)

        let flashData = try Data(contentsOf: cfg.flashImageURL)
        XCTAssertEqual(flashData.count, PippinMachine.flashByteCount)
        XCTAssertTrue(flashData.allSatisfy { $0 == 0xFF })

        let nvramData = try Data(contentsOf: cfg.nvramImageURL)
        XCTAssertEqual(nvramData.count, PippinMachine.nvramByteCount)
        XCTAssertTrue(nvramData.allSatisfy { $0 == 0x00 })

        let pramData = try Data(contentsOf: cfg.pramImageURL)
        XCTAssertEqual(pramData.count, PippinMachine.pramByteCount)
    }

    func testConvertRaw2352BinToISO() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("pippin-bin-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        // Build two 2352-byte Mode 1 raw sectors (sync header + mode=1 + 2048 payload)
        var raw = Data()
        for sectorIdx in 0..<2 {
            var block = Data(repeating: 0, count: 2352)
            block.replaceSubrange(0..<12, with: [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                                                 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00])
            block[15] = 0x01 // Mode 1 -> user data at offset 16..2064
            block.replaceSubrange(16..<(16 + 2048), with: Data(repeating: UInt8(0x10 + sectorIdx), count: 2048))
            raw.append(block)
        }

        let binURL = tmp.appendingPathComponent("disc.bin")
        let isoURL = tmp.appendingPathComponent("disc.iso")
        try raw.write(to: binURL)
        XCTAssertTrue(PippinMachine.isRaw2352CDImage(at: binURL))

        try PippinMachine.convertRawBinToISO(from: binURL, to: isoURL)
        let iso = try Data(contentsOf: isoURL)
        XCTAssertEqual(iso.count, 4096)
        XCTAssertEqual(iso[0], 0x10)
        XCTAssertEqual(iso[2047], 0x10)
        XCTAssertEqual(iso[2048], 0x11)
        XCTAssertEqual(iso[4095], 0x11)
    }

    @MainActor
    func testBuildArgumentsWithAndWithoutCD() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pippin-args-\(UUID().uuidString).classic", isDirectory: true)
        let rom = tmp.appendingPathComponent("pippin.rom")

        let withCD = VMConfig(
            name: "Marathon, Pippin",
            machineFamily: .pippin,
            ramMB: 13,
            cdImagePath: "/tmp/Super_Marathon.iso",
            sound: true,
            pippinVideoOut: .vga,
            pippinROMPath: rom.path,
            bundleURL: tmp
        )
        let args = QEMUManager.buildArguments(for: withCD)
        XCTAssertTrue(args.contains("tcg,tb-size=512"))
        XCTAssertTrue(args.contains("pippin,video-out=vga,audiodev=snd0"))
        XCTAssertTrue(args.contains("coreaudio,id=snd0,out.buffer-length=50000"))
        XCTAssertTrue(args.contains("file=/tmp/Super_Marathon.iso,if=none,id=cd0,media=cdrom,readonly=on,format=raw"))
        XCTAssertTrue(args.contains(PippinMachine.scsiCDDeviceSpec))
        XCTAssertTrue(args.contains("Marathon,, Pippin"))

        let noCD = VMConfig(
            name: "Empty Pippin",
            machineFamily: .pippin,
            ramMB: 5,
            cdImagePath: nil,
            sound: false,
            pippinVideoOut: .ntsc,
            bundleURL: tmp
        )
        let noCDArgs = QEMUManager.buildArguments(for: noCD)
        XCTAssertTrue(noCDArgs.contains("pippin,video-out=ntsc,audiodev=snd0"))
        XCTAssertTrue(noCDArgs.contains("none,id=snd0"))
        XCTAssertTrue(noCDArgs.contains("if=none,id=cd0,media=cdrom,readonly=on"))
        XCTAssertTrue(noCDArgs.contains(PippinMachine.scsiCDDeviceSpec))
    }

    func testGuestBootFramePippinLogoDetection() {
        let width = 640, height = 480
        let black = [UInt8](repeating: 0, count: width * height * 4)
        let blackReady = black.withUnsafeBytes {
            GuestBootFrame.isReady($0.baseAddress!, width: width, height: height, stride: width * 4, family: .pippin)
        }
        XCTAssertFalse(blackReady)

        // Centered white/silver logo patch over pure black background
        var splash = black
        for y in 200..<280 {
            for x in 260..<380 {
                let offset = (y * width + x) * 4
                splash[offset] = 220
                splash[offset + 1] = 220
                splash[offset + 2] = 220
            }
        }
        let splashReady = splash.withUnsafeBytes {
            GuestBootFrame.isReady($0.baseAddress!, width: width, height: height, stride: width * 4, family: .pippin)
        }
        XCTAssertTrue(splashReady)
    }

    func testCheckpointCreateAndRestoreForPippin() throws {
        let fm = FileManager.default
        let bundle = fm.temporaryDirectory.appendingPathComponent("pippin-cp-\(UUID().uuidString).classic", isDirectory: true)
        defer { try? fm.removeItem(at: bundle) }

        let config = VMConfig(name: "Pippin CP", machineFamily: .pippin, bundleURL: bundle)
        try PippinMachine.ensurePersistenceImages(for: config)

        let cp = try VMCheckpointStore.create(for: config, label: "Clean Flash")
        XCTAssertEqual(cp.diskBytes, Int64(PippinMachine.flashByteCount))
        XCTAssertEqual(VMCheckpointStore.list(in: bundle).count, 1)

        // Overwrite live flash with zeroes, then restore checkpoint
        try Data(repeating: 0x00, count: PippinMachine.flashByteCount).write(to: config.flashImageURL)
        try VMCheckpointStore.restore(cp.id, for: config, createBackup: false)

        let restoredFlash = try Data(contentsOf: config.flashImageURL)
        XCTAssertTrue(restoredFlash.allSatisfy { $0 == 0xFF })
    }

    func testPippinControlConfigRoundTripDeduplicationAndClamping() throws {
        var controls = PippinControlConfig.defaultConfig
        XCTAssertEqual(controls.keyCode(for: .blue), UInt16(kVK_ANSI_W))
        XCTAssertEqual(controls.button(forKeyCode: UInt16(kVK_ANSI_W)), .blue)
        XCTAssertEqual(controls.gamepadInput(for: .green), .buttonB)

        // Assigning a key or gamepad input already bound elsewhere clears the duplicate.
        controls.setKeyCode(UInt16(kVK_ANSI_W), for: .red)
        XCTAssertNil(controls.keyCode(for: .blue))
        XCTAssertEqual(controls.keyCode(for: .red), UInt16(kVK_ANSI_W))

        controls.setGamepadInput(.buttonB, for: .yellow)
        XCTAssertNil(controls.gamepadInput(for: .green))
        XCTAssertEqual(controls.gamepadInput(for: .yellow), .buttonB)

        controls.stickMode = .leftDpadRightTrackball
        controls.stickSensitivity = 9.0
        controls.stickDeadzone = 0.01

        let config = VMConfig(name: "Pippin Pads", machineFamily: .pippin, pippinControls: controls)
        XCTAssertEqual(config.pippinControls?.stickSensitivity, PippinControlConfig.maxSensitivity)
        XCTAssertEqual(config.pippinControls?.stickDeadzone, PippinControlConfig.minDeadzone)

        let data = try JSONEncoder().encode(config)
        let jsonObject = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let encodedControls = try XCTUnwrap(jsonObject["pippinControls"] as? [String: Any])
        XCTAssertTrue(encodedControls["keyboardBindings"] is [String: Any])
        XCTAssertTrue(encodedControls["gamepadBindings"] is [String: Any])

        let decoded = try JSONDecoder().decode(VMConfig.self, from: data)
        XCTAssertEqual(decoded.pippinControls, config.pippinControls)

        // Non-Pippin machines clear pippinControls during sanitize.
        let g4 = VMConfig(name: "G4", machineFamily: .powerMacG4, pippinControls: controls)
        XCTAssertNil(g4.pippinControls)
    }

    @MainActor
    func testPippinButtonBitMaskAndStickMath() {
        let allMask = PippinButton.allCases.reduce(UInt32(0)) { $0 | $1.bitMask }
        XCTAssertEqual(allMask, 0x3FF07)
        XCTAssertEqual(PippinButton.square.bitMask, 1 << 0)
        XCTAssertEqual(PippinButton.circle.bitMask, 1 << 1)
        XCTAssertEqual(PippinButton.triangle.bitMask, 1 << 2)
        XCTAssertEqual(PippinButton.blue.bitMask, 1 << 8)
        XCTAssertEqual(PippinButton.yellow.bitMask, 1 << 9)
        XCTAssertEqual(PippinButton.dpadUp.bitMask, 1 << 10)
        XCTAssertEqual(PippinButton.dpadLeft.bitMask, 1 << 11)
        XCTAssertEqual(PippinButton.dpadRight.bitMask, 1 << 12)
        XCTAssertEqual(PippinButton.dpadDown.bitMask, 1 << 13)
        XCTAssertEqual(PippinButton.red.bitMask, 1 << 14)
        XCTAssertEqual(PippinButton.green.bitMask, 1 << 15)
        XCTAssertEqual(PippinButton.rightTrigger.bitMask, 1 << 16)
        XCTAssertEqual(PippinButton.leftTrigger.bitMask, 1 << 17)

        let merged = PippinControllerManager.mergedMask(
            keyboardMask: PippinButton.dpadUp.bitMask | 0x8000_0000,
            gamepadMask: PippinButton.red.bitMask
        )
        XCTAssertEqual(merged, PippinButton.dpadUp.bitMask | PippinButton.red.bitMask)

        // Within radial deadzone -> zero motion
        let zeroDelta = PippinControllerManager.stickTrackballDelta(x: 0.1, y: 0.05, deadzone: 0.15, sensitivity: 1.0)
        XCTAssertEqual(zeroDelta.dx, 0)
        XCTAssertEqual(zeroDelta.dy, 0)

        // Full right + up flips Y for screen coordinates
        let fullDelta = PippinControllerManager.stickTrackballDelta(x: 1.0, y: 0.0, deadzone: 0.15, sensitivity: 1.0)
        XCTAssertEqual(fullDelta.dx, 14.0, accuracy: 0.001)
        XCTAssertEqual(fullDelta.dy, 0.0, accuracy: 0.001)

        let upDelta = PippinControllerManager.stickTrackballDelta(x: 0.0, y: 1.0, deadzone: 0.15, sensitivity: 1.0)
        XCTAssertEqual(upDelta.dx, 0.0, accuracy: 0.001)
        XCTAssertEqual(upDelta.dy, -14.0, accuracy: 0.001)
    }

    func testDisplaySessionSendsGamepadMessage() throws {
        XCTAssertEqual(DisplayMessage.gamepad.rawValue, 23)
    }

    func testKnownPippinROMSHA1Labels() throws {
        XCTAssertEqual(PippinMachine.knownROMSHA1[PippinMachine.kinka13SHA1], "Pippin Kinka 1.3 (4 MB)")
        XCTAssertEqual(PippinMachine.knownROMSHA1["6478ee9e8d5cfe3b00f699f7072482210e00c5cc"], "Pippin Kinka 1.0 (4 MB)")
        XCTAssertEqual(PippinMachine.knownROMSHA1["eb8739cab1807c6c7c51acc7f4a3afc1f9c6ddbb"], "Pippin Kinka Dev (4 MB)")
        XCTAssertEqual(PippinMachine.archiveOrgROMURLs.count, 2)
        for url in PippinMachine.archiveOrgROMURLs {
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, "archive.org")
        }
    }

    func testDownloadKinka13SuccessWithStubAndProgress() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("pippin-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        let payload = Data(repeating: 0x5A, count: PippinMachine.romByteCount)
        let sha256 = PippinMachine.romSHA256(data: payload)
        let url = URL(string: "https://archive.example.org/pippin-kinka13.rom")!
        let session = StubURLProtocol.session(responses: [
            url: .ok(data: payload),
        ])

        final class PhaseRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var phases: [PippinROMDownloader.DownloadPhase] = []
            func record(_ phase: PippinROMDownloader.DownloadPhase) {
                lock.lock()
                phases.append(phase)
                lock.unlock()
            }
        }
        let recorder = PhaseRecorder()
        let dest = tmp.appendingPathComponent("ROMs/pippin.rom")

        let installed = try await PippinROMDownloader.downloadKinka13(
            to: dest,
            mirrors: [url],
            expectedSHA256: sha256,
            session: session
        ) { phase in
            recorder.record(phase)
        }

        XCTAssertEqual(installed, dest)
        XCTAssertEqual(try Data(contentsOf: dest), payload)
        XCTAssertEqual(recorder.phases.first, .connecting)
        XCTAssertTrue(recorder.phases.contains(.verifying))
    }

    func testDownloadKinka13FallsBackToSecondMirror() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("pippin-fallback-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        let payload = Data(repeating: 0x3C, count: PippinMachine.romByteCount)
        let sha256 = PippinMachine.romSHA256(data: payload)
        let badURL = URL(string: "https://archive.example.org/mirror1.rom")!
        let goodURL = URL(string: "https://archive.example.org/mirror2.rom")!
        let session = StubURLProtocol.session(responses: [
            badURL: .status(503),
            goodURL: .ok(data: payload),
        ])

        let dest = tmp.appendingPathComponent("pippin.rom")
        let installed = try await PippinROMDownloader.downloadKinka13(
            to: dest,
            mirrors: [badURL, goodURL],
            expectedSHA256: sha256,
            session: session
        )
        XCTAssertEqual(installed, dest)
        XCTAssertEqual(try Data(contentsOf: dest), payload)
    }

    func testDownloadKinka13RejectsChecksumSizeStatusAndInsecureURL() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("pippin-reject-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        let full = Data(repeating: 0x7E, count: PippinMachine.romByteCount)
        let wrongDigest = String(repeating: "0", count: 64)
        let badDigestURL = URL(string: "https://archive.example.org/bad-digest.rom")!
        let shortURL = URL(string: "https://archive.example.org/short.rom")!
        let missingURL = URL(string: "https://archive.example.org/404.rom")!
        let httpURL = URL(string: "http://archive.example.org/insecure.rom")!

        let session = StubURLProtocol.session(responses: [
            badDigestURL: .ok(data: full),
            shortURL: .ok(data: Data(repeating: 0x7E, count: 2048)),
            missingURL: .status(404),
        ])

        for url in [badDigestURL, shortURL, missingURL, httpURL] {
            let dest = tmp.appendingPathComponent("\(UUID().uuidString).rom")
            do {
                _ = try await PippinROMDownloader.downloadKinka13(
                    to: dest,
                    mirrors: [url],
                    expectedSHA256: wrongDigest,
                    session: session
                )
                XCTFail("Expected downloadKinka13 to reject \(url)")
            } catch {
                XCTAssertFalse(fm.fileExists(atPath: dest.path))
                let dirFiles = try fm.contentsOfDirectory(atPath: tmp.path)
                XCTAssertTrue(dirFiles.allSatisfy { !$0.contains(".part.") })
            }
        }
    }

    func testPippinGameCatalogParseFilterDeduplicateAndSort() throws {
        let redumpJSON = """
        {
          "result": [
            {"name": "Tamagotchi CD-ROM (Japan).zip", "source": "original", "size": "22000000", "sha1": "0123456789abcdef0123456789abcdef01234567"},
            {"name": "Mr. Potato Head Saves Veggie Valley (USA).zip", "source": "original", "size": "45000000", "sha1": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
            {"name": "Pippin Navigator CD Ver. 1.1 (Japan) (Rev A).zip", "source": "original", "size": "38000000"},
            {"name": "[BIOS] Bandai Pippin Kinka 1.3.zip", "source": "original", "size": "4194304"},
            {"name": "Atmark Key Utility.img.zip", "source": "original", "size": "84000"}
          ]
        }
        """.data(using: .utf8)!

        let nonRedumpJSON = """
        {
          "result": [
            {"name": "Tamagotchi CD-ROM (Japan).zip", "source": "original", "size": "21000000"},
            {"name": "Super Marathon (USA).zip", "source": "original", "size": "250000000", "sha1": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},
            {"name": "@World Basics (USA).zip", "source": "original", "size": "18000000"},
            {"name": "Private Disc (USA).zip", "source": "original", "size": "20000000", "private": true},
            {"name": "Tunin' Glue (Europe).zip", "source": "original", "size": "90000000"},
            {"name": "Zebra Title (Japan).zip", "source": "original", "size": "15000000"}
          ]
        }
        """.data(using: .utf8)!

        let redump = try PippinGameCatalog.parseArchiveFiles(
            redumpJSON, collection: "bandai-pippin-redump", sourceLabel: "Redump"
        )
        XCTAssertEqual(redump.count, 3)

        let nonRedump = try PippinGameCatalog.parseArchiveFiles(
            nonRedumpJSON, collection: "non-redump_apple-bandai_pippin", sourceLabel: "Archive.org"
        )
        XCTAssertEqual(nonRedump.count, 5)

        let merged = PippinGameCatalog.mergeAndSort([redump, nonRedump])
        // Tamagotchi (Japan) deduplicated preferring Redump; featured items come first
        XCTAssertEqual(merged.count, 7)
        XCTAssertEqual(merged[0].title, "Super Marathon")
        XCTAssertEqual(merged[1].title, "Pippin Navigator CD Ver. 1.1")
        XCTAssertEqual(merged[2].title, "@World Basics")
        XCTAssertTrue(merged.contains(where: { $0.title == "Tamagotchi CD-ROM" && $0.sourceLabel == "Redump" }))
        XCTAssertEqual(merged.last?.title, "Zebra Title")

        let europe = merged.first(where: { $0.region == .europe })
        XCTAssertEqual(europe?.suggestedVideoOut, .pal)
        let tunin = try XCTUnwrap(europe)
        XCTAssertTrue(tunin.downloadURL.absoluteString.contains("Tunin'%20Glue%20(Europe).zip"))
    }

    func testPippinZipExtractorMode1Mode2MultiTrackAndSecurity() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("pippin-zip-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        func makeRawSector(mode: UInt8, fill: UInt8) -> Data {
            var sector = Data(repeating: 0, count: 2352)
            sector.replaceSubrange(0..<12, with: [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                                                  0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00])
            sector[15] = mode
            let offset = (mode == 2) ? 24 : 16
            sector.replaceSubrange(offset..<(offset + 2048), with: Data(repeating: fill, count: 2048))
            return sector
        }

        // 1. Deflate ZIP with Mode 2 .bin + Track 02 audio + .cue selecting Track 01
        let dataBin = makeRawSector(mode: 2, fill: 0x33) + makeRawSector(mode: 2, fill: 0x44)
        let audioBin = Data(repeating: 0xEE, count: 2352 * 4) // larger audio track that must NOT be chosen
        let cue = """
        FILE "Track 01.bin" BINARY
          TRACK 01 MODE2/2352
            INDEX 01 00:00:00
        FILE "Track 02.bin" BINARY
          TRACK 02 AUDIO
            INDEX 01 00:00:00
        """.data(using: .utf8)!

        let multiZip = tmp.appendingPathComponent("game.zip")
        try ZipFixtureBuilder.writeZip(to: multiZip, entries: [
            (name: "Game.cue", data: cue, deflate: false),
            (name: "Track 01.bin", data: dataBin, deflate: true),
            (name: "Track 02.bin", data: audioBin, deflate: false),
        ])
        let outISO = tmp.appendingPathComponent("out.iso")
        var err = [CChar](repeating: 0, count: 256)
        let ok = multiZip.path.withCString { z in
            outISO.path.withCString { o in
                cm_extract_pippin_zip_to_iso(z, o, nil, nil, nil, &err, err.count)
            }
        }
        let errMsg = String(decoding: err.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        XCTAssertTrue(ok, errMsg)
        let isoData = try Data(contentsOf: outISO)
        XCTAssertEqual(isoData.count, 4096)
        XCTAssertEqual(isoData[0], 0x33)
        XCTAssertEqual(isoData[2047], 0x33)
        XCTAssertEqual(isoData[2048], 0x44)
        XCTAssertEqual(isoData[4095], 0x44)

        // 2. Stored 2048-byte ISO passthrough
        let directISO = Data(repeating: 0x7A, count: 4096)
        let isoZip = tmp.appendingPathComponent("direct.zip")
        try ZipFixtureBuilder.writeZip(to: isoZip, entries: [
            (name: "disc.iso", data: directISO, deflate: false)
        ])
        let outDirect = tmp.appendingPathComponent("direct.iso")
        XCTAssertTrue(isoZip.path.withCString { z in
            outDirect.path.withCString { o in
                cm_extract_pippin_zip_to_iso(z, o, nil, nil, nil, &err, err.count)
            }
        })
        XCTAssertEqual(try Data(contentsOf: outDirect), directISO)

        // 3. Path traversal rejection
        let evilZip = tmp.appendingPathComponent("evil.zip")
        try ZipFixtureBuilder.writeZip(to: evilZip, entries: [
            (name: "../evil.iso", data: directISO, deflate: false)
        ])
        let outEvil = tmp.appendingPathComponent("evil.iso")
        XCTAssertFalse(evilZip.path.withCString { z in
            outEvil.path.withCString { o in
                cm_extract_pippin_zip_to_iso(z, o, nil, nil, nil, &err, err.count)
            }
        })
        XCTAssertFalse(fm.fileExists(atPath: outEvil.path))

        // 4. CRC corruption rejection
        var corruptedZipBytes = try Data(contentsOf: isoZip)
        // Corrupt last byte inside payload (before CD) or flip a bit in stored payload
        corruptedZipBytes[40] ^= 0xFF
        let badCRCZip = tmp.appendingPathComponent("badcrc.zip")
        try corruptedZipBytes.write(to: badCRCZip)
        let outBadCRC = tmp.appendingPathComponent("badcrc.iso")
        XCTAssertFalse(badCRCZip.path.withCString { z in
            outBadCRC.path.withCString { o in
                cm_extract_pippin_zip_to_iso(z, o, nil, nil, nil, &err, err.count)
            }
        })
        XCTAssertFalse(fm.fileExists(atPath: outBadCRC.path))
    }

    func testPippinGameDownloaderResumeVerifyAndReject() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("pippin-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        let cache = tmp.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)

        var mode1Sector = Data(repeating: 0, count: 2352)
        mode1Sector.replaceSubrange(0..<12, with: [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                                                   0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00])
        mode1Sector[15] = 0x01
        mode1Sector.replaceSubrange(16..<(16 + 2048), with: Data(repeating: 0x5C, count: 2048))

        let zipURL = tmp.appendingPathComponent("fixture.zip")
        try ZipFixtureBuilder.writeZip(to: zipURL, entries: [
            (name: "Game (USA).bin", data: mode1Sector, deflate: true)
        ])
        let zipData = try Data(contentsOf: zipURL)
        let sha1 = Insecure.SHA1.hash(data: zipData).map { String(format: "%02x", $0) }.joined()

        let remoteURL = URL(string: "https://archive.example.org/download/pippin/Game%20(USA).zip")!
        let session = StubURLProtocol.session(responses: [
            remoteURL: .rangeAware(data: zipData)
        ])

        let entry = PippinGameEntry(
            id: "test/Game (USA).zip",
            title: "Game",
            displayName: "Game (USA)",
            region: .usa,
            sourceLabel: "Archive.org",
            collection: "test",
            fileName: "Game (USA).zip",
            downloadURL: remoteURL,
            archiveBytes: Int64(zipData.count),
            sha1: sha1,
            suggestedVideoOut: .ntsc,
            featuredRank: 0
        )

        // Pre-seed first 40 bytes in cache to test HTTP Range 206 resume.
        let partFile = cache.appendingPathComponent("\(sha1).zip.part")
        try zipData.prefix(40).write(to: partFile)

        let destISO = tmp.appendingPathComponent("Game (USA).iso")
        let extracted = try await PippinGameDownloader.downloadAndExtract(
            entry,
            to: destISO,
            cacheDir: cache,
            session: session
        )
        XCTAssertEqual(extracted, destISO)
        let outISO = try Data(contentsOf: destISO)
        XCTAssertEqual(outISO.count, 2048)
        XCTAssertTrue(outISO.allSatisfy { $0 == 0x5C })
        XCTAssertFalse(fm.fileExists(atPath: partFile.path))

        // Wrong SHA-1 should fail and remove partial download
        let badEntry = PippinGameEntry(
            id: entry.id,
            title: entry.title,
            displayName: entry.displayName,
            region: entry.region,
            sourceLabel: entry.sourceLabel,
            collection: entry.collection,
            fileName: entry.fileName,
            downloadURL: remoteURL,
            archiveBytes: entry.archiveBytes,
            sha1: String(repeating: "f", count: 40),
            suggestedVideoOut: .ntsc,
            featuredRank: 0
        )
        let destBad = tmp.appendingPathComponent("Bad.iso")
        do {
            _ = try await PippinGameDownloader.downloadAndExtract(
                badEntry, to: destBad, cacheDir: cache, session: session
            )
            XCTFail("Expected SHA-1 mismatch failure")
        } catch {
            XCTAssertFalse(fm.fileExists(atPath: destBad.path))
        }

        // Insecure HTTP must be rejected
        let httpEntry = PippinGameEntry(
            id: "bad/http.zip",
            title: "HTTP",
            displayName: "HTTP (USA)",
            region: .usa,
            sourceLabel: "Archive.org",
            collection: "test",
            fileName: "http.zip",
            downloadURL: URL(string: "http://archive.example.org/test.zip")!,
            archiveBytes: Int64(zipData.count),
            sha1: sha1,
            suggestedVideoOut: .ntsc,
            featuredRank: 0
        )
        do {
            _ = try await PippinGameDownloader.downloadAndExtract(
                httpEntry, to: tmp.appendingPathComponent("http.iso"), cacheDir: cache, session: session
            )
            XCTFail("Expected HTTPS requirement rejection")
        } catch {
            // expected
        }
    }
}

private enum ZipFixtureBuilder {
    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = UInt32(bitPattern: -Int32(crc & 1))
                crc = (crc >> 1) ^ (0xEDB88320 & mask)
            }
        }
        return ~crc
    }

    private static func rawDeflate(_ data: Data) throws -> Data {
        // Apple's NSData.compressed(using: .zlib) produces raw RFC 1951 deflate streams.
        try (data as NSData).compressed(using: .zlib) as Data
    }

    private static func append16(_ d: inout Data, _ v: UInt16) {
        d.append(UInt8(v & 0xFF))
        d.append(UInt8((v >> 8) & 0xFF))
    }

    private static func append32(_ d: inout Data, _ v: UInt32) {
        d.append(UInt8(v & 0xFF))
        d.append(UInt8((v >> 8) & 0xFF))
        d.append(UInt8((v >> 16) & 0xFF))
        d.append(UInt8((v >> 24) & 0xFF))
    }

    static func writeZip(to url: URL, entries: [(name: String, data: Data, deflate: Bool)]) throws {
        var archive = Data()
        var centralDir = Data()

        for item in entries {
            let nameData = Data(item.name.utf8)
            let crc = crc32(item.data)
            let method: UInt16 = item.deflate ? 8 : 0
            let payload = item.deflate ? try rawDeflate(item.data) : item.data
            let localOffset = UInt32(archive.count)

            append32(&archive, 0x04034B50)
            append16(&archive, 20)
            append16(&archive, 0)
            append16(&archive, method)
            append16(&archive, 0)
            append16(&archive, 0)
            append32(&archive, crc)
            append32(&archive, UInt32(payload.count))
            append32(&archive, UInt32(item.data.count))
            append16(&archive, UInt16(nameData.count))
            append16(&archive, 0)
            archive.append(nameData)
            archive.append(payload)

            append32(&centralDir, 0x02014B50)
            append16(&centralDir, 20)
            append16(&centralDir, 20)
            append16(&centralDir, 0)
            append16(&centralDir, method)
            append16(&centralDir, 0)
            append16(&centralDir, 0)
            append32(&centralDir, crc)
            append32(&centralDir, UInt32(payload.count))
            append32(&centralDir, UInt32(item.data.count))
            append16(&centralDir, UInt16(nameData.count))
            append16(&centralDir, 0)
            append16(&centralDir, 0)
            append16(&centralDir, 0)
            append16(&centralDir, 0)
            append32(&centralDir, 0)
            append32(&centralDir, localOffset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDir.count)
        archive.append(centralDir)

        append32(&archive, 0x06054B50)
        append16(&archive, 0)
        append16(&archive, 0)
        append16(&archive, UInt16(entries.count))
        append16(&archive, UInt16(entries.count))
        append32(&archive, cdSize)
        append32(&archive, cdOffset)
        append16(&archive, 0)

        try archive.write(to: url, options: .atomic)
    }
}

private final class StubURLProtocol: URLProtocol {
    enum StubResponse {
        case ok(data: Data)
        case status(Int)
        case rangeAware(data: Data)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var registeredResponses: [URL: StubResponse] = [:]

    static func session(responses: [URL: StubResponse]) -> URLSession {
        lock.lock()
        registeredResponses.merge(responses) { _, new in new }
        lock.unlock()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.lock.lock()
        let stub = Self.registeredResponses[url]
        Self.lock.unlock()

        switch stub {
        case .ok(let data):
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": String(data.count)]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .status(let code):
            let response = HTTPURLResponse(
                url: url,
                statusCode: code,
                httpVersion: "HTTP/1.1",
                headerFields: [:]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case .rangeAware(let data):
            var start = 0
            if let range = request.value(forHTTPHeaderField: "Range"),
               range.hasPrefix("bytes="),
               let dash = range.dropFirst(6).split(separator: "-").first,
               let parsed = Int(dash), parsed >= 0, parsed < data.count {
                start = parsed
            }
            let slice = Data(data.dropFirst(start))
            let code = start > 0 ? 206 : 200
            var headers = ["Content-Length": String(slice.count)]
            if start > 0 {
                headers["Content-Range"] = "bytes \(start)-\(data.count - 1)/\(data.count)"
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: code,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: slice)
            client?.urlProtocolDidFinishLoading(self)
        case nil:
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
        }
    }

    override func stopLoading() {}
}

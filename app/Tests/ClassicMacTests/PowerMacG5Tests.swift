import XCTest
@testable import ClassicMac

@MainActor
final class PowerMacG5Tests: XCTestCase {
    private func optionValues(_ flag: String, in args: [String]) -> [String] {
        var result: [String] = []
        var idx = 0
        while idx + 1 < args.count {
            if args[idx] == flag {
                result.append(args[idx + 1])
                idx += 2
            } else {
                idx += 1
            }
        }
        return result
    }

    private func makeG5Config(
        ramMB: Int = 2048,
        cpuCount: Int? = 2,
        graphicsCard: GraphicsCard = .standard,
        g5GraphicsROMPath: String? = nil,
        g5GraphicsGLMode: G5GraphicsGLMode? = nil,
        bootFromCD: Bool = false,
        cdImagePath: String? = nil,
        tabletInput: Bool = true,
        sharedFolderPath: String? = nil,
        networking: Bool = true,
        printingEnabled: Bool = false,
        useBrowserDisplay: Bool = false,
        bundleURL: URL = URL(fileURLWithPath: "/tmp/g5-test.classic")
    ) -> VMConfig {
        VMConfig(
            name: "Power Mac G5",
            machineFamily: .powerMacG5,
            ramMB: ramMB,
            depth: ColorDepth.millions.rawValue,
            useBrowserDisplay: useBrowserDisplay,
            cdImagePath: cdImagePath,
            bootFromCD: bootFromCD,
            networking: networking,
            sound: false,
            printingEnabled: printingEnabled,
            graphicsCard: graphicsCard,
            tabletInput: tabletInput,
            sharedFolderPath: sharedFolderPath,
            cpuCount: cpuCount,
            g5GraphicsROMPath: g5GraphicsROMPath,
            g5GraphicsGLMode: g5GraphicsGLMode,
            bundleURL: bundleURL
        )
    }

    func testConfigDefaultsSanitizationAndJSONRoundTrip() throws {
        XCTAssertTrue(MachineFamily.powerMacG5.isOSXFamily)
        XCTAssertTrue(MachineFamily.powerMacOSX.isOSXFamily)
        XCTAssertFalse(MachineFamily.powerMacG4.isOSXFamily)
        XCTAssertTrue(MachineFamily.powerMacG5.supportsSharedFolder)
        XCTAssertTrue(MachineFamily.powerMacG5.supportsPrinting)

        let defaults = makeG5Config()
        XCTAssertEqual(defaults.ramMB, 2048)
        XCTAssertEqual(defaults.effectiveCPUCount, 2)
        XCTAssertEqual(defaults.depth, ColorDepth.millions.rawValue)
        XCTAssertEqual(defaults.graphicsCard, .standard)
        XCTAssertFalse(defaults.toolsCDInserted)
        XCTAssertFalse(defaults.classicInputHelpers)

        // Clamping checks
        let clamped = VMConfig(
            name: "G5 Bounds",
            machineFamily: .powerMacG5,
            ramMB: 65_536,
            depth: ColorDepth.thousands.rawValue,
            graphicsCard: .atiRadeon,
            cpuCount: 64
        )
        XCTAssertEqual(clamped.ramMB, 16_384)
        XCTAssertEqual(clamped.effectiveCPUCount, 16)
        XCTAssertEqual(clamped.depth, ColorDepth.millions.rawValue)
        XCTAssertEqual(clamped.graphicsCard, .standard)

        let low = VMConfig(name: "G5 Low", machineFamily: .powerMacG5, ramMB: 128, cpuCount: 0)
        XCTAssertEqual(low.ramMB, 512)
        XCTAssertEqual(low.effectiveCPUCount, 1)

        // G5 graphics card on non-G5 resets to standard
        let g4WithG5Card = VMConfig(
            name: "G4",
            machineFamily: .powerMacG4,
            graphicsCard: .atiRadeon9800,
            cpuCount: 4,
            g5GraphicsROMPath: "/tmp/rom.bin",
            g5GraphicsGLMode: .fast
        )
        XCTAssertEqual(g4WithG5Card.graphicsCard, .standard)
        XCTAssertNil(g4WithG5Card.cpuCount)
        XCTAssertNil(g4WithG5Card.g5GraphicsROMPath)
        XCTAssertNil(g4WithG5Card.g5GraphicsGLMode)

        // JSON round-trip preserves G5 keys
        let original = makeG5Config(
            ramMB: 4096,
            cpuCount: 4,
            graphicsCard: .atiRadeon9800,
            g5GraphicsROMPath: "/tmp/radeon9800.rom",
            g5GraphicsGLMode: .on
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(VMConfig.self, from: data)
        XCTAssertEqual(decoded.machineFamily, .powerMacG5)
        XCTAssertEqual(decoded.cpuCount, 4)
        XCTAssertEqual(decoded.g5GraphicsROMPath, "/tmp/radeon9800.rom")
        XCTAssertEqual(decoded.g5GraphicsGLMode, .on)
    }

    func testStandardVGAArgumentsOmitVGARomfileAndUSBOff() {
        let vm = makeG5Config(ramMB: 4096, cpuCount: 4)
        let args = QEMUManager.buildArguments(for: vm)

        XCTAssertEqual(optionValues("-M", in: args), ["mac99,via=pmu"])
        XCTAssertEqual(optionValues("-cpu", in: args), ["970fx"])
        XCTAssertEqual(optionValues("-smp", in: args), ["4"])
        XCTAssertEqual(optionValues("-m", in: args), ["4096"])
        XCTAssertEqual(optionValues("-boot", in: args), ["c"])
        XCTAssertEqual(optionValues("-rtc", in: args), ["base=utc"])
        XCTAssertEqual(optionValues("-g", in: args), ["1024x768x32"])
        XCTAssertEqual(optionValues("-vga", in: args), ["std"])
        XCTAssertTrue(optionValues("-bios", in: args).first?.hasSuffix("/openbios-ppc64-g5") == true)

        let globals = optionValues("-global", in: args)
        XCTAssertTrue(globals.contains("macio-newworld.audiodev=snd0"))
        XCTAssertTrue(globals.contains("VGA.host-resize=on"))
        XCTAssertTrue(globals.contains("VGA.vgamem_mb=64"))
        // Regression guard: passing -global VGA.romfile= panics Mac OS X 10.3.9.
        XCTAssertFalse(globals.contains { $0.hasPrefix("VGA.romfile") })
        XCTAssertFalse(args.contains { $0.contains("usb=off") })

        let drives = optionValues("-drive", in: args)
        XCTAssertTrue(drives.contains { $0.contains("if=mtd,index=0") && $0.contains("/nvram.img") })
        XCTAssertTrue(drives.contains { $0.contains("if=none,id=sata0") })
        XCTAssertTrue(drives.contains { $0.contains("if=ide,index=0,media=cdrom,id=cd0,readonly=on") })

        let devices = optionValues("-device", in: args)
        XCTAssertTrue(devices.contains("ide-hd,bus=sata.0,drive=sata0"))
        XCTAssertTrue(devices.contains("usb-tablet"))
        XCTAssertEqual(optionValues("-nic", in: args), ["user,model=sungem"])
    }

    func testCDBootFallsBackToStandardGraphicsAndSkipsSharedFolder() {
        let vm = makeG5Config(
            graphicsCard: .atiRadeon9800,
            g5GraphicsROMPath: "/tmp/9800.rom",
            g5GraphicsGLMode: .fast,
            bootFromCD: true,
            cdImagePath: "/tmp/Panther, Disc 1.iso",
            sharedFolderPath: "/tmp/HostShare"
        )
        let args = QEMUManager.buildArguments(for: vm)

        XCTAssertEqual(optionValues("-boot", in: args), ["d"])
        XCTAssertEqual(optionValues("-vga", in: args), ["std"])
        XCTAssertFalse(optionValues("-device", in: args).contains { $0.contains("ati-radeon9800") })
        XCTAssertFalse(args.contains("-fsdev"))
        XCTAssertTrue(optionValues("-drive", in: args).contains { $0.contains("Panther,, Disc 1.iso") })
    }

    func testRadeon9800And7000ArgumentsAndGLModes() {
        for mode in G5GraphicsGLMode.allCases {
            let vm9800 = makeG5Config(
                graphicsCard: .atiRadeon9800,
                g5GraphicsROMPath: "/tmp/ati,9800.rom",
                g5GraphicsGLMode: mode
            )
            let args9800 = QEMUManager.buildArguments(for: vm9800)
            XCTAssertEqual(optionValues("-vga", in: args9800), ["none"])
            XCTAssertTrue(
                optionValues("-device", in: args9800)
                    .contains("ati-radeon9800,bus=pci.0,addr=0x10,gl=\(mode.rawValue),romfile=/tmp/ati,,9800.rom")
            )
        }

        let vm7000 = makeG5Config(
            graphicsCard: .atiRadeon7000,
            g5GraphicsROMPath: "/tmp/r7000.rom"
        )
        let args7000 = QEMUManager.buildArguments(for: vm7000)
        XCTAssertEqual(optionValues("-vga", in: args7000), ["none"])
        XCTAssertTrue(
            optionValues("-device", in: args7000)
                .contains("ati-vga,model=rv100,bus=pci.0,addr=0x10,agp=on,romfile=/tmp/r7000.rom")
        )

        XCTAssertTrue(GuestWindows.followsWindow(for: makeG5Config(graphicsCard: .standard)))
        XCTAssertTrue(GuestWindows.followsWindow(for: makeG5Config(graphicsCard: .atiRadeon9800, g5GraphicsROMPath: "/tmp/9800.rom")))
        XCTAssertFalse(GuestWindows.followsWindow(for: vm7000))
        XCTAssertTrue(GuestWindows.followsWindow(for: makeG5Config(graphicsCard: .atiRadeon7000, g5GraphicsROMPath: nil)))
    }

    func testLeopardTabletAxisInsetRelativeMouseSharePrintingAndBrowser() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("g5-leopard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let leopardMachine = DownloadableMachine(
            id: "osx-10.5", name: "Mac OS X 10.5", summary: "Leopard",
            osVersion: "10.5.8", minimumAppVersion: "5.0.1",
            archiveURL: URL(string: "https://example.com/leopard.tar.gz")!,
            archiveBytes: 100, installedBytes: 1000,
            sha256: String(repeating: "b", count: 64),
            machineFamily: .powerMacG5
        )
        try JSONEncoder().encode(VMTemplateMetadata(machine: leopardMachine))
            .write(to: root.appendingPathComponent(VMTemplateMetadata.fileName))

        let vm = makeG5Config(
            sharedFolderPath: "/tmp/Shared,Dir",
            printingEnabled: true,
            useBrowserDisplay: true,
            bundleURL: root
        )
        let ports = QEMUManager.PrinterForwardPorts(lpd: 1515, ipp: 1631, raw: 19100)
        let args = QEMUManager.buildArguments(for: vm, printerPorts: ports)

        let devices = optionValues("-device", in: args)
        XCTAssertTrue(devices.contains("usb-tablet,axis-inset=75"))
        XCTAssertTrue(devices.contains("virtio-9p-pci,bus=pcix1,addr=0x2,fsdev=hostshare,mount_tag=Shared-Dir"))
        XCTAssertTrue(optionValues("-fsdev", in: args).contains("local,id=hostshare,path=/tmp/Shared,,Dir,security_model=none,macos_compat=on"))
        let nic = optionValues("-nic", in: args).first ?? ""
        XCTAssertTrue(nic.contains("model=sungem"))
        XCTAssertTrue(nic.contains("10.0.2.4:515"))
        XCTAssertTrue(nic.contains("10.0.2.4:631"))
        XCTAssertTrue(nic.contains("10.0.2.4:9100"))
        XCTAssertTrue(optionValues("-display", in: args).first?.hasPrefix("vnc=unix:") == true)

        // Relative mouse omits usb-tablet
        let relative = makeG5Config(tabletInput: false)
        let relativeArgs = QEMUManager.buildArguments(for: relative)
        XCTAssertFalse(optionValues("-device", in: relativeArgs).contains { $0.hasPrefix("usb-tablet") })

        // Tiger 10.4.11 also enables axis-inset=75 on usb-tablet, while 10.3.9 omits it
        let tigerMachine = DownloadableMachine(
            id: "osx-10.4-g5", name: "Mac OS X 10.4", summary: "Tiger",
            osVersion: "10.4.11", minimumAppVersion: "5.2.0",
            archiveURL: URL(string: "https://example.com/tiger.tar.gz")!,
            archiveBytes: 100, installedBytes: 1000,
            sha256: String(repeating: "c", count: 64),
            machineFamily: .powerMacG5
        )
        try JSONEncoder().encode(VMTemplateMetadata(machine: tigerMachine))
            .write(to: root.appendingPathComponent(VMTemplateMetadata.fileName))
        XCTAssertTrue(optionValues("-device", in: QEMUManager.buildArguments(for: vm)).contains("usb-tablet,axis-inset=75"))

        let pantherMachine = DownloadableMachine(
            id: "osx-10.3-g5", name: "Mac OS X 10.3", summary: "Panther",
            osVersion: "10.3.9", minimumAppVersion: "5.2.0",
            archiveURL: URL(string: "https://example.com/panther.tar.gz")!,
            archiveBytes: 100, installedBytes: 1000,
            sha256: String(repeating: "d", count: 64),
            machineFamily: .powerMacG5
        )
        try JSONEncoder().encode(VMTemplateMetadata(machine: pantherMachine))
            .write(to: root.appendingPathComponent(VMTemplateMetadata.fileName))
        XCTAssertTrue(optionValues("-device", in: QEMUManager.buildArguments(for: vm)).contains("usb-tablet"))
    }

    func testG5CheckpointSupportsFreshAllFFNVRAM() throws {
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("g5-cp-\(UUID().uuidString).classic", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }

        let vm = makeG5Config(bundleURL: bundle)
        try JSONEncoder().encode(vm).write(to: vm.configURL)
        try Data(repeating: 0xAA, count: 4096).write(to: vm.diskImageURL)
        try Data(repeating: 0xFF, count: OSXNVRAM.byteCount).write(to: vm.nvramImageURL)

        VMCheckpointStore.createFreshInstallIfSupported(in: bundle)
        let list = VMCheckpointStore.list(in: bundle)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?.kind, .freshInstall)

        // Mutate disk + NVRAM and restore
        try Data(repeating: 0x11, count: 4096).write(to: vm.diskImageURL)
        try Data(repeating: 0x22, count: OSXNVRAM.byteCount).write(to: vm.nvramImageURL)
        try VMCheckpointStore.restore(list[0].id, for: vm, createBackup: false)

        XCTAssertEqual(try Data(contentsOf: vm.diskImageURL), Data(repeating: 0xAA, count: 4096))
        XCTAssertEqual(try Data(contentsOf: vm.nvramImageURL), Data(repeating: 0xFF, count: OSXNVRAM.byteCount))
    }

    func testLibraryEntrySupportsPowerMacG5ByOSVersion() {
        func entry(version: String, family: MachineFamily = .powerMacOSX) -> LibraryEntry {
            LibraryEntry(
                machine: DownloadableMachine(
                    id: "test-\(version)",
                    name: "Mac OS X \(version)",
                    summary: "Test",
                    osVersion: version,
                    minimumAppVersion: "4.8.0",
                    archiveURL: URL(string: "https://example.com/test.tar.gz")!,
                    archiveBytes: 100,
                    installedBytes: 1000,
                    sha256: String(repeating: "c", count: 64),
                    machineFamily: family
                ),
                edition: nil
            )
        }

        XCTAssertFalse(entry(version: "10.2.8").supportsPowerMacG5)
        XCTAssertFalse(entry(version: "10.3.3").supportsPowerMacG5)
        XCTAssertTrue(entry(version: "10.3.4").supportsPowerMacG5)
        XCTAssertTrue(entry(version: "10.3.9").supportsPowerMacG5)
        XCTAssertTrue(entry(version: "10.4.11").supportsPowerMacG5)
        XCTAssertTrue(entry(version: "10.5.8").supportsPowerMacG5)
        XCTAssertFalse(entry(version: "9.2.2", family: .powerMacG4).supportsPowerMacG5)
    }

    func testG5GraphicsROMResolutionAndValidation() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("g5-rom-res-\(UUID().uuidString)", isDirectory: true)
        let sharedDir = root.appendingPathComponent("ROMs", isDirectory: true)
        let bundleDir = root.appendingPathComponent("TestG5.classic", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var vm = makeG5Config(graphicsCard: .atiRadeon9800, bundleURL: bundleDir)
        XCTAssertNil(G5GraphicsROM.resolveROMURL(for: vm, sharedDirectory: sharedDir))

        let shared9800 = sharedDir.appendingPathComponent("ati-radeon-9800.rom")
        try Data(repeating: 0xAA, count: G5GraphicsROM.romByteCount).write(to: shared9800)
        XCTAssertEqual(
            G5GraphicsROM.resolveROMURL(for: vm, sharedDirectory: sharedDir)?.standardizedFileURL,
            shared9800.standardizedFileURL
        )

        let bundle9800 = bundleDir.appendingPathComponent("radeon9800.rom")
        try Data(repeating: 0xBB, count: G5GraphicsROM.romByteCount).write(to: bundle9800)
        XCTAssertEqual(
            G5GraphicsROM.resolveROMURL(for: vm, sharedDirectory: sharedDir)?.standardizedFileURL,
            bundle9800.standardizedFileURL
        )

        let explicit9800 = root.appendingPathComponent("explicit-9800.rom")
        try Data(repeating: 0xCC, count: G5GraphicsROM.romByteCount).write(to: explicit9800)
        vm.g5GraphicsROMPath = explicit9800.path
        XCTAssertEqual(
            G5GraphicsROM.resolveROMURL(for: vm, sharedDirectory: sharedDir)?.standardizedFileURL,
            explicit9800.standardizedFileURL
        )
        // buildArguments uses resolved ROM even when g5GraphicsROMPath is nil.
        vm.g5GraphicsROMPath = nil
        let args = QEMUManager.buildArguments(for: vm)
        XCTAssertTrue(optionValues("-device", in: args).contains { $0.contains("romfile=\(bundle9800.path)") })

        // Validate rejects wrong-vendor PCIR option ROM, accepts ATI PCIR option ROM.
        var badROM = Data(repeating: 0, count: 64)
        badROM[0] = 0x55; badROM[1] = 0xAA; badROM[0x18] = 0x20
        badROM.replaceSubrange(0x20..<0x24, with: Data("PCIR".utf8))
        badROM[0x24] = 0xDE; badROM[0x25] = 0x10 // NVIDIA, not ATI 0x1002
        let badURL = root.appendingPathComponent("nvidia.rom")
        try badROM.write(to: badURL)
        XCTAssertThrowsError(try G5GraphicsROM.validateROM(at: badURL, for: .atiRadeon7000))

        badROM[0x24] = 0x02; badROM[0x25] = 0x10 // ATI 0x1002
        let atiURL = root.appendingPathComponent("custom-ati.rom")
        try badROM.write(to: atiURL)
        let validated = try G5GraphicsROM.validateROM(at: atiURL, for: .atiRadeon7000)
        XCTAssertTrue(validated.contains("ATI Radeon 7000"))
    }

    func testG5GraphicsROMDownloaderVerifiesHTTPSAndSHA256() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("g5-rom-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let payload = Data(repeating: 0x42, count: G5GraphicsROM.romByteCount)
        let payloadSHA = G5GraphicsROM.sha256Hex(of: payload)
        final class MockG5ROMURLProtocol: URLProtocol {
            nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                do {
                    guard let handler = Self.handler else { fatalError("Missing handler") }
                    let (resp, data) = try handler(request)
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: data)
                    client?.urlProtocolDidFinishLoading(self)
                } catch {
                    client?.urlProtocol(self, didFailWithError: error)
                }
            }
            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockG5ROMURLProtocol.self]
        let session = URLSession(configuration: cfg)

        // Reject insecure HTTP override.
        do {
            _ = try await G5GraphicsROMDownloader.downloadROM(
                for: .atiRadeon9800,
                to: root.appendingPathComponent("bad-scheme.rom"),
                url: URL(string: "http://example.com/rom.bin")!,
                expectedSHA256: payloadSHA,
                session: session
            )
            XCTFail("Expected HTTP rejection")
        } catch {}

        // Successful HTTPS verified download.
        let goodURL = URL(string: "https://mcchord.net/classicmac/roms/ati-radeon-9800-g5-v1.rom")!
        MockG5ROMURLProtocol.handler = { req in
            let resp = HTTPURLResponse(
                url: req.url ?? goodURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": String(payload.count)]
            )!
            return (resp, payload)
        }
        let dest = root.appendingPathComponent("ati-radeon-9800.rom")
        let installed = try await G5GraphicsROMDownloader.downloadROM(
            for: .atiRadeon9800,
            to: dest,
            url: goodURL,
            expectedSHA256: payloadSHA,
            session: session
        )
        XCTAssertEqual(installed, dest)
        XCTAssertEqual(try Data(contentsOf: dest), payload)

        // Reject SHA-256 mismatch without overwriting destination.
        do {
            _ = try await G5GraphicsROMDownloader.downloadROM(
                for: .atiRadeon9800,
                to: root.appendingPathComponent("bad-sha.rom"),
                url: goodURL,
                expectedSHA256: String(repeating: "0", count: 64),
                session: session
            )
            XCTFail("Expected SHA mismatch failure")
        } catch {}
    }

    func testExtraDiskPathsUseK2SATAUATAAndEHCIUSB() {
        var vm = makeG5Config()
        vm.extraDiskPaths = ["/tmp/sata1.img", "/tmp/uata1.qcow2", "/tmp/usb1.img", "/tmp/usb2.QCOW2"]
        let args = QEMUManager.buildArguments(for: vm)
        let drives = optionValues("-drive", in: args)
        let devices = optionValues("-device", in: args)

        XCTAssertTrue(drives.contains("file=/tmp/sata1.img,format=raw,if=none,id=sata1"))
        XCTAssertTrue(devices.contains("ide-hd,bus=sata.1,drive=sata1"))
        XCTAssertTrue(drives.contains("file=/tmp/uata1.qcow2,format=qcow2,if=none,id=extra1"))
        XCTAssertTrue(devices.contains("ide-hd,bus=ide.2,unit=1,drive=extra1"))
        XCTAssertTrue(drives.contains("file=/tmp/usb1.img,format=raw,if=none,id=extra2"))
        XCTAssertTrue(devices.contains("usb-storage,bus=usb-bus.2,drive=extra2"))
        XCTAssertTrue(drives.contains("file=/tmp/usb2.QCOW2,format=qcow2,if=none,id=extra3"))
        XCTAssertTrue(devices.contains("usb-storage,bus=usb-bus.2,drive=extra3"))
    }
}

import XCTest
import Darwin
@testable import ClassicMac

final class MediaTests: XCTestCase {
    func testStatusSeparatesEmptyDrivesFromMissingDrivesAndPreservesSourcePath() throws {
        let response = "classicmac-media status\r\nCLASSICMAC_MEDIA {\"liveChanges\":true,\"drives\":[{\"device\":\"cd0\",\"inserted\":true,\"path\":\"/tmp/Café \\\"Install\\\".iso\"},{\"device\":\"fd0\",\"inserted\":false}]}\r\n(qemu) "
        let snapshot = try MediaSnapshot.parse(response)
        XCTAssertTrue(snapshot.liveChanges)
        XCTAssertEqual(snapshot[.disc]?.path, "/tmp/Café \"Install\".iso")
        XCTAssertEqual(snapshot[.disc]?.removable, true)
        XCTAssertEqual(snapshot[.disc]?.locked, false)
        XCTAssertEqual(snapshot[.disc]?.trayOpen, false)
        XCTAssertEqual(snapshot[.floppy]?.inserted, false)
        XCTAssertNil(snapshot[.tools])
    }

    func testStatusDecodesRemovableLockedAndTrayOpenFields() throws {
        let response = "CLASSICMAC_MEDIA {\"liveChanges\":true,\"drives\":[{\"device\":\"cd0\",\"inserted\":true,\"removable\":true,\"locked\":true,\"trayOpen\":false,\"path\":\"/tmp/Mac OS 9.iso\"},{\"device\":\"tools0\",\"inserted\":true,\"removable\":false,\"locked\":false,\"trayOpen\":false,\"path\":\"/tmp/ClassicMacTools.iso\"}]}\r\n(qemu) "
        let snapshot = try MediaSnapshot.parse(response)
        XCTAssertEqual(snapshot[.disc]?.removable, true)
        XCTAssertEqual(snapshot[.disc]?.locked, true)
        XCTAssertEqual(snapshot[.disc]?.trayOpen, false)
        XCTAssertEqual(snapshot[.tools]?.removable, false)
    }

    func testParseQMPBlockListHandlesAllDriveLayouts() throws {
        let qmpReturn: [[String: Any]] = [
            [
                "device": "cd0",
                "removable": true,
                "locked": true,
                "tray_open": false,
                "inserted": ["file": "/tmp/Games.iso"],
            ],
            [
                "device": "tools0",
                "removable": true,
                "locked": false,
                "tray_open": false,
            ],
            [
                "device": "",
                "removable": false,
                "locked": false,
                "inserted": [
                    "file": "/Applications/ClassicMac.app/Contents/Resources/ClassicMacTools.iso",
                    "node-name": "classicmac-tools",
                ],
            ],
            [
                "device": "fd0",
                "removable": true,
                "locked": false,
                "tray_open": true,
            ],
        ]
        let pmac = try MediaSnapshot.parseQMPBlockList(qmpReturn, family: .powerMacG4)
        XCTAssertTrue(pmac.liveChanges)
        XCTAssertEqual(pmac[.disc]?.removable, true)
        XCTAssertEqual(pmac[.disc]?.locked, true)
        XCTAssertEqual(pmac[.disc]?.path, "/tmp/Games.iso")
        XCTAssertEqual(pmac[.tools]?.removable, false)
        XCTAssertEqual(pmac[.tools]?.inserted, true)
        XCTAssertEqual(pmac[.floppy]?.trayOpen, true)

        // When ClassicMac Tools is not attached as Virtio on Power Mac G4,
        // the empty IDE placeholder tools0 stays marked non-removable.
        let pmacPlaceholder = try MediaSnapshot.parseQMPBlockList([
            ["device": "cd0", "removable": true, "locked": false, "tray_open": false],
            ["device": "tools0", "removable": true, "locked": false, "tray_open": false],
        ], family: .powerMacG4)
        XCTAssertEqual(pmacPlaceholder[.disc]?.removable, true)
        XCTAssertEqual(pmacPlaceholder[.tools]?.removable, false)

        // Quadra 800 keeps tools0 removable (SCSI ID 4 CD drive).
        let quadra = try MediaSnapshot.parseQMPBlockList([
            ["device": "cd0", "removable": true, "locked": false, "tray_open": false],
            ["device": "tools0", "removable": true, "locked": true, "tray_open": false, "inserted": ["file": "/tmp/Tools.iso"]],
        ], family: .quadra800)
        XCTAssertEqual(quadra[.tools]?.removable, true)
        XCTAssertEqual(quadra[.tools]?.locked, true)
    }

    func testSupportsLiveControlAcrossAllMachineFamilies() {
        XCTAssertTrue(MediaController.supportsLiveControl(for: .quadra800))
        XCTAssertTrue(MediaController.supportsLiveControl(for: .powerMacG4))
        XCTAssertTrue(MediaController.supportsLiveControl(for: .powerMacOSX))
        XCTAssertTrue(MediaController.supportsLiveControl(for: .powerMacG5))
        XCTAssertTrue(MediaController.supportsLiveControl(for: .pippin))
        XCTAssertFalse(MediaController.supportsLiveControl(for: .powerMac7500))
    }

    func testStatusRejectsUnsupportedEngineAndMalformedOutput() {
        for response in [nil, "unknown command: classicmac-media", "CLASSICMAC_MEDIA {bad}", "CLASSICMAC_MEDIA {}"] as [String?] {
            XCTAssertThrowsError(try MediaSnapshot.parse(response))
        }
    }

    func testExplicitMonitorFailureIsNeverAcceptedAsSuccess() {
        XCTAssertThrowsError(try MediaSnapshot.parse("CLASSICMAC_MEDIA {\"liveChanges\":true,\"drives\":[],\"error\":\"Drive is busy\"}")) { error in
            XCTAssertEqual(error.localizedDescription, "Drive is busy")
        }
    }

    func testMonitorQuotedPathsCannotInjectCommands() throws {
        XCTAssertEqual(try MediaCommand.change(.disc, path: "/tmp/Folder \\\"; quit.iso"), "classicmac-media insert cd0 \"/tmp/Folder \\\\\\\"; quit.iso\"")
        XCTAssertEqual(try MediaCommand.change(.floppy, path: nil), "classicmac-media eject fd0")
        for path in ["relative.iso", "/tmp/a\nquit\n", "/tmp/a\rquit", "/tmp/\u{0}.img", "/tmp/tab\t.img"] {
            XCTAssertThrowsError(try MediaCommand.quotedPath(path))
        }
    }

    func testEjectingBootDiscClearsStartupChoiceAndDoesNotTouchOtherSettings() {
        let original = VMConfig(name: "Test", machineFamily: .quadra800, ramMB: 128, cdImagePath: "/tmp/Install.iso", bootFromCD: true, floppyImagePath: "/tmp/Floppy.img")
        let updated = MediaDevice.disc.setting(path: nil, in: original)
        XCTAssertNil(updated.cdImagePath)
        XCTAssertFalse(updated.bootFromCD)
        XCTAssertEqual(updated.floppyImagePath, original.floppyImagePath)
        XCTAssertEqual(updated.id, original.id)
        XCTAssertEqual(updated.ramMB, original.ramMB)
        let replaced = MediaDevice.disc.setting(path: "/tmp/Game.iso", in: updated)
        XCTAssertFalse(replaced.bootFromCD, "Inserting a game disc must not silently change the startup device")

        let floppyOrig = VMConfig(name: "Floppy", machineFamily: .quadra800, ramMB: 128, bootFromCD: false, floppyImagePath: "/tmp/Floppy.img", bootFromFloppy: true)
        let ejectedFloppy = MediaDevice.floppy.setting(path: nil, in: floppyOrig)
        XCTAssertNil(ejectedFloppy.floppyImagePath)
        XCTAssertFalse(ejectedFloppy.bootFromFloppy)
    }

    func testMissingDirectoryAndEmptyImagesAreRejected() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let empty = dir.appendingPathComponent("empty.img")
        try Data().write(to: empty)
        for path in [dir.path, empty.path, dir.appendingPathComponent("missing.iso").path] {
            XCTAssertThrowsError(try MediaCommand.validateImage(path, device: .disc))
        }
        let valid = dir.appendingPathComponent("disc.iso")
        try Data(repeating: 0, count: 2048).write(to: valid)
        XCTAssertNoThrow(try MediaCommand.validateImage(valid.path, device: .disc))
    }

    func testQMPEventMonitorExecutesCommandsAndDeliversTrayAndShutdownEvents() throws {
        let sockPath = "/tmp/cm-qmp-test-\(UUID().uuidString.prefix(8)).sock"
        try? FileManager.default.removeItem(atPath: sockPath)
        defer { try? FileManager.default.removeItem(atPath: sockPath) }

        let serverFD = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(serverFD, 0)
        defer { close(serverFD) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        sockPath.withCString { src in
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { dst in
                    _ = strncpy(dst, src, maxPathLen - 1)
                }
            }
        }
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(serverFD, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindRes, 0)
        XCTAssertEqual(listen(serverFD, 2), 0)

        let trayExpectation = expectation(description: "DEVICE_TRAY_MOVED event delivered")
        let serverDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            defer { serverDone.signal() }
            let clientFD = accept(serverFD, nil, nil)
            guard clientFD >= 0 else { return }
            defer { close(clientFD) }
            let greeting = "{\"QMP\":{\"version\":{\"qemu\":{\"major\":11,\"minor\":0,\"micro\":2}},\"capabilities\":[]}}\n"
            _ = greeting.withCString { write(clientFD, $0, strlen($0)) }

            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 1024)
            var handled = 0
            while handled < 2 {
                let n = read(clientFD, &chunk, chunk.count)
                if n <= 0 { break }
                buffer.append(contentsOf: chunk[0..<n])
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = buffer.prefix(upTo: nl)
                    buffer.removeSubrange(...nl)
                    guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          let cmd = obj["execute"] as? String else { continue }
                    let id = obj["id"] as? Int ?? 0
                    if cmd == "qmp_capabilities" {
                        let rep = "{\"return\":{},\"id\":\(id)}\n"
                        _ = rep.withCString { write(clientFD, $0, strlen($0)) }
                        handled += 1
                    } else if cmd == "query-block" {
                        let trayEvt = "{\"event\":\"DEVICE_TRAY_MOVED\",\"data\":{\"device\":\"cd0\",\"tray-open\":true}}\n"
                        let rep = "{\"return\":[{\"device\":\"cd0\",\"removable\":true,\"locked\":false,\"tray_open\":true}],\"id\":\(id)}\n"
                        let shutEvt = "{\"event\":\"SHUTDOWN\",\"data\":{\"guest\":true,\"reason\":\"guest-reset\"}}\n"
                        _ = (trayEvt + rep + shutEvt).withCString { write(clientFD, $0, strlen($0)) }
                        handled += 1
                    }
                }
            }
        }

        let monitor = QMPEventMonitor(socketPath: sockPath)
        monitor.onTrayMoved = { dev, trayOpen in
            if dev == "cd0" && trayOpen { trayExpectation.fulfill() }
        }
        monitor.start()
        defer { monitor.cancel() }

        let result = try monitor.execute("query-block", timeout: 3.0)
        let snapshot = try MediaSnapshot.parseQMPBlockList(result, family: .powerMacG4)
        XCTAssertEqual(snapshot[.disc]?.trayOpen, true)
        wait(for: [trayExpectation], timeout: 3.0)
        serverDone.wait()
        XCTAssertEqual(monitor.shutdownReason, "guest-reset")
    }
}

@MainActor
final class MediaStateTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    override func setUp() async throws {
        suite = "MediaTests.\(UUID())"
        defaults = UserDefaults(suiteName: suite)!
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    func testRecentsDeduplicateAndBoundHistoryWithoutDroppingMissingFiles() {
        let recents = MediaRecents(defaults: defaults)
        for number in 0..<15 { recents.remember("/tmp/missing-\(number).iso", device: .disc) }
        XCTAssertEqual(recents.items.count, 12)
        recents.remember("/tmp/missing-8.iso", device: .disc)
        XCTAssertEqual(recents.items.count, 12)
        XCTAssertEqual(recents.items.first?.path, "/tmp/missing-8.iso")
        XCTAssertEqual(recents.items.first?.available, false)
        recents.remember("/tmp/Tools.iso", device: .tools)
        XCTAssertEqual(recents.items.count, 12)
        XCTAssertEqual(MediaRecents(defaults: defaults).items, recents.items)
        recents.forget(recents.items[0])
        XCTAssertEqual(recents.items.count, 11)
        recents.clear()
        XCTAssertTrue(MediaRecents(defaults: defaults).items.isEmpty)
    }

    func testRunningPowerMacToolsStagesWithoutContactingMonitor() async {
        let controller = MediaController(recents: MediaRecents(defaults: defaults))
        let config = VMConfig(name: "Test", machineFamily: .powerMacG4, ramMB: 512)
        let success = await controller.change(.tools, path: nil, config: config, running: true, paused: false)
        XCTAssertTrue(success)
        XCTAssertNil(controller.snapshots[config.id])
        XCTAssertTrue(controller.messages[config.id]?.contains("next startup") == true)
        XCTAssertFalse(controller.busyIDs.contains(config.id))
    }

    func testPausedQuadraAndPowerMacRejectLiveChangeWithoutSavingOrForcingEject() async {
        let controller = MediaController(recents: MediaRecents(defaults: defaults))
        for (family, device) in [(MachineFamily.quadra800, MediaDevice.floppy), (.powerMacG4, .disc), (.powerMacOSX, .disc), (.powerMacG5, .disc)] {
            let config = VMConfig(name: "Test", machineFamily: family, ramMB: family.defaultRAMMB)
            let success = await controller.change(device, path: nil, config: config, running: true, paused: true)
            XCTAssertFalse(success)
            XCTAssertTrue(controller.errors[config.id]?.contains("Resume") == true)
            XCTAssertNil(controller.messages[config.id])
            XCTAssertFalse(controller.busyIDs.contains(config.id))
        }
    }

    func testHostOpticalDrivePathMatchingAndValidation() {
        XCTAssertTrue(HostOpticalDrive.isHostOpticalPath("/dev/rdisk4"))
        XCTAssertTrue(HostOpticalDrive.isHostOpticalPath("/dev/disk4"))
        XCTAssertTrue(HostOpticalDrive.isHostOpticalPath("/dev/sr0"))
        XCTAssertTrue(HostOpticalDrive.isHostOpticalPath("/dev/cdrom"))
        XCTAssertFalse(HostOpticalDrive.isHostOpticalPath("/tmp/disc.iso"))
        XCTAssertFalse(HostOpticalDrive.isHostOpticalPath("disk4"))
        XCTAssertFalse(HostOpticalDrive.isHostOpticalPath("/dev/rdisk4\nquit"))

        _ = HostOpticalDrive.detect()
        XCTAssertNoThrow(try MediaCommand.validateImage("/dev/cdrom", device: .disc))
        XCTAssertThrowsError(try MediaCommand.validateImage("/dev/rdisk99999", device: .disc))
        XCTAssertThrowsError(try MediaCommand.validateImage("/dev/cdrom", device: .floppy))
    }
}

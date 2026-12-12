import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import ClassicMac

final class V560FeaturesTests: XCTestCase {
    // MARK: - Sharp-Bilinear Area-Coverage Scaling Math

    func testSharpBilinearAreaCoverageExactWeights() {
        // Upscaling 100 -> 250 (2.5x):
        // dst pixel 0 covers src [0.0, 0.4] -> wholly inside texel 0 (zero blur)
        let p0 = SharpBilinearMath.texelBlend(destinationPixel: 0, sourceLength: 100, destinationLength: 250)
        XCTAssertEqual(p0.leftIndex, 0)
        XCTAssertEqual(p0.rightWeight, 0.0, accuracy: 1e-6)

        // dst pixel 1 covers src [0.4, 0.8] -> wholly inside texel 0 (zero blur)
        let p1 = SharpBilinearMath.texelBlend(destinationPixel: 1, sourceLength: 100, destinationLength: 250)
        XCTAssertEqual(p1.leftIndex, 0)
        XCTAssertEqual(p1.rightWeight, 0.0, accuracy: 1e-6)

        // dst pixel 2 covers src [0.8, 1.2] -> splits texel 0 and texel 1 equally (50/50)
        let p2 = SharpBilinearMath.texelBlend(destinationPixel: 2, sourceLength: 100, destinationLength: 250)
        XCTAssertEqual(p2.leftIndex, 0)
        XCTAssertEqual(p2.rightIndex, 1)
        XCTAssertEqual(p2.rightWeight, 0.5, accuracy: 1e-6)

        // dst pixel 3 covers src [1.2, 1.6] -> wholly inside texel 1 (zero blur)
        let p3 = SharpBilinearMath.texelBlend(destinationPixel: 3, sourceLength: 100, destinationLength: 250)
        XCTAssertEqual(p3.leftIndex, 1)
        XCTAssertEqual(p3.rightWeight, 0.0, accuracy: 1e-6)

        // Retina engagement predicate: 1.5x points on 2x Retina = 3.0 exact physical -> false;
        // 1.33x points on 2x Retina = 2.66 physical -> true.
        XCTAssertFalse(SharpBilinearMath.shouldUseSharpBilinear(scaleMode: .sharp, scale: 1.33, backingScale: 2.0))
        XCTAssertFalse(SharpBilinearMath.shouldUseSharpBilinear(scaleMode: .fit, scale: 1.5, backingScale: 2.0))
        XCTAssertTrue(SharpBilinearMath.shouldUseSharpBilinear(scaleMode: .fit, scale: 1.33, backingScale: 2.0))
        XCTAssertFalse(SharpBilinearMath.shouldUseSharpBilinear(scaleMode: .fit, scale: 0.5, backingScale: 1.0))
    }

    // MARK: - Mach-O & ISO9660 / HFS+ Installer Auto-Detection + Intel Rejection

    func testMachOArchitectureDetectionAcrossThinAndFatHeaders() throws {
        // Thin PowerPC 32-bit (big-endian)
        let ppcThin = makeThinMachO(magicBE: 0xFEED_FACE, cpuType: MacDiskImage.cpuTypePowerPC, littleEndian: false)
        let ppcArchs = try XCTUnwrap(MacDiskImage.inspectMachOArchitectures(ppcThin))
        XCTAssertTrue(ppcArchs.hasPowerPC)
        XCTAssertFalse(ppcArchs.isIntelOnly)

        // Thin Intel x86_64 (little-endian)
        let x64Thin = makeThinMachO(magicBE: 0xCFFA_EDFE, cpuType: MacDiskImage.cpuTypeX86_64, littleEndian: true)
        let x64Archs = try XCTUnwrap(MacDiskImage.inspectMachOArchitectures(x64Thin))
        XCTAssertTrue(x64Archs.hasX86_64)
        XCTAssertTrue(x64Archs.isIntelOnly)

        // Universal Fat (PowerPC + x86) -> NOT Intel-only
        let universal = makeFatMachO(cpuTypes: [MacDiskImage.cpuTypePowerPC, MacDiskImage.cpuTypeX86])
        let univArchs = try XCTUnwrap(MacDiskImage.inspectMachOArchitectures(universal))
        XCTAssertTrue(univArchs.supportsPowerPC)
        XCTAssertTrue(univArchs.supportsIntel)
        XCTAssertFalse(univArchs.isIntelOnly)

        // Intel-only Fat (x86 + x86_64) -> Intel-only
        let intelFat = makeFatMachO(cpuTypes: [MacDiskImage.cpuTypeX86, MacDiskImage.cpuTypeX86_64])
        let intelArchs = try XCTUnwrap(MacDiskImage.inspectMachOArchitectures(intelFat))
        XCTAssertTrue(intelArchs.isIntelOnly)
    }

    func testISO9660InstallerInspectionRejectsIntelMachKernelAndDetectsPPC() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cm-iso-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Intel-only OS X ISO -> rejected immediately
        let intelISO = dir.appendingPathComponent("MacOSX_Install.iso")
        let intelKernel = makeThinMachO(magicBE: 0xCEFA_EDFE, cpuType: MacDiskImage.cpuTypeX86, littleEndian: true)
        try makeSyntheticISO9660(volumeID: "MAC_OS_X_INSTALL", kernelData: intelKernel).write(to: intelISO)
        let intelResult = MacDiskImage.inspectInstallerImage(at: intelISO)
        XCTAssertEqual(intelResult.volumeName, "MAC_OS_X_INSTALL")
        XCTAssertTrue(intelResult.isIntelOnlyMacOSX)
        XCTAssertNotNil(intelResult.rejectionReason)
        XCTAssertNil(intelResult.suggestedFamily)

        // 2. Universal Tiger ISO -> accepted, suggests Power Mac G5
        let tigerISO = dir.appendingPathComponent("Tiger_DVD.iso")
        let universalKernel = makeFatMachO(cpuTypes: [MacDiskImage.cpuTypePowerPC, MacDiskImage.cpuTypeX86])
        try makeSyntheticISO9660(volumeID: "Mac OS X 10.4 Tiger", kernelData: universalKernel).write(to: tigerISO)
        let tigerResult = MacDiskImage.inspectInstallerImage(at: tigerISO)
        XCTAssertFalse(tigerResult.isIntelOnlyMacOSX)
        XCTAssertEqual(tigerResult.suggestedFamily, .powerMacG5)
        XCTAssertEqual(tigerResult.suggestedName, "Mac OS X 10.4 Tiger")

        // 3. Mac OS 9.2.2 ISO -> suggests Power Mac G4
        let os9ISO = dir.appendingPathComponent("OS9.iso")
        try makeSyntheticISO9660(volumeID: "Mac OS 9.2.2", kernelData: nil).write(to: os9ISO)
        let os9Result = MacDiskImage.inspectInstallerImage(at: os9ISO)
        XCTAssertFalse(os9Result.isIntelOnlyMacOSX)
        XCTAssertEqual(os9Result.suggestedFamily, .powerMacG4)
        XCTAssertEqual(os9Result.suggestedName, "Mac OS 9.2.2")
    }

    // MARK: - USB Transfer Disk QMP Payloads & Bus Topology

    @MainActor
    func testUSBTransferDiskPayloadsAndNonCollidingBusTargets() throws {
        let rawBlockdev = MediaController.usbBlockdevAddArguments(path: "/tmp/xfer.img")
        XCTAssertEqual(rawBlockdev["node-name"] as? String, "cm-xfer-disk")
        XCTAssertEqual(rawBlockdev["driver"] as? String, "raw")
        XCTAssertEqual(rawBlockdev["read-only"] as? Bool, false)

        let qcowBlockdev = MediaController.usbBlockdevAddArguments(path: "/tmp/xfer.qcow2")
        XCTAssertEqual(qcowBlockdev["driver"] as? String, "qcow2")

        let g4 = VMConfig(name: "G4", machineFamily: .powerMacG4)
        let g4Dev = try XCTUnwrap(MediaController.usbDeviceAddArguments(for: g4))
        XCTAssertEqual(g4Dev["bus"] as? String, "usb-bus.0")
        XCTAssertEqual(g4Dev["id"] as? String, "cm-xfer-usb")

        let g4Legacy = VMConfig(name: "G4Legacy", machineFamily: .powerMacG4, useVirtioDisk: true)
        XCTAssertNil(MediaController.usbDeviceAddArguments(for: g4Legacy))

        let osxNoExtra = VMConfig(name: "OSX", machineFamily: .powerMacOSX)
        let osxDev0 = try XCTUnwrap(MediaController.usbDeviceAddArguments(for: osxNoExtra))
        XCTAssertEqual(osxDev0["bus"] as? String, "osx-usb.0")
        XCTAssertNil(osxDev0["port"])

        let osxWith3Extras = VMConfig(
            name: "OSX3",
            machineFamily: .powerMacOSX,
            extraDiskPaths: ["/tmp/e1.img", "/tmp/e2.img", "/tmp/e3.img"]
        )
        let osxDev3 = try XCTUnwrap(MediaController.usbDeviceAddArguments(for: osxWith3Extras))
        XCTAssertEqual(osxDev3["bus"] as? String, "osx-usb.0")
        XCTAssertEqual(osxDev3["port"] as? String, "3.3")
        // Verify buildArguments also includes osx-hub for 3 extra disks so port 3.3 exists.
        let osx3Args = QEMUManager.buildArguments(for: osxWith3Extras)
        XCTAssertTrue(osx3Args.contains("usb-hub,id=osx-hub,bus=osx-usb.0"))

        let g5 = VMConfig(name: "G5", machineFamily: .powerMacG5)
        let g5Dev = try XCTUnwrap(MediaController.usbDeviceAddArguments(for: g5))
        XCTAssertEqual(g5Dev["bus"] as? String, "usb-bus.2")

        let quadra = VMConfig(name: "Q800", machineFamily: .quadra800)
        XCTAssertNil(MediaController.usbDeviceAddArguments(for: quadra))
    }

    // MARK: - Inactive Ghost Cursor Suppression

    @MainActor
    func testGuestScreenHidesCursorLayerWhenWindowInactiveOrPointerExited() {
        let session = GuestDisplaySession(vmID: UUID(), family: .powerMacG4)
        let view = GuestScreenNSView(session: session)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        view.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        view.setTestGeometry(surfaceSize: CGSize(width: 640, height: 480),
                             imageRect: CGRect(x: 0, y: 0, width: 640, height: 480),
                             scale: 1.0)

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let cursorImg = ctx.makeImage()!

        session.state.cursorImage = cursorImg
        session.state.cursorHotSpot = .zero
        session.state.cursorPosition = CGPoint(x: 100, y: 100)
        session.state.cursorVisible = true
        session.state.hasCursorPosition = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))

        // Active window + pointer inside -> cursor layer visible
        view.setTestFocusState(windowActive: true, pointerInside: true)
        XCTAssertFalse(view.isCursorLayerHidden)

        // Pointer exits guest view -> cursor layer hidden (no frozen ghost cursor)
        view.setTestFocusState(windowActive: true, pointerInside: false)
        XCTAssertTrue(view.isCursorLayerHidden)

        // Window resigns key -> cursor layer hidden
        view.setTestFocusState(windowActive: false, pointerInside: true)
        XCTAssertTrue(view.isCursorLayerHidden)
    }

    // MARK: - Duplicate Machine & Offline Disk Grow Validation

    @MainActor
    func testDuplicateVMClonesBundleWithFreshUUIDAndStripsTransientLogs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cm-dup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let indexURL = root.appendingPathComponent("library.json")
        let mediaDir = root.appendingPathComponent("Media", isDirectory: true)
        let store = VMStore(indexURL: indexURL, mediaDir: mediaDir, migrateLegacy: false)

        let bundleURL = root.appendingPathComponent("Macintosh.classic", isDirectory: true)
        let discsDir = bundleURL.appendingPathComponent("Discs", isDirectory: true)
        try FileManager.default.createDirectory(at: discsDir, withIntermediateDirectories: true)
        let inBundleCD = discsDir.appendingPathComponent("Game.iso")
        let inBundleExtra = bundleURL.appendingPathComponent("data.img")
        try Data(repeating: 0x11, count: 2048).write(to: inBundleCD)
        try Data(repeating: 0x22, count: 2048).write(to: inBundleExtra)
        let orig = VMConfig(
            name: "Macintosh",
            machineFamily: .powerMacG4,
            cdImagePath: inBundleCD.path,
            extraDiskPaths: [inBundleExtra.path, "/tmp/external-shared.img"],
            bundleURL: bundleURL
        )
        try Data(repeating: 0xAA, count: 4096).write(to: orig.diskImageURL)
        try Data("stale stderr".utf8).write(to: bundleURL.appendingPathComponent("qemu.log"))
        try Data("older stderr".utf8).write(to: bundleURL.appendingPathComponent("qemu.log.1"))
        XCTAssertTrue(store.save(orig))

        let copy = try XCTUnwrap(store.duplicateVM(orig, checkRunning: false))
        XCTAssertNotEqual(copy.id, orig.id)
        XCTAssertEqual(copy.name, "Macintosh Copy")
        XCTAssertNotEqual(copy.folder.path, orig.folder.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.diskImageURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.folder.appendingPathComponent("qemu.log").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.folder.appendingPathComponent("qemu.log.1").path))
        // Verify in-bundle media paths were remapped to the duplicated bundle while external paths stayed intact.
        XCTAssertEqual(copy.cdImagePath, copy.folder.standardizedFileURL.appendingPathComponent("Discs/Game.iso").path)
        XCTAssertEqual(copy.extraDiskPaths, [
            copy.folder.standardizedFileURL.appendingPathComponent("data.img").path,
            "/tmp/external-shared.img",
        ])
        XCTAssertEqual(store.vms.count, 2)
    }

    func testResizeDiskImageRejectsShrinkOrEqualSize() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cm-resize-\(UUID().uuidString).img")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let fh = try FileHandle(forWritingTo: tmp)
        try fh.truncate(atOffset: 2 * 1_073_741_824) // sparse 2 GiB
        try fh.close()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let shrinkResult = QEMUManager.resizeDiskImage(at: tmp, newSizeGB: 1)
        if case .success = shrinkResult {
            XCTFail("Expected shrink to be rejected")
        }
        let equalResult = QEMUManager.resizeDiskImage(at: tmp, newSizeGB: 2)
        if case .success = equalResult {
            XCTFail("Expected same-size resize to be rejected")
        }
    }

    // MARK: - Rotating Session Logs & Diagnostics Sanitization

    func testSessionLogRotationAndSizeCap() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cm-logrot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = try XCTUnwrap(SessionLogWriter(directory: dir, header: "session-1", maxBytes: 128))
        w1.append(Data(repeating: UInt8(ascii: "A"), count: 200))
        w1.close()

        let log1 = try String(contentsOf: dir.appendingPathComponent("qemu.log"), encoding: .utf8)
        XCTAssertTrue(log1.contains("session-1"))
        XCTAssertTrue(log1.contains("session log capped"))

        let w2 = try XCTUnwrap(SessionLogWriter(directory: dir, header: "session-2", maxBytes: 128))
        w2.close()

        let w3 = try XCTUnwrap(SessionLogWriter(directory: dir, header: "session-3", maxBytes: 128))
        w3.close()

        let cur = try String(contentsOf: dir.appendingPathComponent("qemu.log"), encoding: .utf8)
        let prev1 = try String(contentsOf: dir.appendingPathComponent("qemu.log.1"), encoding: .utf8)
        let prev2 = try String(contentsOf: dir.appendingPathComponent("qemu.log.2"), encoding: .utf8)
        XCTAssertTrue(cur.contains("session-3"))
        XCTAssertTrue(prev1.contains("session-2"))
        XCTAssertTrue(prev2.contains("session-1"))
    }

    func testDiagnosticsSanitizationAndZipExport() throws {
        let rawLog = "Opened /users/alice/Documents/Secret/MyMac.classic by Alice Smith (alice) on Alice-MacBook-Pro.local at /Users/bob/Desktop"
        let redacted = DiagnosticsExporter.redactSensitiveText(
            rawLog,
            homeDirectory: "/Users/alice",
            username: "alice",
            fullUserName: "Alice Smith",
            hostName: "Alice-MacBook-Pro.local"
        )
        XCTAssertFalse(redacted.lowercased().contains("alice"))
        XCTAssertFalse(redacted.contains("bob"))
        XCTAssertFalse(redacted.contains("MacBook-Pro"))
        XCTAssertTrue(redacted.contains("<HOME>/Documents/Secret/MyMac.classic"))
        XCTAssertTrue(redacted.contains("/Users/<USER>/Desktop"))

        let cfg = VMConfig(
            name: "Alice Mac",
            machineFamily: .powerMacG4,
            cdImagePath: "/Users/alice/ISOs/MacOS9.iso",
            networkMACAddress: "52:54:00:aa:bb:cc",
            printerName: "Office_HP_LaserJet",
            sharedFolderPath: "/Users/alice/PrivateShare",
            extraDiskPaths: ["/Users/alice/Disks/Games.img"]
        )
        let rawJSON = try JSONEncoder().encode(cfg)
        var rawDict = try XCTUnwrap(JSONSerialization.jsonObject(with: rawJSON) as? [String: Any])
        rawDict["password"] = "hunter2"
        let jsonWithSecret = try JSONSerialization.data(withJSONObject: rawDict)
        let sanitizedJSON = DiagnosticsExporter.sanitizeConfigJSON(
            jsonWithSecret,
            homeDirectory: "/Users/alice",
            username: "alice",
            fullUserName: "Alice Smith",
            hostName: "Alice-MacBook-Pro.local"
        )
        let sanitizedText = try XCTUnwrap(String(data: sanitizedJSON, encoding: .utf8))
        XCTAssertFalse(sanitizedText.lowercased().contains("alice"))
        XCTAssertFalse(sanitizedText.contains("Office_HP_LaserJet"))
        XCTAssertFalse(sanitizedText.contains("aa:bb:cc"))
        XCTAssertFalse(sanitizedText.contains("hunter2"))
        XCTAssertTrue(sanitizedText.contains("52:54:00:xx:xx:xx"))
        XCTAssertTrue(sanitizedText.contains("<REDACTED_PRINTER>"))
        XCTAssertTrue(sanitizedText.contains("<REDACTED>/MacOS9.iso"))
        XCTAssertTrue(sanitizedText.contains("<REDACTED>/PrivateShare"))
        XCTAssertTrue(sanitizedText.contains("<REDACTED>/Games.img"))

        // Export real zip archive and verify non-empty zip signature (PK\x03\x04)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cm-diag-\(UUID().uuidString)", isDirectory: true)
        let bundle = dir.appendingPathComponent("Test.classic", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var vm = cfg
        vm.bundleURL = bundle
        try rawJSON.write(to: vm.configURL)
        try Data("qemu stderr /Users/alice/secret\n".utf8).write(to: bundle.appendingPathComponent("qemu.log"))

        let zipURL = dir.appendingPathComponent("diag.zip")
        try DiagnosticsExporter.exportDiagnosticsZip(
            machines: [vm],
            to: zipURL,
            appLogsDir: dir.appendingPathComponent("no-logs"),
            homeDirectory: "/Users/alice",
            username: "alice"
        )
        let zipData = try Data(contentsOf: zipURL)
        XCTAssertGreaterThan(zipData.count, 100)
        XCTAssertEqual([UInt8](zipData.prefix(2)), [0x50, 0x4B]) // "PK"
    }

    // MARK: - Synthetic Fixture Builders

    private func makeThinMachO(magicBE: UInt32, cpuType: UInt32, littleEndian: Bool) -> Data {
        var data = Data(count: 32)
        writeBE32(&data, at: 0, magicBE)
        if littleEndian {
            writeLE32(&data, at: 4, cpuType)
        } else {
            writeBE32(&data, at: 4, cpuType)
        }
        return data
    }

    private func makeFatMachO(cpuTypes: [UInt32]) -> Data {
        var data = Data(count: 8 + cpuTypes.count * 20)
        writeBE32(&data, at: 0, 0xCAFE_BABE)
        writeBE32(&data, at: 4, UInt32(cpuTypes.count))
        for (i, cpu) in cpuTypes.enumerated() {
            writeBE32(&data, at: 8 + i * 20, cpu)
        }
        return data
    }

    private func makeSyntheticISO9660(volumeID: String, kernelData: Data?) -> Data {
        let totalSectors = 22
        var image = Data(count: totalSectors * 2048)

        // Sector 16: Primary Volume Descriptor
        let pvd = 16 * 2048
        image[pvd] = 0x01
        let cd001 = Array("CD001".utf8)
        image.replaceSubrange((pvd + 1)..<(pvd + 6), with: cd001)
        let volBytes = Array(volumeID.utf8.prefix(32))
        image.replaceSubrange((pvd + 40)..<(pvd + 40 + volBytes.count), with: volBytes)

        // Root directory record at PVD + 156 pointing to sector 18, length 2048
        image[pvd + 156] = 34
        writeLE32(&image, at: pvd + 156 + 2, 18)
        writeLE32(&image, at: pvd + 156 + 10, 2048)

        if let kernelData {
            // Put mach_kernel directory entry in sector 18 pointing to sector 19
            let dirOff = 18 * 2048
            let name = Array("mach_kernel;1".utf8)
            let recLen = 33 + name.count + ((33 + name.count) % 2)
            image[dirOff] = UInt8(recLen)
            writeLE32(&image, at: dirOff + 2, 19)
            writeLE32(&image, at: dirOff + 10, UInt32(kernelData.count))
            image[dirOff + 32] = UInt8(name.count)
            image.replaceSubrange((dirOff + 33)..<(dirOff + 33 + name.count), with: name)

            let kernelOff = 19 * 2048
            image.replaceSubrange(kernelOff..<(kernelOff + kernelData.count), with: kernelData)
        }
        return image
    }

    private func writeBE32(_ data: inout Data, at offset: Int, _ value: UInt32) {
        data[offset] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }

    private func writeLE32(_ data: inout Data, at offset: Int, _ value: UInt32) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 16) & 0xFF)
        data[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
}

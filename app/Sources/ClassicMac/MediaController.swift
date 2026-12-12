import AppKit
import Darwin
import IOKit
import IOKit.storage
import SwiftUI
import PlatinumKit

// The same three drive identities are used by the launcher, native menu, QMP
// block layer, and HMP bridge. Never expose arbitrary monitor commands through
// the media UI.
enum MediaDevice: String, Codable, CaseIterable {
    case disc = "cd0", tools = "tools0", floppy = "fd0"

    var label: String {
        switch self {
        case .disc: return "Disc"
        case .tools: return "ClassicMac Tools"
        case .floppy: return "Floppy disk"
        }
    }

    func path(in config: VMConfig) -> String? {
        switch self {
        case .disc: return config.cdImagePath?.nilIfEmpty
        case .floppy: return config.floppyImagePath?.nilIfEmpty
        case .tools: return config.toolsCDInserted ? AppPaths.toolsCD?.path : nil
        }
    }

    func setting(path: String?, in config: VMConfig) -> VMConfig {
        var updated = config
        switch self {
        case .disc:
            updated.cdImagePath = path
            if path == nil { updated.bootFromCD = false }
        case .floppy:
            updated.floppyImagePath = path
            if path == nil { updated.bootFromFloppy = false }
        case .tools: updated.toolsCDInserted = path != nil
        }
        return updated
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

struct MediaDriveState: Decodable, Equatable {
    let device: MediaDevice
    let path: String?
    let inserted: Bool
    let removable: Bool
    let locked: Bool
    let trayOpen: Bool

    private enum CodingKeys: String, CodingKey {
        case device, path, inserted, removable, locked, trayOpen
    }

    init(
        device: MediaDevice,
        path: String?,
        inserted: Bool,
        removable: Bool = true,
        locked: Bool = false,
        trayOpen: Bool = false
    ) {
        self.device = device
        self.path = path
        self.inserted = inserted
        self.removable = removable
        self.locked = locked
        self.trayOpen = trayOpen
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        device = try c.decode(MediaDevice.self, forKey: .device)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        inserted = try c.decode(Bool.self, forKey: .inserted)
        removable = try c.decodeIfPresent(Bool.self, forKey: .removable) ?? true
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        trayOpen = try c.decodeIfPresent(Bool.self, forKey: .trayOpen) ?? false
    }
}

struct PendingForceMediaChange: Equatable {
    let device: MediaDevice
    let path: String?
    let config: VMConfig
}

struct MediaSnapshot: Decodable, Equatable {
    let drives: [MediaDriveState]
    let liveChanges: Bool
    let error: String?

    subscript(_ device: MediaDevice) -> MediaDriveState? {
        drives.first { $0.device == device }
    }

    static func parse(_ response: String?) throws -> Self {
        guard let response,
              let line = response.components(separatedBy: .newlines).last(where: { $0.hasPrefix("CLASSICMAC_MEDIA ") }),
              let data = line.dropFirst("CLASSICMAC_MEDIA ".count).data(using: .utf8),
              let snapshot = try? JSONDecoder().decode(Self.self, from: data) else {
            throw MediaError("The Mac's media controls aren't responding. Wait for startup to finish, or shut down the Mac to change its media.")
        }
        if let error = snapshot.error { throw MediaError(error) }
        return snapshot
    }

    static func parseQMPBlockList(_ raw: Any, family: MachineFamily? = nil) throws -> Self {
        guard let entries = raw as? [[String: Any]] else {
            throw MediaError("The Mac's media controls aren't responding. Wait for startup to finish, or shut down the Mac to change its media.")
        }

        let virtioTools = entries.contains { entry in
            let inserted = entry["inserted"] as? [String: Any]
            return inserted?["node-name"] as? String == "classicmac-tools"
        }

        var drives: [MediaDriveState] = []
        for entry in entries {
            let insertedInfo = entry["inserted"] as? [String: Any]
            let nodeName = insertedInfo?["node-name"] as? String
            let rawDevice = entry["device"] as? String ?? ""

            if virtioTools && rawDevice == "tools0" {
                continue
            }

            if nodeName == "classicmac-tools" {
                drives.append(
                    MediaDriveState(
                        device: .tools,
                        path: insertedInfo?["file"] as? String,
                        inserted: insertedInfo != nil,
                        removable: false,
                        locked: false,
                        trayOpen: false
                    )
                )
                continue
            }

            guard let device = MediaDevice(rawValue: rawDevice) else { continue }
            let rawRemovable = entry["removable"] as? Bool ?? false
            // On Power Mac G4, ClassicMac Tools is delivered as a startup Virtio
            // volume; any empty IDE `tools0` placeholder is kept inactive.
            let removable = (family == .powerMacG4 && device == .tools) ? false : rawRemovable
            drives.append(
                MediaDriveState(
                    device: device,
                    path: insertedInfo?["file"] as? String,
                    inserted: insertedInfo != nil,
                    removable: removable,
                    locked: entry["locked"] as? Bool ?? false,
                    trayOpen: entry["tray_open"] as? Bool ?? false
                )
            )
        }

        return MediaSnapshot(
            drives: drives,
            liveChanges: drives.contains { $0.removable },
            error: nil
        )
    }
}

struct MediaError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct HostOpticalDrive: Identifiable, Hashable, Sendable {
    let devicePath: String
    let bsdName: String
    let label: String
    let volumeName: String?

    var id: String { devicePath }

    static func isHostOpticalPath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return false
        }
        if trimmed == "/dev/cdrom" {
            return true
        }
        let patterns = [
            "^/dev/r?disk[0-9]+$",
            "^/dev/sr[0-9]+$",
            "^/dev/scd[0-9]+$",
            "^/dev/cdrom[0-9]*$",
        ]
        return patterns.contains { trimmed.range(of: $0, options: .regularExpression) != nil }
    }

    static func detect() -> [HostOpticalDrive] {
        var mountedNames: [String: String] = [:]
        if let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeNameKey],
            options: [.skipHiddenVolumes]
        ) {
            for url in urls {
                var fs = statfs()
                if statfs(url.path, &fs) == 0 {
                    let dev = withUnsafePointer(to: &fs.f_mntfromname) { ptr in
                        ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                            String(cString: $0)
                        }
                    }
                    if dev.hasPrefix("/dev/"),
                       let volName = try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName,
                       !volName.isEmpty {
                        // Normalize /dev/diskNsM -> diskN
                        let base = String(dev.dropFirst("/dev/".count))
                        let whole = base.replacingOccurrences(
                            of: "s[0-9]+$",
                            with: "",
                            options: .regularExpression
                        )
                        mountedNames[whole] = mountedNames[whole] ?? volName
                    }
                }
            }
        }

        let mediaClasses = [kIOCDMediaClass, kIODVDMediaClass, kIOBDMediaClass]
        var seenBSD = Set<String>()
        var drives: [HostOpticalDrive] = []

        for mediaClass in mediaClasses {
            guard let matching = IOServiceMatching(mediaClass) else { continue }
            let dict = matching as NSMutableDictionary
            dict[kIOMediaEjectableKey] = true
            dict[kIOMediaWholeKey] = true

            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iterator) }

            while case let entry = IOIteratorNext(iterator), entry != 0 {
                defer { IOObjectRelease(entry) }
                guard let bsdName = IORegistryEntryCreateCFProperty(
                    entry,
                    kIOBSDNameKey as CFString,
                    kCFAllocatorDefault,
                    0
                )?.takeRetainedValue() as? String, !bsdName.isEmpty else {
                    continue
                }
                guard seenBSD.insert(bsdName).inserted else { continue }

                let hwName = hardwareDisplayName(for: entry)
                let volumeName = mountedNames[bsdName]
                let devicePath = "/dev/r\(bsdName)"
                let label: String
                if let volumeName, let hwName {
                    label = "\(volumeName) (\(hwName))"
                } else if let volumeName {
                    label = "\(volumeName) (\(bsdName))"
                } else if let hwName {
                    label = "\(hwName) (\(bsdName))"
                } else {
                    label = "Optical Drive (\(bsdName))"
                }
                drives.append(
                    HostOpticalDrive(
                        devicePath: devicePath,
                        bsdName: bsdName,
                        label: label,
                        volumeName: volumeName
                    )
                )
            }
        }
        return drives.sorted { $0.bsdName.localizedStandardCompare($1.bsdName) == .orderedAscending }
    }

    private static func hardwareDisplayName(for service: io_registry_entry_t) -> String? {
        var current = service
        IOObjectRetain(current)
        for _ in 0..<8 {
            if let chars = IORegistryEntryCreateCFProperty(
                current,
                "Device Characteristics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] {
                let vendor = (chars["Vendor Name"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let product = (chars["Product Name"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let combined = [vendor, product].filter { !$0.isEmpty }.joined(separator: " ")
                IOObjectRelease(current)
                if !combined.isEmpty { return combined }
                return nil
            }
            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            if kr != KERN_SUCCESS || parent == 0 {
                break
            }
            current = parent
        }
        return nil
    }
}

enum MediaCommand {
    // HMP string syntax supports escaped quotes/backslashes. Reject control
    // characters rather than permitting a filename to become another command.
    static func quotedPath(_ path: String) throws -> String {
        guard path.hasPrefix("/"), !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw MediaError("Choose an image with a filename that has no line breaks or control characters.")
        }
        return "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func change(_ device: MediaDevice, path: String?) throws -> String {
        if let path { return "classicmac-media insert \(device.rawValue) \(try quotedPath(path))" }
        return "classicmac-media eject \(device.rawValue)"
    }

    static func validateImage(_ path: String, device: MediaDevice) throws {
        _ = try quotedPath(path)
        if device == .disc && HostOpticalDrive.isHostOpticalPath(path) {
            if path != "/dev/cdrom" {
                var st = stat()
                guard stat(path, &st) == 0,
                      (st.st_mode & S_IFMT) == S_IFCHR || (st.st_mode & S_IFMT) == S_IFBLK else {
                    throw MediaError("The selected physical optical drive is unavailable. Insert a disc and try again.")
                }
            }
            return
        }
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isReadableKey, .isWritableKey])
        guard values?.isRegularFile == true, values?.isReadable == true, (values?.fileSize ?? 0) > 0 else {
            throw MediaError("“\(url.lastPathComponent)” is unavailable or empty. Locate the image again, or choose another file.")
        }
        if device == .floppy && values?.isWritable != true {
            throw MediaError("The floppy image is read-only. Choose a writable raw floppy image.")
        }
    }
}

struct RecentMedia: Codable, Equatable, Identifiable {
    var path: String
    let device: MediaDevice
    var id: String { "\(device.rawValue):\(path)" }
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
    var available: Bool { FileManager.default.isReadableFile(atPath: path) }
}

@MainActor
final class MediaRecents: ObservableObject {
    static let shared = MediaRecents()
    @Published private(set) var items: [RecentMedia]
    private let defaults: UserDefaults
    private let key = "ClassicMac.RecentMedia.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([RecentMedia].self, from: $0) } ?? []
    }

    func remember(_ path: String, device: MediaDevice) {
        guard device != .tools else { return }
        let item = RecentMedia(path: URL(fileURLWithPath: path).standardizedFileURL.path, device: device)
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
        items = Array(items.prefix(12))
        persist()
    }

    func forget(_ item: RecentMedia) { items.removeAll { $0.id == item.id }; persist() }
    func clear() { items.removeAll(); persist() }
    private func persist() { if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: key) } }
}

@MainActor
final class MediaController: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = MediaController()
    nonisolated static let usbTransferNodeName = "cm-xfer-disk"
    nonisolated static let usbTransferDeviceID = "cm-xfer-usb"

    @Published private(set) var snapshots: [UUID: MediaSnapshot] = [:]
    @Published private(set) var usbTransferPaths: [UUID: String] = [:]
    @Published private(set) var busyIDs: Set<UUID> = []
    @Published private(set) var messages: [UUID: String] = [:]
    @Published private(set) var errors: [UUID: String] = [:]
    @Published private(set) var pendingForceChanges: [UUID: PendingForceMediaChange] = [:]
    private(set) var resolvedPaths: [UUID: String?] = [:]
    private var refreshingIDs: Set<UUID> = []
    private var windows: [UUID: NSWindow] = [:]
    private var listening = false
    private let recentMedia: MediaRecents

    init(recents: MediaRecents? = nil) {
        recentMedia = recents ?? .shared
        super.init()
    }

    nonisolated static func supportsLiveControl(for family: MachineFamily) -> Bool {
        family != .powerMac7500
    }

    func clearPendingForce(for id: UUID) {
        pendingForceChanges.removeValue(forKey: id)
        errors[id] = nil
    }

    func clearUSBTransferState(for id: UUID) {
        usbTransferPaths.removeValue(forKey: id)
    }

    nonisolated static func usbBlockdevAddArguments(path: String) -> [String: Any] {
        [
            "node-name": usbTransferNodeName,
            "driver": VMConfig.diskFormat(for: path),
            "file": [
                "driver": "file",
                "filename": path,
            ],
            "read-only": false,
        ]
    }

    nonisolated static func usbDeviceAddArguments(for config: VMConfig) -> [String: Any]? {
        guard let target = QEMUManager.usbTransferBusTarget(for: config) else { return nil }
        var args: [String: Any] = [
            "driver": "usb-storage",
            "id": usbTransferDeviceID,
            "drive": usbTransferNodeName,
            "bus": target.bus,
            "removable": true,
        ]
        if let port = target.port {
            args["port"] = port
        }
        return args
    }

    func attachUSBTransferDisk(
        path: String,
        config: VMConfig,
        running: Bool,
        paused: Bool
    ) async -> Bool {
        let id = config.id
        guard !busyIDs.contains(id) else { return false }
        busyIDs.insert(id)
        errors[id] = nil
        messages[id] = nil
        defer { busyIDs.remove(id) }

        do {
            guard config.supportsUSBTransferDisk else {
                throw MediaError("Live USB transfer disks are available for Power Mac G4, Power Mac G4 (OS X), and Power Mac G5.")
            }
            guard running else {
                throw MediaError("Start up this Mac first to hot-plug a USB transfer disk.")
            }
            guard !paused else {
                throw MediaError("Resume the Mac before attaching a USB transfer disk.")
            }
            guard usbTransferPaths[id] == nil else {
                throw MediaError("Eject the current USB transfer disk before attaching another.")
            }
            _ = try MediaCommand.quotedPath(path)
            let url = URL(fileURLWithPath: path)
            let stdPath = url.standardizedFileURL.path
            if stdPath == config.diskImageURL.standardizedFileURL.path ||
                config.effectiveExtraDiskPaths.contains(where: { URL(fileURLWithPath: $0).standardizedFileURL.path == stdPath }) {
                throw MediaError("This disk image is already attached to the Mac as a hard drive.")
            }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey, .isWritableKey, .fileSizeKey])
            guard values?.isRegularFile == true, values?.isReadable == true, (values?.fileSize ?? 0) > 0 else {
                throw MediaError("“\(url.lastPathComponent)” is unavailable or empty. Choose a valid disk image.")
            }
            guard values?.isWritable == true else {
                throw MediaError("“\(url.lastPathComponent)” is read-only. Choose a writable disk image (.img, .raw, or .qcow2).")
            }
            guard let deviceArgs = Self.usbDeviceAddArguments(for: config) else {
                throw MediaError("No free USB bus is available for this machine.")
            }
            guard let monitor = QEMUManager.shared.qmpMonitor(for: id) else {
                throw MediaError("The Mac's control connection is not ready yet. Wait a moment and try again.")
            }

            let blockdevArgs = Self.usbBlockdevAddArguments(path: path)
            try await executeQMP("blockdev-add", arguments: blockdevArgs, monitor: monitor)
            do {
                try await executeQMP("device_add", arguments: deviceArgs, monitor: monitor)
            } catch {
                try? await executeQMP("blockdev-del", arguments: ["node-name": Self.usbTransferNodeName], monitor: monitor)
                throw error
            }
            usbTransferPaths[id] = path
            messages[id] = "Attached USB transfer disk “\(url.lastPathComponent)”."
            return true
        } catch {
            messages[id] = nil
            errors[id] = error.localizedDescription
            return false
        }
    }

    func detachUSBTransferDisk(for id: UUID, running: Bool, paused: Bool) async -> Bool {
        guard !busyIDs.contains(id) else { return false }
        busyIDs.insert(id)
        errors[id] = nil
        messages[id] = nil
        defer { busyIDs.remove(id) }

        do {
            guard running else {
                usbTransferPaths.removeValue(forKey: id)
                return true
            }
            guard !paused else {
                throw MediaError("Resume the Mac before ejecting the USB transfer disk.")
            }
            guard let monitor = QEMUManager.shared.qmpMonitor(for: id) else {
                throw MediaError("The Mac's control connection is not ready.")
            }
            try await executeQMP("device_del", arguments: ["id": Self.usbTransferDeviceID], monitor: monitor)
            try? await Task.sleep(nanoseconds: 300_000_000)
            try? await executeQMP("blockdev-del", arguments: ["node-name": Self.usbTransferNodeName], monitor: monitor)
            usbTransferPaths.removeValue(forKey: id)
            messages[id] = "USB transfer disk ejected. (Eject the volume inside Mac OS first for clean unmounts.)"
            return true
        } catch {
            messages[id] = nil
            errors[id] = error.localizedDescription
            return false
        }
    }

    func startListening() {
        guard !listening else { return }
        listening = true
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(openFromNative(_:)), name: .init("com.classicmac.media"), object: nil)
    }

    @objc private func openFromNative(_ notification: Notification) {
        guard let raw = notification.object as? String, let id = UUID(uuidString: raw),
              QEMUManager.shared.isRunning(id) else { return }
        present(for: id)
    }

    func present(for id: UUID) {
        guard VMStore.shared.vms.first(where: { $0.id == id })?.machineFamily != .powerMac7500 else { return }
        guard let config = VMStore.shared.vms.first(where: { $0.id == id }) else { return }
        if let window = windows[id] {
            window.makeKeyAndOrderFront(nil)
        } else {
            let window = PlatinumWindow(title: "Media \u{2014} \(config.name)", kind: .document,
                                        boxes: .document, growable: true,
                                        contentSize: NSSize(width: 540, height: 440)) {
                MediaWindowContent(id: id)
            }
            window.minSize = PlatinumWindow.frameSize(forContent: NSSize(width: 500, height: 380), kind: .document)
            window.delegate = self
            window.center()
            windows[id] = window
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows = windows.filter { $0.value !== window }
    }

    func refresh(_ id: UUID, running: Bool) async {
        guard running else {
            snapshots[id] = nil
            pendingForceChanges[id] = nil
            return
        }
        guard !refreshingIDs.contains(id), !busyIDs.contains(id) else { return }
        let family = VMStore.shared.vms.first(where: { $0.id == id })?.machineFamily
        if let family, !Self.supportsLiveControl(for: family) {
            snapshots[id] = nil
            return
        }
        refreshingIDs.insert(id)
        defer { refreshingIDs.remove(id) }
        do {
            let latest = try await fetchSnapshot(id: id, family: family)
            snapshots[id] = latest
            if let pending = pendingForceChanges[id],
               let drive = latest[pending.device],
               !drive.inserted || !drive.locked || drive.trayOpen {
                pendingForceChanges[id] = nil
                errors[id] = nil
            }
        } catch {
            snapshots[id] = nil
        }
    }

    private func fetchSnapshot(id: UUID, family: MachineFamily?) async throws -> MediaSnapshot {
        if let monitor = QEMUManager.shared.qmpMonitor(for: id) {
            return try await Task.detached(priority: .userInitiated) {
                let blockList = try monitor.execute("query-block")
                return try MediaSnapshot.parseQMPBlockList(blockList, family: family)
            }.value
        }
        return try await requestHMP("classicmac-media status", id: id)
    }

    private func executeQMP(
        _ command: String,
        arguments: [String: Any]? = nil,
        monitor: QMPEventMonitor
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            _ = try monitor.execute(command, arguments: arguments)
        }.value
    }

    private func requestHMP(_ command: String, id: UUID) async throws -> MediaSnapshot {
        let socketPath = QEMUManager.monitorSocketURL(for: id).path
        return try await Task.detached(priority: .userInitiated) {
            try MediaSnapshot.parse(HMPClient.command(command, socketPath: socketPath))
        }.value
    }

    // Configuration writes happen only after a live operation is confirmed.
    // Removable drives (SCSI/IDE optical discs and Quadra's removable Virtio
    // floppy) apply immediately while running; startup-only Virtio disks
    // (such as Power Mac G4 Tools) stage changes for the next startup.
    func change(
        _ device: MediaDevice,
        path: String?,
        config: VMConfig,
        running: Bool,
        paused: Bool,
        force: Bool = false
    ) async -> Bool {
        let id = config.id
        guard !busyIDs.contains(id) else { return false }
        busyIDs.insert(id)
        pendingForceChanges[id] = nil
        errors[id] = nil
        messages[id] = nil
        defer { busyIDs.remove(id) }
        do {
            var resolvedPath = path
            if let sourcePath = path {
                try MediaCommand.validateImage(sourcePath, device: device)
                if config.machineFamily == .pippin && device == .disc {
                    let sourceURL = URL(fileURLWithPath: sourcePath)
                    let ext = sourceURL.pathExtension.lowercased()
                    if ext == "bin" || ext == "cue" || PippinMachine.isRaw2352CDImage(at: sourceURL) {
                        let baseName = sourceURL.deletingPathExtension().lastPathComponent
                        let discsDir = config.folder.appendingPathComponent("Discs", isDirectory: true)
                        let isoURL = VMStore.uniqueFileURL(in: discsDir, suggestedName: "\(baseName).iso")
                        messages[id] = "Converting raw Pippin disc image…"
                        try await Task.detached(priority: .userInitiated) {
                            try PippinMachine.convertRawBinToISO(from: sourceURL, to: isoURL)
                        }.value
                        resolvedPath = isoURL.path
                    }
                }
            }

            let canTryLive = running &&
                Self.supportsLiveControl(for: config.machineFamily) &&
                !(config.machineFamily == .powerMacG4 && device == .tools)

            if canTryLive {
                guard !paused else {
                    throw MediaError("Resume the Mac before changing its media so it can safely finish disk activity.")
                }
                let current = try await fetchSnapshot(id: id, family: config.machineFamily)
                let currentDrive = current[device]
                let driveIsLive = currentDrive?.removable == true

                if driveIsLive, let currentDrive {
                    let monitor = QEMUManager.shared.qmpMonitor(for: id)
                    var result = current

                    if device == .floppy {
                        // The writable floppy must finish its guest-side eject
                        // before insertion. Never force-replace a mounted image.
                        if currentDrive.inserted && resolvedPath != nil {
                            throw MediaError("Eject the floppy disk first, then insert the replacement after the Mac finishes using it.")
                        }
                        if resolvedPath == nil {
                            if currentDrive.inserted {
                                if let monitor {
                                    try await executeQMP(
                                        "blockdev-open-tray",
                                        arguments: ["device": device.rawValue, "force": false],
                                        monitor: monitor
                                    )
                                } else {
                                    _ = try await requestHMP(MediaCommand.change(device, path: nil), id: id)
                                }
                                messages[id] = "Waiting for the Mac to finish using the floppy disk…"
                                let deadline = Date().addingTimeInterval(12)
                                result = try await fetchSnapshot(id: id, family: config.machineFamily)
                                while result[device]?.inserted == true && Date() < deadline {
                                    guard QEMUManager.shared.isRunning(id), !QEMUManager.shared.isPaused(id) else {
                                        throw MediaError("The Mac stopped or paused before the floppy eject finished. Check the disk after resuming.")
                                    }
                                    try await Task.sleep(nanoseconds: 250_000_000)
                                    result = try await fetchSnapshot(id: id, family: config.machineFamily)
                                }
                            }
                        } else if let resolvedPath {
                            if let monitor {
                                try await executeQMP(
                                    "blockdev-change-medium",
                                    arguments: [
                                        "device": device.rawValue,
                                        "filename": resolvedPath,
                                        "format": "raw",
                                        "force": false,
                                        "read-only-mode": "read-write",
                                    ],
                                    monitor: monitor
                                )
                                result = try await fetchSnapshot(id: id, family: config.machineFamily)
                            } else {
                                result = try await requestHMP(MediaCommand.change(device, path: resolvedPath), id: id)
                            }
                        }
                    } else {
                        // Optical media (cd0 on all QEMU families; tools0 on Quadra 800).
                        var latestDrive = currentDrive
                        if !force && latestDrive.inserted && latestDrive.locked && !latestDrive.trayOpen {
                            if let monitor {
                                try? await executeQMP(
                                    "blockdev-open-tray",
                                    arguments: ["device": device.rawValue, "force": false],
                                    monitor: monitor
                                )
                                for _ in 0..<4 {
                                    try await Task.sleep(nanoseconds: 250_000_000)
                                    let polled = try await fetchSnapshot(id: id, family: config.machineFamily)
                                    result = polled
                                    if let d = polled[device] {
                                        latestDrive = d
                                        if !d.inserted || !d.locked || d.trayOpen { break }
                                    }
                                }
                            }
                            if latestDrive.inserted && latestDrive.locked && !latestDrive.trayOpen {
                                pendingForceChanges[id] = PendingForceMediaChange(
                                    device: device,
                                    path: resolvedPath,
                                    config: config
                                )
                                if resolvedPath == nil {
                                    throw MediaError("Mac OS is currently using this disc. Eject it from the Mac desktop (drag to Trash or press \u{2318}Y / \u{2318}E) for a clean unmount, or choose Force Eject.")
                                } else {
                                    throw MediaError("Mac OS is currently using the current disc. Eject it from the Mac desktop first so the replacement mounts automatically, or choose Force Replace.")
                                }
                            }
                        }

                        if let monitor {
                            if let resolvedPath {
                                let format = (device == .disc && HostOpticalDrive.isHostOpticalPath(resolvedPath))
                                    ? "host_device"
                                    : "raw"
                                try await executeQMP(
                                    "blockdev-change-medium",
                                    arguments: [
                                        "device": device.rawValue,
                                        "filename": resolvedPath,
                                        "format": format,
                                        "force": force || !latestDrive.locked || latestDrive.trayOpen,
                                        "read-only-mode": "read-only",
                                    ],
                                    monitor: monitor
                                )
                            } else if latestDrive.inserted {
                                try await executeQMP(
                                    "eject",
                                    arguments: [
                                        "device": device.rawValue,
                                        "force": force || !latestDrive.locked || latestDrive.trayOpen,
                                    ],
                                    monitor: monitor
                                )
                            }
                            result = try await fetchSnapshot(id: id, family: config.machineFamily)
                        } else {
                            result = try await requestHMP(MediaCommand.change(device, path: resolvedPath), id: id)
                        }
                    }

                    snapshots[id] = result
                    guard let drive = result[device],
                          drive.inserted == (resolvedPath != nil),
                          resolvedPath == nil || drive.path == resolvedPath else {
                        throw MediaError(
                            device == .floppy
                                ? "The Mac is still using the floppy. Eject it from the Mac desktop, then try again. Nothing was forced out."
                                : "The media change could not be confirmed. Wait a moment, then try again."
                        )
                    }
                    if resolvedPath == nil {
                        messages[id] = force
                            ? "\(device.label) force-ejected."
                            : "\(device.label) ejected."
                    } else if device == .floppy {
                        messages[id] = "Floppy disk inserted."
                    } else if config.machineFamily == .quadra800 {
                        messages[id] = "\(device.label) inserted in its drive. If it does not appear in Mac OS, restart the Mac."
                    } else if force {
                        messages[id] = "\(device.label) replaced. If a previous disc icon remains in Mac OS, eject it from the desktop."
                    } else {
                        messages[id] = "\(device.label) inserted."
                    }
                } else {
                    messages[id] = "Saved for the next startup. Shut down and start the Mac to apply this change."
                }
            } else {
                messages[id] = running ? "Saved for the next startup. Shut down and start the Mac to apply this change." : "Media saved."
            }

            let latest = VMStore.shared.vms.first(where: { $0.id == id }) ?? config
            var updated = device.setting(path: resolvedPath, in: latest)
            if updated.machineFamily == .pippin && device == .disc {
                updated.bootFromCD = resolvedPath?.isEmpty == false
            }
            resolvedPaths[id] = resolvedPath
            if config.bundleURL != nil || VMStore.shared.vms.contains(where: { $0.id == id }) {
                if !VMStore.shared.save(updated) {
                    throw MediaError(VMStore.shared.lastError?.message ?? "The media choice could not be saved.")
                }
            }
            if let resolvedPath { recentMedia.remember(resolvedPath, device: device) }
            return true
        } catch {
            messages[id] = nil
            errors[id] = error.localizedDescription
            return false
        }
    }
}

private struct MediaWindowContent: View {
    let id: UUID
    @ObservedObject private var store = VMStore.shared
    @ObservedObject private var manager = QEMUManager.shared

    var body: some View {
        if let config = store.vms.first(where: { $0.id == id }) {
            MediaDrawerView(config: Binding(get: { store.vms.first(where: { $0.id == id }) ?? config }, set: { _ = store.save($0) }), isRunning: manager.isRunning(id), isPaused: manager.isPaused(id))
        } else {
            VStack(spacing: 8) {
                PlatinumIcon("caution", size: 32)
                Text("This Mac is no longer in ClassicMac.").platinumText(.emphasis)
                Text("Open it again to manage its media.").platinumText(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Platinum.face.color)
        }
    }
}

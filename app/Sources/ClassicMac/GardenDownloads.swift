import CryptoKit
import Foundation
import SwiftUI

// The one folder every linked Mac shares. Files download into ClassicMac's
// support folder, then move here whole, so a running Mac never sees half of one.
enum GardenFolder {
    static let name = "Garden Downloads"

    /// ~/Documents/ClassicMac/Garden Downloads. Its last component is also the
    /// name of the disk on the classic Mac's desktop.
    static var url: URL { AppPaths.defaultLibraryDir.appendingPathComponent(name, isDirectory: true) }

    static var partialsDir: URL {
        AppPaths.supportDir.appendingPathComponent("Garden/Partial", isDirectory: true)
    }

    static func create() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    /// A single, plain path component.
    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && !name.hasPrefix(".") &&
            !name.contains("/") && !name.contains("\\") &&
            !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// Images ClassicMac can put straight into a Mac's CD drive.
    static func isDiscImage(_ url: URL) -> Bool {
        ["iso", "toast", "cdr"].contains(url.pathExtension.lowercased())
    }

    /// The name a file gets in the shared folder: at most 31 plain characters,
    /// the classic Mac limit, with its extension kept. The same source name
    /// always gives the same result, and a shortened name carries a checksum
    /// so two long names can't land on one file.
    static func guestFileName(for original: String) -> String {
        let plain = String(original.map { character -> Character in
            guard character.isASCII, let value = character.asciiValue, value >= 32, value < 127,
                  character != ":", character != "/", character != "\\" else { return "_" }
            return character
        })
        let limit = 31
        if plain.count <= limit && plain == original { return plain }
        let ext = (plain as NSString).pathExtension
        let suffix = ext.isEmpty || ext.count > 8 ? "" : ".\(ext)"
        let base = suffix.isEmpty ? plain : String(plain.dropLast(suffix.count))
        let mark = "~\(md5(Data(original.utf8)).prefix(4))"
        return "\(base.prefix(limit - suffix.count - mark.count))\(mark)\(suffix)"
    }

    /// Finder type and creator, so a double-click on the classic Mac opens the
    /// file in StuffIt Expander, Disk Copy or SimpleText.
    static func typeAndCreator(forFileName name: String) -> String? {
        switch (name as NSString).pathExtension.lowercased() {
        case "sit": return "SIT!SITx"
        case "hqx": return "TEXTSITx"
        case "bin": return "BINASITx"
        case "zip": return "ZIP SITx"
        case "cpt": return "PACTSITx"
        case "img", "dsk", "image": return "rohdddsk"
        case "txt": return "TEXTttxt"
        default: return nil
        }
    }

    /// The shared-folder driver reads a file's type and creator from a
    /// "<name>.idump" file beside it, which it hides from Mac OS.
    static func writeFinderInfo(for file: URL) {
        guard let code = typeAndCreator(forFileName: file.lastPathComponent) else { return }
        try? Data((code + "\n").utf8).write(to: file.appendingPathExtension("idump"), options: .atomic)
    }

    /// Moves a finished download into the folder. A file already there is kept:
    /// the classic Mac may have it open.
    static func store(_ partial: URL, as destination: URL) throws {
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            try? FileManager.default.removeItem(at: partial)
            return
        }
        writeFinderInfo(for: destination)
        try FileManager.default.moveItem(at: partial, to: destination)
    }

    private static func md5(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// How a Mac sees the Garden Downloads folder.
enum GardenLink: Equatable {
    /// Sharing doesn't exist for this kind of Mac.
    case unavailable
    case notLinked
    /// It already shares a folder of the person's own, which is left alone.
    case usesOtherFolder(String)
    /// Linked while running: the disk appears at the next startup.
    case nextStartup
    case linked

    static func state(for vm: VMConfig, pending: Bool, folder: URL = GardenFolder.url) -> GardenLink {
        guard vm.machineFamily.supportsSharedFolder else { return .unavailable }
        guard let path = vm.sharedFolderPath, !path.isEmpty else { return .notLinked }
        let shared = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        guard shared.path == folder.standardizedFileURL.path else { return .usesOtherFolder(shared.lastPathComponent) }
        return pending ? .nextStartup : .linked
    }
}

/// Passes on at most about ten progress reports a second.
final class GardenProgressGate: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast

    func shouldReport() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        guard now.timeIntervalSince(last) >= 0.1 else { return false }
        last = now
        return true
    }
}

/// The Macs linked to the folder.
@MainActor
final class GardenModel: ObservableObject {
    static let shared = GardenModel()

    /// Macs linked while running, which see the disk after they next start.
    @Published private(set) var pendingLinks: Set<UUID> = []
    @Published var lastError: AppError?

    func link(_ id: UUID) {
        let store = VMStore.shared
        guard var vm = store.vms.first(where: { $0.id == id }),
              GardenLink.state(for: vm, pending: false) == .notLinked else { return }
        do {
            try GardenFolder.create()
        } catch {
            lastError = AppError("The Garden Downloads Folder Could Not Be Made", error.localizedDescription)
            return
        }
        vm.sharedFolderPath = GardenFolder.url.path
        guard store.save(vm) else { return }
        if QEMUManager.shared.isRunning(id) { pendingLinks.insert(id) }
    }

    func unlink(_ id: UUID) {
        let store = VMStore.shared
        guard var vm = store.vms.first(where: { $0.id == id }) else { return }
        switch GardenLink.state(for: vm, pending: false) {
        case .linked, .nextStartup: break
        default: return
        }
        vm.sharedFolderPath = nil
        if store.save(vm) { pendingLinks.remove(id) }
    }

    /// A Mac that has shut down picks up its link when it next starts.
    func runningMacsChanged(_ running: Set<UUID>) {
        pendingLinks.formIntersection(running)
    }
}

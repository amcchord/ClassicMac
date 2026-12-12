import AppKit
import Darwin
import Foundation

/// Writes and rotates per-VM emulator session logs (`qemu.log` -> `qemu.log.1` -> `qemu.log.2`)
/// inside a `.classic` bundle, capping each file at 5 MiB so runaway stderr never fills disk.
final class SessionLogWriter: @unchecked Sendable {
    static let maxBytes: UInt64 = 5 * 1024 * 1024
    static let logFileName = "qemu.log"
    static let maxBackups = 2

    private let lock = NSLock()
    private let fileURL: URL
    private let maxBytes: UInt64
    private var handle: FileHandle?
    private var bytesWritten: UInt64 = 0
    private var truncated = false

    /// Rotates existing `qemu.log` -> `qemu.log.1` -> `qemu.log.2` inside `directory`.
    static func rotate(in directory: URL, maxBackups: Int = maxBackups) {
        let fm = FileManager.default
        if maxBackups >= 1 {
            let oldest = directory.appendingPathComponent("\(logFileName).\(maxBackups)")
            try? fm.removeItem(at: oldest)
            if maxBackups > 1 {
                for index in stride(from: maxBackups - 1, through: 1, by: -1) {
                    let src = directory.appendingPathComponent("\(logFileName).\(index)")
                    let dst = directory.appendingPathComponent("\(logFileName).\(index + 1)")
                    if fm.fileExists(atPath: src.path) {
                        try? fm.moveItem(at: src, to: dst)
                    }
                }
            }
            let current = directory.appendingPathComponent(logFileName)
            let firstBackup = directory.appendingPathComponent("\(logFileName).1")
            if fm.fileExists(atPath: current.path) {
                try? fm.moveItem(at: current, to: firstBackup)
            }
        }
    }

    init?(directory: URL, header: String? = nil, maxBytes: UInt64 = SessionLogWriter.maxBytes) {
        self.fileURL = directory.appendingPathComponent(Self.logFileName)
        self.maxBytes = maxBytes
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        Self.rotate(in: directory)
        guard fm.createFile(atPath: fileURL.path, contents: nil, attributes: nil),
              let fh = try? FileHandle(forWritingTo: fileURL) else {
            return nil
        }
        self.handle = fh
        if let header, !header.isEmpty {
            append(Data((header + "\n").utf8))
        }
    }

    deinit {
        close()
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let handle, !truncated else { return }

        if bytesWritten + UInt64(chunk.count) <= maxBytes {
            try? handle.write(contentsOf: chunk)
            bytesWritten += UInt64(chunk.count)
            return
        }

        let remaining = maxBytes > bytesWritten ? Int(maxBytes - bytesWritten) : 0
        if remaining > 0 {
            try? handle.write(contentsOf: chunk.prefix(remaining))
            bytesWritten += UInt64(remaining)
        }
        let notice = Data("\n[ClassicMac: session log capped at \(maxBytes / (1024 * 1024)) MiB]\n".utf8)
        try? handle.write(contentsOf: notice)
        truncated = true
    }

    func close() {
        lock.lock()
        let fh = handle
        handle = nil
        lock.unlock()
        try? fh?.close()
    }
}

/// Builds a privacy-sanitized diagnostic `.zip` containing host system specs,
/// redacted machine `config.json` files, rotated per-VM `qemu.log*` files, and
/// recent crash logs from `~/Library/Logs/ClassicMac`.
enum DiagnosticsExporter {
    static let maxAppLogFiles = 10

    /// Replaces user home directories, usernames, full names, and hostnames in
    /// free-form log text with generic placeholders so diagnostics never leak
    /// local PII.
    static func redactSensitiveText(
        _ input: String,
        homeDirectory: String = NSHomeDirectory(),
        username: String = NSUserName(),
        fullUserName: String = NSFullUserName(),
        hostName: String = ProcessInfo.processInfo.hostName
    ) -> String {
        var text = input
        let normalizedHome = homeDirectory.hasSuffix("/")
            ? String(homeDirectory.dropLast())
            : homeDirectory
        if !normalizedHome.isEmpty && normalizedHome != "/" {
            text = text.replacingOccurrences(of: normalizedHome, with: "<HOME>", options: [.caseInsensitive])
        }
        // Catch any `/Users/<name>` paths case-insensitively even if they differ from the current home.
        if let regex = try? NSRegularExpression(pattern: #"/Users/[^/\s"'`,;:]+"#, options: [.caseInsensitive]) {
            let range = NSRange(location: 0, length: (text as NSString).length)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "/Users/<USER>")
        }
        if !fullUserName.isEmpty && fullUserName.count >= 3 {
            text = text.replacingOccurrences(of: fullUserName, with: "<FULL_NAME>", options: [.caseInsensitive])
        }
        let cleanHost = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanHost.isEmpty && cleanHost.lowercased() != "localhost" {
            text = text.replacingOccurrences(of: cleanHost, with: "<HOST>", options: [.caseInsensitive])
            if let dot = cleanHost.firstIndex(of: ".") {
                let shortHost = String(cleanHost[..<dot])
                if shortHost.count >= 3 && shortHost.lowercased() != "localhost" {
                    let escapedShort = NSRegularExpression.escapedPattern(for: shortHost)
                    if let hostRegex = try? NSRegularExpression(
                        pattern: #"(?<![A-Za-z0-9_-])"# + escapedShort + #"(?![A-Za-z0-9_-])"#,
                        options: [.caseInsensitive]
                    ) {
                        let range = NSRange(location: 0, length: (text as NSString).length)
                        text = hostRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "<HOST>")
                    }
                }
            }
        }
        if !username.isEmpty && username.count >= 3 {
            let escaped = NSRegularExpression.escapedPattern(for: username)
            if let userRegex = try? NSRegularExpression(
                pattern: #"(?<![A-Za-z0-9_])"# + escaped + #"(?![A-Za-z0-9_])"#,
                options: [.caseInsensitive]
            ) {
                let range = NSRange(location: 0, length: (text as NSString).length)
                text = userRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "<USER>")
            }
        }
        return text
    }

    private static func maskMACAddress(_ mac: String) -> String {
        let parts = mac.split(whereSeparator: { $0 == ":" || $0 == "-" })
        guard parts.count == 6 else { return "<REDACTED_MAC>" }
        return "\(parts[0]):\(parts[1]):\(parts[2]):xx:xx:xx"
    }

    private static func scrubSecretJSONValues(_ node: Any) -> Any {
        let secretKeyNeedles = ["password", "passwd", "secret", "token", "credential", "apikey", "api_key"]
        if var dict = node as? [String: Any] {
            for (key, value) in dict {
                let lk = key.lowercased()
                if secretKeyNeedles.contains(where: { lk.contains($0) }) {
                    dict[key] = "<REDACTED>"
                } else {
                    dict[key] = scrubSecretJSONValues(value)
                }
            }
            return dict
        }
        if let arr = node as? [Any] {
            return arr.map { scrubSecretJSONValues($0) }
        }
        return node
    }

    /// Sanitizes a persisted `config.json` payload by redacting host filesystem
    /// paths, printer names, MAC suffixes, and secret fields while preserving
    /// filenames and machine settings needed for triage.
    static func sanitizeConfigJSON(
        _ data: Data,
        homeDirectory: String = NSHomeDirectory(),
        username: String = NSUserName(),
        fullUserName: String = NSFullUserName(),
        hostName: String = ProcessInfo.processInfo.hostName
    ) -> Data {
        func fallbackRedacted() -> Data {
            let raw = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
                ?? ""
            return Data(redactSensitiveText(
                raw,
                homeDirectory: homeDirectory,
                username: username,
                fullUserName: fullUserName,
                hostName: hostName
            ).utf8)
        }

        guard let parsed = try? JSONSerialization.jsonObject(with: data),
              var obj = scrubSecretJSONValues(parsed) as? [String: Any] else {
            return fallbackRedacted()
        }
        let pathKeys = [
            "sharedFolderPath",
            "cdImagePath",
            "floppyImagePath",
            "pippinROMPath",
            "g5GraphicsROMPath",
        ]
        for key in pathKeys {
            if let path = obj[key] as? String, !path.isEmpty {
                let leaf = URL(fileURLWithPath: path).lastPathComponent
                obj[key] = "<REDACTED>/\(leaf)"
            }
        }
        if let extras = obj["extraDiskPaths"] as? [String] {
            obj["extraDiskPaths"] = extras.map { path -> String in
                let leaf = URL(fileURLWithPath: path).lastPathComponent
                return "<REDACTED>/\(leaf)"
            }
        }
        if let printer = obj["printerName"] as? String, !printer.isEmpty {
            obj["printerName"] = "<REDACTED_PRINTER>"
        }
        if let mac = obj["networkMACAddress"] as? String, !mac.isEmpty {
            obj["networkMACAddress"] = maskMACAddress(mac)
        }
        if let name = obj["name"] as? String {
            obj["name"] = redactSensitiveText(
                name,
                homeDirectory: homeDirectory,
                username: username,
                fullUserName: fullUserName,
                hostName: hostName
            )
        }
        if let sanitized = try? JSONSerialization.data(
            withJSONObject: obj,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ), let text = String(data: sanitized, encoding: .utf8) {
            return Data(redactSensitiveText(
                text,
                homeDirectory: homeDirectory,
                username: username,
                fullUserName: fullUserName,
                hostName: hostName
            ).utf8)
        }
        return fallbackRedacted()
    }

    static func systemSummaryText(
        homeDirectory: String = NSHomeDirectory(),
        username: String = NSUserName()
    ) -> String {
        let info = ProcessInfo.processInfo
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "unknown"
        #endif

        var lines: [String] = [
            "ClassicMac Diagnostics Summary",
            "Generated: \(ISO8601DateFormatter().string(from: Date()))",
            "App Version: \(version) (\(build))",
            "Host OS: macOS \(info.operatingSystemVersionString)",
            "Host Architecture: \(arch)",
            "Host CPUs: \(info.processorCount) (active: \(info.activeProcessorCount))",
            "Host Physical Memory: \(ByteCountFormatter.string(fromByteCount: Int64(info.physicalMemory), countStyle: .memory))",
            "",
            "Emulation Engines:",
        ]
        for family in MachineFamily.allCases {
            let available = AppPaths.qemuIsAvailable(for: family)
            let missing = AppPaths.missingFirmware(for: family)
            let missingText = missing.isEmpty ? "firmware ok" : "missing: \(missing.joined(separator: ", "))"
            lines.append("  - \(family.rawValue): \(available ? "available" : "missing") (\(missingText))")
        }
        return redactSensitiveText(lines.joined(separator: "\n") + "\n", homeDirectory: homeDirectory, username: username)
    }

    /// Creates a privacy-sanitized diagnostics `.zip` archive at `destinationURL`.
    static func exportDiagnosticsZip(
        machines: [VMConfig],
        to destinationURL: URL,
        appLogsDir: URL = AppLog.logsDir,
        homeDirectory: String = NSHomeDirectory(),
        username: String = NSUserName()
    ) throws {
        let fm = FileManager.default
        let stagingRoot = fm.temporaryDirectory
            .appendingPathComponent("ClassicMac-Diagnostics-\(UUID().uuidString)", isDirectory: true)
        let bundleRoot = stagingRoot.appendingPathComponent("ClassicMac-Diagnostics", isDirectory: true)
        try fm.createDirectory(at: bundleRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingRoot) }

        try systemSummaryText(homeDirectory: homeDirectory, username: username)
            .write(to: bundleRoot.appendingPathComponent("system-info.txt"), atomically: true, encoding: .utf8)

        let machinesDir = bundleRoot.appendingPathComponent("machines", isDirectory: true)
        try fm.createDirectory(at: machinesDir, withIntermediateDirectories: true)

        var usedFolderNames = Set<String>()
        for (index, vm) in machines.enumerated() {
            var base = vm.name
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            base = redactSensitiveText(base, homeDirectory: homeDirectory, username: username)
            if base.isEmpty { base = "machine-\(index + 1)" }
            var folderName = base
            var suffix = 2
            while !usedFolderNames.insert(folderName).inserted {
                folderName = "\(base)-\(suffix)"
                suffix += 1
            }
            let vmOutDir = machinesDir.appendingPathComponent(folderName, isDirectory: true)
            try fm.createDirectory(at: vmOutDir, withIntermediateDirectories: true)

            if let cfgData = try? Data(contentsOf: vm.configURL) {
                let sanitized = sanitizeConfigJSON(cfgData, homeDirectory: homeDirectory, username: username)
                try? sanitized.write(to: vmOutDir.appendingPathComponent("config-sanitized.json"), options: .atomic)
            }

            let logCandidates = [
                SessionLogWriter.logFileName,
                "\(SessionLogWriter.logFileName).1",
                "\(SessionLogWriter.logFileName).2",
            ]
            for name in logCandidates {
                let src = vm.folder.appendingPathComponent(name)
                if let raw = try? String(contentsOf: src, encoding: .utf8) {
                    let redacted = redactSensitiveText(raw, homeDirectory: homeDirectory, username: username)
                    try? redacted.write(to: vmOutDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
            }
        }

        if fm.fileExists(atPath: appLogsDir.path),
           let entries = try? fm.contentsOfDirectory(
            at: appLogsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
           ) {
            let recentLogs = entries
                .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .sorted { lhs, rhs in
                    let d1 = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let d2 = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return d1 > d2
                }
                .prefix(maxAppLogFiles)

            if !recentLogs.isEmpty {
                let logsOutDir = bundleRoot.appendingPathComponent("app-logs", isDirectory: true)
                try fm.createDirectory(at: logsOutDir, withIntermediateDirectories: true)
                for logURL in recentLogs {
                    if let raw = try? String(contentsOf: logURL, encoding: .utf8) {
                        let redacted = redactSensitiveText(raw, homeDirectory: homeDirectory, username: username)
                        let safeName = redactSensitiveText(logURL.lastPathComponent, homeDirectory: homeDirectory, username: username)
                        try? redacted.write(to: logsOutDir.appendingPathComponent(safeName), atomically: true, encoding: .utf8)
                    }
                }
            }
        }

        try? fm.removeItem(at: destinationURL)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", bundleRoot.path, destinationURL.path]
        let errPipe = Pipe()
        ditto.standardError = errPipe
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(
                domain: "ClassicMac.Diagnostics",
                code: Int(ditto.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: errText.isEmpty ? "Could not compress diagnostic archive." : errText]
            )
        }
    }

    @MainActor
    static func presentSavePanel(machines: [VMConfig]) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let defaultName = "ClassicMac-Diagnostics-\(formatter.string(from: Date())).zip"

        let panel = NSSavePanel()
        panel.title = "Export ClassicMac Diagnostics"
        panel.message = "Saves a privacy-sanitized zip containing system specs, redacted machine settings, and recent session logs. No personal files or disk images are included."
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        if let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first {
            panel.directoryURL = desktop
        }
        guard panel.runModal() == .OK, let targetURL = panel.url else { return }

        Task {
            let errorText: String? = await Task.detached(priority: .userInitiated) {
                do {
                    try exportDiagnosticsZip(machines: machines, to: targetURL)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let errorText {
                WindowManager.shared.presentError(
                    AppError("Couldn't Export Diagnostics", errorText)
                ) {}
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([targetURL])
            }
        }
    }
}

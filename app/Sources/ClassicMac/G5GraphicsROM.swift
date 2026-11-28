import CryptoKit
import Foundation

enum G5GraphicsROMError: LocalizedError {
    case unsupportedCard(String)
    case missingROM(String)
    case invalidROM(String)
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedCard(let msg),
             .missingROM(let msg),
             .invalidROM(let msg),
             .downloadFailed(let msg):
            return msg
        }
    }
}

/// Resolution, validation, and HTTPS download constants for Power Mac G5
/// ATI Radeon 9800 / 7000 Mac FCode video card ROMs.
enum G5GraphicsROM {
    static let romByteCount = 131_072
    static let maxUserROMBytes = 1_048_576

    // Verified Apple OEM / ATI Retail Mac Edition FCode ROMs (128 KB).
    static let radeon9800SHA256 = "55bfd73835cd358c5ea8a3ae9fa2f5589e22c83e5a5249229de8c7f042004dbb"
    static let radeon7000SHA256 = "471cfd4e58b0fddf7befc72ccf79ffd06460edc6a4c34cbae23ed9f329aebc0f"

    static let radeon9800URL = URL(string: "https://mcchord.net/classicmac/roms/ati-radeon-9800-g5-v1.rom")!
    static let radeon7000URL = URL(string: "https://mcchord.net/classicmac/roms/ati-radeon-7000-g5-v1.rom")!

    static let knownROMSHA256Labels: [String: String] = [
        radeon9800SHA256: "ATI Radeon 9800 XT Mac Edition (1.23, 128 KB)",
        "66ac3e934736bce76155964cf9c5244d00611a8a2b610bdac3a57dc55edf9393": "ATI Radeon 9800 Pro Mac SE (1.26, 128 KB)",
        radeon7000SHA256: "ATI Radeon 7000 Mac Edition (2.26, 128 KB)",
    ]

    static func defaultURL(for card: GraphicsCard) -> URL? {
        switch card {
        case .atiRadeon9800: return radeon9800URL
        case .atiRadeon7000: return radeon7000URL
        case .standard, .atiRadeon: return nil
        }
    }

    static func expectedSHA256(for card: GraphicsCard) -> String? {
        switch card {
        case .atiRadeon9800: return radeon9800SHA256
        case .atiRadeon7000: return radeon7000SHA256
        case .standard, .atiRadeon: return nil
        }
    }

    static func envOverrideKey(for card: GraphicsCard) -> String? {
        switch card {
        case .atiRadeon9800: return "CLASSICMAC_G5_RADEON9800_ROM_URL"
        case .atiRadeon7000: return "CLASSICMAC_G5_RADEON7000_ROM_URL"
        case .standard, .atiRadeon: return nil
        }
    }

    static func sharedFilename(for card: GraphicsCard) -> String? {
        switch card {
        case .atiRadeon9800: return "ati-radeon-9800.rom"
        case .atiRadeon7000: return "ati-radeon-7000.rom"
        case .standard, .atiRadeon: return nil
        }
    }

    static func bundleCandidateNames(for card: GraphicsCard) -> [String] {
        switch card {
        case .atiRadeon9800: return ["ati-radeon-9800.rom", "radeon9800.rom"]
        case .atiRadeon7000: return ["ati-radeon-7000.rom", "radeon7000.rom"]
        case .standard, .atiRadeon: return []
        }
    }

    static func sharedROMURL(for card: GraphicsCard, sharedDirectory: URL? = nil) -> URL? {
        guard let filename = sharedFilename(for: card) else { return nil }
        if let sharedDirectory {
            return sharedDirectory.appendingPathComponent(filename)
        }
        return AppPaths.g5GraphicsROM(for: card)
    }

    static func resolvedDownloadURL(for card: GraphicsCard) -> URL? {
        if let key = envOverrideKey(for: card),
           let raw = ProcessInfo.processInfo.environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let url = URL(string: raw),
           url.scheme?.lowercased() == "https",
           url.host != nil {
            return url
        }
        return defaultURL(for: card)
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isReadableRegularROM(_ url: URL) -> Bool {
        let fm = FileManager.default
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true,
              values?.isSymbolicLink == false,
              let size = values?.fileSize,
              (1...maxUserROMBytes).contains(size),
              fm.isReadableFile(atPath: url.path) else {
            return false
        }
        return true
    }

    /// Resolves a G5 graphics ROM in priority order:
    /// 1. Explicit `config.g5GraphicsROMPath` (when inspecting `config.graphicsCard`)
    /// 2. Card-specific ROM file placed inside the `.classic` bundle
    /// 3. Shared ClassicMac `ROMs/ati-radeon-{9800,7000}.rom`
    static func resolveROMURL(
        for config: VMConfig,
        card: GraphicsCard? = nil,
        sharedDirectory: URL? = nil
    ) -> URL? {
        let targetCard = card ?? config.graphicsCard
        guard targetCard.isG5Card else { return nil }

        if (card == nil || card == config.graphicsCard),
           let raw = config.g5GraphicsROMPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            let explicit = URL(fileURLWithPath: raw)
            if isReadableRegularROM(explicit) {
                return explicit
            }
        }

        for name in bundleCandidateNames(for: targetCard) {
            let candidate = config.folder.appendingPathComponent(name)
            if isReadableRegularROM(candidate) {
                return candidate
            }
        }

        if let shared = sharedROMURL(for: targetCard, sharedDirectory: sharedDirectory),
           isReadableRegularROM(shared) {
            return shared
        }
        return nil
    }

    @discardableResult
    static func validateROM(at url: URL, for card: GraphicsCard) throws -> String {
        guard card.isG5Card else {
            throw G5GraphicsROMError.unsupportedCard("\(card.label) does not use a G5 video ROM.")
        }
        let fm = FileManager.default
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink == false else {
            throw G5GraphicsROMError.invalidROM("Selected \(card.label) ROM must be a regular file, not a folder or symlink.")
        }
        guard let size = values?.fileSize, (1...maxUserROMBytes).contains(size) else {
            throw G5GraphicsROMError.invalidROM("\(card.label) ROM size must be between 1 byte and 1 MB.")
        }
        guard fm.isReadableFile(atPath: url.path), let data = try? Data(contentsOf: url) else {
            throw G5GraphicsROMError.invalidROM("The selected \(card.label) ROM file could not be read.")
        }

        let digest = sha256Hex(of: data)
        if let label = knownROMSHA256Labels[digest] {
            return label
        }

        // If the ROM advertises a standard PCI expansion ROM header + PCIR table,
        // verify it carries ATI vendor ID (0x1002).
        if data.count >= 0x30 && data[0] == 0x55 && data[1] == 0xAA {
            let pcirOffset = Int(data[0x18]) | (Int(data[0x19]) << 8)
            if pcirOffset >= 0, pcirOffset + 8 <= data.count,
               data[pcirOffset..<(pcirOffset + 4)] == Data("PCIR".utf8) {
                let vendorID = UInt16(data[pcirOffset + 4]) | (UInt16(data[pcirOffset + 5]) << 8)
                guard vendorID == 0x1002 else {
                    throw G5GraphicsROMError.invalidROM("The selected ROM is not an ATI PCI/AGP video ROM (vendor 0x\(String(format: "%04x", vendorID))).")
                }
            }
        }

        let kb = max(1, (size + 1023) / 1024)
        return "Custom \(card.label) Mac ROM (\(kb) KB)"
    }
}

/// Downloads and cryptographically verifies G5 ATI Radeon 9800 / 7000 Mac FCode ROMs
/// from `mcchord.net` (or HTTPS `CLASSICMAC_G5_RADEON*_ROM_URL` overrides).
enum G5GraphicsROMDownloader {
    enum DownloadPhase: Equatable, Sendable {
        case connecting
        case downloading(received: Int64, total: Int64)
        case verifying
    }

    private final class HTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard request.url?.scheme?.lowercased() == "https" else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    @discardableResult
    static func downloadROM(
        for card: GraphicsCard,
        to destination: URL? = nil,
        url overrideURL: URL? = nil,
        expectedSHA256: String? = nil,
        expectedByteCount: Int? = nil,
        session: URLSession? = nil,
        onProgress: @escaping @Sendable (DownloadPhase) -> Void = { _ in }
    ) async throws -> URL {
        guard card.isG5Card,
              let targetURL = overrideURL ?? G5GraphicsROM.resolvedDownloadURL(for: card),
              let resolvedDestination = destination ?? AppPaths.g5GraphicsROM(for: card),
              let sha = expectedSHA256 ?? G5GraphicsROM.expectedSHA256(for: card) else {
            throw G5GraphicsROMError.unsupportedCard("\(card.label) does not support automatic ROM download.")
        }
        guard targetURL.scheme?.lowercased() == "https", targetURL.host != nil else {
            throw G5GraphicsROMError.downloadFailed("Radeon ROM downloads require an HTTPS URL.")
        }

        let ownedSession: URLSession?
        let activeSession: URLSession
        if let session {
            ownedSession = nil
            activeSession = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 120
            let created = URLSession(configuration: config)
            ownedSession = created
            activeSession = created
        }
        defer { ownedSession?.invalidateAndCancel() }

        let expectedLength = Int64(expectedByteCount ?? G5GraphicsROM.romByteCount)
        let expectedDigest = sha.lowercased()
        let fm = FileManager.default
        let destDir = resolvedDestination.deletingLastPathComponent()
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        try Task.checkCancellation()
        onProgress(.connecting)

        let delegate = HTTPSRedirectDelegate()
        var request = URLRequest(url: targetURL)
        request.setValue("ClassicMac/5.2.0", forHTTPHeaderField: "User-Agent")

        let tempURL = destDir.appendingPathComponent(".\(resolvedDestination.lastPathComponent).part.\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempURL) }

        let (bytes, response) = try await activeSession.bytes(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else {
            throw G5GraphicsROMError.downloadFailed("Unexpected server response from \(targetURL.host ?? "mcchord.net").")
        }
        guard http.statusCode == 200 else {
            throw G5GraphicsROMError.downloadFailed("The server returned HTTP \(http.statusCode).")
        }
        if http.expectedContentLength > 0 && http.expectedContentLength != expectedLength {
            throw G5GraphicsROMError.downloadFailed("Unexpected ROM size (\(http.expectedContentLength) bytes).")
        }

        _ = fm.createFile(atPath: tempURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tempURL)
        var handleClosed = false
        defer { if !handleClosed { try? handle.close() } }

        var hasher = SHA256()
        var buffer = [UInt8]()
        buffer.reserveCapacity(32_768)
        var received: Int64 = 0
        var lastReported: Int64 = 0
        onProgress(.downloading(received: 0, total: expectedLength))

        for try await byte in bytes {
            try Task.checkCancellation()
            received += 1
            if received > expectedLength {
                throw G5GraphicsROMError.downloadFailed("Downloaded ROM exceeded \(expectedLength) bytes.")
            }
            buffer.append(byte)
            if buffer.count >= 32_768 {
                let chunk = Data(buffer)
                buffer.removeAll(keepingCapacity: true)
                hasher.update(data: chunk)
                try handle.write(contentsOf: chunk)
                if received - lastReported >= 32_768 {
                    lastReported = received
                    onProgress(.downloading(received: received, total: expectedLength))
                }
            }
        }
        if !buffer.isEmpty {
            let chunk = Data(buffer)
            hasher.update(data: chunk)
            try handle.write(contentsOf: chunk)
        }

        try handle.close()
        handleClosed = true
        onProgress(.downloading(received: received, total: expectedLength))

        guard received == expectedLength else {
            throw G5GraphicsROMError.downloadFailed("Incomplete ROM download (\(received) of \(expectedLength) bytes).")
        }

        onProgress(.verifying)
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expectedDigest else {
            throw G5GraphicsROMError.downloadFailed("Downloaded \(card.label) ROM failed SHA-256 verification.")
        }

        if fm.fileExists(atPath: resolvedDestination.path) {
            _ = try fm.replaceItemAt(resolvedDestination, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: resolvedDestination)
        }
        return resolvedDestination
    }
}

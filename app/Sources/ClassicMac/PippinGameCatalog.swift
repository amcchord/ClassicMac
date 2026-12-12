import CryptoKit
import Foundation
import CMachineArchive

/// Regions parsed from Archive.org Pippin game filenames.
enum PippinGameRegion: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case all
    case usa
    case japan
    case europe
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all:    return "All Regions"
        case .usa:    return "USA"
        case .japan:  return "Japan"
        case .europe: return "Europe"
        case .other:  return "Other"
        }
    }

    var shortLabel: String {
        switch self {
        case .all:    return "All"
        case .usa:    return "USA"
        case .japan:  return "Japan"
        case .europe: return "Europe"
        case .other:  return "Other"
        }
    }

    static func detect(from name: String) -> Self {
        let lower = name.lowercased()
        if lower.contains("(usa)") || lower.contains("(us)") || lower.contains(", usa)") || lower.contains("(usa,") {
            return .usa
        }
        if lower.contains("(japan)") || lower.contains("(jp)") || lower.contains("(ja)") {
            return .japan
        }
        if lower.contains("(europe)") || lower.contains("(eu)") || lower.contains("(uk)") ||
            lower.contains("(france)") || lower.contains("(germany)") {
            return .europe
        }
        if lower.contains("(world)") || lower.contains("(en") {
            return .usa
        }
        return .other
    }
}

/// An Archive.org Apple / Bandai Pippin disc entry ready for streaming download + ISO extraction.
struct PippinGameEntry: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let title: String
    let displayName: String
    let region: PippinGameRegion
    let sourceLabel: String
    let collection: String
    let fileName: String
    let downloadURL: URL
    let archiveBytes: Int64
    let sha1: String?
    let suggestedVideoOut: PippinVideoOut
    let featuredRank: Int

    var isFeatured: Bool { featuredRank < Int.max }

    var safeBaseFileName: String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\0")
        let stripped = displayName.unicodeScalars.map { forbidden.contains($0) ? "-" : Character($0) }
        var clean = String(stripped).trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasPrefix(".") { clean.removeFirst() }
        if clean.isEmpty { clean = "Pippin Disc" }
        if clean.count > 80 { clean = String(clean.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines) }
        return clean
    }

    /// Destination 2048-byte ISO path inside ClassicMac's Media folder.
    var localISOURL: URL {
        AppPaths.mediaDir.appendingPathComponent("\(safeBaseFileName) (Pippin).iso")
    }

    /// True if a valid extracted 2048-byte-aligned ISO already exists locally.
    var isInstalledLocally: Bool {
        isValidISO(at: localISOURL)
    }

    func isValidISO(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              size >= 2048,
              size % 2048 == 0 else {
            return false
        }
        return true
    }

    var formattedArchiveSize: String {
        ByteCountFormatter.string(fromByteCount: archiveBytes, countStyle: .file)
    }

    func matches(query: String, region filterRegion: PippinGameRegion) -> Bool {
        if filterRegion != .all && region != filterRegion {
            return false
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return true }
        return displayName.localizedCaseInsensitiveContains(q) ||
            title.localizedCaseInsensitiveContains(q) ||
            region.shortLabel.localizedCaseInsensitiveContains(q) ||
            sourceLabel.localizedCaseInsensitiveContains(q)
    }
}

/// Fetches and merges public Pippin disc catalogs from the Internet Archive (archive.org).
enum PippinGameCatalog {
    static let redumpURL = URL(string: "https://archive.org/metadata/bandai-pippin-redump/files")!
    static let nonRedumpURL = URL(string: "https://archive.org/metadata/non-redump_apple-bandai_pippin/files")!
    static let minimumDiscArchiveBytes: Int64 = 1_048_576
    static let maximumDiscArchiveBytes: Int64 = 1_200_000_000
    static let maximumMetadataBytes = 8 * 1_048_576

    private static let featuredPrefixes: [String] = [
        "super marathon",
        "pippin navigator",
        "@world basics",
        "macintosh on pippin",
        "mr. potato head",
        "power rangers",
        "saban's power rangers",
        "tamagotchi",
        "tunin' glue",
        "tv works",
    ]

    private struct MetadataEnvelope: Decodable {
        let result: [ArchiveFileRecord]?
        let games: [OverrideGameRecord]?
    }

    private struct ArchiveFileRecord: Decodable {
        let name: String?
        let source: String?
        let format: String?
        let size: StringOrInt?
        let sha1: String?
        let `private`: StringOrBool?
    }

    private struct OverrideGameRecord: Decodable {
        let id: String?
        let title: String
        let displayName: String?
        let region: PippinGameRegion?
        let sourceLabel: String?
        let collection: String?
        let fileName: String?
        let downloadURL: URL
        let archiveBytes: Int64
        let sha1: String?
    }

    private enum StringOrInt: Decodable {
        case string(String)
        case int(Int64)

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let v = try? c.decode(Int64.self) { self = .int(v); return }
            if let s = try? c.decode(String.self) { self = .string(s); return }
            self = .int(0)
        }

        var int64Value: Int64 {
            switch self {
            case .int(let v): return v
            case .string(let s): return Int64(s) ?? 0
            }
        }
    }

    private enum StringOrBool: Decodable {
        case bool(Bool)
        case string(String)

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let b = try? c.decode(Bool.self) { self = .bool(b); return }
            if let s = try? c.decode(String.self) { self = .string(s); return }
            self = .bool(false)
        }

        var isTrue: Bool {
            switch self {
            case .bool(let b): return b
            case .string(let s): return s.lowercased() == "true" || s == "1"
            }
        }
    }

    static func resolvedFeedURLs() -> [(url: URL, collection: String, sourceLabel: String)] {
        if let raw = ProcessInfo.processInfo.environment["CLASSICMAC_PIPPIN_GAMES_URL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let url = URL(string: raw),
           url.scheme?.lowercased() == "https",
           url.host != nil {
            return [(url, "custom", "Archive.org")]
        }
        return [
            (redumpURL, "bandai-pippin-redump", "Redump"),
            (nonRedumpURL, "non-redump_apple-bandai_pippin", "Archive.org"),
        ]
    }

    static func cleanTitle(from fileName: String) -> String {
        let base = fileName.hasSuffix(".zip") || fileName.hasSuffix(".ZIP")
            ? String(fileName.dropLast(4))
            : (fileName as NSString).deletingPathExtension
        // Remove parenthesized region/revision tags to obtain the canonical game title.
        var result = ""
        var depth = 0
        for ch in base {
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                depth = max(0, depth - 1)
            } else if depth == 0 {
                result.append(ch)
            }
        }
        while result.contains("  ") {
            result = result.replacingOccurrences(of: "  ", with: " ")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func featuredRank(for title: String) -> Int {
        let lower = title.lowercased()
        for (idx, prefix) in featuredPrefixes.enumerated() where lower.contains(prefix) {
            return idx
        }
        return Int.max
    }

    static func archiveDownloadURL(collection: String, fileName: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "archive.org"
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        guard let encodedCollection = collection.addingPercentEncoding(withAllowedCharacters: allowed),
              let encodedFile = fileName.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        components.percentEncodedPath = "/download/\(encodedCollection)/\(encodedFile)"
        return components.url
    }

    static func parseArchiveFiles(
        _ data: Data,
        collection: String,
        sourceLabel: String
    ) throws -> [PippinGameEntry] {
        guard data.count <= maximumMetadataBytes else {
            throw PippinError.downloadFailed("The Pippin game catalog response was too large.")
        }
        let envelope = try JSONDecoder().decode(MetadataEnvelope.self, from: data)

        if let games = envelope.games {
            return games.compactMap { g in
                guard g.downloadURL.scheme?.lowercased() == "https",
                      g.downloadURL.host != nil,
                      g.archiveBytes >= minimumDiscArchiveBytes,
                      g.archiveBytes <= maximumDiscArchiveBytes else { return nil }
                let display = g.displayName ?? g.title
                let region = g.region ?? PippinGameRegion.detect(from: display)
                let col = g.collection ?? collection
                let fname = g.fileName ?? g.downloadURL.lastPathComponent
                let clean = cleanTitle(from: display)
                return PippinGameEntry(
                    id: g.id ?? "\(col)/\(fname)",
                    title: clean.isEmpty ? g.title : clean,
                    displayName: display,
                    region: region,
                    sourceLabel: g.sourceLabel ?? sourceLabel,
                    collection: col,
                    fileName: fname,
                    downloadURL: g.downloadURL,
                    archiveBytes: g.archiveBytes,
                    sha1: g.sha1?.lowercased(),
                    suggestedVideoOut: region == .europe ? .pal : .ntsc,
                    featuredRank: featuredRank(for: display)
                )
            }
        }

        guard let records = envelope.result else {
            return []
        }

        var items: [PippinGameEntry] = []
        items.reserveCapacity(records.count)
        for rec in records {
            guard rec.source == "original",
                  rec.private?.isTrue != true,
                  let name = rec.name,
                  !name.contains("/"), !name.contains("\\"),
                  name.lowercased().hasSuffix(".zip"),
                  !name.localizedCaseInsensitiveContains("[bios]") else {
                continue
            }
            let size = rec.size?.int64Value ?? 0
            guard size >= minimumDiscArchiveBytes, size <= maximumDiscArchiveBytes else {
                continue
            }
            guard let url = archiveDownloadURL(collection: collection, fileName: name) else {
                continue
            }
            let display = String(name.dropLast(4))
            let region = PippinGameRegion.detect(from: display)
            let title = cleanTitle(from: name)
            let sha1 = rec.sha1?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let validSHA1 = (sha1?.count == 40 && sha1?.allSatisfy({ "0123456789abcdef".contains($0) }) == true) ? sha1 : nil
            items.append(PippinGameEntry(
                id: "\(collection)/\(name)",
                title: title.isEmpty ? display : title,
                displayName: display,
                region: region,
                sourceLabel: sourceLabel,
                collection: collection,
                fileName: name,
                downloadURL: url,
                archiveBytes: size,
                sha1: validSHA1,
                suggestedVideoOut: region == .europe ? .pal : .ntsc,
                featuredRank: featuredRank(for: display)
            ))
        }
        return items
    }

    static func mergeAndSort(_ lists: [[PippinGameEntry]]) -> [PippinGameEntry] {
        struct DedupKey: Hashable {
            let normalizedTitle: String
            let region: PippinGameRegion
        }

        var byKey: [DedupKey: PippinGameEntry] = [:]
        for list in lists {
            for entry in list {
                let norm = entry.title.lowercased()
                    .replacingOccurrences(of: "[^a-z0-9]+", with: "", options: .regularExpression)
                let key = DedupKey(
                    normalizedTitle: norm.isEmpty ? entry.displayName.lowercased() : norm,
                    region: entry.region
                )
                if let existing = byKey[key] {
                    // Prefer Redump-verified dumps over non-Redump dumps.
                    if existing.sourceLabel != "Redump" && entry.sourceLabel == "Redump" {
                        byKey[key] = entry
                    }
                } else {
                    byKey[key] = entry
                }
            }
        }

        return byKey.values.sorted { lhs, rhs in
            if lhs.featuredRank != rhs.featuredRank {
                return lhs.featuredRank < rhs.featuredRank
            }
            let cmp = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    static func fetch(session: URLSession? = nil) async throws -> [PippinGameEntry] {
        let feeds = resolvedFeedURLs()
        let ownedSession: URLSession?
        let activeSession: URLSession
        if let session {
            ownedSession = nil
            activeSession = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 25
            cfg.timeoutIntervalForResource = 60
            let created = URLSession(configuration: cfg)
            ownedSession = created
            activeSession = created
        }
        defer { ownedSession?.invalidateAndCancel() }

        var lists: [[PippinGameEntry]] = []
        var firstError: Error?

        for feed in feeds {
            try Task.checkCancellation()
            do {
                var request = URLRequest(url: feed.url)
                request.setValue("ClassicMac/5.4.1", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await activeSession.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw PippinError.downloadFailed("Archive.org returned an unexpected status.")
                }
                let parsed = try parseArchiveFiles(data, collection: feed.collection, sourceLabel: feed.sourceLabel)
                lists.append(parsed)
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        let merged = mergeAndSort(lists)
        if merged.isEmpty, let firstError {
            throw PippinError.downloadFailed("Could not load Pippin games from archive.org: \(firstError.localizedDescription)")
        }
        return merged
    }
}

/// Resumable HTTPS downloader + SHA-1 verifier + streaming `.zip` -> `.iso` extractor
/// for Archive.org Pippin games and local raw `.bin`/`.cue` images.
enum PippinGameDownloader {
    enum Phase: Equatable, Sendable {
        case connecting
        case downloading(received: Int64, total: Int64, bytesPerSecond: Double?, etaSeconds: Double?)
        case verifying(done: Int64, total: Int64)
        case extracting(done: Int64, total: Int64)
    }

    static var defaultCacheDir: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? AppPaths.supportDir
        let dir = base.appendingPathComponent("ClassicMac/PippinDownloads", isDirectory: true)
        AppPaths.ensureDirectory(dir)
        return dir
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

    private final class CBridgeContext {
        let cancelFlag = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        let onProgress: (Int64, Int64) -> Void

        init(onProgress: @escaping (Int64, Int64) -> Void) {
            cancelFlag.initialize(to: 0)
            self.onProgress = onProgress
        }

        deinit {
            cancelFlag.deallocate()
        }

        func requestCancel() {
            cancelFlag.pointee = 1
        }
    }

    @discardableResult
    static func downloadAndExtract(
        _ entry: PippinGameEntry,
        to destinationURL: URL? = nil,
        cacheDir: URL? = nil,
        session: URLSession? = nil,
        onPhase: @escaping @Sendable (Phase) -> Void = { _ in }
    ) async throws -> URL {
        let destISO = destinationURL ?? entry.localISOURL
        if entry.isValidISO(at: destISO) {
            return destISO
        }

        guard entry.downloadURL.scheme?.lowercased() == "https", entry.downloadURL.host != nil else {
            throw PippinError.downloadFailed("Pippin disc downloads require an HTTPS URL.")
        }

        let fm = FileManager.default
        let cache = cacheDir ?? defaultCacheDir
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try fm.createDirectory(at: destISO.deletingLastPathComponent(), withIntermediateDirectories: true)

        let cacheKey = (entry.sha1 ?? entry.safeBaseFileName)
            .replacingOccurrences(of: "/", with: "_")
        let zipPartURL = cache.appendingPathComponent("\(cacheKey).zip.part")

        var existingSize: Int64 = 0
        if fm.fileExists(atPath: zipPartURL.path),
           let attrs = try? fm.attributesOfItem(atPath: zipPartURL.path),
           let fileLen = attrs[.size] as? Int64 {
            if fileLen > entry.archiveBytes {
                try? fm.removeItem(at: zipPartURL)
            } else {
                existingSize = fileLen
            }
        }

        if existingSize < entry.archiveBytes {
            try await downloadZipPart(
                from: entry.downloadURL,
                to: zipPartURL,
                existingOffset: existingSize,
                expectedTotal: entry.archiveBytes,
                session: session,
                onPhase: onPhase
            )
        }

        if let expectedSHA1 = entry.sha1?.lowercased(), expectedSHA1.count == 40 {
            try await verifySHA1(of: zipPartURL, expected: expectedSHA1, total: entry.archiveBytes, onPhase: onPhase)
        }

        try await extractZipToISO(zipURL: zipPartURL, destISO: destISO, onPhase: onPhase)
        try? fm.removeItem(at: zipPartURL)
        return destISO
    }

    private static func downloadZipPart(
        from url: URL,
        to zipPartURL: URL,
        existingOffset: Int64,
        expectedTotal: Int64,
        session: URLSession?,
        onPhase: @escaping @Sendable (Phase) -> Void
    ) async throws {
        let ownedSession: URLSession?
        let activeSession: URLSession
        if let session {
            ownedSession = nil
            activeSession = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 3600
            let created = URLSession(configuration: cfg)
            ownedSession = created
            activeSession = created
        }
        defer { ownedSession?.invalidateAndCancel() }

        onPhase(.connecting)
        let delegate = HTTPSRedirectDelegate()
        var request = URLRequest(url: url)
        request.setValue("ClassicMac/5.4.1", forHTTPHeaderField: "User-Agent")
        if existingOffset > 0 {
            request.setValue("bytes=\(existingOffset)-", forHTTPHeaderField: "Range")
        }

        let (bytes, response) = try await activeSession.bytes(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else {
            throw PippinError.downloadFailed("Unexpected server response while downloading Pippin disc.")
        }

        let fm = FileManager.default
        var written: Int64 = existingOffset
        if existingOffset > 0 && http.statusCode == 206 {
            // Resuming in-place.
        } else if (200..<300).contains(http.statusCode) {
            written = 0
            try? fm.removeItem(at: zipPartURL)
        } else {
            throw PippinError.downloadFailed("Archive.org returned HTTP \(http.statusCode).")
        }

        if !fm.fileExists(atPath: zipPartURL.path) {
            _ = fm.createFile(atPath: zipPartURL.path, contents: nil)
        }
        let handle = try FileHandle(forUpdating: zipPartURL)
        var handleClosed = false
        defer { if !handleClosed { try? handle.close() } }
        try handle.seek(toOffset: UInt64(written))

        let total = expectedTotal > 0 ? expectedTotal : max(0, http.expectedContentLength + written)
        var meter = TransferMeter()
        meter.reset(totalBytes: total)
        meter.record(done: written, total: total)

        var buffer = [UInt8]()
        buffer.reserveCapacity(65_536)
        var lastReportAt = Date(timeIntervalSince1970: 0)

        for try await byte in bytes {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 65_536 {
                let chunk = Data(buffer)
                buffer.removeAll(keepingCapacity: true)
                try handle.write(contentsOf: chunk)
                written += Int64(chunk.count)
                if total > 0 && written > total {
                    throw PippinError.downloadFailed("Downloaded archive exceeded its expected size.")
                }
                let now = Date()
                if now.timeIntervalSince(lastReportAt) >= 0.1 {
                    lastReportAt = now
                    meter.record(done: written, total: total, at: now)
                    onPhase(.downloading(
                        received: written,
                        total: total,
                        bytesPerSecond: meter.bytesPerSecond,
                        etaSeconds: meter.etaSeconds
                    ))
                }
            }
        }

        if !buffer.isEmpty {
            let chunk = Data(buffer)
            try handle.write(contentsOf: chunk)
            written += Int64(chunk.count)
        }
        try handle.close()
        handleClosed = true

        if total > 0 && written != total {
            throw PippinError.downloadFailed("Download ended early (\(written) of \(total) bytes).")
        }
        meter.record(done: written, total: total)
        onPhase(.downloading(
            received: written,
            total: total,
            bytesPerSecond: meter.bytesPerSecond,
            etaSeconds: meter.etaSeconds
        ))
    }

    private static func verifySHA1(
        of url: URL,
        expected: String,
        total: Int64,
        onPhase: @escaping @Sendable (Phase) -> Void
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = Insecure.SHA1()
            var done: Int64 = 0
            onPhase(.verifying(done: 0, total: total))
            while true {
                try Task.checkCancellation()
                let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
                done += Int64(chunk.count)
                onPhase(.verifying(done: done, total: total))
            }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard digest == expected else {
                try? FileManager.default.removeItem(at: url)
                throw PippinError.downloadFailed("Downloaded Pippin archive failed SHA-1 verification and was removed. Please retry.")
            }
        }.value
    }

    static func extractZipToISO(
        zipURL: URL,
        destISO: URL,
        onPhase: @escaping @Sendable (Phase) -> Void = { _ in }
    ) async throws {
        try FileManager.default.createDirectory(at: destISO.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bridge = CBridgeContext { done, total in
            onPhase(.extracting(done: done, total: total))
        }
        try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                var errBuf = [CChar](repeating: 0, count: 512)
                let ptr = Unmanaged.passUnretained(bridge).toOpaque()
                let progressCB: CMProgressFn = { rawCtx, done, total in
                    guard let rawCtx else { return }
                    let ctx = Unmanaged<CBridgeContext>.fromOpaque(rawCtx).takeUnretainedValue()
                    ctx.onProgress(done, total)
                }
                let cancelCB: CMCancelFn = { rawCtx in
                    guard let rawCtx else { return false }
                    let ctx = Unmanaged<CBridgeContext>.fromOpaque(rawCtx).takeUnretainedValue()
                    return ctx.cancelFlag.pointee != 0
                }
                let ok = zipURL.path.withCString { zipCStr in
                    destISO.path.withCString { isoCStr in
                        cm_extract_pippin_zip_to_iso(zipCStr, isoCStr, progressCB, cancelCB, ptr, &errBuf, errBuf.count)
                    }
                }
                if !ok {
                    let message = String(decoding: errBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    throw PippinError.invalidDiscImage(message.isEmpty ? "Could not extract Pippin disc image." : message)
                }
            }.value
        } onCancel: {
            bridge.requestCancel()
        }
    }

    @discardableResult
    static func convertLocalDisc(
        from sourceURL: URL,
        to destISO: URL,
        onPhase: @escaping @Sendable (Phase) -> Void = { _ in }
    ) async throws -> URL {
        try FileManager.default.createDirectory(at: destISO.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let cueURL = PippinMachine.multiTrackCueURL(for: sourceURL) {
            try await Task.detached(priority: .userInitiated) {
                try PippinMachine.convertMultiTrackCueToISO(from: cueURL, to: destISO) { done, total in
                    onPhase(.extracting(done: done, total: total))
                }
            }.value
            return destISO
        }
        let bridge = CBridgeContext { done, total in
            onPhase(.extracting(done: done, total: total))
        }
        try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                var errBuf = [CChar](repeating: 0, count: 512)
                let ptr = Unmanaged.passUnretained(bridge).toOpaque()
                let progressCB: CMProgressFn = { rawCtx, done, total in
                    guard let rawCtx else { return }
                    let ctx = Unmanaged<CBridgeContext>.fromOpaque(rawCtx).takeUnretainedValue()
                    ctx.onProgress(done, total)
                }
                let cancelCB: CMCancelFn = { rawCtx in
                    guard let rawCtx else { return false }
                    let ctx = Unmanaged<CBridgeContext>.fromOpaque(rawCtx).takeUnretainedValue()
                    return ctx.cancelFlag.pointee != 0
                }
                let ok = sourceURL.path.withCString { srcCStr in
                    destISO.path.withCString { isoCStr in
                        cm_convert_raw_bin_to_iso(srcCStr, isoCStr, progressCB, cancelCB, ptr, &errBuf, errBuf.count)
                    }
                }
                if !ok {
                    let message = String(decoding: errBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    throw PippinError.invalidDiscImage(message.isEmpty ? "Could not convert Pippin disc image." : message)
                }
            }.value
        } onCancel: {
            bridge.requestCancel()
        }
        return destISO
    }
}

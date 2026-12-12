import Compression
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Network
import Security
import UniformTypeIdentifiers

/// Loopback-only HTTP/1.0–1.1 downgrade proxy for classic Mac browsers.
///
/// Supports both explicit HTTP proxy requests (`GET http://host/path`) and
/// transparent origin-form requests (`GET /path` + `Host: host`), validates
/// targets against SSRF before dialing the validated IP directly over
/// `NWConnection` + `NWProtocolTLS` (eliminating DNS rebinding and host proxy
/// bypasses) with automatic HTTP fallback, streams responses with strict byte
/// caps, rewrites responses for retro browsers, and transcodes WebP/AVIF to
/// JPEG/PNG with pre-decode dimension guards.
final class RetroWebProxy: @unchecked Sendable {
    static let guestAddress = "10.0.2.5"
    static let guestPort: UInt16 = 8080
    static let maxHeaderBytes = 65_536
    static let maxRequestBodyBytes = 16 * 1024 * 1024
    static let maxResponseBodyBytes = 32 * 1024 * 1024
    static let maxImageDimension = 8_192
    static let maxImagePixels = 33_554_432
    static let maxConcurrentConnections = 64

    struct ParsedHTTPRequest: Equatable, Sendable {
        let method: String
        let rawTarget: String
        let httpVersion: String
        let scheme: String
        let host: String
        let port: Int
        let pathAndQuery: String
        let headers: [(String, String)]
        let body: Data

        static func == (lhs: ParsedHTTPRequest, rhs: ParsedHTTPRequest) -> Bool {
            guard lhs.method == rhs.method,
                  lhs.rawTarget == rhs.rawTarget,
                  lhs.httpVersion == rhs.httpVersion,
                  lhs.scheme == rhs.scheme,
                  lhs.host == rhs.host,
                  lhs.port == rhs.port,
                  lhs.pathAndQuery == rhs.pathAndQuery,
                  lhs.body == rhs.body,
                  lhs.headers.count == rhs.headers.count else {
                return false
            }
            for (a, b) in zip(lhs.headers, rhs.headers) {
                if a.0 != b.0 || a.1 != b.1 { return false }
            }
            return true
        }
    }

    struct UpstreamResponse: Equatable, Sendable {
        let statusCode: Int
        let statusText: String
        let headers: [(String, String)]
        let body: Data

        static func == (lhs: UpstreamResponse, rhs: UpstreamResponse) -> Bool {
            guard lhs.statusCode == rhs.statusCode,
                  lhs.statusText == rhs.statusText,
                  lhs.body == rhs.body,
                  lhs.headers.count == rhs.headers.count else {
                return false
            }
            for (a, b) in zip(lhs.headers, rhs.headers) {
                if a.0 != b.0 || a.1 != b.1 { return false }
            }
            return true
        }
    }

    struct DowngradedResponse: Equatable, Sendable {
        let statusCode: Int
        let statusText: String
        let headers: [(String, String)]
        let body: Data

        static func == (lhs: DowngradedResponse, rhs: DowngradedResponse) -> Bool {
            guard lhs.statusCode == rhs.statusCode,
                  lhs.statusText == rhs.statusText,
                  lhs.body == rhs.body,
                  lhs.headers.count == rhs.headers.count else {
                return false
            }
            for (a, b) in zip(lhs.headers, rhs.headers) {
                if a.0 != b.0 || a.1 != b.1 { return false }
            }
            return true
        }
    }

    enum SSRFCheckResult: Equatable, Sendable {
        case allowed([String])
        case blocked(String)
        case resolutionFailed(String)
    }

    typealias DNSResolver = @Sendable (_ host: String) -> [String]?
    typealias UpstreamFetcher = @Sendable (
        _ url: URL,
        _ validatedIP: String,
        _ method: String,
        _ headers: [(String, String)],
        _ body: Data
    ) throws -> UpstreamResponse

    private let requestedPort: UInt16
    private let dnsResolver: DNSResolver
    private let upstreamFetcher: UpstreamFetcher?
    private let connectionSlots = DispatchSemaphore(value: maxConcurrentConnections)
    private let networkQueue = DispatchQueue(label: "com.classicmac.retrowebproxy.net", qos: .userInitiated, attributes: .concurrent)

    private let stateLock = NSLock()
    private var running = false
    private var listenFD: Int32 = -1
    private var activeClientFDs: Set<Int32> = []
    private var activeUpstreams: [ObjectIdentifier: NWConnection] = [:]
    private var acceptQueue: DispatchQueue?
    private(set) var boundPort: UInt16 = 0

    init(
        port: UInt16 = 0,
        dnsResolver: DNSResolver? = nil,
        upstreamFetcher: UpstreamFetcher? = nil
    ) {
        self.requestedPort = port
        self.dnsResolver = dnsResolver ?? { Self.systemDNSResolve($0) }
        self.upstreamFetcher = upstreamFetcher
    }

    deinit {
        stop()
    }

    func start() throws {
        stateLock.lock()
        if running {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        let (fd, port) = try bindLoopback(port: requestedPort)
        let queue = DispatchQueue(label: "com.classicmac.retrowebproxy.accept", qos: .userInitiated)

        stateLock.lock()
        running = true
        listenFD = fd
        boundPort = port
        acceptQueue = queue
        stateLock.unlock()

        queue.async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
    }

    func stop() {
        stateLock.lock()
        running = false
        let fd = listenFD
        let clients = Array(activeClientFDs)
        let upstreams = Array(activeUpstreams.values)
        listenFD = -1
        boundPort = 0
        activeClientFDs.removeAll()
        activeUpstreams.removeAll()
        acceptQueue = nil
        stateLock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        for cfd in clients {
            Darwin.shutdown(cfd, SHUT_RDWR)
        }
        for conn in upstreams {
            conn.cancel()
        }
    }

    private var isServerRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    private func registerUpstream(_ conn: NWConnection) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard running else { return false }
        activeUpstreams[ObjectIdentifier(conn)] = conn
        return true
    }

    private func unregisterUpstream(_ conn: NWConnection) {
        stateLock.lock()
        activeUpstreams.removeValue(forKey: ObjectIdentifier(conn))
        stateLock.unlock()
    }

    // MARK: - Socket Plumbing

    private func bindLoopback(port: UInt16) throws -> (Int32, UInt16) {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var closedOnExit = true
        defer { if closedOnExit { Darwin.close(fd) } }

        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EADDRINUSE)
        }
        guard Darwin.listen(fd, 64) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(fd, sa, &len)
            }
        }
        guard nameRes == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        closedOnExit = false
        return (fd, UInt16(bigEndian: bound.sin_port))
    }

    private func acceptLoop(listenFD: Int32) {
        let workerQueue = DispatchQueue.global(qos: .userInitiated)
        while isServerRunning {
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(listenFD, sa, &len)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            _ = fcntl(clientFD, F_SETFD, FD_CLOEXEC)
            var yes: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

            // Acquire connection slot non-blocking before dispatching so bursts
            // never starve GCD threads or exhaust file descriptors.
            if connectionSlots.wait(timeout: .now()) != .success {
                try? writeErrorResponse(
                    fd: clientFD,
                    status: 503,
                    reason: "Service Unavailable",
                    detail: "Too many concurrent proxy connections."
                )
                Darwin.close(clientFD)
                continue
            }

            stateLock.lock()
            let stillRunning = running
            if stillRunning {
                activeClientFDs.insert(clientFD)
            }
            stateLock.unlock()

            guard stillRunning else {
                connectionSlots.signal()
                Darwin.close(clientFD)
                break
            }

            workerQueue.async { [weak self] in
                guard let self else {
                    Darwin.close(clientFD)
                    return
                }
                defer {
                    self.connectionSlots.signal()
                    self.stateLock.lock()
                    self.activeClientFDs.remove(clientFD)
                    self.stateLock.unlock()
                    Darwin.close(clientFD)
                }
                self.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        let reader = SocketReader(fd: fd)
        do {
            guard let headerData = try reader.readUntil(
                delimiter: Data("\r\n\r\n".utf8),
                maxBytes: Self.maxHeaderBytes,
                timeoutSeconds: 15
            ) else {
                return
            }

            let rawHeaderText = String(data: headerData, encoding: .isoLatin1) ?? ""
            guard let parsedHead = Self.parseHTTPRequestHead(rawHeaderText) else {
                try writeErrorResponse(fd: fd, status: 400, reason: "Bad Request", detail: "Malformed HTTP request.")
                return
            }

            if parsedHead.method == "CONNECT" {
                try writeErrorResponse(
                    fd: fd,
                    status: 501,
                    reason: "Not Implemented",
                    detail: "HTTPS CONNECT tunneling is not proxied; browse over HTTP to use Retro Web Proxy."
                )
                return
            }

            let body = try readRequestBody(reader: reader, headers: parsedHead.headers)
            let req = ParsedHTTPRequest(
                method: parsedHead.method,
                rawTarget: parsedHead.rawTarget,
                httpVersion: parsedHead.httpVersion,
                scheme: parsedHead.scheme,
                host: parsedHead.host,
                port: parsedHead.port,
                pathAndQuery: parsedHead.pathAndQuery,
                headers: parsedHead.headers,
                body: body
            )

            let validatedIPs: [String]
            switch Self.validateTargetHost(req.host, dnsResolver: dnsResolver) {
            case .allowed(let ips):
                validatedIPs = ips
            case .blocked(let reason):
                try writeErrorResponse(fd: fd, status: 403, reason: "Forbidden", detail: reason)
                return
            case .resolutionFailed(let reason):
                try writeErrorResponse(fd: fd, status: 502, reason: "Bad Gateway", detail: reason)
                return
            }
            guard let targetIP = validatedIPs.first else {
                try writeErrorResponse(fd: fd, status: 502, reason: "Bad Gateway", detail: "No validated IP address available.")
                return
            }

            let upstream: UpstreamResponse
            do {
                upstream = try fetchWithHTTPSUpgrade(req, validatedIP: targetIP)
            } catch {
                try writeErrorResponse(
                    fd: fd,
                    status: 502,
                    reason: "Bad Gateway",
                    detail: "Could not reach \(req.host): \(error.localizedDescription)"
                )
                return
            }

            let downgraded: DowngradedResponse
            do {
                downgraded = try Self.downgradeResponse(
                    upstream,
                    requestHost: req.host,
                    requestPath: req.pathAndQuery,
                    isHeadRequest: req.method == "HEAD"
                )
            } catch {
                try writeErrorResponse(
                    fd: fd,
                    status: 502,
                    reason: "Bad Gateway",
                    detail: "Upstream response could not be decoded: \(error.localizedDescription)"
                )
                return
            }

            let wire = Self.serializeHTTPResponse(downgraded, includeBody: req.method != "HEAD")
            try Self.writeAll(fd: fd, data: wire)
        } catch {
            // Connection error or timeout; close socket cleanly.
        }
    }

    private func readRequestBody(reader: SocketReader, headers: [(String, String)]) throws -> Data {
        let lowerMap = Dictionary(
            headers.map { ($0.0.lowercased(), $0.1) },
            uniquingKeysWith: { _, latest in latest }
        )
        if let te = lowerMap["transfer-encoding"]?.lowercased(), te.contains("chunked") {
            return try readChunkedBody(reader: reader, maxBytes: Self.maxRequestBodyBytes)
        }
        if let clStr = lowerMap["content-length"], let cl = Int(clStr.trimmingCharacters(in: .whitespaces)) {
            guard cl >= 0, cl <= Self.maxRequestBodyBytes else {
                throw ProxyError.bodyTooLarge
            }
            return cl > 0 ? try reader.readExact(cl, timeoutSeconds: 30) : Data()
        }
        return Data()
    }

    private func readChunkedBody(reader: SocketReader, maxBytes: Int) throws -> Data {
        var out = Data()
        while true {
            guard let lineData = try reader.readUntil(
                delimiter: Data("\r\n".utf8),
                maxBytes: 4096,
                timeoutSeconds: 15
            ) else {
                return out
            }
            let sizeToken = (String(data: lineData, encoding: .isoLatin1) ?? "")
                .split(separator: ";", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let chunkLen = Int(sizeToken, radix: 16), chunkLen >= 0 else {
                throw ProxyError.invalidHTTP
            }
            if chunkLen == 0 {
                while let trailer = try reader.readUntil(
                    delimiter: Data("\r\n".utf8),
                    maxBytes: 4096,
                    timeoutSeconds: 5
                ), !trailer.isEmpty {
                    continue
                }
                return out
            }
            guard out.count + chunkLen <= maxBytes else {
                throw ProxyError.bodyTooLarge
            }
            let chunk = try reader.readExact(chunkLen, timeoutSeconds: 30)
            out.append(chunk)
            _ = try reader.readExact(2, timeoutSeconds: 10)
        }
    }

    private func writeErrorResponse(fd: Int32, status: Int, reason: String, detail: String) throws {
        let escaped = detail
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let html = "<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01//EN\"><html><head><title>\(status) \(reason)</title></head><body><h1>\(status) \(reason)</h1><p>\(escaped)</p><hr><small>ClassicMac Retro Web Proxy</small></body></html>"
        let body = Data(html.utf8)
        let resp = DowngradedResponse(
            statusCode: status,
            statusText: reason,
            headers: [
                ("Content-Type", "text/html; charset=utf-8"),
                ("Content-Length", String(body.count)),
                ("Connection", "close"),
            ],
            body: body
        )
        try Self.writeAll(fd: fd, data: Self.serializeHTTPResponse(resp, includeBody: true))
    }

    // MARK: - HTTP Request Parsing

    private static func containsCRLFOrNUL(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0 == "\r" || $0 == "\n" || $0 == "\0" }
    }

    private static func isValidHeaderName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            scalar.value > 0x20 && scalar.value < 0x7F && scalar != ":"
        }
    }

    static func parseHTTPRequestHead(_ rawHeaderText: String) -> ParsedHTTPRequest? {
        let lines = rawHeaderText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty,
              !containsCRLFOrNUL(requestLine) else {
            return nil
        }
        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let version = parts.count >= 3 ? String(parts[2]) : "HTTP/1.0"
        guard !method.isEmpty,
              method.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-") }),
              !containsCRLFOrNUL(target),
              !containsCRLFOrNUL(version) else {
            return nil
        }

        var headers: [(String, String)] = []
        var hostHeader: String?
        for line in lines.dropFirst() {
            if line.isEmpty { continue }
            if containsCRLFOrNUL(line) { return nil }
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard isValidHeaderName(name), !containsCRLFOrNUL(value) else { return nil }
            headers.append((name, value))
            if name.lowercased() == "host", hostHeader == nil {
                hostHeader = value
            }
        }

        if method == "CONNECT" {
            guard let (host, port) = splitHostAndPort(target, defaultPort: 443) else { return nil }
            return ParsedHTTPRequest(
                method: method,
                rawTarget: target,
                httpVersion: version,
                scheme: "https",
                host: host,
                port: port,
                pathAndQuery: "/",
                headers: headers,
                body: Data()
            )
        }

        let scheme: String
        let host: String
        let port: Int
        let pathAndQuery: String

        if target.lowercased().hasPrefix("http://") || target.lowercased().hasPrefix("https://") {
            guard let comps = URLComponents(string: target),
                  let parsedHost = comps.host, !parsedHost.isEmpty else {
                return nil
            }
            if let explicitPort = comps.port {
                guard (1...65535).contains(explicitPort) else { return nil }
                port = explicitPort
            } else {
                port = (comps.scheme ?? "http").lowercased() == "https" ? 443 : 80
            }
            scheme = (comps.scheme ?? "http").lowercased()
            host = parsedHost
            var pq = comps.percentEncodedPath
            if pq.isEmpty { pq = "/" }
            if let q = comps.percentEncodedQuery { pq += "?\(q)" }
            guard !containsCRLFOrNUL(pq) else { return nil }
            pathAndQuery = pq
        } else if target.hasPrefix("/") {
            guard let hostHeader, !hostHeader.isEmpty,
                  let (parsedHost, parsedPort) = splitHostAndPort(hostHeader, defaultPort: 80),
                  !parsedHost.isEmpty else {
                return nil
            }
            scheme = "http"
            host = parsedHost
            port = parsedPort
            pathAndQuery = target
        } else {
            return nil
        }

        return ParsedHTTPRequest(
            method: method,
            rawTarget: target,
            httpVersion: version,
            scheme: scheme,
            host: host,
            port: port,
            pathAndQuery: pathAndQuery,
            headers: headers,
            body: Data()
        )
    }

    private static func splitHostAndPort(_ authority: String, defaultPort: Int) -> (String, Int)? {
        let trimmed = authority.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !containsCRLFOrNUL(trimmed) else { return nil }
        if trimmed.hasPrefix("[") {
            guard let close = trimmed.firstIndex(of: "]") else { return nil }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            guard !host.isEmpty else { return nil }
            let rest = trimmed[trimmed.index(after: close)...]
            if rest.isEmpty {
                return (host, defaultPort)
            }
            guard rest.hasPrefix(":"),
                  let p = Int(rest.dropFirst()),
                  (1...65535).contains(p) else {
                return nil
            }
            return (host, p)
        }
        if let colon = trimmed.lastIndex(of: ":"), trimmed.firstIndex(of: ":") == colon {
            let host = String(trimmed[..<colon])
            let portStr = String(trimmed[trimmed.index(after: colon)...])
            guard !host.isEmpty, let p = Int(portStr), (1...65535).contains(p) else {
                return nil
            }
            return (host, p)
        }
        return (trimmed, defaultPort)
    }

    // MARK: - SSRF Protection

    static func validateTargetHost(
        _ rawHost: String,
        dnsResolver: DNSResolver = { RetroWebProxy.systemDNSResolve($0) }
    ) -> SSRFCheckResult {
        let host = rawHost
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty,
              !host.contains("@"),
              !host.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return .blocked("Invalid target host.")
        }

        // Scoped IPv6 zone IDs (e.g. `fe80::1%en0`, `::1%lo0`) or `%` in hostnames
        // are never valid public internet destinations.
        let unzonedHost = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        let hadZone = host.contains("%")

        if isBlockedHostname(unzonedHost) {
            return .blocked("Access to local or private host “\(host)” is blocked.")
        }

        if let literalCheck = checkIPLiteral(unzonedHost) {
            if hadZone || literalCheck.blocked {
                return .blocked("Access to private or loopback IP “\(host)” is blocked.")
            }
            return .allowed([literalCheck.canonicalIP])
        }

        if hadZone {
            return .blocked("Zone identifiers are not permitted in hostnames.")
        }

        guard let resolvedAddresses = dnsResolver(unzonedHost), !resolvedAddresses.isEmpty else {
            return .resolutionFailed("Could not resolve host “\(unzonedHost)”.")
        }
        var validated: [String] = []
        for ip in resolvedAddresses {
            if isBlockedIPAddress(ip) {
                return .blocked("Host “\(unzonedHost)” resolves to blocked address \(ip).")
            }
            let clean = ip.trimmingCharacters(in: CharacterSet(charactersIn: "[] \t\r\n"))
            if !validated.contains(clean) {
                validated.append(clean)
            }
        }
        return validated.isEmpty ? .resolutionFailed("No valid IP addresses for “\(unzonedHost)”.") : .allowed(validated)
    }

    static func isBlockedHostname(_ rawHost: String) -> Bool {
        var lower = rawHost.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        while lower.hasSuffix(".") {
            lower.removeLast()
        }
        if lower.isEmpty { return true }
        let exact: Set<String> = [
            "localhost",
            "localhost.localdomain",
            "ip6-localhost",
            "ip6-loopback",
            "metadata.google.internal",
            "metadata.goog",
            "instance-data",
        ]
        if exact.contains(lower) { return true }
        let blockedSuffixes = [".localhost", ".local", ".localdomain", ".internal", ".home.arpa"]
        return blockedSuffixes.contains { lower.hasSuffix($0) }
    }

    /// Returns `(blocked, canonicalIP)` if `host` parses as an IP literal, or `nil`
    /// if it is a DNS hostname.
    private static func checkIPLiteral(_ host: String) -> (blocked: Bool, canonicalIP: String)? {
        let unzoned = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        var ipv4 = in_addr()
        if inet_pton(AF_INET, unzoned, &ipv4) == 1 {
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let canonical = inet_ntop(AF_INET, &ipv4, &buf, socklen_t(buf.count)).map { String(cString: $0) } ?? unzoned
            return (isBlockedIPv4(UInt32(bigEndian: ipv4.s_addr)), canonical)
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, unzoned, &ipv6) == 1 {
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            let canonical = inet_ntop(AF_INET6, &ipv6, &buf, socklen_t(buf.count)).map { String(cString: $0) } ?? unzoned
            return (isBlockedIPv6(ipv6), canonical)
        }
        // Catch alternate IPv4 notations (decimal integer, octal, hex, 2/3-part)
        // accepted by inet_aton so SSRF filters cannot be bypassed via `2130706433` or `0x7f000001`.
        let isNumericOrHex = !unzoned.isEmpty && unzoned.allSatisfy { ch in
            ch.isHexDigit || ch == "." || ch == "x" || ch == "X"
        }
        if isNumericOrHex && inet_aton(unzoned, &ipv4) == 1 {
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let canonical = inet_ntop(AF_INET, &ipv4, &buf, socklen_t(buf.count)).map { String(cString: $0) } ?? unzoned
            return (isBlockedIPv4(UInt32(bigEndian: ipv4.s_addr)), canonical)
        }
        return nil
    }

    static func isBlockedIPAddress(_ ip: String) -> Bool {
        let cleaned = ip.trimmingCharacters(in: CharacterSet(charactersIn: "[] \t\r\n"))
        if cleaned.contains("%") { return true }
        if let result = checkIPLiteral(cleaned) {
            return result.blocked
        }
        return true
    }

    private static func isBlockedIPv4(_ addr: UInt32) -> Bool {
        let b0 = (addr >> 24) & 0xFF
        let b1 = (addr >> 16) & 0xFF
        let b2 = (addr >> 8) & 0xFF

        if b0 == 0 { return true }                              // 0.0.0.0/8
        if b0 == 10 { return true }                             // 10.0.0.0/8 (RFC1918)
        if b0 == 100 && (b1 & 0xC0) == 64 { return true }       // 100.64.0.0/10 (CGNAT)
        if b0 == 127 { return true }                            // 127.0.0.0/8 (loopback)
        if b0 == 169 && b1 == 254 { return true }               // 169.254.0.0/16 (link-local)
        if b0 == 172 && (b1 & 0xF0) == 16 { return true }       // 172.16.0.0/12 (RFC1918)
        if b0 == 192 && b1 == 0 && b2 == 0 { return true }      // 192.0.0.0/24
        if b0 == 192 && b1 == 0 && b2 == 2 { return true }      // 192.0.2.0/24
        if b0 == 192 && b1 == 168 { return true }               // 192.168.0.0/16 (RFC1918)
        if b0 == 198 && (b1 == 18 || b1 == 19) { return true }  // 198.18.0.0/15
        if b0 == 198 && b1 == 51 && b2 == 100 { return true }   // 198.51.100.0/24
        if b0 == 203 && b1 == 0 && b2 == 113 { return true }    // 203.0.113.0/24
        if b0 >= 224 { return true }                            // multicast + reserved + broadcast
        return false
    }

    private static func isBlockedIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return true }

        // Block entire ::/96 prefix (covers ::, ::1, and deprecated IPv4-compatible ::a.b.c.d)
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return true }

        // IPv4-mapped ::ffff:a.b.c.d
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isBlockedIPv4(v4)
        }
        // NAT64 well-known prefix 64:ff9b::/96
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B &&
            bytes[4..<12].allSatisfy({ $0 == 0 }) {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isBlockedIPv4(v4)
        }

        if (bytes[0] & 0xFE) == 0xFC { return true } // fc00::/7 (ULA)
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true } // fe80::/10 (link-local)
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0 { return true } // fec0::/10 (site-local)
        if bytes[0] == 0xFF { return true } // ff00::/8 (multicast)
        return false
    }

    static func systemDNSResolve(_ host: String) -> [String]? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let head = result else {
            return nil
        }
        defer { freeaddrinfo(head) }

        var ips: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = head
        while let current = cursor {
            if let sa = current.pointee.ai_addr {
                var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                if current.pointee.ai_family == AF_INET {
                    sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
                        var sinAddr = sin.pointee.sin_addr
                        if inet_ntop(AF_INET, &sinAddr, &buf, socklen_t(buf.count)) != nil {
                            ips.append(String(cString: buf))
                        }
                    }
                } else if current.pointee.ai_family == AF_INET6 {
                    sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { sin6 in
                        var sin6Addr = sin6.pointee.sin6_addr
                        if inet_ntop(AF_INET6, &sin6Addr, &buf, socklen_t(buf.count)) != nil {
                            ips.append(String(cString: buf))
                        }
                    }
                }
            }
            cursor = current.pointee.ai_next
        }
        return ips.isEmpty ? nil : ips
    }

    // MARK: - Direct-IP Upstream Fetching (NWConnection + NWProtocolTLS)

    private func fetchWithHTTPSUpgrade(_ req: ParsedHTTPRequest, validatedIP: String) throws -> UpstreamResponse {
        let forwardedHeaders = Self.filteredRequestHeaders(req.headers)
        let shouldTryHTTPSFirst = (req.port == 80 || req.port == 443)

        if shouldTryHTTPSFirst {
            let httpsPort = req.port == 80 ? 443 : req.port
            let httpsURL = try Self.makeUpstreamURL(
                scheme: "https",
                host: req.host,
                port: httpsPort,
                pathAndQuery: req.pathAndQuery
            )
            do {
                return try performUpstreamFetch(
                    url: httpsURL,
                    validatedIP: validatedIP,
                    useTLS: true,
                    sniHost: req.host,
                    port: httpsPort,
                    method: req.method,
                    pathAndQuery: req.pathAndQuery,
                    headers: forwardedHeaders,
                    body: req.body
                )
            } catch {
                guard req.port == 80 && Self.shouldFallbackToHTTP(for: error) else {
                    throw error
                }
            }
        }

        let httpURL = try Self.makeUpstreamURL(
            scheme: "http",
            host: req.host,
            port: req.port,
            pathAndQuery: req.pathAndQuery
        )
        return try performUpstreamFetch(
            url: httpURL,
            validatedIP: validatedIP,
            useTLS: false,
            sniHost: req.host,
            port: req.port,
            method: req.method,
            pathAndQuery: req.pathAndQuery,
            headers: forwardedHeaders,
            body: req.body
        )
    }

    private func performUpstreamFetch(
        url: URL,
        validatedIP: String,
        useTLS: Bool,
        sniHost: String,
        port: Int,
        method: String,
        pathAndQuery: String,
        headers: [(String, String)],
        body: Data
    ) throws -> UpstreamResponse {
        if let upstreamFetcher {
            return try upstreamFetcher(url, validatedIP, method, headers, body)
        }
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw ProxyError.invalidHTTP
        }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.connectionTimeout = 15
        let params: NWParameters
        if useTLS {
            let tlsOptions = NWProtocolTLS.Options()
            let secOpts = tlsOptions.securityProtocolOptions
            sec_protocol_options_set_min_tls_protocol_version(secOpts, .TLSv12)
            sniHost.withCString { sec_protocol_options_set_tls_server_name(secOpts, $0) }
            let expectedHost = sniHost
            sec_protocol_options_set_verify_block(secOpts, { _, trust, verifyComplete in
                let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
                let policy = SecPolicyCreateSSL(true, expectedHost as CFString)
                SecTrustSetPolicies(secTrust, policy)
                var cfError: CFError?
                let trusted = SecTrustEvaluateWithError(secTrust, &cfError)
                verifyComplete(trusted)
            }, networkQueue)
            params = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        } else {
            params = NWParameters(tls: nil, tcp: tcpOptions)
        }
        params.preferNoProxies = true

        let conn = NWConnection(host: NWEndpoint.Host(validatedIP), port: nwPort, using: params)
        guard registerUpstream(conn) else {
            conn.cancel()
            throw ProxyError.socketEOF
        }
        defer {
            conn.cancel()
            unregisterUpstream(conn)
        }

        // Wait for connection ready with bounded timeout.
        let connectResult = LockedBox<Result<Void, Error>?>(nil)
        let connectSem = DispatchSemaphore(value: 0)
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if connectResult.setIfNil(.success(())) { connectSem.signal() }
            case .failed(let err):
                if connectResult.setIfNil(.failure(ProxyError.tlsOrConnectFailure(err.localizedDescription))) {
                    connectSem.signal()
                }
            case .cancelled:
                if connectResult.setIfNil(.failure(ProxyError.socketEOF)) { connectSem.signal() }
            default:
                break
            }
        }
        conn.start(queue: networkQueue)

        if connectSem.wait(timeout: .now() + 15) == .timedOut {
            conn.cancel()
            throw ProxyError.tlsOrConnectFailure("Connection timed out.")
        }
        switch connectResult.get() {
        case .success:
            break
        case .failure(let err):
            throw err
        case nil:
            throw ProxyError.tlsOrConnectFailure("Connection failed.")
        }

        // Serialize and send HTTP/1.1 request over the validated connection.
        let reqWire = Self.buildUpstreamRequestWire(
            method: method,
            pathAndQuery: pathAndQuery,
            host: sniHost,
            port: port,
            useTLS: useTLS,
            headers: headers,
            body: body
        )
        let sendBox = LockedBox<Error?>(nil)
        let sendSem = DispatchSemaphore(value: 0)
        conn.send(content: reqWire, completion: .contentProcessed { err in
            sendBox.set(err)
            sendSem.signal()
        })
        if sendSem.wait(timeout: .now() + 15) == .timedOut {
            conn.cancel()
            throw ProxyError.socketTimeout
        }
        if let sendErr = sendBox.get() {
            throw ProxyError.tlsOrConnectFailure(sendErr.localizedDescription)
        }

        // Stream upstream response incrementally with strict header + body caps.
        return try readUpstreamHTTPResponse(conn: conn, isHeadRequest: method == "HEAD", timeout: 30)
    }

    private func readUpstreamHTTPResponse(
        conn: NWConnection,
        isHeadRequest: Bool,
        timeout: TimeInterval
    ) throws -> UpstreamResponse {
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = Data()
        let delimiter = Data("\r\n\r\n".utf8)

        func receiveChunk() throws -> (Data, Bool) {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                conn.cancel()
                throw ProxyError.socketTimeout
            }
            let box = LockedBox<(Data, Bool, Error?)>((Data(), false, nil))
            let sem = DispatchSemaphore(value: 0)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                box.set((data ?? Data(), isComplete, error))
                sem.signal()
            }
            if sem.wait(timeout: .now() + remaining) == .timedOut {
                conn.cancel()
                throw ProxyError.socketTimeout
            }
            let (chunk, isComplete, err) = box.get()
            if let err, chunk.isEmpty {
                throw err
            }
            return (chunk, isComplete)
        }

        var headerEndRange: Range<Data.Index>?
        while headerEndRange == nil {
            if let range = buffer.range(of: delimiter) {
                headerEndRange = range
                break
            }
            if buffer.count > Self.maxHeaderBytes {
                throw ProxyError.invalidUpstreamResponse
            }
            let (chunk, isComplete) = try receiveChunk()
            if !chunk.isEmpty {
                buffer.append(chunk)
            }
            if isComplete && buffer.range(of: delimiter) == nil {
                throw ProxyError.invalidUpstreamResponse
            }
        }

        guard let range = headerEndRange else {
            throw ProxyError.invalidUpstreamResponse
        }
        let headerData = Data(buffer[..<range.lowerBound])
        var remainder = Data(buffer[range.upperBound...])

        guard let headText = String(data: headerData, encoding: .isoLatin1),
              let parsed = Self.parseUpstreamResponseHead(headText) else {
            throw ProxyError.invalidUpstreamResponse
        }

        let noBodyStatus = isHeadRequest
            || (100...199).contains(parsed.statusCode)
            || parsed.statusCode == 204
            || parsed.statusCode == 304
        if noBodyStatus {
            return UpstreamResponse(
                statusCode: parsed.statusCode,
                statusText: parsed.statusText,
                headers: parsed.headers,
                body: Data()
            )
        }

        let lowerMap = Dictionary(
            parsed.headers.map { ($0.0.lowercased(), $0.1) },
            uniquingKeysWith: { _, latest in latest }
        )
        let isChunked = lowerMap["transfer-encoding"]?.lowercased().contains("chunked") == true
        let contentLength: Int? = lowerMap["content-length"].flatMap {
            Int($0.trimmingCharacters(in: .whitespaces))
        }

        let body: Data
        if isChunked {
            body = try readChunkedUpstreamBody(initial: remainder, receiveChunk: receiveChunk)
        } else if let cl = contentLength {
            guard cl >= 0, cl <= Self.maxResponseBodyBytes else {
                throw ProxyError.bodyTooLarge
            }
            while remainder.count < cl {
                let (chunk, isComplete) = try receiveChunk()
                if !chunk.isEmpty {
                    guard remainder.count + chunk.count <= Self.maxResponseBodyBytes else {
                        throw ProxyError.bodyTooLarge
                    }
                    remainder.append(chunk)
                }
                if isComplete { break }
            }
            body = Data(remainder.prefix(cl))
        } else {
            if remainder.count > Self.maxResponseBodyBytes {
                throw ProxyError.bodyTooLarge
            }
            while true {
                let (chunk, isComplete) = try receiveChunk()
                if !chunk.isEmpty {
                    guard remainder.count + chunk.count <= Self.maxResponseBodyBytes else {
                        throw ProxyError.bodyTooLarge
                    }
                    remainder.append(chunk)
                }
                if isComplete { break }
            }
            body = remainder
        }

        return UpstreamResponse(
            statusCode: parsed.statusCode,
            statusText: parsed.statusText,
            headers: parsed.headers,
            body: body
        )
    }

    private func readChunkedUpstreamBody(
        initial: Data,
        receiveChunk: () throws -> (Data, Bool)
    ) throws -> Data {
        var raw = initial
        var out = Data()
        let crlf = Data("\r\n".utf8)

        func ensureBytes(_ minCount: Int) throws {
            while raw.count < minCount {
                let (chunk, isComplete) = try receiveChunk()
                if !chunk.isEmpty {
                    raw.append(chunk)
                }
                if isComplete && raw.count < minCount {
                    throw ProxyError.invalidUpstreamResponse
                }
            }
        }

        func readLine() throws -> String {
            while true {
                if let r = raw.range(of: crlf) {
                    let line = Data(raw[..<r.lowerBound])
                    raw.removeSubrange(..<r.upperBound)
                    return String(data: line, encoding: .isoLatin1) ?? ""
                }
                if raw.count > 8192 { throw ProxyError.invalidUpstreamResponse }
                let (chunk, isComplete) = try receiveChunk()
                if !chunk.isEmpty { raw.append(chunk) }
                if isComplete && raw.range(of: crlf) == nil {
                    throw ProxyError.invalidUpstreamResponse
                }
            }
        }

        while true {
            let line = try readLine()
            let token = line.split(separator: ";", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let chunkLen = Int(token, radix: 16), chunkLen >= 0 else {
                throw ProxyError.invalidUpstreamResponse
            }
            if chunkLen == 0 {
                return out
            }
            guard chunkLen <= Self.maxResponseBodyBytes,
                  out.count + chunkLen <= Self.maxResponseBodyBytes else {
                throw ProxyError.bodyTooLarge
            }
            try ensureBytes(chunkLen + 2)
            out.append(raw.prefix(chunkLen))
            raw.removeFirst(chunkLen + 2)
        }
    }

    static func parseUpstreamResponseHead(_ rawHeaderText: String) -> (statusCode: Int, statusText: String, headers: [(String, String)])? {
        let lines = rawHeaderText.components(separatedBy: "\r\n")
        guard let statusLine = lines.first, statusLine.hasPrefix("HTTP/") else { return nil }
        let parts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2, let code = Int(parts[1]), (100...599).contains(code) else {
            return nil
        }
        let reason = parts.count >= 3 ? sanitizeHeaderText(String(parts[2])) : "OK"
        var headers: [(String, String)] = []
        for line in lines.dropFirst() {
            if line.isEmpty { continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = sanitizeHeaderText(String(line[..<colon]).trimmingCharacters(in: .whitespaces))
            let val = sanitizeHeaderText(String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
            guard isValidHeaderName(name) else { continue }
            headers.append((name, val))
        }
        return (code, reason.isEmpty ? "OK" : reason, headers)
    }

    static func buildUpstreamRequestWire(
        method: String,
        pathAndQuery: String,
        host: String,
        port: Int,
        useTLS: Bool,
        headers: [(String, String)],
        body: Data
    ) -> Data {
        let formattedHost = host.contains(":") ? "[\(host)]" : host
        let defaultPort = useTLS ? 443 : 80
        let hostHeader = port == defaultPort ? formattedHost : "\(formattedHost):\(port)"
        let safeMethod = sanitizeHeaderText(method)
        let safePath = sanitizeHeaderText(pathAndQuery.hasPrefix("/") ? pathAndQuery : "/\(pathAndQuery)")

        var lines: [String] = [
            "\(safeMethod) \(safePath) HTTP/1.1",
            "Host: \(sanitizeHeaderText(hostHeader))",
            "Accept-Encoding: gzip, deflate",
            "Connection: close",
        ]
        for (name, val) in headers {
            let safeName = sanitizeHeaderText(name)
            let safeVal = sanitizeHeaderText(val)
            guard isValidHeaderName(safeName) else { continue }
            lines.append("\(safeName): \(safeVal)")
        }
        if !body.isEmpty {
            lines.append("Content-Length: \(body.count)")
        }
        var out = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        if !body.isEmpty {
            out.append(body)
        }
        return out
    }

    static func shouldFallbackToHTTP(for error: Error) -> Bool {
        if let proxyErr = error as? ProxyError {
            switch proxyErr {
            case .tlsOrConnectFailure, .socketTimeout:
                return true
            default:
                return false
            }
        }
        if error is NWError {
            return true
        }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain
    }

    private static func makeUpstreamURL(
        scheme: String,
        host: String,
        port: Int,
        pathAndQuery: String
    ) throws -> URL {
        let formattedHost = host.contains(":") ? "[\(host)]" : host
        let defaultPort = scheme == "https" ? 443 : 80
        let portPart = port == defaultPort ? "" : ":\(port)"
        let normalizedPath = pathAndQuery.hasPrefix("/") ? pathAndQuery : "/\(pathAndQuery)"
        guard let url = URL(string: "\(scheme)://\(formattedHost)\(portPart)\(normalizedPath)") else {
            throw ProxyError.invalidHTTP
        }
        return url
    }

    private static func filteredRequestHeaders(_ headers: [(String, String)]) -> [(String, String)] {
        let drop: Set<String> = [
            "host",
            "connection",
            "keep-alive",
            "proxy-connection",
            "proxy-authenticate",
            "proxy-authorization",
            "te",
            "trailer",
            "transfer-encoding",
            "upgrade",
            "content-length",
            "accept-encoding",
        ]
        return headers.filter { !drop.contains($0.0.lowercased()) }
    }

    // MARK: - Response Downgrade Pipeline (Pure & Unit-Testable)

    static func downgradeResponse(
        _ upstream: UpstreamResponse,
        requestHost: String = "",
        requestPath: String = "/",
        isHeadRequest: Bool = false
    ) throws -> DowngradedResponse {
        let normalizedStatus = upstream.statusCode == 308 ? 301 : upstream.statusCode
        let rawStatusText = upstream.statusCode == 308
            ? "Moved Permanently"
            : (upstream.statusText.isEmpty ? "OK" : upstream.statusText)
        let statusText = sanitizeHeaderText(rawStatusText)

        var contentType = ""
        var contentEncoding = ""
        for (k, v) in upstream.headers {
            let lk = k.lowercased()
            if lk == "content-type" { contentType = v }
            if lk == "content-encoding" { contentEncoding = v }
        }

        var body = isHeadRequest ? Data() : try decompressBodyIfNeeded(upstream.body, encoding: contentEncoding)
        var rewrittenContentType: String?

        if !isHeadRequest && !body.isEmpty {
            let lowerCT = contentType.lowercased()
            if lowerCT.contains("image/webp") || lowerCT.contains("image/avif")
                || isWebPOrAVIFMagic(body) {
                if let transcoded = transcodeModernImage(body) {
                    body = transcoded.data
                    rewrittenContentType = transcoded.mimeType
                }
            } else if isHTMLContentType(lowerCT) {
                body = rewriteHTMLData(body)
            } else if isRewritableTextContentType(lowerCT, host: requestHost, path: requestPath) {
                body = downgradeHTTPSLinksInData(body)
            }
        }

        let strippedHeaders: Set<String> = [
            "strict-transport-security",
            "content-security-policy",
            "content-security-policy-report-only",
            "upgrade-insecure-requests",
            "transfer-encoding",
            "content-encoding",
            "content-length",
            "connection",
            "keep-alive",
            "proxy-connection",
            "alt-svc",
            "public-key-pins",
            "public-key-pins-report-only",
            "cross-origin-opener-policy",
            "cross-origin-embedder-policy",
            "cross-origin-resource-policy",
            "permissions-policy",
        ]

        var outHeaders: [(String, String)] = []
        var emittedContentType = false
        for (name, value) in upstream.headers {
            let cleanName = sanitizeHeaderText(name)
            guard isValidHeaderName(cleanName) else { continue }
            let cleanVal = sanitizeHeaderText(value)
            let lower = cleanName.lowercased()
            if strippedHeaders.contains(lower) {
                continue
            }
            if lower == "location" {
                outHeaders.append(("Location", downgradeHTTPSString(cleanVal)))
            } else if lower == "set-cookie" {
                outHeaders.append(("Set-Cookie", sanitizeSetCookieHeader(cleanVal)))
            } else if lower == "content-type", let rewrittenContentType {
                outHeaders.append(("Content-Type", rewrittenContentType))
                emittedContentType = true
            } else {
                outHeaders.append((cleanName, cleanVal))
            }
        }
        if let rewrittenContentType, !emittedContentType {
            outHeaders.append(("Content-Type", rewrittenContentType))
        }
        outHeaders.append(("Content-Length", String(body.count)))
        outHeaders.append(("Connection", "close"))

        return DowngradedResponse(
            statusCode: normalizedStatus,
            statusText: statusText.isEmpty ? "OK" : statusText,
            headers: outHeaders,
            body: body
        )
    }

    static func sanitizeHeaderText(_ text: String) -> String {
        text.replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\0", with: "")
    }

    static func serializeHTTPResponse(_ response: DowngradedResponse, includeBody: Bool) -> Data {
        let safeStatus = sanitizeHeaderText(response.statusText)
        var head = "HTTP/1.1 \(response.statusCode) \(safeStatus.isEmpty ? "OK" : safeStatus)\r\n"
        for (name, value) in response.headers {
            let safeName = sanitizeHeaderText(name)
            guard isValidHeaderName(safeName) else { continue }
            let safeValue = sanitizeHeaderText(value)
            head += "\(safeName): \(safeValue)\r\n"
        }
        head += "\r\n"
        var wire = Data(head.utf8)
        if includeBody && !response.body.isEmpty {
            wire.append(response.body)
        }
        return wire
    }

    // MARK: - Header & Link Rewriting

    static func sanitizeSetCookieHeader(_ header: String) -> String {
        let parts = header.split(separator: ";", omittingEmptySubsequences: false)
        var kept: [String] = []
        for (index, rawPart) in parts.enumerated() {
            let trimmed = rawPart.trimmingCharacters(in: .whitespaces)
            if index == 0 {
                kept.append(trimmed)
                continue
            }
            let lower = trimmed.lowercased()
            if lower == "secure" || lower == "partitioned" || lower.hasPrefix("samesite=") || lower == "samesite" {
                continue
            }
            if !trimmed.isEmpty {
                kept.append(trimmed)
            }
        }
        return kept.joined(separator: "; ")
    }

    static func downgradeHTTPSString(_ input: String) -> String {
        var text = replaceCaseInsensitive(input, target: "https://", replacement: "http://")
        text = replaceCaseInsensitive(text, target: #"https:\/\/"#, replacement: #"http:\/\/"#)
        return text
    }

    private static func downgradeHTTPSLinksInData(_ data: Data) -> Data {
        if let utf8 = String(data: data, encoding: .utf8) {
            return Data(downgradeHTTPSString(utf8).utf8)
        }
        if let latin1 = String(data: data, encoding: .isoLatin1),
           let out = downgradeHTTPSString(latin1).data(using: .isoLatin1) {
            return out
        }
        return data
    }

    // MARK: - HTML Compatibility Rewrites

    static func rewriteHTML(_ html: String) -> String {
        var result = unwrapNonRedirectNoscript(html)
        result = promoteLazyImages(result)
        result = stripBlockingMetaAndSubresourceAttributes(result)
        result = downgradeHTTPSString(result)
        return result
    }

    private static func rewriteHTMLData(_ data: Data) -> Data {
        if let utf8 = String(data: data, encoding: .utf8) {
            return Data(rewriteHTML(utf8).utf8)
        }
        if let latin1 = String(data: data, encoding: .isoLatin1),
           let out = rewriteHTML(latin1).data(using: .isoLatin1) {
            return out
        }
        return data
    }

    static func unwrapNonRedirectNoscript(_ html: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"<noscript\b[^>]*>([\s\S]*?)</noscript>"#,
            options: [.caseInsensitive]
        ) else {
            return html
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }

        var output = ""
        var cursor = 0
        for match in matches {
            output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let fullMatch = ns.substring(with: match.range)
            let inner = ns.substring(with: match.range(at: 1))
            let lowerInner = inner.lowercased()
            let isMetaRefresh = lowerInner.contains("http-equiv") && lowerInner.contains("refresh")
            output += isMetaRefresh ? fullMatch : inner
            cursor = match.range.location + match.range.length
        }
        output += ns.substring(from: cursor)
        return output
    }

    static func promoteLazyImages(_ html: String) -> String {
        guard let imgRegex = try? NSRegularExpression(
            pattern: #"<img\b[^>]*>"#,
            options: [.caseInsensitive]
        ) else {
            return html
        }
        let ns = html as NSString
        let matches = imgRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }

        var output = ""
        var cursor = 0
        for match in matches {
            output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let tag = ns.substring(with: match.range)
            output += promoteLazyImageTag(tag)
            cursor = match.range.location + match.range.length
        }
        output += ns.substring(from: cursor)
        return output
    }

    private static func promoteLazyImageTag(_ tag: String) -> String {
        guard let lazyValue = extractAttribute(named: "data-src", in: tag)
            ?? extractAttribute(named: "data-lazy-src", in: tag)
            ?? extractAttribute(named: "data-original", in: tag),
              !lazyValue.isEmpty else {
            return tag
        }

        let currentSrc = extractAttribute(named: "src", in: tag)
        let shouldReplace: Bool
        if let currentSrc {
            let trimmed = currentSrc.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            shouldReplace = trimmed.isEmpty
                || trimmed.hasPrefix("data:")
                || trimmed.contains("blank.gif")
                || trimmed.contains("spacer.gif")
                || trimmed.contains("1x1")
        } else {
            shouldReplace = true
        }
        guard shouldReplace else { return tag }

        let escaped = lazyValue.replacingOccurrences(of: "\"", with: "&quot;")
        if let srcRegex = try? NSRegularExpression(
            pattern: #"(?<=\s)src\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)"#,
            options: [.caseInsensitive]
        ) {
            let range = NSRange(location: 0, length: (tag as NSString).length)
            if srcRegex.firstMatch(in: tag, range: range) != nil {
                return srcRegex.stringByReplacingMatches(
                    in: tag,
                    range: range,
                    withTemplate: "src=\"\(NSRegularExpression.escapedTemplate(for: escaped))\""
                )
            }
        }
        if tag.hasSuffix("/>") {
            return String(tag.dropLast(2)) + " src=\"\(escaped)\" />"
        }
        return String(tag.dropLast(1)) + " src=\"\(escaped)\">"
    }

    private static func extractAttribute(named name: String, in tag: String) -> String? {
        let escapedName = NSRegularExpression.escapedPattern(for: name)
        guard let regex = try? NSRegularExpression(
            pattern: #"(?<=\s)"# + escapedName + #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#,
            options: [.caseInsensitive]
        ) else {
            return nil
        }
        let ns = tag as NSString
        guard let match = regex.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        for group in 1...3 {
            let r = match.range(at: group)
            if r.location != NSNotFound {
                return ns.substring(with: r)
            }
        }
        return nil
    }

    private static func stripBlockingMetaAndSubresourceAttributes(_ html: String) -> String {
        var result = html
        if let cspMeta = try? NSRegularExpression(
            pattern: #"<meta\b[^>]*http-equiv\s*=\s*["']?content-security-policy["']?[^>]*>"#,
            options: [.caseInsensitive]
        ) {
            let range = NSRange(location: 0, length: (result as NSString).length)
            result = cspMeta.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        if let sri = try? NSRegularExpression(
            pattern: #"\s+(?:integrity|crossorigin)\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)"#,
            options: [.caseInsensitive]
        ) {
            let range = NSRange(location: 0, length: (result as NSString).length)
            result = sri.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        return result
    }

    private static func isHTMLContentType(_ lowerCT: String) -> Bool {
        lowerCT.contains("text/html") || lowerCT.contains("application/xhtml+xml")
    }

    private static func isRewritableTextContentType(_ lowerCT: String, host: String, path: String) -> Bool {
        let lowerHost = host.lowercased()
        let lowerPath = path.lowercased()
        if lowerHost.contains("swscan.apple.com")
            || lowerHost.contains("swcdn.apple.com")
            || lowerPath.hasSuffix(".sucatalog")
            || lowerPath.hasSuffix(".plist")
            || lowerPath.hasSuffix(".dist") {
            return true
        }
        let tokens = [
            "text/css",
            "text/javascript",
            "application/javascript",
            "application/x-javascript",
            "application/json",
            "application/xml",
            "text/xml",
            "application/x-apple-plist",
            "application/rss+xml",
            "application/atom+xml",
        ]
        return tokens.contains { lowerCT.contains($0) }
    }

    private static func replaceCaseInsensitive(_ text: String, target: String, replacement: String) -> String {
        text.replacingOccurrences(of: target, with: replacement, options: [.caseInsensitive])
    }

    // MARK: - Image Transcoding (WebP / AVIF -> JPEG / PNG via ImageIO)

    private static func isWebPOrAVIFMagic(_ data: Data) -> Bool {
        if data.count >= 12 {
            let b = [UInt8](data.prefix(12))
            if b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 &&
                b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50 {
                return true
            }
            if b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70 &&
                b[8] == 0x61 && b[9] == 0x76 && b[10] == 0x69 {
                return true
            }
        }
        return false
    }

    static func transcodeModernImage(_ data: Data) -> (data: Data, mimeType: String)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        // Inspect image dimensions before decoding to defend against decompression bombs.
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue {
            guard w > 0, h > 0,
                  w <= maxImageDimension,
                  h <= maxImageDimension,
                  Int64(w) * Int64(h) <= Int64(maxImagePixels) else {
                return nil
            }
        }
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
              cgImage.width <= maxImageDimension,
              cgImage.height <= maxImageDimension,
              Int64(cgImage.width) * Int64(cgImage.height) <= Int64(maxImagePixels) else {
            return nil
        }

        let hasAlpha = imageHasAlphaChannel(cgImage)
        let targetType: CFString = hasAlpha
            ? (UTType.png.identifier as CFString)
            : (UTType.jpeg.identifier as CFString)
        let mimeType = hasAlpha ? "image/png" : "image/jpeg"

        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, targetType, 1, nil) else {
            return nil
        }
        let properties: CFDictionary? = hasAlpha
            ? nil
            : ([kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        CGImageDestinationAddImage(dest, cgImage, properties)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return (out as Data, mimeType)
    }

    private static func imageHasAlphaChannel(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            return true
        @unknown default:
            return false
        }
    }

    // MARK: - Body Decompression (gzip / deflate / br)

    static func decompressBodyIfNeeded(_ data: Data, encoding: String) throws -> Data {
        let lower = encoding.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty, lower != "identity", !data.isEmpty else { return data }
        if lower.contains("gzip") {
            guard let decoded = gunzipData(data) else {
                throw ProxyError.decompressionFailed("gzip")
            }
            return decoded
        }
        if lower.contains("deflate") {
            if let raw = decompressRaw(data, algorithm: COMPRESSION_ZLIB) {
                return raw
            }
            if data.count > 2, let stripped = decompressRaw(Data(data.dropFirst(2)), algorithm: COMPRESSION_ZLIB) {
                return stripped
            }
            throw ProxyError.decompressionFailed("deflate")
        }
        if lower.contains("br") {
            guard let decoded = decompressRaw(data, algorithm: COMPRESSION_BROTLI) else {
                throw ProxyError.decompressionFailed("br")
            }
            return decoded
        }
        return data
    }

    private static func gunzipData(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 0x08 else {
            return nil
        }
        let flags = bytes[3]
        var idx = 10
        if (flags & 0x04) != 0 {
            guard idx + 2 <= bytes.count else { return nil }
            let xlen = Int(bytes[idx]) | (Int(bytes[idx + 1]) << 8)
            idx += 2 + xlen
        }
        if (flags & 0x08) != 0 {
            while idx < bytes.count && bytes[idx] != 0 { idx += 1 }
            idx += 1
        }
        if (flags & 0x10) != 0 {
            while idx < bytes.count && bytes[idx] != 0 { idx += 1 }
            idx += 1
        }
        if (flags & 0x02) != 0 {
            idx += 2
        }
        guard idx < bytes.count - 8 else { return nil }
        let deflatePayload = Data(bytes[idx..<(bytes.count - 8)])
        return decompressRaw(deflatePayload, algorithm: COMPRESSION_ZLIB)
    }

    private static func decompressRaw(_ input: Data, algorithm: compression_algorithm) -> Data? {
        let dummyDst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        let dummySrc = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer {
            dummyDst.deallocate()
            dummySrc.deallocate()
        }
        var stream = compression_stream(
            dst_ptr: dummyDst,
            dst_size: 0,
            src_ptr: dummySrc,
            src_size: 0,
            state: nil
        )
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, algorithm) == COMPRESSION_STATUS_OK else {
            return nil
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 64 * 1024
        var out = Data()
        var outBuf = [UInt8](repeating: 0, count: chunkSize)

        let success: Bool = input.withUnsafeBytes { rawInput in
            guard let srcBase = rawInput.bindMemory(to: UInt8.self).baseAddress else { return false }
            stream.src_ptr = srcBase
            stream.src_size = input.count
            while true {
                let status: compression_status = outBuf.withUnsafeMutableBytes { rawOut in
                    guard let dstBase = rawOut.bindMemory(to: UInt8.self).baseAddress else {
                        return COMPRESSION_STATUS_ERROR
                    }
                    stream.dst_ptr = dstBase
                    stream.dst_size = chunkSize
                    return compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    if out.count + produced > maxResponseBodyBytes { return false }
                    out.append(contentsOf: outBuf[0..<produced])
                }
                if status == COMPRESSION_STATUS_END {
                    return true
                }
                if status != COMPRESSION_STATUS_OK {
                    return false
                }
            }
        }
        return success ? out : nil
    }

    // MARK: - Internal Helpers

    private final class LockedBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T

        init(_ initial: T) {
            self.value = initial
        }

        func get() -> T {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func set(_ newValue: T) {
            lock.lock()
            value = newValue
            lock.unlock()
        }

        func setIfNil<U>(_ newValue: U) -> Bool where T == U? {
            lock.lock()
            defer { lock.unlock() }
            guard value == nil else { return false }
            value = newValue
            return true
        }
    }

    enum ProxyError: LocalizedError {
        case invalidHTTP
        case bodyTooLarge
        case invalidUpstreamResponse
        case decompressionFailed(String)
        case tlsOrConnectFailure(String)
        case socketEOF
        case socketTimeout

        var errorDescription: String? {
            switch self {
            case .invalidHTTP: return "Malformed HTTP message."
            case .bodyTooLarge: return "Message body exceeded size limit."
            case .invalidUpstreamResponse: return "Upstream server returned an invalid HTTP response."
            case .decompressionFailed(let enc): return "Could not decompress \(enc) upstream payload."
            case .tlsOrConnectFailure(let msg): return msg
            case .socketEOF: return "Connection closed."
            case .socketTimeout: return "Connection timed out."
            }
        }
    }

    private static func writeAll(fd: Int32, data: Data) throws {
        guard !data.isEmpty else { return }
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
                if n > 0 {
                    sent += n
                    continue
                }
                if n < 0 && errno == EINTR { continue }
                if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    if Darwin.poll(&pfd, 1, 10_000) > 0 { continue }
                }
                throw ProxyError.socketEOF
            }
        }
    }

    private final class SocketReader {
        private let fd: Int32
        private var buffer = Data()

        init(fd: Int32) {
            self.fd = fd
        }

        func readUntil(delimiter: Data, maxBytes: Int, timeoutSeconds: TimeInterval) throws -> Data? {
            while true {
                if let range = buffer.range(of: delimiter) {
                    let result = Data(buffer[..<range.lowerBound])
                    buffer.removeSubrange(..<range.upperBound)
                    return result
                }
                if buffer.count >= maxBytes {
                    throw ProxyError.invalidHTTP
                }
                let got = try fillBuffer(timeoutSeconds: timeoutSeconds)
                if got == 0 {
                    if buffer.isEmpty { return nil }
                    throw ProxyError.socketEOF
                }
            }
        }

        func readExact(_ count: Int, timeoutSeconds: TimeInterval) throws -> Data {
            while buffer.count < count {
                let got = try fillBuffer(timeoutSeconds: timeoutSeconds)
                if got == 0 { throw ProxyError.socketEOF }
            }
            let out = Data(buffer.prefix(count))
            buffer.removeFirst(count)
            return out
        }

        private func fillBuffer(timeoutSeconds: TimeInterval) throws -> Int {
            let timeoutMs = Int32(max(1, Int(timeoutSeconds * 1000)))
            while true {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let pr = Darwin.poll(&pfd, 1, timeoutMs)
                if pr < 0 {
                    if errno == EINTR { continue }
                    throw ProxyError.socketEOF
                }
                if pr == 0 { throw ProxyError.socketTimeout }
                var tmp = [UInt8](repeating: 0, count: 16_384)
                let n = tmp.withUnsafeMutableBytes { ptr in
                    Darwin.recv(fd, ptr.baseAddress, ptr.count, 0)
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    throw ProxyError.socketEOF
                }
                if n == 0 { return 0 }
                buffer.append(contentsOf: tmp[..<n])
                return n
            }
        }
    }
}

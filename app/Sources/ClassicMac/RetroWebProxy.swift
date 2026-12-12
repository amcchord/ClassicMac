import Compression
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Loopback-only HTTP/1.0–1.1 downgrade proxy for classic Mac browsers.
///
/// Supports both explicit HTTP proxy requests (`GET http://host/path`) and
/// transparent origin-form requests (`GET /path` + `Host: host`), upgrades
/// outbound connections to modern TLS 1.2/1.3 with automatic HTTP fallback,
/// rewrites responses for retro browsers, transcodes WebP/AVIF to JPEG/PNG,
/// and enforces strict SSRF protection against private and loopback targets.
final class RetroWebProxy: @unchecked Sendable {
    static let guestAddress = "10.0.2.5"
    static let guestPort: UInt16 = 8080
    static let maxHeaderBytes = 65_536
    static let maxRequestBodyBytes = 16 * 1024 * 1024
    static let maxResponseBodyBytes = 32 * 1024 * 1024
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
        case allowed
        case blocked(String)
        case resolutionFailed(String)
    }

    typealias DNSResolver = @Sendable (_ host: String) -> [String]?
    typealias UpstreamFetcher = @Sendable (
        _ url: URL,
        _ method: String,
        _ headers: [(String, String)],
        _ body: Data
    ) throws -> UpstreamResponse

    private let requestedPort: UInt16
    private let dnsResolver: DNSResolver
    private let upstreamFetcher: UpstreamFetcher?
    private let connectionSlots = DispatchSemaphore(value: maxConcurrentConnections)

    private let stateLock = NSLock()
    private var running = false
    private var listenFD: Int32 = -1
    private var activeClientFDs: Set<Int32> = []
    private var acceptQueue: DispatchQueue?
    private(set) var boundPort: UInt16 = 0

    private let session: URLSession
    private let noRedirectDelegate = NoRedirectSessionDelegate()

    init(
        port: UInt16 = 0,
        dnsResolver: DNSResolver? = nil,
        upstreamFetcher: UpstreamFetcher? = nil
    ) {
        self.requestedPort = port
        self.dnsResolver = dnsResolver ?? { Self.systemDNSResolve($0) }
        self.upstreamFetcher = upstreamFetcher
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 45
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldUsePipelining = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.tlsMinimumSupportedProtocolVersion = .TLSv12
        self.session = URLSession(configuration: cfg, delegate: noRedirectDelegate, delegateQueue: nil)
    }

    deinit {
        stop()
        session.invalidateAndCancel()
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
        listenFD = -1
        boundPort = 0
        activeClientFDs.removeAll()
        acceptQueue = nil
        stateLock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        for cfd in clients {
            Darwin.shutdown(cfd, SHUT_RDWR)
        }
    }

    private var isServerRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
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

            stateLock.lock()
            let stillRunning = running
            if stillRunning {
                activeClientFDs.insert(clientFD)
            }
            stateLock.unlock()

            guard stillRunning else {
                Darwin.close(clientFD)
                break
            }

            workerQueue.async { [weak self] in
                guard let self else {
                    Darwin.close(clientFD)
                    return
                }
                self.connectionSlots.wait()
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

            switch Self.validateTargetHost(req.host, dnsResolver: dnsResolver) {
            case .allowed:
                break
            case .blocked(let reason):
                try writeErrorResponse(fd: fd, status: 403, reason: "Forbidden", detail: reason)
                return
            case .resolutionFailed(let reason):
                try writeErrorResponse(fd: fd, status: 502, reason: "Bad Gateway", detail: reason)
                return
            }

            let upstream: UpstreamResponse
            do {
                upstream = try fetchWithHTTPSUpgrade(req)
            } catch {
                try writeErrorResponse(
                    fd: fd,
                    status: 502,
                    reason: "Bad Gateway",
                    detail: "Could not reach \(req.host): \(error.localizedDescription)"
                )
                return
            }

            let downgraded = Self.downgradeResponse(
                upstream,
                requestHost: req.host,
                requestPath: req.pathAndQuery,
                isHeadRequest: req.method == "HEAD"
            )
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

    static func parseHTTPRequestHead(_ rawHeaderText: String) -> ParsedHTTPRequest? {
        let lines = rawHeaderText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else { return nil }
        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let version = parts.count >= 3 ? String(parts[2]) : "HTTP/1.0"

        var headers: [(String, String)] = []
        var hostHeader: String?
        for line in lines.dropFirst() {
            if line.isEmpty { continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            headers.append((name, value))
            if name.lowercased() == "host", hostHeader == nil {
                hostHeader = value
            }
        }

        if method == "CONNECT" {
            let (host, port) = splitHostAndPort(target, defaultPort: 443)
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
            scheme = (comps.scheme ?? "http").lowercased()
            host = parsedHost
            port = comps.port ?? (scheme == "https" ? 443 : 80)
            var pq = comps.percentEncodedPath
            if pq.isEmpty { pq = "/" }
            if let q = comps.percentEncodedQuery { pq += "?\(q)" }
            pathAndQuery = pq
        } else if target.hasPrefix("/") {
            guard let hostHeader, !hostHeader.isEmpty else { return nil }
            let (parsedHost, parsedPort) = splitHostAndPort(hostHeader, defaultPort: 80)
            guard !parsedHost.isEmpty else { return nil }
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

    private static func splitHostAndPort(_ authority: String, defaultPort: Int) -> (String, Int) {
        let trimmed = authority.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") {
            if let close = trimmed.firstIndex(of: "]") {
                let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
                let rest = trimmed[trimmed.index(after: close)...]
                if rest.hasPrefix(":"), let p = Int(rest.dropFirst()), (1...65535).contains(p) {
                    return (host, p)
                }
                return (host, defaultPort)
            }
        }
        if let colon = trimmed.lastIndex(of: ":"),
           trimmed.firstIndex(of: ":") == colon,
           let p = Int(trimmed[trimmed.index(after: colon)...]),
           (1...65535).contains(p) {
            return (String(trimmed[..<colon]), p)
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

        if isBlockedHostname(host) {
            return .blocked("Access to local or private host “\(host)” is blocked.")
        }

        if let literalBlocked = checkIPLiteral(host) {
            return literalBlocked
                ? .blocked("Access to private or loopback IP “\(host)” is blocked.")
                : .allowed
        }

        guard let resolvedAddresses = dnsResolver(host), !resolvedAddresses.isEmpty else {
            return .resolutionFailed("Could not resolve host “\(host)”.")
        }
        for ip in resolvedAddresses {
            if isBlockedIPAddress(ip) {
                return .blocked("Host “\(host)” resolves to blocked address \(ip).")
            }
        }
        return .allowed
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

    /// Returns `true` if the string parses as a blocked IP literal, `false` if it
    /// parses as a globally routable IP literal, or `nil` if it is a hostname.
    private static func checkIPLiteral(_ host: String) -> Bool? {
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            return isBlockedIPv4(UInt32(bigEndian: ipv4.s_addr))
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            return isBlockedIPv6(ipv6)
        }
        // Catch alternate IPv4 notations (decimal integer, octal, hex, 2/3-part)
        // that inet_aton accepts so SSRF filters cannot be bypassed via `2130706433` or `0x7f000001`.
        let isNumericOrHex = host.allSatisfy { ch in
            ch.isHexDigit || ch == "." || ch == "x" || ch == "X"
        }
        if isNumericOrHex && inet_aton(host, &ipv4) == 1 {
            return isBlockedIPv4(UInt32(bigEndian: ipv4.s_addr))
        }
        return nil
    }

    static func isBlockedIPAddress(_ ip: String) -> Bool {
        let cleaned = ip.trimmingCharacters(in: CharacterSet(charactersIn: "[] \t\r\n"))
        if let result = checkIPLiteral(cleaned) {
            return result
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

        let isAllZero = bytes.allSatisfy { $0 == 0 }
        if isAllZero { return true } // ::
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true } // ::1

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

    // MARK: - Upstream Fetching (HTTPS Upgrade + HTTP Fallback)

    private func fetchWithHTTPSUpgrade(_ req: ParsedHTTPRequest) throws -> UpstreamResponse {
        let forwardedHeaders = Self.filteredRequestHeaders(req.headers)
        let shouldTryHTTPSFirst = (req.port == 80 || req.port == 443)

        if shouldTryHTTPSFirst {
            let httpsURL = try Self.makeUpstreamURL(
                scheme: "https",
                host: req.host,
                port: req.port == 80 ? 443 : req.port,
                pathAndQuery: req.pathAndQuery
            )
            do {
                return try performUpstreamFetch(
                    url: httpsURL,
                    method: req.method,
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
            method: req.method,
            headers: forwardedHeaders,
            body: req.body
        )
    }

    private func performUpstreamFetch(
        url: URL,
        method: String,
        headers: [(String, String)],
        body: Data
    ) throws -> UpstreamResponse {
        if let upstreamFetcher {
            return try upstreamFetcher(url, method, headers, body)
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        urlRequest.timeoutInterval = 20
        for (k, v) in headers {
            urlRequest.addValue(v, forHTTPHeaderField: k)
        }
        if !body.isEmpty {
            urlRequest.httpBody = body
        }

        let sem = DispatchSemaphore(value: 0)
        var fetchedData: Data?
        var fetchedResponse: URLResponse?
        var fetchedError: Error?

        let task = session.dataTask(with: urlRequest) { data, response, error in
            fetchedData = data
            fetchedResponse = response
            fetchedError = error
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 45)

        if let fetchedError {
            throw fetchedError
        }
        guard let httpResp = fetchedResponse as? HTTPURLResponse else {
            throw ProxyError.invalidUpstreamResponse
        }
        let bodyData = fetchedData ?? Data()
        guard bodyData.count <= Self.maxResponseBodyBytes else {
            throw ProxyError.bodyTooLarge
        }

        var headerPairs: [(String, String)] = []
        for (rawKey, rawVal) in httpResp.allHeaderFields {
            let key = String(describing: rawKey)
            let val = String(describing: rawVal)
            if key.lowercased() == "set-cookie" {
                for cookie in Self.splitCombinedSetCookieHeader(val) {
                    headerPairs.append(("Set-Cookie", cookie))
                }
            } else {
                headerPairs.append((key, val))
            }
        }

        return UpstreamResponse(
            statusCode: httpResp.statusCode,
            statusText: HTTPURLResponse.localizedString(forStatusCode: httpResp.statusCode).capitalized,
            headers: headerPairs,
            body: bodyData
        )
    }

    static func shouldFallbackToHTTP(for error: Error) -> Bool {
        if let proxyErr = error as? ProxyError, case .tlsOrConnectFailure = proxyErr {
            return true
        }
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        let fallbackCodes: Set<Int> = [
            NSURLErrorSecureConnectionFailed,
            NSURLErrorServerCertificateHasBadDate,
            NSURLErrorServerCertificateUntrusted,
            NSURLErrorServerCertificateHasUnknownRoot,
            NSURLErrorServerCertificateNotYetValid,
            NSURLErrorClientCertificateRejected,
            NSURLErrorClientCertificateRequired,
            NSURLErrorCannotConnectToHost,
            NSURLErrorTimedOut,
            NSURLErrorNetworkConnectionLost,
            NSURLErrorCannotLoadFromNetwork,
        ]
        return fallbackCodes.contains(ns.code)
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
    ) -> DowngradedResponse {
        let normalizedStatus = upstream.statusCode == 308 ? 301 : upstream.statusCode
        let statusText = upstream.statusCode == 308
            ? "Moved Permanently"
            : (upstream.statusText.isEmpty ? "OK" : upstream.statusText)

        var contentType = ""
        var contentEncoding = ""
        for (k, v) in upstream.headers {
            let lk = k.lowercased()
            if lk == "content-type" { contentType = v }
            if lk == "content-encoding" { contentEncoding = v }
        }

        var body = isHeadRequest ? Data() : decompressBodyIfNeeded(upstream.body, encoding: contentEncoding)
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
            let lower = name.lowercased()
            if strippedHeaders.contains(lower) {
                continue
            }
            if lower == "location" {
                outHeaders.append(("Location", downgradeHTTPSString(value)))
            } else if lower == "set-cookie" {
                outHeaders.append(("Set-Cookie", sanitizeSetCookieHeader(value)))
            } else if lower == "content-type", let rewrittenContentType {
                outHeaders.append(("Content-Type", rewrittenContentType))
                emittedContentType = true
            } else {
                outHeaders.append((name, value))
            }
        }
        if let rewrittenContentType, !emittedContentType {
            outHeaders.append(("Content-Type", rewrittenContentType))
        }
        outHeaders.append(("Content-Length", String(body.count)))
        outHeaders.append(("Connection", "close"))

        return DowngradedResponse(
            statusCode: normalizedStatus,
            statusText: statusText,
            headers: outHeaders,
            body: body
        )
    }

    static func serializeHTTPResponse(_ response: DowngradedResponse, includeBody: Bool) -> Data {
        var head = "HTTP/1.1 \(response.statusCode) \(response.statusText)\r\n"
        for (name, value) in response.headers {
            head += "\(name): \(value)\r\n"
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

    /// Splits a Foundation-merged `Set-Cookie` header back into separate cookies,
    /// avoiding splitting inside `Expires=Wed, 21 Oct 2026 07:28:00 GMT`.
    static func splitCombinedSetCookieHeader(_ combined: String) -> [String] {
        var cookies: [String] = []
        var current = ""
        var inExpires = false
        let chars = Array(combined)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "," {
                if inExpires {
                    current.append(ch)
                    inExpires = false
                } else {
                    let trimmed = current.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { cookies.append(trimmed) }
                    current = ""
                }
            } else {
                current.append(ch)
                if ch == "=" {
                    let suffix = current.lowercased()
                    if suffix.hasSuffix("expires=") {
                        inExpires = true
                    }
                } else if ch == ";" {
                    inExpires = false
                }
            }
            i += 1
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { cookies.append(tail) }
        return cookies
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

    /// Unwraps `<noscript>...</noscript>` fallback content so classic browsers
    /// without modern JS render images and content, while skipping redirect
    /// `<noscript><meta http-equiv="refresh"...></noscript>` blocks.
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

    /// Promotes `data-src` / `data-lazy-src` / `data-original` attributes on
    /// `<img>` tags when `src` is absent or holds an inline placeholder.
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
            // RIFF....WEBP
            if b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 &&
                b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50 {
                return true
            }
            // ....ftypavif / ....ftypavis
            if b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70 &&
                b[8] == 0x61 && b[9] == 0x76 && b[10] == 0x69 {
                return true
            }
        }
        return false
    }

    static func transcodeModernImage(_ data: Data) -> (data: Data, mimeType: String)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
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

    static func decompressBodyIfNeeded(_ data: Data, encoding: String) -> Data {
        let lower = encoding.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty, lower != "identity", !data.isEmpty else { return data }
        if lower.contains("gzip") {
            return gunzipData(data) ?? data
        }
        if lower.contains("deflate") {
            return decompressRaw(data, algorithm: COMPRESSION_ZLIB)
                ?? (data.count > 2 ? decompressRaw(Data(data.dropFirst(2)), algorithm: COMPRESSION_ZLIB) : nil)
                ?? data
        }
        if lower.contains("br") {
            return decompressRaw(data, algorithm: COMPRESSION_BROTLI) ?? data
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
        if (flags & 0x04) != 0 { // FEXTRA
            guard idx + 2 <= bytes.count else { return nil }
            let xlen = Int(bytes[idx]) | (Int(bytes[idx + 1]) << 8)
            idx += 2 + xlen
        }
        if (flags & 0x08) != 0 { // FNAME
            while idx < bytes.count && bytes[idx] != 0 { idx += 1 }
            idx += 1
        }
        if (flags & 0x10) != 0 { // FCOMMENT
            while idx < bytes.count && bytes[idx] != 0 { idx += 1 }
            idx += 1
        }
        if (flags & 0x02) != 0 { // FHCRC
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

    enum ProxyError: LocalizedError {
        case invalidHTTP
        case bodyTooLarge
        case invalidUpstreamResponse
        case tlsOrConnectFailure(String)
        case socketEOF
        case socketTimeout

        var errorDescription: String? {
            switch self {
            case .invalidHTTP: return "Malformed HTTP message."
            case .bodyTooLarge: return "Message body exceeded size limit."
            case .invalidUpstreamResponse: return "Upstream server returned a non-HTTP response."
            case .tlsOrConnectFailure(let msg): return msg
            case .socketEOF: return "Connection closed."
            case .socketTimeout: return "Connection timed out."
            }
        }
    }

    private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            // Return the 3xx response to the downgrade pipeline so Location:
            // is rewritten to http:// and every hop passes SSRF validation.
            completionHandler(nil)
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

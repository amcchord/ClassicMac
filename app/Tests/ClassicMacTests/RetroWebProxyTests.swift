import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ClassicMac

final class RetroWebProxyTests: XCTestCase {
    // MARK: - Request Parsing

    func testParseExplicitAndTransparentRequests() throws {
        let explicitHead = "GET http://example.com/news/index.html?page=2 HTTP/1.1\r\nHost: example.com\r\nUser-Agent: Mozilla/4.0"
        let explicit = try XCTUnwrap(RetroWebProxy.parseHTTPRequestHead(explicitHead))
        XCTAssertEqual(explicit.method, "GET")
        XCTAssertEqual(explicit.host, "example.com")
        XCTAssertEqual(explicit.port, 80)
        XCTAssertEqual(explicit.pathAndQuery, "/news/index.html?page=2")

        let transparentHead = "GET /css/main.css HTTP/1.0\r\nHost: retro.example.org:8080\r\nAccept: */*"
        let transparent = try XCTUnwrap(RetroWebProxy.parseHTTPRequestHead(transparentHead))
        XCTAssertEqual(transparent.method, "GET")
        XCTAssertEqual(transparent.host, "retro.example.org")
        XCTAssertEqual(transparent.port, 8080)
        XCTAssertEqual(transparent.pathAndQuery, "/css/main.css")

        let connectHead = "CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443"
        let connect = try XCTUnwrap(RetroWebProxy.parseHTTPRequestHead(connectHead))
        XCTAssertEqual(connect.method, "CONNECT")
        XCTAssertEqual(connect.host, "example.com")
        XCTAssertEqual(connect.port, 443)

        // Port 0 and CRLF/NUL injection must be rejected.
        XCTAssertNil(RetroWebProxy.parseHTTPRequestHead("GET http://example.com:0/ HTTP/1.1\r\nHost: example.com:0"))
        XCTAssertNil(RetroWebProxy.parseHTTPRequestHead("GET / HTTP/1.1\r\nHost: example.com:0"))
        XCTAssertNil(RetroWebProxy.parseHTTPRequestHead("GET / HTTP/1.1\r\nHost: example.com\r\nX-Test: ok\rInjected"))
    }

    // MARK: - SSRF Protection

    func testSSRFBlocksLoopbackPrivateMetadataAndAlternateIPNotations() {
        let blockedTargets = [
            "localhost",
            "LOCALHOST.",
            "sub.localhost",
            "myprinter.local",
            "router.localdomain",
            "metadata.google.internal",
            "127.0.0.1",
            "127.42.0.9",
            "127.1",
            "2130706433",     // decimal 127.0.0.1
            "0x7f000001",     // hex 127.0.0.1
            "0.0.0.0",
            "10.0.0.1",
            "10.255.255.254",
            "172.16.0.1",
            "172.31.255.254",
            "192.168.0.1",
            "192.168.1.100",
            "169.254.169.254",
            "100.64.0.1",
            "224.0.0.1",
            "255.255.255.255",
            "::1",
            "[::1]",
            "::",
            "::127.0.0.1",
            "::10.0.0.1",
            "::1%lo0",
            "fe80::1%en0",
            "::ffff:127.0.0.1",
            "::ffff:10.0.0.2",
            "::ffff:192.168.1.1",
            "fc00::1",
            "fd12:3456:789a::1",
            "fe80::1",
            "ff02::1",
        ]

        for target in blockedTargets {
            let result = RetroWebProxy.validateTargetHost(target, dnsResolver: { _ in ["93.184.216.34"] })
            guard case .blocked = result else {
                XCTFail("Expected SSRF block for \(target), got \(result)")
                continue
            }
        }
    }

    func testSSRFBlocksPrivateDNSResolutionAndAllowsPublicTargets() {
        let evilResult = RetroWebProxy.validateTargetHost("rebind.example.com", dnsResolver: { _ in
            ["93.184.216.34", "192.168.1.1"]
        })
        guard case .blocked = evilResult else {
            return XCTFail("Expected block when any DNS answer is RFC1918, got \(evilResult)")
        }

        let publicIPResult = RetroWebProxy.validateTargetHost("93.184.216.34")
        XCTAssertEqual(publicIPResult, .allowed(["93.184.216.34"]))

        let publicHostResult = RetroWebProxy.validateTargetHost("example.com", dnsResolver: { _ in
            ["93.184.216.34", "2606:2800:220:1:248:1893:25c8:1946"]
        })
        XCTAssertEqual(publicHostResult, .allowed(["93.184.216.34", "2606:2800:220:1:248:1893:25c8:1946"]))
    }

    // MARK: - Response Downgrade Pipeline

    func testResponseDowngradeRewritesLinksHeadersCookiesAnd308() throws {
        let html = """
        <html><head>
        <meta http-equiv="Content-Security-Policy" content="default-src https:">
        <script src="https://cdn.example.com/app.js" integrity="sha384-abc" crossorigin="anonymous"></script>
        </head><body>
        <a href="HTTPS://example.com/login">Login</a>
        <noscript><img src="https://img.example.com/hero.jpg"></noscript>
        <noscript><meta http-equiv="refresh" content="0;url=https://example.com/nojs"></noscript>
        <img class="photo" src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" data-src="https://img.example.com/lazy1.jpg">
        <img data-lazy-src="https://img.example.com/lazy2.png" alt="pic">
        <script>var u = "https:\\/\\/api.example.com\\/v1";</script>
        </body></html>
        """
        let upstream = RetroWebProxy.UpstreamResponse(
            statusCode: 308,
            statusText: "Permanent Redirect",
            headers: [
                ("Content-Type", "text/html; charset=utf-8"),
                ("Location", "https://www.example.com/new"),
                ("Strict-Transport-Security", "max-age=31536000"),
                ("Content-Security-Policy", "upgrade-insecure-requests"),
                ("Upgrade-Insecure-Requests", "1"),
                ("Transfer-Encoding", "chunked"),
                ("Set-Cookie", "sid=abc123; Path=/; Secure; HttpOnly; SameSite=Strict; Partitioned"),
            ],
            body: Data(html.utf8)
        )

        let downgraded = try RetroWebProxy.downgradeResponse(upstream, requestHost: "example.com", requestPath: "/")
        XCTAssertEqual(downgraded.statusCode, 301)

        // Verify CRLF sanitization on serialized responses and decompression failure error.
        let crlfResp = RetroWebProxy.DowngradedResponse(
            statusCode: 200,
            statusText: "OK\r\nX-Injected: evil",
            headers: [("X-Safe", "val\r\nX-Bad: 1"), ("Content-Length", "0")],
            body: Data()
        )
        let wireText = String(data: RetroWebProxy.serializeHTTPResponse(crlfResp, includeBody: false), encoding: .utf8) ?? ""
        XCTAssertFalse(wireText.contains("\r\nX-Injected:"))
        XCTAssertFalse(wireText.contains("\r\nX-Bad:"))

        let corruptGzip = RetroWebProxy.UpstreamResponse(
            statusCode: 200,
            statusText: "OK",
            headers: [("Content-Type", "text/html"), ("Content-Encoding", "gzip")],
            body: Data("not-actually-gzip".utf8)
        )
        XCTAssertThrowsError(try RetroWebProxy.downgradeResponse(corruptGzip))

        let headerMap = Dictionary(downgraded.headers.map { ($0.0.lowercased(), $0.1) }, uniquingKeysWith: { _, latest in latest })
        XCTAssertEqual(headerMap["location"], "http://www.example.com/new")
        XCTAssertNil(headerMap["strict-transport-security"])
        XCTAssertNil(headerMap["content-security-policy"])
        XCTAssertNil(headerMap["upgrade-insecure-requests"])
        XCTAssertNil(headerMap["transfer-encoding"])
        XCTAssertEqual(headerMap["connection"], "close")
        XCTAssertEqual(headerMap["content-length"], String(downgraded.body.count))

        let cookie = try? XCTUnwrap(headerMap["set-cookie"])
        XCTAssertEqual(cookie, "sid=abc123; Path=/; HttpOnly")

        let outHTML = String(data: downgraded.body, encoding: .utf8) ?? ""
        XCTAssertTrue(outHTML.contains(#"href="http://example.com/login""#))
        XCTAssertTrue(outHTML.contains(#"<img src="http://img.example.com/hero.jpg">"#))
        XCTAssertFalse(outHTML.contains("<noscript><img"))
        XCTAssertTrue(outHTML.contains("<noscript><meta http-equiv=\"refresh\""))
        XCTAssertTrue(outHTML.contains(#"src="http://img.example.com/lazy1.jpg""#))
        XCTAssertTrue(outHTML.contains(#"src="http://img.example.com/lazy2.png""#))
        XCTAssertTrue(outHTML.contains(#"http:\/\/api.example.com\/v1"#))
        XCTAssertFalse(outHTML.contains("integrity="))
        XCTAssertFalse(outHTML.contains("crossorigin="))
        XCTAssertFalse(outHTML.lowercased().contains("http-equiv=\"content-security-policy\""))
    }

    func testAppleSoftwareUpdatePlistLinksDowngraded() throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>URL</key><string>https://swcdn.apple.com/content/downloads/pkg/Update.pkg</string>
        </dict></plist>
        """
        let upstream = RetroWebProxy.UpstreamResponse(
            statusCode: 200,
            statusText: "OK",
            headers: [("Content-Type", "text/plain")],
            body: Data(plist.utf8)
        )
        let downgraded = try RetroWebProxy.downgradeResponse(
            upstream,
            requestHost: "swscan.apple.com",
            requestPath: "/content/catalogs/index.sucatalog"
        )
        let body = String(data: downgraded.body, encoding: .utf8) ?? ""
        XCTAssertTrue(body.contains("http://swcdn.apple.com/content/downloads/pkg/Update.pkg"))
        XCTAssertFalse(body.contains("https://"))
    }

    func testWebPTranscodesToJPEGForOpaqueAndPNGForAlpha() throws {
        let opaqueWebP = try XCTUnwrap(makeSyntheticWebP(hasAlpha: false))
        let opaqueUpstream = RetroWebProxy.UpstreamResponse(
            statusCode: 200,
            statusText: "OK",
            headers: [("Content-Type", "image/webp")],
            body: opaqueWebP
        )
        let opaqueOut = try RetroWebProxy.downgradeResponse(opaqueUpstream)
        let opaqueCT = opaqueOut.headers.first { $0.0.lowercased() == "content-type" }?.1
        XCTAssertEqual(opaqueCT, "image/jpeg")
        XCTAssertEqual([UInt8](opaqueOut.body.prefix(2)), [0xFF, 0xD8]) // JPEG SOI

        let alphaWebP = try XCTUnwrap(makeSyntheticWebP(hasAlpha: true))
        let alphaUpstream = RetroWebProxy.UpstreamResponse(
            statusCode: 200,
            statusText: "OK",
            headers: [("Content-Type", "image/webp")],
            body: alphaWebP
        )
        let alphaOut = try RetroWebProxy.downgradeResponse(alphaUpstream)
        let alphaCT = alphaOut.headers.first { $0.0.lowercased() == "content-type" }?.1
        XCTAssertEqual(alphaCT, "image/png")
        XCTAssertEqual([UInt8](alphaOut.body.prefix(4)), [0x89, 0x50, 0x4E, 0x47]) // PNG magic
    }

    // MARK: - Live Loopback Proxy End-to-End

    private final class URLRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [String] = []
        func append(_ url: String) {
            lock.lock()
            urls.append(url)
            lock.unlock()
        }
        func snapshot() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return urls
        }
    }

    func testLoopbackProxyHTTPSUpgradeFallbackAndSSRFBlock() throws {
        let recorder = URLRecorder()

        let proxy = RetroWebProxy(
            port: 0,
            dnsResolver: { host in
                if host == "example.com" || host == "legacy.example" {
                    return ["93.184.216.34"]
                }
                return nil
            },
            upstreamFetcher: { url, validatedIP, _, _, _ in
                recorder.append("\(url.absoluteString)@\(validatedIP)")
                if url.host == "legacy.example" && url.scheme == "https" {
                    throw RetroWebProxy.ProxyError.tlsOrConnectFailure("TLS handshake failed")
                }
                if url.path == "/badgzip" {
                    return RetroWebProxy.UpstreamResponse(
                        statusCode: 200,
                        statusText: "OK",
                        headers: [("Content-Type", "text/html"), ("Content-Encoding", "gzip")],
                        body: Data("corrupt".utf8)
                    )
                }
                return RetroWebProxy.UpstreamResponse(
                    statusCode: 200,
                    statusText: "OK",
                    headers: [("Content-Type", "text/html")],
                    body: Data("<a href=\"https://example.com/ok\">OK</a>".utf8)
                )
            }
        )
        try proxy.start()
        defer { proxy.stop() }
        XCTAssertGreaterThan(proxy.boundPort, 0)

        // 1. SSRF attempt must get HTTP 403 without dialing upstream.
        let ssrfResp = try sendRawHTTP(
            port: proxy.boundPort,
            request: "GET http://127.0.0.1/secret HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        )
        XCTAssertTrue(ssrfResp.hasPrefix("HTTP/1.1 403 Forbidden"))

        // 2. Explicit proxy request upgrades to HTTPS and dials the validated IP directly.
        let explicitResp = try sendRawHTTP(
            port: proxy.boundPort,
            request: "GET http://example.com/home HTTP/1.1\r\nHost: example.com\r\n\r\n"
        )
        XCTAssertTrue(explicitResp.hasPrefix("HTTP/1.1 200 OK"))
        XCTAssertTrue(explicitResp.contains("http://example.com/ok"))

        // 3. Transparent origin-form request on TLS-broken host falls back to HTTP.
        let fallbackResp = try sendRawHTTP(
            port: proxy.boundPort,
            request: "GET /old HTTP/1.1\r\nHost: legacy.example\r\n\r\n"
        )
        XCTAssertTrue(fallbackResp.hasPrefix("HTTP/1.1 200 OK"))

        // 4. Corrupt compressed body returns HTTP 502 instead of stripping Content-Encoding.
        let badGzipResp = try sendRawHTTP(
            port: proxy.boundPort,
            request: "GET http://example.com/badgzip HTTP/1.1\r\nHost: example.com\r\n\r\n"
        )
        XCTAssertTrue(badGzipResp.hasPrefix("HTTP/1.1 502 Bad Gateway"))

        let recorded = recorder.snapshot()
        XCTAssertTrue(recorded.contains("https://example.com/home@93.184.216.34"))
        XCTAssertTrue(recorded.contains("https://legacy.example/old@93.184.216.34"))
        XCTAssertTrue(recorded.contains("http://legacy.example/old@93.184.216.34"))
    }

    // MARK: - VMConfig & QEMURunner Integration

    @MainActor
    func testRetroWebProxyConfigSerializationAndQEMUArgs() throws {
        // Legacy JSON lacking retroWebProxy decodes cleanly as false.
        let base = VMConfig(name: "Legacy", machineFamily: .powerMacG4)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any])
        obj.removeValue(forKey: "retroWebProxy")
        let decodedLegacy = try JSONDecoder().decode(VMConfig.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertFalse(decodedLegacy.retroWebProxy)
        XCTAssertFalse(decodedLegacy.usesRetroWebProxy)

        // Enabled in SLIRP mode -> emits guestfwd=tcp:10.0.2.5:8080-cmd:/usr/bin/nc 127.0.0.1 <port>.
        let enabled = VMConfig(name: "BrowserG4", machineFamily: .powerMacG4, networking: true, retroWebProxy: true)
        XCTAssertTrue(enabled.usesRetroWebProxy)
        let roundTrip = try JSONDecoder().decode(VMConfig.self, from: JSONEncoder().encode(enabled))
        XCTAssertTrue(roundTrip.retroWebProxy)

        let args = QEMUManager.buildArguments(for: enabled, webProxyPort: 54321)
        let nicIdx = try XCTUnwrap(args.firstIndex(of: "-nic"))
        XCTAssertTrue(args[nicIdx + 1].contains("guestfwd=tcp:10.0.2.5:8080-cmd:/usr/bin/nc 127.0.0.1 54321"))

        // Bridged mode disables SLIRP web proxy forwarding cleanly.
        let bridged = VMConfig(
            name: "BridgedG4",
            machineFamily: .powerMacG4,
            networking: true,
            networkMode: .bridged,
            retroWebProxy: true
        )
        XCTAssertFalse(bridged.usesRetroWebProxy)
        let bridgedArgs = QEMUManager.buildArguments(for: bridged, webProxyPort: 54321)
        XCTAssertFalse(bridgedArgs.joined(separator: " ").contains("10.0.2.5:8080"))

        // Unsupported family sanitizes retroWebProxy to false.
        let pippin = VMConfig(name: "Pippin", machineFamily: .pippin, retroWebProxy: true)
        XCTAssertFalse(pippin.retroWebProxy)
    }

    // MARK: - Helpers

    private func makeSyntheticWebP(hasAlpha: Bool) -> Data? {
        // Minimal valid 2x2 WebP fixtures (VP8 opaque & VP8L lossless RGBA).
        let b64 = hasAlpha
            ? "UklGRh4AAABXRUJQVlA4TBEAAAAvAUAAEAdQwM6UuYCBiOh/AAA="
            : "UklGRjoAAABXRUJQVlA4IC4AAADQAQCdASoCAAIAAUAmJaACdLoB+AADsAD+5fo/+hJ+CT8En7p//zYGqLN8tAAA"
        return Data(base64Encoded: b64)
    }

    private func sendRawHTTP(port: UInt16, request: String) throws -> String {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard res == 0 else { throw POSIXError(.ECONNREFUSED) }

        let reqBytes = Array(request.utf8)
        _ = reqBytes.withUnsafeBytes { ptr in
            Darwin.send(fd, ptr.baseAddress, ptr.count, 0)
        }

        var resp = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            resp.append(contentsOf: buf[..<n])
        }
        return String(data: resp, encoding: .utf8) ?? ""
    }
}

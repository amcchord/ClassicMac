import CVMNetInfo
import Darwin
import Foundation
import ServiceManagement
import SystemConfiguration

// MARK: - Persisted Network Enums & Value Types

enum NetworkMode: String, Codable, CaseIterable, Identifiable {
    case user
    case bridged
    case shared
    case host
    case socket

    var id: String { rawValue }

    var label: String {
        switch self {
        case .user: return "Shared NAT (SLIRP)"
        case .bridged: return "Bridged Network"
        case .shared: return "VMnet Shared NAT"
        case .host: return "Host-Only Network"
        case .socket: return "Virtual LAN (Socket)"
        }
    }

    var shortLabel: String {
        switch self {
        case .user: return "Shared NAT"
        case .bridged: return "Bridged"
        case .shared: return "VMnet Shared"
        case .host: return "Host-Only"
        case .socket: return "Virtual LAN"
        }
    }

    var summary: String {
        switch self {
        case .user:
            return "Shares this Mac\u{2019}s internet connection with zero privileges (10.0.2.0/24). Supports Port Forwarding and Virtual Printing."
        case .bridged:
            return "Connects directly to a host Ethernet or Wi-Fi interface on your local LAN via macOS vmnet."
        case .shared:
            return "Creates a macOS vmnet NAT network with custom IPv4 subnet routing."
        case .host:
            return "Creates an isolated macOS vmnet network reachable only between this Mac and guest VMs."
        case .socket:
            return "Links multiple ClassicMac machines together over UDP multicast or TCP point-to-point sockets."
        }
    }

    var requiresPrivilegedHelper: Bool {
        self == .bridged || self == .shared || self == .host
    }

    var usesSLIRP: Bool {
        self == .user
    }

    var supportsPortForwards: Bool {
        self == .user
    }

    var supportsCustomSubnet: Bool {
        self == .shared || self == .host
    }
}

enum NetworkNICModel: String, Codable, CaseIterable, Identifiable {
    case auto
    case sungem
    case rtl8139
    case ne2kPCI = "ne2k_pci"
    case pcnet
    case e1000
    case dp83932

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Automatic"
        case .sungem: return "Apple SunGEM (Built-in Power Mac)"
        case .rtl8139: return "Realtek RTL8139"
        case .ne2kPCI: return "Novell NE2000 PCI"
        case .pcnet: return "AMD PCnet-PCI II"
        case .e1000: return "Intel PRO/1000 (e1000)"
        case .dp83932: return "Sonic DP83932 (Quadra 800)"
        }
    }

    static func supportedModels(for family: MachineFamily) -> [NetworkNICModel] {
        switch family {
        case .quadra800:
            return [.auto, .dp83932]
        case .powerMacG4, .powerMacOSX, .powerMacG5:
            return [.auto, .sungem, .rtl8139, .ne2kPCI, .pcnet, .e1000]
        case .powerMac7500, .pippin, .compact68k, .oldworldPpc, .windowsPC:
            return [.auto]
        }
    }
}

enum NetworkSocketMode: String, Codable, CaseIterable, Identifiable {
    case mcast
    case listen
    case connect

    var id: String { rawValue }

    var label: String {
        switch self {
        case .mcast: return "UDP Multicast"
        case .listen: return "TCP Listen (Server)"
        case .connect: return "TCP Connect (Client)"
        }
    }

    static let defaultMulticastEndpoint = "230.0.0.1:1234"
    static let defaultTCPEndpoint = "127.0.0.1:4444"
}

struct NetworkPortForward: Codable, Hashable, Identifiable {
    var proto: String
    var hostAddress: String?
    var hostPort: Int
    var guestPort: Int
    var label: String?

    var id: String {
        "\(normalizedProto):\(effectiveHostAddress):\(hostPort)->\(guestPort)"
    }

    var normalizedProto: String {
        proto.lowercased() == "udp" ? "udp" : "tcp"
    }

    var effectiveHostAddress: String {
        let trimmed = hostAddress?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "127.0.0.1" : trimmed
    }

    func qemuHostfwdToken() -> String {
        "hostfwd=\(normalizedProto):\(effectiveHostAddress):\(hostPort)-:\(guestPort)"
    }

    private enum CodingKeys: String, CodingKey {
        case proto = "protocol"
        case hostAddress
        case hostPort
        case guestPort
        case label
    }

    init(proto: String = "tcp", hostAddress: String? = "127.0.0.1", hostPort: Int, guestPort: Int) {
        self.proto = proto
        self.hostAddress = hostAddress
        self.hostPort = hostPort
        self.guestPort = guestPort
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        proto = (try? c.decode(String.self, forKey: .proto)) ?? "tcp"
        hostAddress = try? c.decodeIfPresent(String.self, forKey: .hostAddress)
        hostPort = (try? c.decode(Int.self, forKey: .hostPort)) ?? 0
        if let value = try? c.decode(String.self, forKey: .label), !value.isEmpty {
            label = String(value.prefix(64))
        }
        guestPort = (try? c.decode(Int.self, forKey: .guestPort)) ?? 0
    }

    static func validate(_ rules: [NetworkPortForward]) -> String? {
        var seen = Set<String>()
        for rule in rules {
            guard rule.proto.lowercased() == "tcp" || rule.proto.lowercased() == "udp" else {
                return "Port forward protocol must be tcp or udp."
            }
            guard (1...65535).contains(rule.hostPort), (1...65535).contains(rule.guestPort) else {
                return "Port forward ports must be between 1 and 65535."
            }
            var ipv4 = in_addr()
            guard inet_pton(AF_INET, rule.effectiveHostAddress, &ipv4) == 1 else {
                return "Host bind address \u{201C}\(rule.effectiveHostAddress)\u{201D} is not a valid IPv4 address."
            }
            let key = "\(rule.normalizedProto):\(rule.effectiveHostAddress):\(rule.hostPort)"
            if !seen.insert(key).inserted {
                return "Duplicate host port forward for \(key)."
            }
        }
        return nil
    }
}

// MARK: - MAC & CIDR Validation Helpers

enum NetworkMAC {
    static func normalize(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        let unified = trimmed.replacingOccurrences(of: "-", with: ":").lowercased()
        let parts = unified.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return unified }
        let formatted = parts.map { part -> String in
            part.count == 1 ? "0\(part)" : String(part)
        }
        return formatted.joined(separator: ":")
    }

    static func isValid(_ raw: String, family: MachineFamily? = nil) -> Bool {
        guard let normalized = normalize(raw) else { return false }
        let parts = normalized.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return false }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(6)
        for p in parts {
            guard p.count == 2, let val = UInt8(p, radix: 16) else {
                return false
            }
            bytes.append(val)
        }
        // Reject all-zeros, broadcast, and multicast (bit 0 of first octet must be 0).
        if bytes.allSatisfy({ $0 == 0 }) || bytes.allSatisfy({ $0 == 0xff }) {
            return false
        }
        if (bytes[0] & 0x01) != 0 {
            return false
        }
        if family == .quadra800 {
            return bytes[0] == 0x08 && bytes[1] == 0x00 && bytes[2] == 0x07
        }
        return true
    }

    static func randomUnicast(for family: MachineFamily = .powerMacG4) -> String {
        let prefix: [UInt8] = family == .quadra800 ? [0x08, 0x00, 0x07] : [0x52, 0x54, 0x00]
        let tail = (0..<3).map { _ in UInt8.random(in: 0x00...0xff) }
        return (prefix + tail).map { String(format: "%02x", $0) }.joined(separator: ":")
    }
}

enum NetworkCIDR {
    struct Parsed {
        let network: String
        let startIP: String
        let endIP: String
        let mask: String
        let prefix: Int
    }

    static func parseIPv4CIDR(_ raw: String) -> Parsed? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let prefix = Int(parts[1]),
              (8...30).contains(prefix) else {
            return nil
        }
        var addr = in_addr()
        guard inet_pton(AF_INET, String(parts[0]), &addr) == 1 else {
            return nil
        }
        let ipHost = UInt32(bigEndian: addr.s_addr)
        let maskHost: UInt32 = prefix == 0 ? 0 : (~UInt32(0) << (32 - prefix))
        let netHost = ipHost & maskHost
        let bcastHost = netHost | ~maskHost
        guard bcastHost &- netHost >= 4 else { return nil }

        func format(_ host: UInt32) -> String {
            var a = in_addr(s_addr: host.bigEndian)
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &a, &buf, socklen_t(INET_ADDRSTRLEN))
            return String(cString: buf)
        }

        return Parsed(
            network: format(netHost),
            startIP: format(netHost + 1),
            endIP: format(bcastHost - 1),
            mask: format(maskHost),
            prefix: prefix
        )
    }

    static func validateEndpoint(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty,
              let port = Int(parts[1]),
              (1...65535).contains(port) else {
            return false
        }
        return true
    }
}

// MARK: - Host Bridged Interface Discovery

struct HostNetworkInterface: Identifiable, Hashable {
    var id: String { bsdName }
    let bsdName: String
    let displayName: String
    let isUp: Bool

    var pickerLabel: String {
        let status = isUp ? "Link Up" : "Inactive"
        return "\(bsdName) \u{2014} \(displayName) (\(status))"
    }
}

enum NetworkInterfaceDiscovery {
    static func bridgableInterfaces() -> [HostNetworkInterface] {
        var rawPtr: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
        let count = cm_vmnet_copy_shared_interfaces(&rawPtr)
        defer {
            if let rawPtr {
                cm_vmnet_free_interfaces(rawPtr, count)
            }
        }

        var vmnetNames: [String] = []
        if let rawPtr, count > 0 {
            for idx in 0..<Int(count) {
                if let cstr = rawPtr[idx] {
                    vmnetNames.append(String(cString: cstr))
                }
            }
        }

        let scDisplayNames = systemConfigurationDisplayNames()
        let activeUpSet = upInterfaceNames()

        return vmnetNames.map { bsd in
            let friendly = scDisplayNames[bsd] ?? fallbackInterfaceLabel(bsd)
            return HostNetworkInterface(
                bsdName: bsd,
                displayName: friendly,
                isUp: activeUpSet.contains(bsd)
            )
        }
    }

    private static func systemConfigurationDisplayNames() -> [String: String] {
        var result: [String: String] = [:]
        guard let list = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else {
            return result
        }
        for iface in list {
            guard let bsd = SCNetworkInterfaceGetBSDName(iface) as String?,
                  let name = SCNetworkInterfaceGetLocalizedDisplayName(iface) as String? else {
                continue
            }
            result[bsd] = name
        }
        return result
    }

    private static func upInterfaceNames() -> Set<String> {
        var up = Set<String>()
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else {
            return up
        }
        defer { freeifaddrs(first) }
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let node = cur {
            let flags = Int32(node.pointee.ifa_flags)
            if (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0,
               let namePtr = node.pointee.ifa_name {
                up.insert(String(cString: namePtr))
            }
            cur = node.pointee.ifa_next
        }
        return up
    }

    private static func fallbackInterfaceLabel(_ bsd: String) -> String {
        if bsd == "en0" { return "Built-in Interface" }
        return "Network Interface"
    }
}

// MARK: - Privileged Helper Registration & IPC Session

@MainActor
final class NetworkHelperManager: ObservableObject {
    static let shared = NetworkHelperManager()
    static let daemonPlistName = "com.classicmac.nethelper.plist"
    static let defaultSocketPath = "/var/run/com.classicmac.nethelper.sock"

    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published private(set) var lastStatusMessage: String?

    private let service = SMAppService.daemon(plistName: daemonPlistName)

    private init() {
        refreshStatus()
    }

    var activeControlSocketPath: String {
        if let override = ProcessInfo.processInfo.environment["CLASSICMAC_NETHELPER_SOCKET"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }
        return Self.defaultSocketPath
    }

    var isSocketReachable: Bool {
        FileManager.default.fileExists(atPath: activeControlSocketPath)
    }

    var isReadyForPrivilegedNetworking: Bool {
        if ProcessInfo.processInfo.environment["CLASSICMAC_NETHELPER_SOCKET"] != nil {
            return isSocketReachable
        }
        return status == .enabled || isSocketReachable
    }

    var statusDescription: String {
        if let override = ProcessInfo.processInfo.environment["CLASSICMAC_NETHELPER_SOCKET"] {
            return isSocketReachable
                ? "Helper override active (\(override))"
                : "Helper override missing (\(override))"
        }
        switch status {
        case .enabled:
            return "Installed and enabled (Background Service)"
        case .requiresApproval:
            return "Requires approval in System Settings \u{2192} Login Items"
        case .notRegistered:
            return "Not installed"
        case .notFound:
            let bundled = Bundle.main.bundleURL
                .appendingPathComponent("Contents/Library/LaunchDaemons/\(Self.daemonPlistName)")
            if FileManager.default.fileExists(atPath: bundled.path) {
                return "Not installed (install app in Applications)"
            }
            return "Helper plist missing from app bundle"
        @unknown default:
            return "Unknown status"
        }
    }

    func refreshStatus() {
        status = service.status
    }

    func registerHelper() {
        do {
            try service.register()
            lastStatusMessage = nil
        } catch {
            lastStatusMessage = error.localizedDescription
        }
        refreshStatus()
    }

    func unregisterHelper() {
        do {
            try service.unregister()
            lastStatusMessage = nil
        } catch {
            lastStatusMessage = error.localizedDescription
        }
        refreshStatus()
    }
}

struct NetHelperDgramSockets {
    let qemuSocketPath: String
    let helperSocketPath: String
}

final class NetHelperSession {
    enum SessionError: LocalizedError {
        case helperUnavailable(String)
        case socketError(String)
        case rejected(String)

        var errorDescription: String? {
            switch self {
            case .helperUnavailable(let msg): return msg
            case .socketError(let msg): return msg
            case .rejected(let msg): return msg
            }
        }
    }

    let sockets: NetHelperDgramSockets
    private var controlFD: Int32 = -1
    private let ipcDirectory: URL

    private init(controlFD: Int32, sockets: NetHelperDgramSockets, ipcDirectory: URL) {
        self.controlFD = controlFD
        self.sockets = sockets
        self.ipcDirectory = ipcDirectory
    }

    deinit {
        stop()
    }

    static func ipcRootDirectory() throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/ClassicMac-\(getuid())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o700)
        return dir
    }

    static func allocateSocketPair(vmID: UUID, rootDir: URL) -> NetHelperDgramSockets {
        let tag = String(vmID.uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        let qPath = rootDir.appendingPathComponent("q-\(tag).sock").path
        let hPath = rootDir.appendingPathComponent("h-\(tag).sock").path
        return NetHelperDgramSockets(qemuSocketPath: qPath, helperSocketPath: hPath)
    }

    static func start(for config: VMConfig, controlSocketPath: String) throws -> NetHelperSession {
        let rootDir = try ipcRootDirectory()
        let pair = allocateSocketPair(vmID: config.id, rootDir: rootDir)

        try? FileManager.default.removeItem(atPath: pair.qemuSocketPath)
        try? FileManager.default.removeItem(atPath: pair.helperSocketPath)

        guard FileManager.default.fileExists(atPath: controlSocketPath) else {
            throw SessionError.helperUnavailable(
                "The ClassicMac Network Helper service is not installed or running (\(controlSocketPath)). Enable it in Get Info \u{2192} Network or switch to Shared NAT (SLIRP)."
            )
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw SessionError.socketError("Failed to create helper client socket: \(String(cString: strerror(errno)))")
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        guard controlSocketPath.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(fd)
            throw SessionError.socketError("Control socket path exceeds sun_path limit.")
        }
        _ = withUnsafeMutablePointer(to: &addr.sun_path.0) { ptr in
            controlSocketPath.withCString { strcpy(ptr, $0) }
        }

        let connectRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRC == 0 else {
            let errStr = String(cString: strerror(errno))
            Darwin.close(fd)
            throw SessionError.helperUnavailable("Could not connect to ClassicMac Network Helper: \(errStr)")
        }

        let req: [String: Any] = [
            "mode": config.effectiveNetworkMode.rawValue,
            "interface": config.networkInterface ?? "",
            "cidr": config.networkSubnetCIDR ?? "",
            "mac": config.networkMACAddress ?? "",
            "qemuSocketPath": pair.qemuSocketPath,
            "helperSocketPath": pair.helperSocketPath
        ]
        var payload = try JSONSerialization.data(withJSONObject: req)
        payload.append(0x0a)

        let writeOK = payload.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            var sent = 0
            while sent < rawBuf.count {
                let n = Darwin.write(fd, base.advanced(by: sent), rawBuf.count - sent)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                sent += n
            }
            return true
        }
        guard writeOK else {
            Darwin.close(fd)
            throw SessionError.socketError("Failed to send network configuration to helper.")
        }

        var respBytes = Data()
        var ch: UInt8 = 0
        while respBytes.count < 4096 {
            let n = Darwin.read(fd, &ch, 1)
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                break
            }
            if ch == 0x0a { break }
            respBytes.append(ch)
        }

        guard let obj = try? JSONSerialization.jsonObject(with: respBytes) as? [String: Any],
              (obj["ok"] as? Bool) == true else {
            let message = (try? JSONSerialization.jsonObject(with: respBytes) as? [String: Any])?["message"] as? String
            Darwin.close(fd)
            try? FileManager.default.removeItem(atPath: pair.helperSocketPath)
            throw SessionError.rejected(message ?? "ClassicMac Network Helper rejected the network session.")
        }

        return NetHelperSession(controlFD: fd, sockets: pair, ipcDirectory: rootDir)
    }

    func stop() {
        if controlFD >= 0 {
            Darwin.close(controlFD)
            controlFD = -1
        }
        try? FileManager.default.removeItem(atPath: sockets.qemuSocketPath)
        try? FileManager.default.removeItem(atPath: sockets.helperSocketPath)
    }
}

import Darwin
import Foundation
import XCTest
@testable import ClassicMac

@MainActor
final class NetworkTests: XCTestCase {
    func testLegacyConfigWithoutNetworkKeysDefaultsToSLIRP() throws {
        var json = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: JSONEncoder().encode(VMConfig(name: "Legacy", machineFamily: .powerMacG4))
            ) as? [String: Any]
        )
        for key in [
            "networkMode", "networkInterface", "networkSubnetCIDR", "networkMACAddress",
            "networkNICModel", "networkPortForwards", "networkSocketMode", "networkSocketEndpoint"
        ] {
            json.removeValue(forKey: key)
        }
        let decoded = try JSONDecoder().decode(VMConfig.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(decoded.networking)
        XCTAssertEqual(decoded.effectiveNetworkMode, .user)
        XCTAssertTrue(decoded.usesSLIRPNetworking)
        XCTAssertEqual(decoded.effectiveNICModel, "sungem")
    }

    func testSanitizeStripsNetworkingOnUnsupportedFamiliesAndClampsQuadraNIC() {
        let copland = VMConfig(
            name: "Copland",
            machineFamily: .powerMac7500,
            networking: true,
            networkMode: .bridged,
            networkInterface: "en0",
            networkSubnetCIDR: "192.168.64.1/24",
            networkMACAddress: "52:54:00:aa:bb:cc",
            networkNICModel: .e1000,
            networkPortForwards: [NetworkPortForward(hostPort: 18022, guestPort: 22)],
            networkSocketMode: .mcast,
            networkSocketEndpoint: "230.0.0.1:1234"
        )
        XCTAssertFalse(copland.networking)
        XCTAssertNil(copland.networkMode)
        XCTAssertNil(copland.networkInterface)
        XCTAssertNil(copland.networkMACAddress)
        XCTAssertNil(copland.networkNICModel)
        XCTAssertNil(copland.networkPortForwards)

        let pippin = VMConfig(
            name: "Pippin",
            machineFamily: .pippin,
            networking: true,
            networkMode: .socket
        )
        XCTAssertFalse(pippin.networking)
        XCTAssertNil(pippin.networkMode)

        let quadra = VMConfig(
            name: "Quadra",
            machineFamily: .quadra800,
            networkMACAddress: " 08-00-07-AA-BB-CC ",
            networkNICModel: .sungem
        )
        XCTAssertEqual(quadra.networkMACAddress, "08:00:07:aa:bb:cc")
        XCTAssertEqual(quadra.networkNICModel, .auto)
        XCTAssertEqual(quadra.effectiveNICModel, "dp83932")
    }

    func testMACAndCIDRAndPortForwardValidation() {
        XCTAssertTrue(NetworkMAC.isValid("52:54:00:12:34:56"))
        XCTAssertTrue(NetworkMAC.isValid("08:00:07:12:34:56", family: .quadra800))
        XCTAssertFalse(NetworkMAC.isValid("52:54:00:12:34:56", family: .quadra800))
        XCTAssertFalse(NetworkMAC.isValid("01:00:5e:00:00:01")) // multicast bit
        XCTAssertFalse(NetworkMAC.isValid("00:00:00:00:00:00"))
        XCTAssertFalse(NetworkMAC.isValid("ff:ff:ff:ff:ff:ff"))
        XCTAssertFalse(NetworkMAC.isValid("not-a-mac"))

        let generatedQ = NetworkMAC.randomUnicast(for: .quadra800)
        XCTAssertTrue(generatedQ.hasPrefix("08:00:07:"))
        XCTAssertTrue(NetworkMAC.isValid(generatedQ, family: .quadra800))

        let cidr = NetworkCIDR.parseIPv4CIDR("192.168.64.1/24")
        XCTAssertEqual(cidr?.network, "192.168.64.0")
        XCTAssertEqual(cidr?.startIP, "192.168.64.1")
        XCTAssertEqual(cidr?.endIP, "192.168.64.254")
        XCTAssertEqual(cidr?.mask, "255.255.255.0")
        XCTAssertNil(NetworkCIDR.parseIPv4CIDR("192.168.64.1/31"))
        XCTAssertNil(NetworkCIDR.parseIPv4CIDR("not-cidr"))

        let validForwards = [
            NetworkPortForward(proto: "tcp", hostAddress: "127.0.0.1", hostPort: 18022, guestPort: 22),
            NetworkPortForward(proto: "udp", hostAddress: "127.0.0.1", hostPort: 18022, guestPort: 22),
        ]
        XCTAssertNil(NetworkPortForward.validate(validForwards))
        XCTAssertEqual(validForwards[0].qemuHostfwdToken(), "hostfwd=tcp:127.0.0.1:18022-:22")

        let dupForwards = [
            NetworkPortForward(proto: "tcp", hostPort: 18022, guestPort: 22),
            NetworkPortForward(proto: "tcp", hostPort: 18022, guestPort: 2222),
        ]
        XCTAssertNotNil(NetworkPortForward.validate(dupForwards))
    }

    func testQEMUNetworkArgumentsAcrossModesAndFamilies() {
        let g4Default = VMConfig(name: "G4", machineFamily: .powerMacG4, networking: true)
        let g4Args = QEMUManager.buildArguments(for: g4Default)
        guard let idx = g4Args.firstIndex(of: "-nic") else {
            return XCTFail("Missing -nic")
        }
        XCTAssertEqual(g4Args[idx + 1], "user,model=sungem")

        let slirpFwd = VMConfig(
            name: "SLIRP",
            machineFamily: .powerMacG4,
            networking: true,
            networkMACAddress: "52:54:00:aa:bb:cc",
            networkNICModel: .rtl8139,
            networkPortForwards: [
                NetworkPortForward(proto: "tcp", hostAddress: "127.0.0.1", hostPort: 18022, guestPort: 22)
            ]
        )
        let fwdArgs = QEMUManager.networkArguments(for: slirpFwd)
        XCTAssertEqual(
            fwdArgs,
            [
                "-nic", "user,model=rtl8139,mac=52:54:00:aa:bb:cc,hostfwd=tcp:127.0.0.1:18022-:22",
                "-global", "rtl8139.romfile=",
                "-global", "rtl8139.tx-delay-ns=1000000"
            ]
        )

        let socketVM = VMConfig(
            name: "LAN",
            machineFamily: .powerMacG4,
            networking: true,
            networkMode: .socket,
            networkMACAddress: "52:54:00:11:22:33",
            networkSocketMode: .mcast,
            networkSocketEndpoint: "230.0.0.1:1234"
        )
        XCTAssertEqual(
            QEMUManager.networkArguments(for: socketVM),
            ["-nic", "socket,model=sungem,mac=52:54:00:11:22:33,mcast=230.0.0.1:1234"]
        )

        let sockets = NetHelperDgramSockets(
            qemuSocketPath: "/tmp/ClassicMac-test/q-1.sock",
            helperSocketPath: "/tmp/ClassicMac-test/h-1.sock"
        )
        for family: MachineFamily in [.quadra800, .powerMacG4, .powerMacOSX, .powerMacG5] {
            let mac = family == .quadra800 ? "08:00:07:11:22:33" : "52:54:00:11:22:33"
            let expectedNIC = family == .quadra800 ? "dp83932" : "sungem"
            let bridged = VMConfig(
                name: "Bridged",
                machineFamily: family,
                networking: true,
                networkMode: .bridged,
                networkInterface: "en0",
                networkMACAddress: mac
            )
            XCTAssertEqual(
                QEMUManager.networkArguments(for: bridged, dgramSockets: sockets),
                [
                    "-netdev", "dgram,id=net0,local.type=unix,local.path=/tmp/ClassicMac-test/q-1.sock,remote.type=unix,remote.path=/tmp/ClassicMac-test/h-1.sock",
                    "-net", "nic,model=\(expectedNIC),netdev=net0,macaddr=\(mac)"
                ]
            )
        }
    }

    func testInterfaceDiscoveryRunsWithoutError() {
        let interfaces = NetworkInterfaceDiscovery.bridgableInterfaces()
        for iface in interfaces {
            XCTAssertFalse(iface.bsdName.isEmpty)
            XCTAssertFalse(iface.displayName.isEmpty)
        }
    }

    func testMockLoopbackNetHelperSessionForwardsDgramFramesAndCleansUp() throws {
        // Locate ClassicMacNetHelper built alongside the XCTest bundle.
        let bundleURL = Bundle(for: Self.self).bundleURL
        let buildProductsDir = bundleURL.deletingLastPathComponent()
        let helperURL = buildProductsDir.appendingPathComponent("ClassicMacNetHelper")
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            throw XCTSkip("ClassicMacNetHelper binary not found at \(helperURL.path)")
        }

        let tmpRoot = URL(fileURLWithPath: "/tmp/ClassicMac-\(getuid())", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        chmod(tmpRoot.path, 0o700)
        let ctrlSock = tmpRoot.appendingPathComponent("test-ctrl-\(UUID().uuidString.prefix(8)).sock").path
        defer { try? FileManager.default.removeItem(atPath: ctrlSock) }

        let helperProc = Process()
        helperProc.executableURL = helperURL
        helperProc.arguments = ["--socket", ctrlSock, "--mock-loopback"]
        helperProc.standardOutput = FileHandle.nullDevice
        helperProc.standardError = FileHandle.nullDevice
        try helperProc.run()
        defer {
            if helperProc.isRunning {
                helperProc.terminate()
                helperProc.waitUntilExit()
            }
        }

        let deadline = Date().addingTimeInterval(3.0)
        while !FileManager.default.fileExists(atPath: ctrlSock) && Date() < deadline {
            usleep(20_000)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: ctrlSock))

        let config = VMConfig(
            name: "Helper Test",
            machineFamily: .powerMacG4,
            networking: true,
            networkMode: .bridged,
            networkInterface: "en0",
            networkMACAddress: "52:54:00:aa:bb:cc"
        )
        let session = try NetHelperSession.start(for: config, controlSocketPath: ctrlSock)
        XCTAssertTrue(FileManager.default.fileExists(atPath: session.sockets.helperSocketPath))

        // Bind mock QEMU AF_UNIX, SOCK_DGRAM socket at qemuSocketPath
        let qFD = Darwin.socket(AF_UNIX, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(qFD, 0)
        defer { Darwin.close(qFD) }

        var qAddr = sockaddr_un()
        qAddr.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutablePointer(to: &qAddr.sun_path.0) { ptr in
            session.sockets.qemuSocketPath.withCString { strcpy(ptr, $0) }
        }
        try? FileManager.default.removeItem(atPath: session.sockets.qemuSocketPath)
        let bindRC = withUnsafePointer(to: &qAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(qFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindRC, 0)

        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(qFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        // Send a 60-byte Ethernet frame with IEEE Local Experimental EtherType 0x88b5
        var frame = [UInt8](repeating: 0, count: 60)
        // dst MAC
        frame[0] = 0x52; frame[1] = 0x54; frame[2] = 0x00; frame[3] = 0x00; frame[4] = 0x00; frame[5] = 0x01
        // src MAC
        frame[6] = 0x52; frame[7] = 0x54; frame[8] = 0x00; frame[9] = 0xaa; frame[10] = 0xbb; frame[11] = 0xcc
        // EtherType 0x88b5
        frame[12] = 0x88; frame[13] = 0xb5
        frame[14] = 0xca; frame[15] = 0xfe

        var hAddr = sockaddr_un()
        hAddr.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutablePointer(to: &hAddr.sun_path.0) { ptr in
            session.sockets.helperSocketPath.withCString { strcpy(ptr, $0) }
        }
        let sent = frame.withUnsafeBytes { raw in
            withUnsafePointer(to: &hAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.sendto(qFD, raw.baseAddress, raw.count, 0, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
        }
        XCTAssertEqual(sent, frame.count)

        var recvBuf = [UInt8](repeating: 0, count: 256)
        let recvd = Darwin.recv(qFD, &recvBuf, recvBuf.count, 0)
        XCTAssertEqual(recvd, frame.count)
        // Reflected frame swaps dst/src and toggles LAA bit on reflected src
        XCTAssertEqual(Array(recvBuf[0..<6]), Array(frame[6..<12]))
        XCTAssertEqual(recvBuf[12], 0x88)
        XCTAssertEqual(recvBuf[13], 0xb5)
        XCTAssertEqual(recvBuf[14], 0xca)
        XCTAssertEqual(recvBuf[15], 0xfe)

        session.stop()
        // Wait briefly for helper session cleanup to unlink helperSocketPath
        let cleanDeadline = Date().addingTimeInterval(2.0)
        while FileManager.default.fileExists(atPath: session.sockets.helperSocketPath) && Date() < cleanDeadline {
            usleep(20_000)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.sockets.helperSocketPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.sockets.qemuSocketPath))
    }
}

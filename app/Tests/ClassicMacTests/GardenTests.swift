import XCTest
@testable import ClassicMac

final class GardenTests: XCTestCase {
    func testMacsAreMatchedBySystemAndProcessor() {
        let quadra = GardenTarget(processor: .m68k, system: 8)
        let os9 = GardenTarget(processor: .powerPC, system: 9)
        let tiger = GardenTarget(processor: .powerPC, system: 10)
        let titles: [([Double], [GardenArchitecture])] = [
            ([6, 7], [.m68k]), ([8.5, 9], [.ppc]), ([10], [.carbon]), ([], []),
        ]
        func answers(_ target: GardenTarget) -> [Bool] {
            titles.map { target.mayRun(systems: $0.0, architectures: $0.1) }
        }
        XCTAssertEqual(answers(quadra), [true, false, false, true])
        XCTAssertEqual(answers(os9), [true, true, false, true])
        XCTAssertEqual(answers(tiger), [false, false, true, true])
    }

    func testVersionGroups() {
        XCTAssertEqual(GardenSystem.group(forVersion: "7.5.5"), 7)
        XCTAssertEqual(GardenSystem.group(forVersion: "8.1"), 8)
        XCTAssertEqual(GardenSystem.group(forVersion: "8.6"), 8.5)
        XCTAssertEqual(GardenSystem.group(forVersion: "Mac OS 9.2.2"), 9)
        XCTAssertEqual(GardenSystem.group(forVersion: "10.4.11"), 10)
        XCTAssertNil(GardenSystem.group(forVersion: "Tiger"))
    }

    func testGuestFileNamesFitAClassicMacAndStayDistinct() {
        XCTAssertEqual(GardenFolder.guestFileName(for: "lido7.56.sit"), "lido7.56.sit")
        let first = GardenFolder.guestFileName(for: "A_Very_Long_Program_Name_Version_1.0.sit")
        let second = GardenFolder.guestFileName(for: "A_Very_Long_Program_Name_Version_2.0.sit")
        XCTAssertEqual(first.count, 31)
        XCTAssertTrue(first.hasSuffix(".sit"))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first, GardenFolder.guestFileName(for: "A_Very_Long_Program_Name_Version_1.0.sit"))
        let accented = GardenFolder.guestFileName(for: "Café:1.hqx")
        XCTAssertFalse(accented.contains(":"))
        XCTAssertTrue(accented.allSatisfy(\.isASCII))
        XCTAssertTrue(accented.hasSuffix(".hqx"))
    }

    func testFinderInfoIsTypeThenCreator() throws {
        for name in ["a.sit", "a.hqx", "a.sit.bin", "a.zip", "a.cpt", "a.img", "a.txt"] {
            XCTAssertEqual(GardenFolder.typeAndCreator(forFileName: name)?.utf8.count, 8, name)
        }
        XCTAssertNil(GardenFolder.typeAndCreator(forFileName: "a.toast"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        GardenFolder.writeFinderInfo(for: folder.appendingPathComponent("a.sit"))
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("a.sit.idump"), encoding: .utf8), "SIT!SITx\n")
    }

    func testUnsafeFileNamesAreRefused() {
        XCTAssertTrue(GardenFolder.isSafeName("a b.sit"))
        for name in ["", ".hidden", "../a.sit", "a/b.sit", "a\\b.sit", "a\nb.sit"] {
            XCTAssertFalse(GardenFolder.isSafeName(name), name)
        }
    }

    func testLinkStates() {
        let folder = URL(fileURLWithPath: "/tmp/ClassicMac/Garden Downloads", isDirectory: true)
        func state(_ family: MachineFamily, _ path: String?, pending: Bool = false) -> GardenLink {
            GardenLink.state(for: VMConfig(name: "Test", machineFamily: family, sharedFolderPath: path),
                             pending: pending, folder: folder)
        }
        XCTAssertEqual(state(.powerMacG4, nil), .notLinked)
        XCTAssertEqual(state(.quadra800, folder.path), .linked)
        XCTAssertEqual(state(.quadra800, folder.path, pending: true), .nextStartup)
        XCTAssertEqual(state(.powerMacG4, "/tmp/Mine"), .usesOtherFolder("Mine"))
        XCTAssertEqual(state(.powerMacOSX, nil), .unavailable)
    }

    func testPageTextBecomesSystemsAndProcessors() {
        XCTAssertEqual(GardenSystem.groups(in: "System 1 - 5 - System 7.0 - 7.6"), [1, 7])
        XCTAssertEqual(GardenSystem.groups(in: "Mac OS 8.5 - Mac OS 9 - Mac OS X"), [8.5, 9, 10])
        XCTAssertEqual(GardenSystem.groups(in: "Mac OS 9 (updated 2012)"), [9])
        XCTAssertEqual(GardenSystem.groups(in: ""), [])
        XCTAssertEqual(GardenArchitecture.all(in: "68k PPC"), [.m68k, .ppc])
        XCTAssertEqual(GardenArchitecture.all(in: "PPC (Carbonized)"), [.carbon])
        XCTAssertEqual(GardenArchitecture.all(in: "PPC x86 (Intel:Mac)"), [.ppc, .intel])
        XCTAssertNil(GardenPageInfo(architecture: "", files: [""]))
        XCTAssertEqual(GardenPageInfo(architecture: "68k PPC", files: ["System 7 - Mac OS 9"])?.summary,
                       "68K and PowerPC · System 7 to Mac OS 9")
    }

    func testPageVerdicts() throws {
        let quadra = GardenTarget(processor: .m68k, system: 8)
        let mixed = try XCTUnwrap(GardenPageInfo(architecture: "68k PPC", files: ["System 7.0 - 7.6", "Mac OS 9"]))
        XCTAssertEqual(mixed.verdict(for: quadra), .partly)
        XCTAssertEqual(mixed.verdict(for: GardenTarget(processor: .powerPC, system: 9)), .all)
        let carbon = try XCTUnwrap(GardenPageInfo(architecture: "PPC", files: ["Mac OS X"]))
        XCTAssertEqual(carbon.verdict(for: quadra), .no)
    }

    func testWebsiteSearchAddress() {
        XCTAssertEqual(GardenBrowser.searchURL(for: " dark castle ")?.absoluteString,
                       "https://macintoshgarden.org/search/node/dark%20castle")
        XCTAssertEqual(GardenBrowser.searchURL(for: "a/b?c")?.absoluteString,
                       "https://macintoshgarden.org/search/node/a%2Fb%3Fc")
        XCTAssertNil(GardenBrowser.searchURL(for: "   "))
    }

    func testOnlyRealFilesBecomeDownloads() {
        let file = URL(string: "https://old.mac.gdn/games/x.hqx?expires=1")
        func keep(_ url: URL?, _ status: Int, _ type: String?, _ disposition: String? = nil, canShow: Bool = true) -> Bool {
            GardenBrowser.isSoftware(url: url, status: status, mimeType: type, disposition: disposition, canShow: canShow)
        }
        XCTAssertTrue(keep(file, 200, "text/plain"))
        XCTAssertFalse(keep(file, 403, "text/html"))
        XCTAssertFalse(keep(file, 200, "text/html"))
        XCTAssertTrue(keep(URL(string: "https://macintoshgarden.org/get"), 200, "application/octet-stream", canShow: false))
        XCTAssertTrue(keep(URL(string: "https://macintoshgarden.org/get"), 200, "text/plain", "attachment; filename=a.sit"))
        XCTAssertFalse(keep(URL(string: "https://macintoshgarden.org/apps/x"), 200, "text/html"))
    }

    func testRedirectsStayOnTheGardensOwnHosts() {
        XCTAssertTrue(GardenBrowser.isGardenHost("US.mac.gdn"))
        XCTAssertTrue(GardenBrowser.isGardenHost("macintoshgarden.org"))
        XCTAssertFalse(GardenBrowser.isGardenHost("notmac.gdn"))
        XCTAssertFalse(GardenBrowser.isGardenHost("mac.gdn.example.com"))
    }
}

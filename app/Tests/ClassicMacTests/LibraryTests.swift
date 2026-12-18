import XCTest
@testable import ClassicMac

final class LibraryTests: XCTestCase {
    private func machine(_ id: String, family: MachineFamily = .powerMacG4, name: String? = nil,
                         osVersion: String = "9.2.2", summary: String? = nil) -> DownloadableMachine {
        DownloadableMachine(id: id, name: name ?? id, summary: summary ?? "Summary of \(id)", osVersion: osVersion,
                            minimumAppVersion: "3.0.0",
                            archiveURL: URL(string: "https://example.com/\(id).tar.gz")!,
                            archiveBytes: 1_000, installedBytes: 2_000, sha256: String(repeating: "a", count: 64),
                            machineFamily: family)
    }

    func testCuratedEditionsLeadAndOlderVersionsHide() {
        let machines = [
            machine("copland-d11e4-activities-v3", family: .powerMac7500),
            machine("os922-deluxe-v5"),
            machine("os922-deluxe-v6"),
            machine("mac-os-9.2.1-ati-32gb-v4"),
            machine("os922-superdeluxe-v2"),
            machine("os922-mega-deluxe-v7"),
            machine("future-edition", name: "A Future Mac"),
        ]
        let current = LibraryEntry.entries(from: machines, includeOlder: false).map(\.id)
        XCTAssertEqual(current, ["os922-mega-deluxe-v7", "os922-superdeluxe-v2", "os922-deluxe-v6",
                                 "mac-os-9.2.1-ati-32gb-v4", "copland-d11e4-activities-v3",
                                 "future-edition"])
        let all = LibraryEntry.entries(from: machines, includeOlder: true).map(\.id)
        XCTAssertEqual(all.last, "os922-deluxe-v5")
    }

    func testMegaDeluxeUsesCurrentCatalogDetails() throws {
        let entries = LibraryEntry.entries(from: [
            machine("os922-mega-deluxe-v7"),
            machine("os922-mega-deluxe-v9", summary: "158 titles in eight Launcher tabs")
        ], includeOlder: false)
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.versionLabel, "v9")
        XCTAssertTrue(entry.matches(query: "Mega Deluxe v9", category: .all))
        XCTAssertEqual(entry.description, "158 titles in eight Launcher tabs")
        XCTAssertNil(entry.contentEdition)
        XCTAssertEqual(entry.graphicsCard, .atiRadeon)
    }

    func testEditionMetadataAndFallbacks() {
        let deluxe = LibraryEntry(machine: machine("os922-deluxe-v6"), edition: LibraryEdition.edition(for: "os922-deluxe-v6"))
        XCTAssertEqual(deluxe.title, "Mac OS 9.2.2 Deluxe")
        XCTAssertEqual(deluxe.versionLabel, "v6")
        XCTAssertEqual(deluxe.graphicsCard, .atiRadeon)
        XCTAssertEqual(deluxe.edition?.contents.flatMap(\.items).filter { !$0.contains("After Dark") }.count ?? 0 >= 16, true)

        let full921 = LibraryEntry(machine: machine("os921-full-v5", osVersion: "9.2.1"), edition: nil)
        XCTAssertEqual(full921.title, "Mac OS 9.2.1 (Full)")
        XCTAssertEqual(full921.graphicsCard, .atiRadeon)

        let unknown = LibraryEntry(machine: machine("future-edition", name: "A Future Mac"), edition: nil)
        XCTAssertEqual(unknown.title, "A Future Mac")
        XCTAssertEqual(unknown.osLabel, "Mac OS 9.2.2")
        XCTAssertEqual(unknown.graphicsCard, .standard)
        XCTAssertNil(unknown.versionLabel)

        // Copland never gets the ATI card, whatever an edition says.
        let copland = LibraryEntry(machine: machine("copland-d11e4-activities-v3", family: .powerMac7500),
                                   edition: LibraryEdition.edition(for: "copland-d11e4-activities-v3"))
        XCTAssertEqual(copland.graphicsCard, .standard)
    }

    func testSuperDeluxeListsAllFiftyFourGames() {
        let edition = LibraryEdition.edition(for: "os922-superdeluxe-v2")!
        let games = edition.contents.filter { !["Productivity", "Utilities"].contains($0.category) }
        XCTAssertEqual(games.flatMap(\.items).count, 54)
    }

    func testNewCatalogRevisionsMatchByFamilyAndKeepLiveCatalogDescriptions() {
        for id in ["os922-deluxe-v11", "os922-superdeluxe-v8", "os922-mega-deluxe-v7", "mac-os-9.2.1-ati-32gb-v5"] {
            let entry = LibraryEntry(machine: machine(id), edition: LibraryEdition.edition(for: id))
            XCTAssertNotNil(entry.edition)
            XCTAssertEqual(entry.description, "Summary of \(id)")
            XCTAssertEqual(entry.graphicsCard, .atiRadeon)
        }
        let clean921 = LibraryEdition.edition(for: "mac-os-9.2.1-ati-32gb-v4")!
        XCTAssertTrue(clean921.notes.contains { $0.contains("1920 × 1440") && $0.contains("live window resizing") })
    }

    func testRetroBoot320EditionsCopyAndBaselines() {
        let deluxe = LibraryEdition.edition(for: "os922-deluxe-v10")!
        XCTAssertEqual(deluxe.baselineVersion, 10)
        XCTAssertFalse(deluxe.notes.joined(separator: "\n").contains("Deluxe Read Me"))
        XCTAssertFalse(deluxe.contents.flatMap(\.items).contains("ACTION GoMac and Menus"))
        XCTAssertTrue(deluxe.contents.flatMap(\.items).contains("ACTION GoMac"))
        let deluxeEntry = LibraryEntry(machine: machine("os922-deluxe-v10"), edition: deluxe)
        XCTAssertEqual(deluxeEntry.description, deluxe.description)

        let superDeluxe = LibraryEdition.edition(for: "os922-superdeluxe-v7")!
        XCTAssertEqual(superDeluxe.baselineVersion, 7)
        XCTAssertFalse(superDeluxe.contents.flatMap(\.items).contains("ACTION GoMac and Menus"))
        XCTAssertTrue(superDeluxe.contents.flatMap(\.items).contains("ACTION GoMac"))
        let superEntry = LibraryEntry(machine: machine("os922-superdeluxe-v7"), edition: superDeluxe)
        XCTAssertEqual(superEntry.description, superDeluxe.description)

        let mega = LibraryEdition.edition(for: "os922-mega-deluxe-v6")!
        XCTAssertEqual(mega.baselineVersion, 6)
        XCTAssertTrue(mega.tagline.contains("146 classic games, creative apps, and utilities across 8 Launcher tabs"))
        XCTAssertTrue(mega.description.contains("146 classic games, creative apps, and utilities across 8 Launcher tabs"))
        XCTAssertFalse(mega.description.contains("111"))
        XCTAssertFalse(mega.contents.flatMap(\.items).contains("ACTION GoMac and Menus"))
        XCTAssertTrue(mega.contents.flatMap(\.items).contains("ACTION GoMac"))
        let megaEntry = LibraryEntry(machine: machine("os922-mega-deluxe-v6"), edition: mega)
        XCTAssertEqual(megaEntry.tagline, mega.tagline)

        let highlighted = DownloadableMachine(
            id: "custom-edition-v1", name: "Custom Edition", summary: "A custom edition.",
            osVersion: "9.2.2", minimumAppVersion: "4.8.1",
            archiveURL: URL(string: "https://example.com/custom.tar.gz")!,
            archiveBytes: 1_000, installedBytes: 2_000,
            sha256: String(repeating: "a", count: 64),
            tags: ["productivity"], highlights: ["Includes AppleWorks 6"]
        )
        let customEntry = LibraryEntry(machine: highlighted, edition: nil)
        XCTAssertTrue(customEntry.matches(query: "AppleWorks", category: .macOS9))
        XCTAssertTrue(customEntry.matches(query: "productivity", category: .macOS9))
    }
}

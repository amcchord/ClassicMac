import Foundation

// Whether a title on the Macintosh Garden should run on one of the person's
// Macs. These are hints from what the title's page says, not promises: what a
// page leaves out never rules a title out.

enum GardenArchitecture: Int, Comparable, Sendable {
    case m68k, ppc, carbon, intel, appleSilicon

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// The processors in an "Architecture:" line such as "68k PPC".
    static func all(in text: String) -> [GardenArchitecture] {
        var rest = text.lowercased()
        var found: [GardenArchitecture] = []
        if rest.contains("68k") { found.append(.m68k) }
        if rest.contains("carbon") {
            found.append(.carbon)
            rest = rest.replacingOccurrences(of: #"ppc\s*\(carbon[^)]*\)"#, with: "", options: .regularExpression)
        }
        if rest.contains("ppc") || rest.contains("powerpc") { found.append(.ppc) }
        if rest.contains("x86") || rest.contains("intel") || rest.contains("x64") { found.append(.intel) }
        if rest.contains("arm") { found.append(.appleSilicon) }
        return found.sorted()
    }
}

/// The Garden's own system groups: 1 (System 1 to 5), 6, 7, 8, 8.5, 9 and 10
/// (Mac OS X).
enum GardenSystem {
    /// The group for a version such as "7.5.5", "8.6" or "9.2.2".
    static func group(forVersion version: String) -> Double? {
        let digits = version.drop { !$0.isNumber }.prefix { $0.isNumber || $0 == "." }
        let parts = digits.split(separator: ".").compactMap { Int($0) }
        guard let major = parts.first, major >= 1 else { return nil }
        switch major {
        case 1..<6: return 1
        case 6, 7, 9: return Double(major)
        case 8: return parts.count > 1 && parts[1] >= 5 ? 8.5 : 8
        default: return 10
        }
    }

    /// The groups in a "For System 7.0 - Mac OS 9" line.
    static func groups(in text: String) -> [Double] {
        guard let pattern = try? NSRegularExpression(pattern: #"os\s*x\b|\d+(?:\.\d+)*"#, options: .caseInsensitive) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        let found = pattern.matches(in: text, range: range).compactMap { match -> Double? in
            guard let place = Range(match.range, in: text) else { return nil }
            let word = String(text[place])
            guard word.first?.isNumber == true else { return 10 }
            // A year or a size isn't a system version.
            guard let major = Int(word.prefix { $0.isNumber }), major < 40 else { return nil }
            return group(forVersion: word)
        }
        return Set(found).sorted()
    }

    static func name(_ group: Double) -> String {
        switch group {
        case ..<6: return "System 1–5"
        case ..<8: return "System \(Int(group))"
        case 8.5: return "Mac OS 8.5"
        case 10...: return "Mac OS X"
        default: return "Mac OS \(Int(group))"
        }
    }
}

/// What one Mac can run.
struct GardenTarget: Hashable, Sendable {
    enum Processor: Hashable, Sendable { case m68k, powerPC }

    let processor: Processor
    let system: Double

    func mayRun(systems: [Double], architectures: [GardenArchitecture]) -> Bool {
        if let oldest = systems.min() {
            guard system >= 10 ? systems.contains(10) : oldest <= system else { return false }
        }
        guard !architectures.isEmpty else { return true }
        let m68k = architectures.contains(.m68k)
        switch processor {
        case .m68k: return m68k
        // Mac OS 8 and 9 run 68K software on PowerPC themselves.
        case .powerPC: return architectures.contains(.ppc) || architectures.contains(.carbon) || (m68k && system < 10)
        }
    }
}

extension GardenTarget {
    /// What this Mac can run, or nil for a Pippin or Copland.
    init?(vm: VMConfig, osVersion: String?) {
        let known = osVersion.flatMap { GardenSystem.group(forVersion: $0) }
        switch vm.machineFamily {
        case .quadra800: self.init(processor: .m68k, system: known ?? 8)
        case .powerMacG4: self.init(processor: .powerPC, system: known ?? (vm.useVirtioDisk ? 8.5 : 9))
        case .powerMacOSX, .powerMacG5: self.init(processor: .powerPC, system: 10)
        case .powerMac7500, .pippin, .compact68k, .oldworldPpc, .windowsPC: return nil
        }
    }
}

/// What a title's page says it needs: the "Architecture:" line, and the "For
/// System 7.0 - Mac OS 9" line under each download.
struct GardenPageInfo: Equatable, Sendable {
    enum Verdict: Equatable, Sendable { case all, partly, no }

    let architectures: [GardenArchitecture]
    /// The systems each download names; empty when it names none.
    let files: [[Double]]

    init?(architecture: String, files: [String]) {
        architectures = GardenArchitecture.all(in: architecture)
        self.files = files.map { GardenSystem.groups(in: $0) }
        if architectures.isEmpty && self.files.allSatisfy(\.isEmpty) { return nil }
    }

    func verdict(for target: GardenTarget) -> Verdict {
        let downloads: [[Double]] = files.isEmpty ? [[]] : files
        let answers = downloads.map { target.mayRun(systems: $0, architectures: architectures) }
        if answers.allSatisfy({ $0 }) { return .all }
        return answers.contains(true) ? .partly : .no
    }

    /// For example "68K and PowerPC · System 7 to Mac OS 9".
    var summary: String {
        var processors: [String] = []
        if architectures.contains(.m68k) { processors.append("68K") }
        if architectures.contains(.ppc) || architectures.contains(.carbon) { processors.append("PowerPC") }
        if processors.isEmpty && !architectures.isEmpty { processors.append("Not for classic Macs") }
        var parts = processors.isEmpty ? [] : [processors.joined(separator: " and ")]
        let systems = files.flatMap { $0 }
        if let first = systems.min(), let last = systems.max() {
            parts.append(first == last ? GardenSystem.name(first) : "\(GardenSystem.name(first)) to \(GardenSystem.name(last))")
        }
        return parts.joined(separator: " · ")
    }
}

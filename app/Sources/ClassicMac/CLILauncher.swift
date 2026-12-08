import AppKit
import CMachineArchive
import CryptoKit
import Darwin
import Foundation
import PlatinumKit
import SwiftUI

enum CLIScaleMode: String, Equatable, CaseIterable {
    case sharp
    case oneX = "1x"
    case twoX = "2x"
    case fit

    init?(cliValue: String) {
        switch cliValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "sharp": self = .sharp
        case "1x": self = .oneX
        case "2x": self = .twoX
        case "fit": self = .fit
        default: return nil
        }
    }

    var guestDisplayScale: GuestDisplayScale {
        switch self {
        case .sharp: return .sharp
        case .oneX: return .oneX
        case .twoX: return .twoX
        case .fit: return .fit
        }
    }
}

struct CLISessionOverrides: Equatable {
    var cdImagePath: String?
    var bootFromCD: Bool?
    var pippinROMPath: String?
    var pippinVideoOut: PippinVideoOut?
    var ramMB: Int?
    var sharedFolderPath: String?
    var scaleMode: CLIScaleMode?
    var forceBrowserDisplayOff: Bool = false

    var hasMediaOrBootOverride: Bool {
        cdImagePath != nil || bootFromCD != nil
    }

    func applying(to base: VMConfig) throws -> VMConfig {
        var copy = base
        if let pippinROMPath {
            guard copy.machineFamily == .pippin else {
                throw CLILaunchError.usage("--rom can only be used with Apple / Bandai Pippin machines.")
            }
            let romURL = URL(fileURLWithPath: pippinROMPath)
            do {
                _ = try PippinMachine.validateROM(at: romURL)
            } catch {
                throw CLILaunchError.runtime(error.localizedDescription)
            }
            copy.pippinROMPath = romURL.path
        }
        if let pippinVideoOut {
            guard copy.machineFamily == .pippin else {
                throw CLILaunchError.usage("--video-out can only be used with Apple / Bandai Pippin machines.")
            }
            copy.pippinVideoOut = pippinVideoOut
        }
        if let ramMB {
            guard ramMB > 0 else {
                throw CLILaunchError.usage("--ram must be a positive integer in MB.")
            }
            copy.ramMB = ramMB
        }
        if let sharedFolderPath {
            guard copy.machineFamily.supportsSharedFolder else {
                throw CLILaunchError.usage("--shared-folder is not supported for \(copy.machineFamily.label).")
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: sharedFolderPath, isDirectory: &isDir), isDir.boolValue else {
                throw CLILaunchError.runtime("Shared folder does not exist or is not a directory: \(sharedFolderPath)")
            }
            copy.sharedFolderPath = sharedFolderPath
        }
        if let cdImagePath {
            guard copy.machineFamily != .powerMac7500 else {
                throw CLILaunchError.usage("--cd cannot be used with Copland (Power Mac 7500).")
            }
            copy.cdImagePath = cdImagePath
        }
        if let explicitBoot = bootFromCD {
            if explicitBoot && (copy.cdImagePath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                throw CLILaunchError.usage("--boot-cd requires a CD or disc image.")
            }
            copy.bootFromCD = explicitBoot
        } else if cdImagePath != nil {
            copy.bootFromCD = (copy.machineFamily == .pippin)
        }
        if forceBrowserDisplayOff {
            copy.useBrowserDisplay = false
        }
        copy.sanitize()
        return copy
    }
}

struct CLILaunchRequest: Equatable {
    var machineSelector: String?
    var family: MachineFamily?
    var rawDiscPath: String?
    var bootFromCD: Bool?
    var pippinROMPath: String?
    var pippinVideoOut: PippinVideoOut?
    var ramMB: Int?
    var sharedFolderPath: String?
    var scaleMode: CLIScaleMode?
    var fullScreen: Bool = false
    var windowed: Bool = false
    var keepOpen: Bool = false
    var forceExit: Bool = false
}

enum CLIParseResult: Equatable {
    case gui(openBundleURL: URL?)
    case help
    case version
    case listMachines
    case launch(CLILaunchRequest)
}

enum CLILaunchError: LocalizedError, Equatable {
    case usage(String)
    case runtime(String)

    var errorDescription: String? {
        switch self {
        case .usage(let msg), .runtime(let msg): return msg
        }
    }
}

struct CLIResolvedMachine {
    var config: VMConfig
    var isInLibrary: Bool
}

enum CLILauncher {
    static let discExtensions: Set<String> = [
        "iso", "img", "toast", "cdr", "bin", "cue", "raw", "zip",
    ]

    static var appVersionString: String {
        if let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return v
        }
        return "5.4.1"
    }

    static func canonicalFamily(for raw: String) -> MachineFamily? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "pippin", "applepippin", "bandaipippin":
            return .pippin
        case "powermacg4", "powermac", "ppc", "g4", "mac99", "os9":
            return .powerMacG4
        case "powermacosx", "osx", "macosx":
            return .powerMacOSX
        case "powermacg5", "g5", "ppc64":
            return .powerMacG5
        case "quadra800", "quadra", "q800", "68k":
            return .quadra800
        case "powermac7500", "copland", "7500", "pm7500":
            return .powerMac7500
        default:
            return nil
        }
    }

    static func isDiscImagePath(_ path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return discExtensions.contains(ext)
    }

    static func isClassicBundlePath(_ path: String) -> Bool {
        URL(fileURLWithPath: path).pathExtension.lowercased() == VMConfig.packageExtension
    }

    static func isClassicConfigJsonPath(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        return url.lastPathComponent.lowercased() == "config.json"
            && url.deletingLastPathComponent().pathExtension.lowercased() == VMConfig.packageExtension
    }

    static func resolveFilesystemPath(_ raw: String, currentDirectory: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("file://"), let url = URL(string: value), url.isFileURL {
            value = url.path
        }
        let expanded = (value as NSString).expandingTildeInPath
        let base = URL(fileURLWithPath: currentDirectory, isDirectory: true)
        return URL(fileURLWithPath: expanded, relativeTo: base).standardizedFileURL.path
    }

    private static func isLaunchServicesIgnoredFlag(_ arg: String) -> Bool {
        if arg.hasPrefix("-psn_") { return true }
        return arg.hasPrefix("-Apple") || arg.hasPrefix("-NS")
    }

    static func parse(
        arguments: [String],
        currentDirectory: String = FileManager.default.currentDirectoryPath
    ) throws -> CLIParseResult {
        var req = CLILaunchRequest()
        var directLaunch = false
        var bareBundleURL: URL?
        var afterDoubleDash = false
        var index = 1

        func takeValue(option: String, inline: String?) throws -> String {
            if let inline {
                return inline
            }
            guard index + 1 < arguments.count else {
                throw CLILaunchError.usage("Missing value for \(option).")
            }
            index += 1
            return arguments[index]
        }

        func setFamily(_ fam: MachineFamily) throws {
            if let existing = req.family, existing != fam {
                throw CLILaunchError.usage("Multiple machine families specified.")
            }
            req.family = fam
            directLaunch = true
        }

        while index < arguments.count {
            let arg = arguments[index]
            if !afterDoubleDash && arg == "--" {
                afterDoubleDash = true
                index += 1
                continue
            }

            if !afterDoubleDash && isLaunchServicesIgnoredFlag(arg) {
                if arg.hasPrefix("-Apple") || arg.hasPrefix("-NS"),
                   index + 1 < arguments.count {
                    let next = arguments[index + 1]
                    if !next.hasPrefix("-"),
                       !isClassicBundlePath(next),
                       !isClassicConfigJsonPath(next),
                       !isDiscImagePath(next) {
                        index += 1
                    }
                }
                index += 1
                continue
            }

            if !afterDoubleDash && arg.hasPrefix("-") && arg != "-" {
                let name: String
                let inlineValue: String?
                if arg.hasPrefix("--"), let eq = arg.firstIndex(of: "=") {
                    name = String(arg[..<eq])
                    inlineValue = String(arg[arg.index(after: eq)...])
                } else {
                    name = arg
                    inlineValue = nil
                }

                switch name {
                case "-h", "--help":
                    return .help
                case "--version":
                    return .version
                case "--list-machines":
                    return .listMachines
                case "-l", "--launch":
                    if inlineValue != nil { throw CLILaunchError.usage("\(name) does not take a value.") }
                    directLaunch = true
                case "-f", "--fullscreen":
                    if inlineValue != nil { throw CLILaunchError.usage("\(name) does not take a value.") }
                    req.fullScreen = true
                    directLaunch = true
                case "--windowed":
                    if inlineValue != nil { throw CLILaunchError.usage("\(name) does not take a value.") }
                    req.windowed = true
                    directLaunch = true
                case "--keep-open":
                    if inlineValue != nil { throw CLILaunchError.usage("\(name) does not take a value.") }
                    req.keepOpen = true
                    directLaunch = true
                case "--force-exit":
                    if inlineValue != nil { throw CLILaunchError.usage("\(name) does not take a value.") }
                    req.forceExit = true
                    directLaunch = true
                case "--boot-cd":
                    if inlineValue != nil { throw CLILaunchError.usage("\(name) does not take a value.") }
                    if req.bootFromCD == false {
                        throw CLILaunchError.usage("--boot-cd and --no-boot-cd cannot be used together.")
                    }
                    req.bootFromCD = true
                    directLaunch = true
                case "--no-boot-cd":
                    if inlineValue != nil { throw CLILaunchError.usage("\(name) does not take a value.") }
                    if req.bootFromCD == true {
                        throw CLILaunchError.usage("--boot-cd and --no-boot-cd cannot be used together.")
                    }
                    req.bootFromCD = false
                    directLaunch = true
                case "-m", "--machine":
                    let val = try takeValue(option: name, inline: inlineValue)
                    guard !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw CLILaunchError.usage("Missing value for \(name).")
                    }
                    if req.machineSelector != nil {
                        throw CLILaunchError.usage("Multiple machine targets specified.")
                    }
                    req.machineSelector = val
                    directLaunch = true
                case "--family":
                    let val = try takeValue(option: name, inline: inlineValue)
                    guard let fam = canonicalFamily(for: val) else {
                        throw CLILaunchError.usage("Unknown machine family: \(val)")
                    }
                    try setFamily(fam)
                case "--pippin":
                    if inlineValue != nil { throw CLILaunchError.usage("\(name) does not take a value.") }
                    try setFamily(.pippin)
                case "--ppc", "--powermac", "--g4":
                    if inlineValue != nil { throw CLILaunchError.usage("\(name) does not take a value.") }
                    try setFamily(.powerMacG4)
                case "--osx":
                    if inlineValue != nil { throw CLILaunchError.usage("\(name) does not take a value.") }
                    try setFamily(.powerMacOSX)
                case "--g5":
                    if inlineValue != nil { throw CLILaunchError.usage("\(name) does not take a value.") }
                    try setFamily(.powerMacG5)
                case "--quadra":
                    if inlineValue != nil { throw CLILaunchError.usage("\(name) does not take a value.") }
                    try setFamily(.quadra800)
                case "--copland":
                    if inlineValue != nil { throw CLILaunchError.usage("\(name) does not take a value.") }
                    try setFamily(.powerMac7500)
                case "--cd", "--disc":
                    let val = try takeValue(option: name, inline: inlineValue)
                    guard !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw CLILaunchError.usage("Missing path for \(name).")
                    }
                    if req.rawDiscPath != nil {
                        throw CLILaunchError.usage("Multiple disc images specified.")
                    }
                    req.rawDiscPath = resolveFilesystemPath(val, currentDirectory: currentDirectory)
                    directLaunch = true
                case "--rom":
                    let val = try takeValue(option: name, inline: inlineValue)
                    guard !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw CLILaunchError.usage("Missing path for \(name).")
                    }
                    req.pippinROMPath = resolveFilesystemPath(val, currentDirectory: currentDirectory)
                    directLaunch = true
                case "--video-out":
                    let val = try takeValue(option: name, inline: inlineValue)
                    guard let mode = PippinVideoOut(rawValue: val.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
                        throw CLILaunchError.usage("Invalid --video-out '\(val)'. Expected ntsc, pal, or vga.")
                    }
                    req.pippinVideoOut = mode
                    directLaunch = true
                case "--ram":
                    let val = try takeValue(option: name, inline: inlineValue)
                    guard let mb = Int(val.trimmingCharacters(in: .whitespacesAndNewlines)), mb > 0 else {
                        throw CLILaunchError.usage("Invalid --ram '\(val)'. Expected a positive integer in MB.")
                    }
                    req.ramMB = mb
                    directLaunch = true
                case "--shared-folder":
                    let val = try takeValue(option: name, inline: inlineValue)
                    guard !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw CLILaunchError.usage("Missing path for \(name).")
                    }
                    req.sharedFolderPath = resolveFilesystemPath(val, currentDirectory: currentDirectory)
                    directLaunch = true
                case "--scale":
                    let val = try takeValue(option: name, inline: inlineValue)
                    guard let mode = CLIScaleMode(cliValue: val) else {
                        throw CLILaunchError.usage("Invalid --scale '\(val)'. Expected sharp, 1x, 2x, or fit.")
                    }
                    req.scaleMode = mode
                    directLaunch = true
                default:
                    throw CLILaunchError.usage("Unknown option: \(arg)")
                }
                index += 1
                continue
            }

            // Positional argument
            let resolved = resolveFilesystemPath(arg, currentDirectory: currentDirectory)
            if isClassicConfigJsonPath(resolved) {
                if req.machineSelector != nil {
                    throw CLILaunchError.usage("Multiple machine targets specified.")
                }
                req.machineSelector = URL(fileURLWithPath: resolved).deletingLastPathComponent().path
                directLaunch = true
            } else if isClassicBundlePath(resolved) {
                if req.machineSelector != nil {
                    throw CLILaunchError.usage("Multiple machine targets specified.")
                }
                let bundleURL = URL(fileURLWithPath: resolved)
                req.machineSelector = bundleURL.path
                bareBundleURL = bundleURL
            } else if isDiscImagePath(resolved) {
                if req.rawDiscPath != nil {
                    throw CLILaunchError.usage("Multiple disc images specified.")
                }
                req.rawDiscPath = resolved
                directLaunch = true
            } else {
                throw CLILaunchError.usage(
                    "Unexpected argument '\(arg)'. Pass a .classic bundle, .classic/config.json, a disc image (.iso/.bin/.cue/.zip/.toast/.cdr/.img/.raw), or use --machine."
                )
            }
            index += 1
        }

        if req.fullScreen && req.windowed {
            throw CLILaunchError.usage("--fullscreen and --windowed cannot be used together.")
        }

        if !directLaunch {
            return .gui(openBundleURL: bareBundleURL)
        }
        return .launch(req)
    }

    static var usageText: String {
        """
        ClassicMac \(appVersionString) — Command-line & Frontend Launcher

        Usage:
          ClassicMac [options] [Machine.classic | Machine.classic/config.json] [disc-image]
          ClassicMac --list-machines
          ClassicMac --help | --version

        Options:
          -l, --launch                 Direct-launch mode (no Home window; exit when VM stops)
          -f, --fullscreen             Start directly in Full Screen mode (implies --launch)
              --windowed               Start in windowed mode
          -m, --machine <target>       Target .classic path, config.json, UUID, or machine name
              --family <family>        pippin | powerMacG4 | powerMacOSX | powerMacG5 | quadra800 | powerMac7500
              --pippin                 Shorthand for --family pippin
              --ppc, --powermac, --g4  Shorthand for --family powerMacG4
              --osx                    Shorthand for --family powerMacOSX
              --g5                     Shorthand for --family powerMacG5
              --quadra                 Shorthand for --family quadra800
              --copland                Shorthand for --family powerMac7500 (macOS only)
              --cd, --disc <path>      Session-only CD/disc (.iso/.img/.toast/.cdr/.bin/.cue/.raw/.zip)
              --boot-cd / --no-boot-cd Override bootFromCD for this session only
              --rom <path>             Session-only 4 MB Pippin Kinka ROM override
              --video-out <mode>       Session-only Pippin video mode: ntsc | pal | vga
              --ram <MB>               Session-only RAM override (clamped to machine family limits)
              --shared-folder <dir>    Session-only host shared folder (macOS/Linux)
              --scale <mode>           Session-only guest scale: sharp | 1x | 2x | fit
              --keep-open              Keep ClassicMac open after the guest exits
              --force-exit             Force-stop QEMU immediately when closing in direct-launch mode
              --list-machines          Print machines in your library and exit
              --version                Print ClassicMac version and exit
          -h, --help                   Show this help and exit

        LaunchBox / Frontend Examples:
          Apple / Bandai Pippin (ROMs = .iso / .cue / .bin / .zip):
            ClassicMac --launch --fullscreen --pippin --cd "/path/to/Game.zip"

          PowerPC Mac (Mac OS 9 with ATI 3D, ROMs = game CD images):
            ClassicMac --launch --fullscreen --machine "Mac OS 9.2" --cd "/path/to/Game.iso"

          Per-game .classic bundle (import Machine.classic/config.json in LaunchBox):
            ClassicMac --launch --fullscreen "/path/to/Game.classic/config.json"
        """
    }

    static func formatMachineList(_ machines: [VMConfig]) -> String {
        if machines.isEmpty {
            return "No machines in ClassicMac library.\n"
        }
        return machines.map { vm in
            "\(vm.name)\t\(vm.machineFamily.rawValue)\t\(vm.id.uuidString)\t\(vm.folder.path)"
        }.joined(separator: "\n") + "\n"
    }

    @MainActor
    static func resolveTargetMachine(
        for request: CLILaunchRequest,
        store: VMStore,
        currentDirectory: String = FileManager.default.currentDirectoryPath,
        defaultLibraryDir: URL = AppPaths.defaultLibraryDir
    ) throws -> CLIResolvedMachine {
        if let rawSelector = request.machineSelector {
            let trimmed = rawSelector.trimmingCharacters(in: .whitespacesAndNewlines)
            var candidatePath = resolveFilesystemPath(trimmed, currentDirectory: currentDirectory)
            if isClassicConfigJsonPath(candidatePath) {
                candidatePath = URL(fileURLWithPath: candidatePath).deletingLastPathComponent().path
            }
            let looksLikePath = trimmed.contains("/") || trimmed.contains("\\")
                || trimmed.lowercased().hasPrefix("file://")
                || trimmed.lowercased().hasSuffix(".classic")
                || trimmed.lowercased().hasSuffix("config.json")

            var matched: VMConfig?
            var inLibrary = false
            let fm = FileManager.default
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidatePath, isDirectory: &isDir), isDir.boolValue,
               isClassicBundlePath(candidatePath) {
                let targetURL = URL(fileURLWithPath: candidatePath).standardizedFileURL
                let resolvedTarget = targetURL.resolvingSymlinksInPath().path
                if let existing = store.vms.first(where: {
                    $0.folder.standardizedFileURL.resolvingSymlinksInPath().path == resolvedTarget
                }) {
                    matched = existing
                    inLibrary = true
                } else {
                    guard let loaded = store.loadBundleConfig(at: targetURL) else {
                        throw CLILaunchError.runtime(
                            "Could not load ClassicMac bundle at \(targetURL.path). Verify config.json is valid."
                        )
                    }
                    matched = loaded
                    inLibrary = false
                }
            } else if looksLikePath {
                throw CLILaunchError.runtime("Machine bundle not found: \(candidatePath)")
            } else if let uuid = UUID(uuidString: trimmed) {
                if let found = store.vms.first(where: { $0.id == uuid }) {
                    matched = found
                    inLibrary = true
                }
            } else {
                let nameMatches = store.vms.filter {
                    $0.name.compare(trimmed, options: [.caseInsensitive]) == .orderedSame
                }
                if nameMatches.count > 1 {
                    let choices = nameMatches.map { "\($0.name) (\($0.id.uuidString))" }.joined(separator: ", ")
                    throw CLILaunchError.runtime("Multiple machines named '\(trimmed)': \(choices). Specify a UUID or .classic path.")
                } else if let only = nameMatches.first {
                    matched = only
                    inLibrary = true
                } else {
                    let stemMatches = store.vms.filter {
                        $0.folder.deletingPathExtension().lastPathComponent
                            .compare(trimmed, options: [.caseInsensitive]) == .orderedSame
                    }
                    if stemMatches.count > 1 {
                        let choices = stemMatches.map { "\($0.folder.lastPathComponent) (\($0.id.uuidString))" }.joined(separator: ", ")
                        throw CLILaunchError.runtime("Multiple machine bundles match '\(trimmed)': \(choices). Specify a UUID or full path.")
                    } else if let only = stemMatches.first {
                        matched = only
                        inLibrary = true
                    }
                }
            }

            guard let resolved = matched else {
                throw CLILaunchError.runtime("No ClassicMac machine matched '\(rawSelector)'.")
            }
            if let expectedFamily = request.family, resolved.machineFamily != expectedFamily {
                throw CLILaunchError.runtime(
                    "Machine '\(resolved.name)' is \(resolved.machineFamily.label), which does not match --family \(expectedFamily.rawValue)."
                )
            }
            return CLIResolvedMachine(config: resolved, isInLibrary: inLibrary)
        }

        if let family = request.family {
            let matches = store.vms.filter { $0.machineFamily == family }
            if let preferred = matches.first(where: {
                $0.name.compare(family.defaultName, options: [.caseInsensitive]) == .orderedSame
            }) ?? matches.first {
                return CLIResolvedMachine(config: preferred, isInLibrary: true)
            }
            if family == .pippin {
                let created = try autoCreatePippin(store: store, directory: defaultLibraryDir)
                return CLIResolvedMachine(config: created, isInLibrary: true)
            }
            throw CLILaunchError.runtime(
                "No \(family.label) machine was found in your library. Create one in ClassicMac or pass --machine <path.classic>."
            )
        }

        let launchable = store.vms.filter { $0.machineFamily != .powerMac7500 }
        if request.rawDiscPath != nil {
            if launchable.count == 1 {
                return CLIResolvedMachine(config: launchable[0], isInLibrary: true)
            }
            let families = Set(launchable.map(\.machineFamily))
            if families == [.pippin], let pippin = pickDefault(from: launchable, family: .pippin) {
                return CLIResolvedMachine(config: pippin, isInLibrary: true)
            }
            if families == [.powerMacG4], let g4 = pickDefault(from: launchable, family: .powerMacG4) {
                return CLIResolvedMachine(config: g4, isInLibrary: true)
            }
            if launchable.isEmpty {
                throw CLILaunchError.runtime(
                    "No machines are configured in your library. Pass --pippin to auto-create an Apple Pippin console, or create a machine in ClassicMac first."
                )
            }
            throw CLILaunchError.runtime(
                "Multiple machine models exist in your library. Specify --pippin, --ppc, or --machine <name|path|uuid>."
            )
        }

        if store.vms.count == 1 {
            return CLIResolvedMachine(config: store.vms[0], isInLibrary: true)
        }
        if store.vms.isEmpty {
            throw CLILaunchError.runtime(
                "No machines are configured in your ClassicMac library. Pass --machine <path.classic> or --pippin."
            )
        }
        throw CLILaunchError.runtime(
            "Multiple machines exist in your library. Specify --machine <name|path|uuid>, --family, or a .classic path."
        )
    }

    private static func pickDefault(from list: [VMConfig], family: MachineFamily) -> VMConfig? {
        list.first(where: { $0.name.compare(family.defaultName, options: [.caseInsensitive]) == .orderedSame })
            ?? list.first
    }

    @MainActor
    private static func autoCreatePippin(store: VMStore, directory: URL) throws -> VMConfig {
        let bundleURL = store.uniqueBundleURL(in: directory, name: MachineFamily.pippin.defaultName)
        let config = VMConfig(
            name: MachineFamily.pippin.defaultName,
            machineFamily: .pippin,
            ramMB: PippinMachine.defaultRAMMB,
            diskSizeGB: 0,
            cdImagePath: nil,
            bootFromCD: false,
            networking: false,
            sound: true,
            tabletInput: false,
            classicInputHelpers: false,
            pippinVideoOut: .ntsc,
            flashImageName: "flash.img",
            pippinControls: .defaultConfig,
            bundleURL: bundleURL
        )
        guard let created = store.createVM(config) else {
            let reason = store.lastError?.message ?? "Could not create Apple Pippin bundle."
            store.lastError = nil
            throw CLILaunchError.runtime(reason)
        }
        return created
    }

    static var defaultDiscCacheDir: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("ClassicMac/CLIDiscs", isDirectory: true)
    }

    static func needsDiscPreparation(at sourceURL: URL) -> Bool {
        let ext = sourceURL.pathExtension.lowercased()
        if ext == "zip" || ext == "cue" || ext == "bin" || ext == "raw" {
            return true
        }
        return PippinMachine.isRaw2352CDImage(at: sourceURL)
    }

    private static func fileStamp(for url: URL) throws -> String {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        let attrs = try FileManager.default.attributesOfItem(atPath: resolved.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let nanos = Int64((mtime * 1_000_000_000.0).rounded())
        return "\(resolved.path)|\(size)|\(nanos)"
    }

    private static func sanitizedCacheStem(for url: URL) -> String {
        let raw = url.deletingPathExtension().lastPathComponent
        let cleaned = raw.unicodeScalars.map { scalar -> Character in
            let c = Character(scalar)
            if c.isLetter || c.isNumber || c == "-" || c == "_" || c == "." {
                return c
            }
            return "_"
        }
        let str = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        return str.isEmpty ? "disc" : String(str.prefix(48))
    }

    static func cachedISOURL(for sourceURL: URL, cacheDir: URL = defaultDiscCacheDir) throws -> URL {
        var stamp = try fileStamp(for: sourceURL)
        if sourceURL.pathExtension.lowercased() == "cue" {
            let binURL = try PippinMachine.resolveBinURL(fromCueURL: sourceURL)
            stamp += "||" + (try fileStamp(for: binURL))
        }
        let digest = SHA256.hash(data: Data(stamp.utf8)).map { String(format: "%02x", $0) }.joined()
        let shortHash = String(digest.prefix(16))
        let stem = sanitizedCacheStem(for: sourceURL)
        return cacheDir.appendingPathComponent("\(stem)-\(shortHash).iso")
    }

    static func prepareDiscImage(
        at sourceURL: URL,
        cacheDir: URL = defaultDiscCacheDir,
        onProgress: ((Int64, Int64) -> Void)? = nil,
        shouldCancel: (() -> Bool)? = nil
    ) throws -> URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir), !isDir.boolValue else {
            throw CLILaunchError.runtime("Disc image not found: \(sourceURL.path)")
        }
        let ext = sourceURL.pathExtension.lowercased()
        guard discExtensions.contains(ext) else {
            throw CLILaunchError.usage("Unsupported disc image extension '.\(ext)'.")
        }

        if !needsDiscPreparation(at: sourceURL) {
            return sourceURL
        }

        let destURL = try cachedISOURL(for: sourceURL, cacheDir: cacheDir)
        if let attrs = try? fm.attributesOfItem(atPath: destURL.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           size >= 2048 {
            return destURL
        }

        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        final class Bridge {
            let onProgress: ((Int64, Int64) -> Void)?
            let shouldCancel: (() -> Bool)?
            init(onProgress: ((Int64, Int64) -> Void)?, shouldCancel: (() -> Bool)?) {
                self.onProgress = onProgress
                self.shouldCancel = shouldCancel
            }
        }

        let bridge = Bridge(onProgress: onProgress, shouldCancel: shouldCancel)
        let ptr = Unmanaged.passUnretained(bridge).toOpaque()
        let progressCB: CMProgressFn = { rawCtx, done, total in
            guard let rawCtx else { return }
            let ctx = Unmanaged<Bridge>.fromOpaque(rawCtx).takeUnretainedValue()
            ctx.onProgress?(done, total)
        }
        let cancelCB: CMCancelFn = { rawCtx in
            guard let rawCtx else { return false }
            let ctx = Unmanaged<Bridge>.fromOpaque(rawCtx).takeUnretainedValue()
            return ctx.shouldCancel?() ?? false
        }

        var errBuf = [CChar](repeating: 0, count: 512)
        let ok: Bool = sourceURL.path.withCString { srcCStr in
            destURL.path.withCString { isoCStr in
                if ext == "zip" {
                    return cm_extract_pippin_zip_to_iso(srcCStr, isoCStr, progressCB, cancelCB, ptr, &errBuf, errBuf.count)
                } else {
                    return cm_convert_raw_bin_to_iso(srcCStr, isoCStr, progressCB, cancelCB, ptr, &errBuf, errBuf.count)
                }
            }
        }
        if !ok {
            let message = String(decoding: errBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            throw CLILaunchError.runtime(message.isEmpty ? "Could not prepare disc image '\(sourceURL.lastPathComponent)'." : message)
        }
        return destURL
    }
}

@MainActor
final class CLILaunchController: ObservableObject {
    static let shared = CLILaunchController()

    private(set) var isActive = false
    private(set) var activeVMID: UUID?
    private(set) var keepOpen = false
    private(set) var forceExit = false
    private(set) var isStopping = false

    private var signalSources: [DispatchSourceSignal] = []
    private var pendingTerminateCompletion: (() -> Void)?
    private var didFinish = false

    func isManaging(_ id: UUID) -> Bool {
        isActive && activeVMID == id
    }

    func begin(request: CLILaunchRequest) {
        isActive = true
        keepOpen = request.keepOpen
        forceExit = request.forceExit
        didFinish = false
        isStopping = false

        installSignalHandlers()

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let resolved = try CLILauncher.resolveTargetMachine(for: request, store: VMStore.shared)
                if !resolved.isInLibrary {
                    VMStore.shared.registerTransient(resolved.config)
                }
                let preparedDiscPath: String?
                if let rawPath = request.rawDiscPath {
                    let srcURL = URL(fileURLWithPath: rawPath)
                    if CLILauncher.needsDiscPreparation(at: srcURL) {
                        preparedDiscPath = try await prepareDiscWithDialog(sourceURL: srcURL).path
                    } else {
                        preparedDiscPath = try CLILauncher.prepareDiscImage(at: srcURL).path
                    }
                } else {
                    preparedDiscPath = nil
                }

                let overrides = CLISessionOverrides(
                    cdImagePath: preparedDiscPath,
                    bootFromCD: request.bootFromCD,
                    pippinROMPath: request.pippinROMPath,
                    pippinVideoOut: request.pippinVideoOut,
                    ramMB: request.ramMB,
                    sharedFolderPath: request.sharedFolderPath,
                    scaleMode: request.scaleMode,
                    forceBrowserDisplayOff: request.fullScreen
                )

                // Validate overrides eagerly before starting.
                _ = try overrides.applying(to: resolved.config)

                self.activeVMID = resolved.config.id
                QEMUManager.shared.onMachineExited = { [weak self] id, succeeded, errorMessage in
                    self?.handleMachineExited(id: id, succeeded: succeeded, errorMessage: errorMessage)
                }

                let manager = QEMUManager.shared
                manager.start(resolved.config, sessionOverrides: overrides, fullScreen: request.fullScreen)

                if !manager.isRunning(resolved.config.id)
                    && manager.pendingMissingPippinROMVM == nil
                    && manager.pendingMissingG5GraphicsROMVM == nil {
                    if let err = manager.lastError {
                        self.reportAndExitFailure(err.message)
                    } else {
                        self.finishWithFailure()
                    }
                }
            } catch is CancellationError {
                self.finishWithExit(code: 1)
            } catch {
                self.reportAndExitFailure(error.localizedDescription)
            }
        }
    }

    private func installSignalHandlers() {
        guard signalSources.isEmpty else { return }
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.requestStop(force: false)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    func requestStopFromWindow() {
        requestStop(force: false)
    }

    func handleApplicationTerminate(completion: @escaping () -> Void) {
        pendingTerminateCompletion = completion
        requestStop(force: false)
    }

    private func requestStop(force: Bool) {
        guard isActive else { return }
        guard let id = activeVMID, QEMUManager.shared.isRunning(id) else {
            if let done = pendingTerminateCompletion {
                pendingTerminateCompletion = nil
                done()
            } else {
                finishWithExit(code: 0)
            }
            return
        }

        let shouldForce = force || forceExit || isStopping
        isStopping = true
        if shouldForce {
            QEMUManager.shared.forceStop(id)
        } else {
            QEMUManager.shared.stopDirect(id)
        }
    }

    private func handleMachineExited(id: UUID, succeeded: Bool, errorMessage: String?) {
        guard isActive, id == activeVMID else { return }
        activeVMID = nil
        isStopping = false

        if let done = pendingTerminateCompletion {
            pendingTerminateCompletion = nil
            done()
            return
        }

        if keepOpen {
            WindowManager.shared.showMain()
            return
        }

        if succeeded {
            finishWithExit(code: 0)
        } else if !WindowManager.shared.showingError && QEMUManager.shared.lastError == nil {
            if let errorMessage, !errorMessage.isEmpty {
                fputs("ClassicMac: \(errorMessage)\n", stderr)
            }
            finishWithExit(code: 1)
        }
        // Otherwise WindowManager will call finishWithFailure() when the error alert closes.
    }

    func finishWithFailure() {
        guard isActive, !keepOpen else { return }
        finishWithExit(code: 1)
    }

    func handleROMPromptCancelled(for vmID: UUID) {
        guard isActive, vmID == activeVMID, !QEMUManager.shared.isRunning(vmID) else { return }
        if !keepOpen {
            finishWithExit(code: 1)
        }
    }

    private func finishWithExit(code: Int32) {
        guard !didFinish else { return }
        didFinish = true
        exit(code)
    }

    private func reportAndExitFailure(_ message: String) {
        fputs("ClassicMac: \(message)\n", stderr)
        if keepOpen {
            WindowManager.shared.showMain()
            WindowManager.shared.presentError(AppError("Couldn't Launch Machine", message)) {}
            return
        }
        let nonInteractive = isatty(STDERR_FILENO) != 0
            || ProcessInfo.processInfo.environment["CLASSICMAC_NONINTERACTIVE"] != nil
        if nonInteractive {
            finishWithExit(code: 1)
            return
        }
        WindowManager.shared.presentError(AppError("Couldn't Launch Machine", message)) { [weak self] in
            self?.finishWithFailure()
        }
    }

    private func prepareDiscWithDialog(sourceURL: URL) async throws -> URL {
        final class CancelBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false

            func cancel() {
                lock.lock()
                value = true
                lock.unlock()
            }

            var isCancelled: Bool {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        final class ProgressState: ObservableObject {
            @Published var progress: Double = 0
            @Published var status: String = "Preparing disc image…"
        }

        struct DiscPrepView: View {
            @ObservedObject var state: ProgressState
            let filename: String
            let onCancel: () -> Void

            var body: some View {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Preparing \u{201C}\(filename)\u{201D}")
                        .platinumText(.emphasis)
                    Text(state.status)
                        .platinumText(.small)
                    ProgressView(value: state.progress)
                        .progressViewStyle(.linear)
                    HStack {
                        Spacer()
                        PlatinumButton("Cancel", action: onCancel)
                    }
                }
                .padding(16)
                .frame(width: 380)
                .background(Platinum.face.color)
            }
        }

        let state = ProgressState()
        let cancelBox = CancelBox()
        var dialog: PlatinumWindow?
        dialog = WindowManager.shared.presentDialog(
            title: "Preparing Disc",
            size: NSSize(width: 380, height: 144)
        ) { _ in
            DiscPrepView(state: state, filename: sourceURL.lastPathComponent) {
                cancelBox.cancel()
                dialog?.close()
            }
        }
        dialog?.onClose = {
            cancelBox.cancel()
        }

        defer {
            dialog?.onClose = nil
            dialog?.close()
        }

        let url = try await Task.detached(priority: .userInitiated) {
            try CLILauncher.prepareDiscImage(
                at: sourceURL,
                onProgress: { done, total in
                    let frac = total > 0 ? min(max(Double(done) / Double(total), 0), 1) : 0
                    Task { @MainActor in
                        state.progress = frac
                        state.status = total > 0
                            ? "Converting disc image… \(Int((frac * 100).rounded()))%"
                            : "Converting disc image…"
                    }
                },
                shouldCancel: { cancelBox.isCancelled }
            )
        }.value

        if cancelBox.isCancelled {
            throw CancellationError()
        }
        return url
    }
}

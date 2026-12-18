import Foundation

// The emulated machine model. Determines which QEMU binary and machine type a
// VM boots, which OS versions it can run, and which features are available.
enum MachineFamily: String, Codable, CaseIterable, Identifiable {
    // Motorola 68040 Quadra 800 (qemu-system-m68k -M q800). System 7.1 - 8.1.
    case quadra800
    // PowerPC Power Mac G4 (qemu-system-ppc -M mac99). Mac OS 8.5 - 9.2.2.
    // Boots through OpenBIOS, so no Apple ROM file is needed.
    case powerMacG4
    // PowerPC Mac OS X uses a dedicated QEMU 10 engine and PMU hardware.
    case powerMacOSX
    // PowerPC 970FX Power Mac G5 (qemu-system-ppc64 -M mac99,via=pmu -cpu 970fx).
    case powerMacG5
    // Copland D11E4 on the DingusPPC Power Mac 7500 engine.
    case powerMac7500
    // Apple / Bandai Pippin console (qemu-system-ppc -M pippin).
    case pippin
    case compact68k, oldworldPpc, windowsPC

    var usesRetroBootProfile: Bool {
        self == .compact68k || self == .oldworldPpc || self == .windowsPC
    }

    var id: String { rawValue }

    var isOSXFamily: Bool { self == .powerMacOSX || self == .powerMacG5 }

    var label: String {
        switch self {
        case .quadra800: return "Quadra 800"
        case .powerMacG4, .powerMacOSX: return "Power Mac G4"
        case .powerMacG5: return "Power Mac G5"
        case .powerMac7500: return "Power Mac 7500"
        case .compact68k: return "Compact Macintosh"
        case .oldworldPpc: return "Power Mac 7500"
        case .windowsPC: return "Windows PC"
        case .pippin: return "Apple Pippin"
        }
    }

    var cpuLabel: String {
        switch self {
        case .quadra800: return "Motorola 68040"
        case .powerMacG4, .powerMacOSX: return "PowerPC G4"
        case .powerMacG5: return "PowerPC 970FX (G5)"
        case .powerMac7500: return "PowerPC 601"
        case .compact68k: return "Motorola 68000"
        case .oldworldPpc: return "PowerPC 604e"
        case .windowsPC: return "x86"
        case .pippin: return "PowerPC 603"
        }
    }

    var hardwareLabel: String {
        switch self {
        case .quadra800: return "Macintosh Quadra 800 - Motorola 68040"
        case .powerMacG4, .powerMacOSX: return "Power Mac G4 - PowerPC"
        case .powerMacG5: return "Power Mac G5 - PowerPC 970FX"
        case .powerMac7500: return "Power Mac 7500 - PowerPC 601"
        case .compact68k: return "Compact Macintosh - Motorola 68000"
        case .oldworldPpc: return "Power Mac 7500 - PowerPC 604e"
        case .windowsPC: return "Windows PC - x86"
        case .pippin: return "Apple / Bandai Pippin - PowerPC 603"
        }
    }

    var osSupportLabel: String {
        switch self {
        case .quadra800: return "System 7.1 - Mac OS 8.1"
        case .powerMacG4: return "Mac OS 8.5 - 9.2.2"
        case .powerMacOSX: return "Mac OS X (PowerPC)"
        case .powerMacG5: return "Mac OS X 10.3.9 - 10.5 (PowerPC)"
        case .powerMac7500: return "Copland D11E4 (experimental)"
        case .compact68k: return "System 1.1 - 7.1"
        case .oldworldPpc: return "System 7.5.5 - Mac OS 8.6"
        case .windowsPC: return "Windows 3.11, 95, 98 SE"
        case .pippin: return "Pippin OS"
        }
    }

    var defaultName: String {
        switch self {
        case .quadra800: return "Mac OS 8.1"
        case .powerMacG4: return "Mac OS 9.2"
        case .powerMacOSX: return "Mac OS X"
        case .powerMacG5: return "Power Mac G5"
        case .powerMac7500: return "Copland D11E4"
        case .compact68k: return "Compact Macintosh"
        case .oldworldPpc: return "Power Mac 7500"
        case .windowsPC: return "Windows PC"
        case .pippin: return "Apple Pippin"
        }
    }

    // The Power Mac tops out at 896 MB: Mac OS 9 sound (and general stability
    // under emulation) breaks with 1 GB or more installed.
    var ramPresets: [Int] {
        switch self {
        case .quadra800: return [64, 128, 256, 512, 1000]
        case .powerMacG4: return [128, 256, 512, 768, 896]
        case .powerMacOSX: return [256, 512, 768, 1024, 1536, 2048]
        case .powerMacG5: return [512, 1024, 2048, 4096, 8192, 16384]
        case .powerMac7500: return [32]
        case .compact68k: return [4]
        case .oldworldPpc: return [64, 128, 256, 512]
        case .windowsPC: return [16, 32, 64, 128]
        case .pippin: return PippinMachine.ramPresets
        }
    }

    var defaultRAMMB: Int {
        switch self {
        case .quadra800: return 128
        case .powerMacG4: return 512
        case .powerMacOSX: return 1024
        case .powerMacG5: return PowerMacG5Machine.defaultRAMMB
        case .powerMac7500: return 32
        case .compact68k: return 4
        case .oldworldPpc: return 128
        case .windowsPC: return 128
        case .pippin: return PippinMachine.defaultRAMMB
        }
    }

    var diskSizePresets: [Int] {
        switch self {
        case .quadra800: return [1, 2, 4, 8, 16, 32, 64, 120]
        case .powerMacG4, .powerMacOSX, .powerMacG5: return [2, 4, 8, 16, 32, 64, 120]
        case .powerMac7500: return [1]
        case .compact68k: return [1]
        case .oldworldPpc: return [2]
        case .windowsPC: return [1, 2, 4]
        case .pippin: return [0]
        }
    }

    var defaultDiskSizeGB: Int {
        switch self {
        case .quadra800: return 2
        case .powerMacG4, .powerMacOSX, .powerMacG5: return 32
        case .powerMac7500: return 1
        case .compact68k: return 1
        case .oldworldPpc: return 2
        case .windowsPC: return 4
        case .pippin: return 0
        }
    }

    static func ramLabel(_ mb: Int) -> String {
        if mb >= 1024 && mb % 1024 == 0 {
            return "\(mb / 1024) GB (\(mb) MB)"
        }
        return "\(mb) MB"
    }

    var supportsEnhancedFramebuffer: Bool { self == .quadra800 }
    var supportsSharedFolder: Bool { self == .quadra800 || self == .powerMacG4 || self == .powerMacG5 }
    var supportsSound: Bool { self != .powerMac7500 }
    var supportsNetworking: Bool { !usesRetroBootProfile && self != .powerMac7500 && self != .pippin }
    var supportsPrinting: Bool { !usesRetroBootProfile && self != .powerMac7500 && self != .pippin }
    var supportsCustomResolution: Bool { !usesRetroBootProfile && self != .powerMac7500 && self != .pippin }
    var supportsFloppyDisk: Bool { self == .quadra800 }
    var supportsHardDisk: Bool { self != .pippin }
    var supportsExtraDisks: Bool { !usesRetroBootProfile && self != .pippin && self != .powerMac7500 }
    var supportsUSBTransferDisk: Bool { self == .powerMacG4 || self == .powerMacOSX || self == .powerMacG5 }
    var usesPRAMImage: Bool { self == .quadra800 }
}

enum PowerMacG5Machine {
    static let minRAMMB = 512
    static let maxRAMMB = 16_384
    static let defaultRAMMB = 2048
    static let minCPUs = 1
    static let maxCPUs = 16
    static let defaultCPUs = 2
    static let cpuPresets = [1, 2, 4, 8, 16]

    static func clampedCPUs(_ value: Int) -> Int {
        min(max(value, minCPUs), maxCPUs)
    }

    static func clampedRAM(_ value: Int) -> Int {
        min(max(value, minRAMMB), maxRAMMB)
    }

    static func supportsG5(osVersion: String?) -> Bool {
        guard let raw = osVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return true
        }
        if raw.hasPrefix("10.0") || raw.hasPrefix("10.1") || raw.hasPrefix("10.2") {
            return false
        }
        if raw.hasPrefix("10.3") {
            let parts = raw.split(separator: ".").compactMap { Int($0) }
            if parts.count >= 3 { return parts[2] >= 4 }
            return false
        }
        return raw.hasPrefix("10.4") || raw.hasPrefix("10.5")
    }
}

enum G5GraphicsGLMode: String, Codable, CaseIterable, Identifiable {
    case fast
    case on
    case off

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fast: return "Fast (Host GPU)"
        case .on: return "Exact (Host OpenGL)"
        case .off: return "Software"
        }
    }
}

// The Power Mac's display card. Standard is ClassicMac's VGA framebuffer with
// its bundled Mac OS driver: any size, live window resizing, every depth from
// Black & White to Millions. ATI Radeon is an emulated R100 (PCI 1002:5144,
// "ATY,Rage6p") that runs Mac OS 9's own ATI drivers, so QuickDraw 3D RAVE
// and OpenGL games are accelerated by this Mac's GPU without any custom guest
// driver. Power Mac G5 also supports AGP ATI Radeon 9800 and Radeon 7000
// when paired with a user-supplied card ROM.
enum GraphicsCard: String, Codable, CaseIterable, Identifiable {
    case standard
    case atiRadeon
    case atiRadeon9800
    case atiRadeon7000

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "Standard"
        case .atiRadeon: return "ATI Radeon"
        case .atiRadeon9800: return "ATI Radeon 9800"
        case .atiRadeon7000: return "ATI Radeon 7000"
        }
    }

    var longLabel: String {
        switch self {
        case .standard: return "Standard (any size)"
        case .atiRadeon: return "ATI Radeon (3D acceleration)"
        case .atiRadeon9800: return "ATI Radeon 9800 (Quartz Extreme & OpenGL)"
        case .atiRadeon7000: return "ATI Radeon 7000 (AGP)"
        }
    }

    var isG5Card: Bool {
        self == .atiRadeon9800 || self == .atiRadeon7000
    }
}

// Screen sizes with the ATI card. ATI's Mac OS driver (ATI Driver Update
// 1.9.5) starts every session at 640 x 480 and offers its own fixed modes plus
// the detailed timing in the emulated monitor's EDID. ClassicMac gives the
// monitor exactly the chosen size (landscape, width in 8-pixel steps, within
// ATI's largest 3D mode), at the highest of 75/60/50 Hz whose pixel clock
// stays at or below 162 MHz: ATI's driver ignores EDIDs above about 165 MHz.
// RetroBoot Display, installed in the Library's ATI-ready Macs, switches
// Mac OS to that size during startup (RetroBoot hostd/retroboot/graphics.py).
enum ATIDisplay {
    /// QOM id of the card: status lives at /machine/peripheral/ati0.
    static let deviceID = "ati0"
    static let startupSize = (width: 640, height: 480)
    static let minimum = (width: 640, height: 480)
    static let maximum = (width: 1920, height: 1440)
    /// Live modes use the Radeon driver's programmable timings, including portrait.
    static func windowSize(width: Int, height: Int) -> (width: Int, height: Int) {
        (min(max(width, minimum.width), maximum.width) / 8 * 8,
         min(max(height, minimum.height), maximum.height))
    }
    static let maxPixelClockKHz = 162_000
    static let refreshRates = [75, 60, 50]

    static let fixedSizes: [ResolutionPreset] = [
        (640, 480), (800, 600), (832, 624), (1024, 768), (1152, 870), (1280, 800), (1280, 960),
        (1280, 1024), (1600, 1200), (1920, 1080), (1920, 1200)
    ].map { ResolutionPreset(width: $0.0, height: $0.1) }

    // QEMU's EDID detailed timing pixel clock (hw/display/edid-generate.c).
    static func pixelClockKHz(width: Int, height: Int, hz: Int) -> Int {
        let xblank = width * 35 / 100, yblank = height * 35 / 1000
        return hz * 1000 * (width + xblank) * (height + yblank) / 10_000_000 * 10
    }

    static func refresh(width: Int, height: Int) -> Int? {
        refreshRates.first { pixelClockKHz(width: width, height: height, hz: $0) <= maxPixelClockKHz }
    }

    /// The size itself when the card can show it exactly, else nil.
    static func exactSize(width: Int, height: Int) -> (width: Int, height: Int)? {
        let w = width / 8 * 8
        guard w >= height, (minimum.width...maximum.width).contains(w),
              (minimum.height...maximum.height).contains(height),
              refresh(width: w, height: height) != nil else { return nil }
        return (w, height)
    }

    /// The renderer from an HMP `qom-get ... x-gl-renderer` reply, such as
    /// "CGL; GL 4.1 Metal - 91.7; Apple M5 Max" → "Apple M5 Max". Empty when
    /// 3D is off.
    static func rendererName(fromHMP reply: String) -> String {
        let line = reply.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("(qemu)") && !$0.contains("qom-get") && !$0.hasPrefix("Error") } ?? ""
        let value = line.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard !value.isEmpty else { return "" }
        let parts = value.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        return parts.last ?? value
    }

    /// The closest size the card can show within width x height.
    static func size(fitting width: Int, height: Int) -> (width: Int, height: Int) {
        if let exact = exactSize(width: width, height: height) { return exact }
        let fits = fixedSizes.filter { $0.width <= width && $0.height <= height }
        let best = fits.max { ($0.width * $0.height, $0.width) < ($1.width * $1.height, $1.width) }
        return best.map { ($0.width, $0.height) } ?? startupSize
    }
}

// A single emulated classic Macintosh. Each VM is a self-contained ".classic"
// package (a directory Finder shows as a file) whose location is `bundleURL`;
// the settings below are persisted as config.json inside that package,
// alongside disk.img (and pram.img on the Quadra 800).
struct VMConfig: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var machineFamily: MachineFamily
    var compactModel: String?
    var romDisk: Bool?
    var guestOS: String?
    var ramMB: Int
    var diskImageName: String
    var pramImageName: String
    var diskSizeGB: Int

    // Display
    var width: Int
    var height: Int
    var depth: Int
    var useEnhancedFramebuffer: Bool
    var customResolution: Bool

    // The normal viewer is QEMU's native Cocoa window. Browser viewing starts
    // a private loopback-only VNC/WebSocket endpoint and opens the bundled
    // noVNC client instead. Keep this opt-in so existing and newly created
    // machines retain the ordinary Mac app-window experience.
    var useBrowserDisplay: Bool

    // Media + boot
    var cdImagePath: String?
    var bootFromCD: Bool

    // Writable raw floppy image mounted in the Quadra's removable drive.
    // New World Power Macs did not have floppy hardware, so this setting is
    // only available for the Quadra 800.
    var floppyImagePath: String?
    var bootFromFloppy: Bool

    // Start up with the bundled ClassicMac Tools volume. Power Macs mount it
    // through a read-only Virtio disk (reliable on Mac OS 9); Quadras retain
    // the dedicated SCSI CD drive. The persisted key keeps its original name
    // so existing .classic packages remain compatible.
    var toolsCDInserted: Bool

    // One-time delivery migration. Version 1 moves existing Power Mac VMs to
    // the reliable startup-mounted Virtio Tools volume. Once the user changes
    // the switch, this marker preserves that explicit choice on later runs.
    private var toolsDeliveryVersion: Int
    private static let currentToolsDeliveryVersion = 1

    // Misc / Networking
    var networking: Bool
    var networkMode: NetworkMode?
    var networkInterface: String?
    var networkSubnetCIDR: String?
    var networkMACAddress: String?
    var networkNICModel: NetworkNICModel?
    var networkPortForwards: [NetworkPortForward]?
    var networkSocketMode: NetworkSocketMode?
    var networkSocketEndpoint: String?
    var retroWebProxy: Bool
    var sound: Bool
    var printingEnabled: Bool
    var printerName: String?

    // Display card (Power Mac only). Older packages have no key: Standard.
    var graphicsCard: GraphicsCard

    // PowerPC CPU generation. The 7400/G4 model substantially improves
    // classic QuickDraw and mixed 68K/PowerPC workloads on Mac OS 9.
    // Retail Mac OS 8.5 and 8.6 (ROM 1.4/1.6) predate G4 hardware and retain
    // the G3 model.
    var useG4CPU: Bool

    // The retail Mac OS 8.6 ROM needs a Virtio startup disk on mac99.
    // Existing Power Macs retain their ordinary MacIO IDE hard disk.
    var useVirtioDisk: Bool

    // Tablet input: use a virtio absolute-pointing device so the mouse moves
    // seamlessly in and out of the VM window without needing to be captured.
    // On by default. When off, the standard relative mouse is used and the
    // window grabs the cursor on click (Control-Option-G to release).
    var tabletInput: Bool

    // Host-side input remapping for classic guests: right-click delivered as
    // Control+click (contextual menus) and scroll wheel as arrow keys. On by
    // default; turned off per-VM when a real driver like USB Overdrive is
    // installed in the guest, which would otherwise double up input.
    var classicInputHelpers: Bool

    // DPI-normalized relative mouse tracking for captured Classic Mac games.
    // On by default (maps host DPI to classic 200 DPI baseline).
    var legacyMouseTracking: Bool

    // Host mouse DPI used by legacyMouseTracking (nil = Auto / 1000 DPI;
    // valid range 100...100_000 when explicitly set).
    var mouseDPI: Int?

    // Host folder shared with the guest (appears on the Mac desktop). Optional.
    var sharedFolderPath: String?

    // Additional hard disk images attached alongside the boot disk (up to 4).
    static let maxExtraDisks = 4
    var extraDiskPaths: [String]?

    // Apple / Bandai Pippin options. Optional so existing bundles omit them.
    var pippinVideoOut: PippinVideoOut?
    var flashImageName: String?
    var pippinROMPath: String?
    var pippinControls: PippinControlConfig?

    // Power Mac G5 options. Optional so existing bundles omit them.
    var cpuCount: Int?
    var g5GraphicsROMPath: String?
    var g5GraphicsGLMode: G5GraphicsGLMode?

    // The .classic package on disk that holds this VM. Runtime only: it is the
    // file's location, not part of the persisted config, so it is excluded from
    // Codable (see CodingKeys) and set when the VM is loaded, created, or opened.
    var bundleURL: URL?

    // Only the persisted fields are encoded; bundleURL is intentionally omitted.
    private enum CodingKeys: String, CodingKey {
        case id, name, machineFamily, compactModel, romDisk, guestOS, ramMB, diskImageName, pramImageName, diskSizeGB
        case width, height, depth, useEnhancedFramebuffer, customResolution
        case useBrowserDisplay
        case cdImagePath, bootFromCD, floppyImagePath, bootFromFloppy
        case networking, networkMode, networkInterface, networkSubnetCIDR, networkMACAddress
        case networkNICModel, networkPortForwards, networkSocketMode, networkSocketEndpoint, retroWebProxy
        case sound, printingEnabled, printerName, useG4CPU, useVirtioDisk, sharedFolderPath, extraDiskPaths, graphicsCard
        case classicInputHelpers, legacyMouseTracking, mouseDPI, tabletInput, toolsCDInserted
        case toolsDeliveryVersion
        case pippinVideoOut, flashImageName, pippinROMPath, pippinControls
        case cpuCount, g5GraphicsROMPath, g5GraphicsGLMode
    }

    init(id: UUID = UUID(),
         name: String,
         machineFamily: MachineFamily = .quadra800,
         ramMB: Int = 128,
         diskSizeGB: Int = 2,
         width: Int = 1024,
         height: Int = 768,
         depth: Int = 16,
         useEnhancedFramebuffer: Bool = true,
         customResolution: Bool = false,
         useBrowserDisplay: Bool = false,
         cdImagePath: String? = nil,
         bootFromCD: Bool = true,
         floppyImagePath: String? = nil,
         bootFromFloppy: Bool = false,
         toolsCDInserted: Bool? = nil,
         networking: Bool = true,
         networkMode: NetworkMode? = nil,
         networkInterface: String? = nil,
         networkSubnetCIDR: String? = nil,
         networkMACAddress: String? = nil,
         networkNICModel: NetworkNICModel? = nil,
         networkPortForwards: [NetworkPortForward]? = nil,
         networkSocketMode: NetworkSocketMode? = nil,
         networkSocketEndpoint: String? = nil,
         retroWebProxy: Bool = false,
         sound: Bool = true,
         printingEnabled: Bool = false,
         printerName: String? = nil,
         useG4CPU: Bool = true,
         useVirtioDisk: Bool = false,
         graphicsCard: GraphicsCard = .standard,
         tabletInput: Bool = true,
         classicInputHelpers: Bool = true,
         legacyMouseTracking: Bool = true,
         mouseDPI: Int? = nil,
         sharedFolderPath: String? = nil,
         extraDiskPaths: [String]? = nil,
         pippinVideoOut: PippinVideoOut? = nil,
         flashImageName: String? = nil,
         pippinROMPath: String? = nil,
         pippinControls: PippinControlConfig? = nil,
         cpuCount: Int? = nil,
         g5GraphicsROMPath: String? = nil,
         g5GraphicsGLMode: G5GraphicsGLMode? = nil,
         bundleURL: URL? = nil) {
        self.id = id
        self.name = name
        self.machineFamily = machineFamily
        self.ramMB = ramMB
        self.diskImageName = "disk.img"
        self.pramImageName = "pram.img"
        self.diskSizeGB = diskSizeGB
        self.width = width
        self.height = height
        self.depth = depth
        self.useEnhancedFramebuffer = useEnhancedFramebuffer
        self.customResolution = customResolution
        self.useBrowserDisplay = useBrowserDisplay
        self.cdImagePath = cdImagePath
        self.bootFromCD = bootFromCD
        self.floppyImagePath = machineFamily.supportsFloppyDisk ? floppyImagePath : nil
        self.bootFromFloppy = bootFromFloppy
        self.toolsCDInserted = toolsCDInserted ?? (machineFamily == .powerMacG4)
        self.toolsDeliveryVersion = Self.currentToolsDeliveryVersion
        self.networking = networking
        self.networkMode = networkMode
        self.networkInterface = networkInterface
        self.networkSubnetCIDR = networkSubnetCIDR
        self.networkMACAddress = networkMACAddress
        self.networkNICModel = networkNICModel
        self.networkPortForwards = networkPortForwards
        self.networkSocketMode = networkSocketMode
        self.networkSocketEndpoint = networkSocketEndpoint
        self.retroWebProxy = retroWebProxy
        self.sound = sound
        self.printingEnabled = printingEnabled
        self.printerName = printerName
        self.useG4CPU = machineFamily == .powerMacG4 && useG4CPU
        self.useVirtioDisk = machineFamily == .powerMacG4 && useVirtioDisk
        self.graphicsCard = graphicsCard
        self.tabletInput = tabletInput
        self.classicInputHelpers = classicInputHelpers
        self.legacyMouseTracking = legacyMouseTracking
        self.mouseDPI = mouseDPI
        self.sharedFolderPath = sharedFolderPath
        self.extraDiskPaths = extraDiskPaths
        self.pippinVideoOut = pippinVideoOut
        self.flashImageName = flashImageName
        self.pippinROMPath = pippinROMPath
        self.pippinControls = pippinControls
        self.cpuCount = cpuCount
        self.g5GraphicsROMPath = g5GraphicsROMPath
        self.g5GraphicsGLMode = g5GraphicsGLMode
        self.bundleURL = bundleURL
        sanitize()
    }

    // Bounds accepted by the enhanced framebuffer.
    static let maxWidth = 3840
    static let maxHeight = 2160
    static let minWidth = 512
    static let minHeight = 384

    static let minMouseDPI = 100
    static let maxMouseDPI = 100_000
    static let defaultMouseDPI = 1000

    static func clampedMouseDPI(_ value: Int) -> Int {
        min(max(value, minMouseDPI), maxMouseDPI)
    }

    static func clampedWidth(_ value: Int) -> Int {
        min(max(value, minWidth), maxWidth)
    }

    static func clampedHeight(_ value: Int) -> Int {
        min(max(value, minHeight), maxHeight)
    }

    static func formattedOSLabel(_ rawVersion: String, family: MachineFamily) -> String {
        let v = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard v.first?.isNumber == true else { return rawVersion }
        if family.isOSXFamily || v.hasPrefix("10.") { return "Mac OS X \(v)" }
        if v.hasPrefix("7.") { return "System \(v)" }
        if v.hasPrefix("8.") || v.hasPrefix("9.") { return "Mac OS \(v)" }
        return rawVersion
    }

    static let importingTemplate = CodingUserInfoKey(rawValue: "classicmac.importingTemplate")!

    // Tolerant decoding so VMs created by older builds keep loading.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if decoder.userInfo[Self.importingTemplate] as? Bool == true {
            id = UUID()
        } else {
            id = try c.decode(UUID.self, forKey: .id)
        }
        compactModel = try c.decodeIfPresent(String.self, forKey: .compactModel)
        romDisk = try c.decodeIfPresent(Bool.self, forKey: .romDisk)
        guestOS = try c.decodeIfPresent(String.self, forKey: .guestOS)
        if decoder.userInfo[Self.importingTemplate] as? Bool == true {
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? "RetroBoot"
        } else {
            name = try c.decode(String.self, forKey: .name)
        }
        // VMs created before PPC support have no machineFamily key; they are
        // all Quadra 800s.
        machineFamily = try c.decodeIfPresent(MachineFamily.self, forKey: .machineFamily) ?? .quadra800
        ramMB = try c.decodeIfPresent(Int.self, forKey: .ramMB) ?? 128
        diskImageName = try c.decodeIfPresent(String.self, forKey: .diskImageName) ?? "disk.img"
        pramImageName = try c.decodeIfPresent(String.self, forKey: .pramImageName) ?? "pram.img"
        diskSizeGB = try c.decodeIfPresent(Int.self, forKey: .diskSizeGB) ?? 2
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 1024
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 768
        depth = try c.decodeIfPresent(Int.self, forKey: .depth) ?? 16
        useEnhancedFramebuffer = try c.decodeIfPresent(Bool.self, forKey: .useEnhancedFramebuffer) ?? true
        customResolution = try c.decodeIfPresent(Bool.self, forKey: .customResolution) ?? false
        useBrowserDisplay = try c.decodeIfPresent(Bool.self, forKey: .useBrowserDisplay) ?? false
        cdImagePath = try c.decodeIfPresent(String.self, forKey: .cdImagePath)
        bootFromCD = try c.decodeIfPresent(Bool.self, forKey: .bootFromCD) ?? false
        floppyImagePath = try c.decodeIfPresent(String.self, forKey: .floppyImagePath)
        bootFromFloppy = try c.decodeIfPresent(Bool.self, forKey: .bootFromFloppy) ?? false
        let savedToolsDeliveryVersion = try c.decodeIfPresent(
            Int.self,
            forKey: .toolsDeliveryVersion
        ) ?? 0
        toolsCDInserted = try c.decodeIfPresent(
            Bool.self,
            forKey: .toolsCDInserted
        ) ?? (machineFamily == .powerMacG4)
        // 1.8.0 could save the switch as off after a failed live insertion.
        // Enable the new reliable delivery path once for those Power Mac VMs.
        // Encoding the version marker afterward makes future off choices stick.
        if machineFamily == .powerMacG4 &&
            savedToolsDeliveryVersion < Self.currentToolsDeliveryVersion {
            toolsCDInserted = true
        }
        toolsDeliveryVersion = Self.currentToolsDeliveryVersion
        networking = try c.decodeIfPresent(Bool.self, forKey: .networking) ?? true
        networkMode = try c.decodeIfPresent(NetworkMode.self, forKey: .networkMode)
        networkInterface = try c.decodeIfPresent(String.self, forKey: .networkInterface)
        networkSubnetCIDR = try c.decodeIfPresent(String.self, forKey: .networkSubnetCIDR)
        networkMACAddress = try c.decodeIfPresent(String.self, forKey: .networkMACAddress)
        networkNICModel = try c.decodeIfPresent(NetworkNICModel.self, forKey: .networkNICModel)
        networkPortForwards = try c.decodeIfPresent([NetworkPortForward].self, forKey: .networkPortForwards)
        networkSocketMode = try c.decodeIfPresent(NetworkSocketMode.self, forKey: .networkSocketMode)
        networkSocketEndpoint = try c.decodeIfPresent(String.self, forKey: .networkSocketEndpoint)
        retroWebProxy = try c.decodeIfPresent(Bool.self, forKey: .retroWebProxy) ?? false
        sound = try c.decodeIfPresent(Bool.self, forKey: .sound) ?? true
        printingEnabled = try c.decodeIfPresent(Bool.self, forKey: .printingEnabled) ?? false
        printerName = try c.decodeIfPresent(String.self, forKey: .printerName)
        // Preserve the boot-compatible G3 identity for existing VM packages.
        // Newly created Power Macs opt into G4 through the regular initializer.
        useG4CPU = try c.decodeIfPresent(Bool.self, forKey: .useG4CPU) ?? false
        useVirtioDisk = try c.decodeIfPresent(Bool.self, forKey: .useVirtioDisk) ?? false
        graphicsCard = (try? c.decodeIfPresent(GraphicsCard.self, forKey: .graphicsCard)) ?? .standard
        classicInputHelpers = try c.decodeIfPresent(Bool.self, forKey: .classicInputHelpers) ?? true
        legacyMouseTracking = try c.decodeIfPresent(Bool.self, forKey: .legacyMouseTracking) ?? true
        mouseDPI = try c.decodeIfPresent(Int.self, forKey: .mouseDPI)
        tabletInput = try c.decodeIfPresent(Bool.self, forKey: .tabletInput) ?? true
        sharedFolderPath = try c.decodeIfPresent(String.self, forKey: .sharedFolderPath)
        extraDiskPaths = try c.decodeIfPresent([String].self, forKey: .extraDiskPaths)
        pippinVideoOut = try? c.decodeIfPresent(PippinVideoOut.self, forKey: .pippinVideoOut)
        flashImageName = try c.decodeIfPresent(String.self, forKey: .flashImageName)
        pippinROMPath = try c.decodeIfPresent(String.self, forKey: .pippinROMPath)
        pippinControls = try? c.decodeIfPresent(PippinControlConfig.self, forKey: .pippinControls)
        cpuCount = try c.decodeIfPresent(Int.self, forKey: .cpuCount)
        g5GraphicsROMPath = try c.decodeIfPresent(String.self, forKey: .g5GraphicsROMPath)
        g5GraphicsGLMode = try? c.decodeIfPresent(G5GraphicsGLMode.self, forKey: .g5GraphicsGLMode)
        sanitize()
    }

    // Brings a decoded config back within what its machine family supports, so
    // configs written by older builds (or edited by hand) always boot. In
    // particular Mac OS 9 on the Power Mac loses sound and becomes unstable
    // with 1 GB or more of RAM, so early PPC configs with bigger values are
    // pulled back to 896 MB.
    mutating func sanitize() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        name = trimmedName.isEmpty ? machineFamily.defaultName : trimmedName

        if machineFamily == .powerMacG4 {
            if ramMB > 896 {
                ramMB = 896
            }
            useEnhancedFramebuffer = false
            if graphicsCard.isG5Card {
                graphicsCard = .standard
            }
        } else if machineFamily == .powerMacG5 {
            useG4CPU = false
            useVirtioDisk = false
            if graphicsCard == .atiRadeon {
                graphicsCard = .standard
            }
        } else {
            useG4CPU = false
            useVirtioDisk = false
            graphicsCard = .standard
        }
        width = Self.clampedWidth(width)
        height = Self.clampedHeight(height)

        // A standard-framebuffer Quadra only exposes the known preset modes.
        // Keep the stored size and the picker in agreement when loading an
        // older or hand-edited configuration.
        if machineFamily == .quadra800 && !useEnhancedFramebuffer {
            customResolution = false
        }
        if graphicsCard == .atiRadeon {
            // The card shows its own sizes; keep the stored size one it can show.
            let size = ATIDisplay.size(fitting: width, height: height)
            width = size.width
            height = size.height
            customResolution = ResolutionPreset.matching(width: width, height: height) == nil
        } else if !customResolution {
            let preset = ResolutionPreset.closest(toWidth: width, height: height)
            width = preset.width
            height = preset.height
        }

        // Windows and Linux .classic configs store 32 for Millions of colors;
        // map it to macOS's raw value (24) so bundles stay at Millions.
        if depth == 32 {
            depth = ColorDepth.millions.rawValue
        }
        let validDepths = Set(ColorDepth.allCases.map(\.rawValue))
        if !validDepths.contains(depth) {
            depth = ColorDepth.thousands.rawValue
        }
        if machineFamily == .powerMacG4 &&
            depth != ColorDepth.thousands.rawValue &&
            depth != ColorDepth.millions.rawValue {
            depth = ColorDepth.thousands.rawValue
        }
        if machineFamily == .quadra800 && !useEnhancedFramebuffer && width >= 1152 {
            depth = ColorDepth.greys256.rawValue
        }
        if !machineFamily.supportsSharedFolder {
            sharedFolderPath = nil
        }
        if !machineFamily.supportsExtraDisks {
            extraDiskPaths = nil
        } else if let rawExtraDisks = extraDiskPaths {
            let bootStdPath = diskImageURL.standardizedFileURL.path
            var seen = Set<String>()
            var cleaned: [String] = []
            for raw in rawExtraDisks {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    continue
                }
                let stdPath = URL(fileURLWithPath: trimmed).standardizedFileURL.path
                if trimmed == diskImageName || stdPath == bootStdPath {
                    continue
                }
                if seen.insert(stdPath).inserted {
                    cleaned.append(trimmed)
                    if cleaned.count >= Self.maxExtraDisks {
                        break
                    }
                }
            }
            extraDiskPaths = cleaned.isEmpty ? nil : cleaned
        }
        if !machineFamily.supportsFloppyDisk {
            floppyImagePath = nil
            bootFromFloppy = false
        }
        if floppyImagePath?.isEmpty != false || bootFromCD {
            bootFromFloppy = false
        }
        if machineFamily == .powerMacOSX {
            ramMB = min(max(ramMB, 256), 2048)
            depth = ColorDepth.millions.rawValue
            useEnhancedFramebuffer = false
            toolsCDInserted = false
            classicInputHelpers = false
        }
        if machineFamily == .powerMacG5 {
            ramMB = PowerMacG5Machine.clampedRAM(ramMB)
            cpuCount = PowerMacG5Machine.clampedCPUs(cpuCount ?? PowerMacG5Machine.defaultCPUs)
            depth = ColorDepth.millions.rawValue
            useEnhancedFramebuffer = false
            toolsCDInserted = false
            classicInputHelpers = false
            if let trimmedROM = g5GraphicsROMPath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmedROM.isEmpty {
                g5GraphicsROMPath = trimmedROM
            } else {
                g5GraphicsROMPath = nil
            }
            if graphicsCard == .atiRadeon9800 {
                g5GraphicsGLMode = g5GraphicsGLMode ?? .fast
            } else {
                g5GraphicsGLMode = nil
            }
        } else {
            cpuCount = nil
            g5GraphicsROMPath = nil
            g5GraphicsGLMode = nil
        }
        if machineFamily == .powerMac7500 {
            ramMB = 32
            width = 640; height = 480; depth = 8
            useEnhancedFramebuffer = false; customResolution = false
            useBrowserDisplay = false; useG4CPU = false
            bootFromCD = false; cdImagePath = nil; toolsCDInserted = false
            networking = false; sound = false
            tabletInput = false; classicInputHelpers = false
        }
        if machineFamily == .pippin {
            if ramMB < PippinMachine.minRAMMB || ramMB > PippinMachine.maxRAMMB {
                ramMB = min(max(ramMB, PippinMachine.minRAMMB), PippinMachine.maxRAMMB)
            }
            if ramMB < PippinMachine.minRAMMB {
                ramMB = PippinMachine.defaultRAMMB
            }
            let mode = pippinVideoOut ?? .ntsc
            pippinVideoOut = mode
            let dims = mode.dimensions
            width = dims.width
            height = dims.height
            depth = ColorDepth.thousands.rawValue
            diskSizeGB = 0
            useEnhancedFramebuffer = false
            customResolution = false
            useG4CPU = false
            useVirtioDisk = false
            graphicsCard = .standard
            toolsCDInserted = false
            networking = false
            printingEnabled = false
            printerName = nil
            tabletInput = false
            classicInputHelpers = false
            floppyImagePath = nil
            bootFromFloppy = false
            bootFromCD = cdImagePath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            if let trimmedFlash = flashImageName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmedFlash.isEmpty {
                flashImageName = trimmedFlash
            } else {
                flashImageName = "flash.img"
            }
            if let trimmedROM = pippinROMPath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmedROM.isEmpty {
                pippinROMPath = trimmedROM
            } else {
                pippinROMPath = nil
            }
            if let controls = pippinControls {
                var clean = controls
                clean.stickSensitivity = PippinControlConfig.clampedSensitivity(clean.stickSensitivity)
                clean.stickDeadzone = PippinControlConfig.clampedDeadzone(clean.stickDeadzone)
                pippinControls = clean
            }
        } else {
            pippinVideoOut = nil
            flashImageName = nil
            pippinROMPath = nil
            pippinControls = nil
        }
        if let trimmedPrinter = printerName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedPrinter.isEmpty {
            printerName = trimmedPrinter
        } else {
            printerName = nil
        }
        if !machineFamily.supportsPrinting {
            printingEnabled = false
            printerName = nil
        }
        if machineFamily.usesRetroBootProfile {
            if !machineFamily.ramPresets.contains(ramMB) { ramMB = machineFamily.defaultRAMMB }
            tabletInput = false
            toolsCDInserted = false
            if machineFamily == .compact68k { width = 512; height = 342; depth = 1 }
        }
        if machineFamily != .pippin && ramMB < 8 {
            ramMB = machineFamily.defaultRAMMB
        }
        if let dpi = mouseDPI {
            mouseDPI = Self.clampedMouseDPI(dpi)
        }
        networkInterface = networkInterface?.trimmingCharacters(in: .whitespacesAndNewlines)
        if networkInterface?.isEmpty == true { networkInterface = nil }
        networkSubnetCIDR = networkSubnetCIDR?.trimmingCharacters(in: .whitespacesAndNewlines)
        if networkSubnetCIDR?.isEmpty == true { networkSubnetCIDR = nil }
        networkMACAddress = NetworkMAC.normalize(networkMACAddress)
        if networkPortForwards?.isEmpty == true { networkPortForwards = nil }
        networkSocketEndpoint = networkSocketEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines)
        if networkSocketEndpoint?.isEmpty == true { networkSocketEndpoint = nil }
        if !machineFamily.supportsNetworking {
            networking = false
            networkMode = nil
            networkInterface = nil
            networkSubnetCIDR = nil
            networkMACAddress = nil
            networkNICModel = nil
            networkPortForwards = nil
            networkSocketMode = nil
            networkSocketEndpoint = nil
            retroWebProxy = false
        } else if machineFamily == .quadra800,
                  let nic = networkNICModel, nic != .auto && nic != .dp83932 {
            networkNICModel = .auto
        }
    }

    // Filename extension for a VM package.
    static let packageExtension = "classic"

    // The VM package directory. Falls back to the legacy Application Support
    // location for a config that has not been given a bundle yet (should not
    // happen for loaded/created VMs).
    var folder: URL { bundleURL ?? AppPaths.legacyVMDir(for: id) }
    var diskImageURL: URL { folder.appendingPathComponent(diskImageName) }
    var pramImageURL: URL { folder.appendingPathComponent(pramImageName) }
    var flashImageURL: URL { folder.appendingPathComponent(flashImageName ?? "flash.img") }
    var nvramImageURL: URL { folder.appendingPathComponent("nvram.img") }
    var effectivePippinVideoOut: PippinVideoOut { pippinVideoOut ?? .ntsc }
    var effectivePippinControls: PippinControlConfig { pippinControls ?? .defaultConfig }
    var effectiveCPUCount: Int {
        machineFamily == .powerMacG5
            ? PowerMacG5Machine.clampedCPUs(cpuCount ?? PowerMacG5Machine.defaultCPUs)
            : 1
    }
    var effectiveG5GLMode: G5GraphicsGLMode {
        g5GraphicsGLMode ?? .fast
    }
    var effectiveNetworkMode: NetworkMode {
        networkMode ?? .user
    }
    var usesSLIRPNetworking: Bool {
        networking && effectiveNetworkMode == .user
    }
    var usesRetroWebProxy: Bool {
        retroWebProxy && machineFamily.supportsNetworking && usesSLIRPNetworking
    }
    var supportsUSBTransferDisk: Bool {
        machineFamily.supportsUSBTransferDisk && !(machineFamily == .powerMacG4 && useVirtioDisk)
    }
    var effectiveNICModel: String {
        if machineFamily == .quadra800 {
            return "dp83932"
        }
        if let custom = networkNICModel, custom != .auto,
           NetworkNICModel.supportedModels(for: machineFamily).contains(custom) {
            return custom.rawValue
        }
        return (machineFamily == .powerMacG4 && useVirtioDisk) ? "rtl8139" : "sungem"
    }
    var effectiveSocketMode: NetworkSocketMode {
        networkSocketMode ?? .mcast
    }
    var effectiveSocketEndpoint: String {
        if let trimmed = networkSocketEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmed.isEmpty {
            return trimmed
        }
        return effectiveSocketMode == .mcast
            ? NetworkSocketMode.defaultMulticastEndpoint
            : NetworkSocketMode.defaultTCPEndpoint
    }
    var configURL: URL { folder.appendingPathComponent("config.json") }
    // The machine's last captured screen, saved when it shuts down.
    var previewURL: URL { folder.appendingPathComponent("preview.png") }

    var resolutionLabel: String {
        return "\(width)x\(height)x\(depth)"
    }

    var hasSharedFolder: Bool {
        guard let path = sharedFolderPath else { return false }
        return !path.isEmpty
    }

    var effectiveExtraDiskPaths: [String] {
        extraDiskPaths ?? []
    }

    static func diskFormat(for path: String) -> String {
        path.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .hasSuffix(".qcow2") ? "qcow2" : "raw"
    }

    static func validateExtraDiskPath(
        _ path: String,
        existingPaths: [String] = [],
        bootDiskURL: URL? = nil
    ) throws {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw NSError(
                domain: "ClassicMac.VMConfig",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Choose a valid disk image path without control characters."]
            )
        }
        guard existingPaths.count < maxExtraDisks else {
            throw NSError(
                domain: "ClassicMac.VMConfig",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Up to \(maxExtraDisks) additional hard drives can be attached."]
            )
        }
        let stdPath = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        if let bootDiskURL {
            let bootStdPath = bootDiskURL.standardizedFileURL.path
            if trimmed == bootDiskURL.lastPathComponent || stdPath == bootStdPath {
                throw NSError(
                    domain: "ClassicMac.VMConfig",
                    code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "The boot hard drive cannot be attached again as an additional drive."]
                )
            }
        }
        let existingStd = Set(existingPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        if existingStd.contains(stdPath) {
            throw NSError(
                domain: "ClassicMac.VMConfig",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "That disk image is already attached."]
            )
        }
        let url = URL(fileURLWithPath: trimmed)
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey])
        guard values?.isRegularFile == true, values?.isReadable == true else {
            throw NSError(
                domain: "ClassicMac.VMConfig",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "“\(url.lastPathComponent)” could not be read. Choose a valid disk image file."]
            )
        }
    }

    // Volume name shown on the Mac desktop for the shared folder. Classic Mac
    // volume names cannot contain ":" and are limited to 27 characters.
    var sharedVolumeName: String {
        guard let path = sharedFolderPath, !path.isEmpty else { return "Shared" }
        let base = URL(fileURLWithPath: path).lastPathComponent
        var cleaned = base.replacingOccurrences(of: ":", with: "-")
        cleaned = cleaned.replacingOccurrences(of: ",", with: "-")
        if cleaned.isEmpty {
            return "Shared"
        }
        if cleaned.count > 27 {
            return String(cleaned.prefix(27))
        }
        return cleaned
    }
}

// Color depth presets understood by the framebuffer.
enum ColorDepth: Int, CaseIterable, Identifiable {
    case greys256 = 8
    case thousands = 16
    case millions = 24

    var id: Int { rawValue }

    // Named the way the classic Monitors control panel does.
    var label: String {
        switch self {
        case .greys256: return "256 Colors"
        case .thousands: return "Thousands"
        case .millions: return "Millions"
        }
    }
}

// Common resolutions. The enhanced framebuffer accepts arbitrary sizes; these
// are sensible presets for a class.
struct ResolutionPreset: Identifiable, Hashable {
    var width: Int
    var height: Int
    var id: String { "\(width)x\(height)" }
    var label: String { "\(width) x \(height)" }

    static let all: [ResolutionPreset] = [
        ResolutionPreset(width: 640, height: 480),
        ResolutionPreset(width: 800, height: 600),
        ResolutionPreset(width: 1024, height: 768),
        ResolutionPreset(width: 1152, height: 870),
        ResolutionPreset(width: 1280, height: 1024),
        ResolutionPreset(width: 1440, height: 900)
    ]

    static let recommended = all[2]

    static func matching(width: Int, height: Int) -> ResolutionPreset? {
        all.first { $0.width == width && $0.height == height }
    }

    static func closest(toWidth width: Int, height: Int) -> ResolutionPreset {
        all.min { lhs, rhs in
            let lhsDistance = abs(lhs.width - width) + abs(lhs.height - height)
            let rhsDistance = abs(rhs.width - width) + abs(rhs.height - height)
            return lhsDistance < rhsDistance
        } ?? recommended
    }
}

// RAM presets now live on MachineFamily (see ramPresets there); the Quadra
// keeps its historical values and the Power Mac G4 allows more for Mac OS 9.

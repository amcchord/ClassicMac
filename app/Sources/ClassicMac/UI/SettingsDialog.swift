import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PlatinumKit

/// A Mac's settings, in the shape of the Finder's Get Info window: a "Show:"
/// pop-up for General, Display and Sharing, then Cancel and OK. Edits apply
/// when you click OK.
struct SettingsDialog: View {
    static let size = NSSize(width: 540, height: 600)

    enum Pane: Hashable { case general, display, controls, network, sharing, printing }

    let original: VMConfig
    let handle: DialogHandle
    @State private var config: VMConfig
    @State private var pane: Pane
    @ObservedObject private var controllerManager = PippinControllerManager.shared
    @ObservedObject private var helperManager = NetworkHelperManager.shared
    @State private var widthText: String
    @State private var heightText: String
    @State private var mouseDPIText: String
    @State private var hostInterfaces: [HostNetworkInterface] = []
    @State private var macAddressText: String
    @State private var subnetCIDRText: String
    @State private var socketEndpointText: String
    @State private var portForwards: [NetworkPortForward]
    @State private var newForwardProto = "tcp"
    @State private var newForwardHost = "127.0.0.1"
    @State private var newForwardHostPort = ""
    @State private var newForwardGuestPort = ""
    @State private var errorMessage: String?
    @State private var printers: [HostPrinter] = []
    @State private var defaultPrinterQueue: String?
    @State private var printingStatusMessage: String?
    @State private var printingStatusIsError = false
    @State private var isPrintingTestPage = false
    @State private var romRefreshToken = 0
    @State private var expandDiskTargetGB = 0
    @State private var isExpandingDisk = false
    @State private var diskStatusMessage: String?
    @State private var diskStatusIsError = false
    @ObservedObject private var manager = QEMUManager.shared

    init(original: VMConfig, handle: DialogHandle, initialPane: Pane? = nil) {
        self.original = original
        self.handle = handle
        _config = State(initialValue: original)
        let resolvedPane: Pane = initialPane ?? {
            switch ProcessInfo.processInfo.environment["CLASSICMAC_UI_SETTINGS_PANE"] {
            case "display": return .display
            case "controls": return original.machineFamily == .pippin ? .controls : .general
            case "network": return original.machineFamily.supportsNetworking ? .network : .general
            case "sharing": return .sharing
            case "printing": return .printing
            default: return .general
            }
        }()
        _pane = State(initialValue: resolvedPane)
        _widthText = State(initialValue: String(original.width))
        _heightText = State(initialValue: String(original.height))
        _mouseDPIText = State(initialValue: original.mouseDPI.map(String.init) ?? "")
        _macAddressText = State(initialValue: original.networkMACAddress ?? "")
        _subnetCIDRText = State(initialValue: original.networkSubnetCIDR ?? "")
        _socketEndpointText = State(initialValue: original.networkSocketEndpoint ?? original.effectiveSocketEndpoint)
        _portForwards = State(initialValue: original.networkPortForwards ?? [])
        let nextSizes = Self.expandDiskPresets(largerThan: original.diskSizeGB)
        _expandDiskTargetGB = State(initialValue: nextSizes.first ?? original.diskSizeGB)
    }

    static func expandDiskPresets(largerThan currentGB: Int) -> [Int] {
        [2, 4, 8, 16, 32, 64, 120, 250, 500].filter { $0 > currentGB }
    }

    private var running: Bool { manager.isRunning(original.id) }
    private var copland: Bool { config.machineFamily == .powerMac7500 }
    private var pippin: Bool { config.machineFamily == .pippin }
    private var canEditCurrentPane: Bool { !running || (pippin && pane == .controls) }

    private var paneOptions: [(Pane, String)] {
        if pippin {
            return [
                (Pane.general, "General Information"),
                (Pane.display, "Display"),
                (Pane.controls, "Controls"),
            ]
        }
        var options: [(Pane, String)] = [
            (Pane.general, "General Information"),
            (Pane.display, "Display"),
        ]
        if config.machineFamily.supportsNetworking {
            options.append((Pane.network, "Network"))
        }
        options.append((Pane.sharing, "Sharing & Storage"))
        options.append((Pane.printing, "Printing"))
        return options
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                PlatinumIcon(config.machineFamily.iconName, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(config.name).platinumText(.emphasis).lineLimit(1)
                    Text(config.machineFamily.hardwareLabel).platinumText(.detail)
                }
                Spacer()
            }
            HStack(spacing: 8) {
                Text("Show:").platinumText(.emphasis)
                PlatinumPopUp(selection: $pane, options: paneOptions, width: 190)
                Spacer()
            }
            PlatinumSeparator()
            Group {
                switch pane {
                case .general: generalPane
                case .display: displayPane
                case .controls: controlsPane
                case .network: networkPane
                case .sharing: sharingPane
                case .printing: printingPane
                }
            }
            .disabled(!canEditCurrentPane)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if !canEditCurrentPane {
                HStack(spacing: 8) {
                    PlatinumIcon("lock", size: 16)
                    Text("Shut down this Mac to change its settings.").platinumText(.small)
                }
            } else if let errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    PlatinumIcon("stop", size: 16)
                    Text(errorMessage).platinumText(.small)
                        .foregroundStyle(Platinum.errorText.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: Platinum.buttonGap) {
                Spacer()
                if !canEditCurrentPane {
                    PlatinumButton("OK", role: .default) { handle.close() }
                } else {
                    PlatinumButton("Cancel", role: .cancel) {
                        stopAllCaptures()
                        handle.close()
                    }
                    PlatinumButton("OK", role: .default, action: save)
                }
            }
        }
        .padding(12)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Platinum.face.color)
        .onAppear {
            coerceDepth()
            refreshPrinters()
            refreshNetworkState()
        }
        .onDisappear { stopAllCaptures() }
        .onChange(of: pane) { _, _ in stopAllCaptures() }
        .onChange(of: config.name) { _, _ in errorMessage = nil }
    }

    private func save() {
        stopAllCaptures()
        if running && pippin {
            var updated = VMStore.shared.vms.first(where: { $0.id == original.id }) ?? original
            updated.pippinControls = config.pippinControls
            if updated != original {
                if !VMStore.shared.save(updated) { return }
            }
            PippinControllerManager.shared.updateControls(updated.effectivePippinControls, for: updated.id)
            handle.close()
            return
        }
        do {
            config.name = try MachineTemplateInstaller.normalizedName(config.name)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            NSSound.beep()
            return
        }
        if config.customResolution && config.graphicsCard == .standard {
            config.width = VMConfig.clampedWidth(Int(widthText) ?? config.width)
            config.height = VMConfig.clampedHeight(Int(heightText) ?? config.height)
        }
        if !copland && !pippin {
            let trimmedDPI = mouseDPIText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedDPI.isEmpty || trimmedDPI.caseInsensitiveCompare("auto") == .orderedSame {
                config.mouseDPI = nil
            } else if let dpiValue = Int(trimmedDPI) {
                config.mouseDPI = VMConfig.clampedMouseDPI(dpiValue)
            } else {
                errorMessage = "Mouse DPI must be Auto or a number between 100 and 100000."
                NSSound.beep()
                return
            }
        }
        if config.machineFamily.supportsNetworking && config.networking {
            if let normalizedMAC = NetworkMAC.normalize(macAddressText) {
                guard NetworkMAC.isValid(normalizedMAC, family: config.machineFamily) else {
                    errorMessage = config.machineFamily == .quadra800
                        ? "Invalid MAC address. Quadra 800 requires unicast 08:00:07:xx:xx:xx."
                        : "Invalid unicast MAC address (expected aa:bb:cc:dd:ee:ff)."
                    NSSound.beep()
                    return
                }
                config.networkMACAddress = normalizedMAC
            } else {
                config.networkMACAddress = nil
            }

            switch config.effectiveNetworkMode {
            case .bridged:
                let chosen = (config.networkInterface ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !chosen.isEmpty else {
                    errorMessage = "Choose a host interface (such as en0) for Bridged networking."
                    NSSound.beep()
                    return
                }
                config.networkInterface = chosen
                config.networkSubnetCIDR = nil
                config.networkPortForwards = nil
            case .shared, .host:
                let trimmedCIDR = subnetCIDRText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedCIDR.isEmpty {
                    guard NetworkCIDR.parseIPv4CIDR(trimmedCIDR) != nil else {
                        errorMessage = "Invalid IPv4 subnet CIDR (example: 192.168.64.1/24)."
                        NSSound.beep()
                        return
                    }
                    config.networkSubnetCIDR = trimmedCIDR
                } else {
                    config.networkSubnetCIDR = nil
                }
                config.networkPortForwards = nil
            case .socket:
                let trimmedEndpoint = socketEndpointText.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolved = trimmedEndpoint.isEmpty ? config.effectiveSocketEndpoint : trimmedEndpoint
                guard NetworkCIDR.validateEndpoint(resolved) else {
                    errorMessage = "Socket endpoint must be host:port (example: 230.0.0.1:1234)."
                    NSSound.beep()
                    return
                }
                config.networkSocketEndpoint = resolved
                config.networkSubnetCIDR = nil
                config.networkPortForwards = nil
            case .user:
                if !portForwards.isEmpty, let validationError = NetworkPortForward.validate(portForwards) {
                    errorMessage = validationError
                    NSSound.beep()
                    return
                }
                config.networkPortForwards = portForwards.isEmpty ? nil : portForwards
                config.networkSubnetCIDR = nil
            }
        }
        coerceDepth()
        if config.machineFamily != original.machineFamily {
            do {
                if config.machineFamily == .powerMacG5 {
                    try Data(repeating: 0xFF, count: OSXNVRAM.byteCount).write(to: config.nvramImageURL, options: .atomic)
                } else if config.machineFamily == .powerMacOSX {
                    let seed = try Data(contentsOf: AppPaths.osxFirmwareDir.appendingPathComponent("macosx-flash-seed.img"))
                    try seed.write(to: config.nvramImageURL, options: .atomic)
                }
            } catch {
                errorMessage = "Could not reset startup memory for the selected model. \(error.localizedDescription)"
                NSSound.beep()
                return
            }
        }
        if config != original {
            if !VMStore.shared.save(config) { return }
        }
        handle.close()
    }

    private var canSwitchOSXHardware: Bool {
        guard original.machineFamily.isOSXFamily else { return false }
        let osVersion = VMTemplateMetadata.load(from: config.folder)?.osVersion
        return PowerMacG5Machine.supportsG5(osVersion: osVersion)
    }

    private var osxModelBinding: Binding<MachineFamily> {
        Binding(
            get: { config.machineFamily },
            set: { newFamily in
                guard newFamily != config.machineFamily, newFamily.isOSXFamily else { return }
                config.machineFamily = newFamily
                config.graphicsCard = .standard
                if newFamily == .powerMacG5 {
                    config.ramMB = PowerMacG5Machine.clampedRAM(max(config.ramMB, PowerMacG5Machine.defaultRAMMB))
                    config.cpuCount = PowerMacG5Machine.defaultCPUs
                } else {
                    config.ramMB = min(max(config.ramMB, 256), 2048)
                    config.cpuCount = nil
                    config.g5GraphicsROMPath = nil
                    config.g5GraphicsGLMode = nil
                    config.sharedFolderPath = nil
                }
                coerceDepth()
            }
        )
    }

    private var cpuCountBinding: Binding<Int> {
        Binding(
            get: { config.effectiveCPUCount },
            set: { config.cpuCount = PowerMacG5Machine.clampedCPUs($0) }
        )
    }

    private var g5GLModeBinding: Binding<G5GraphicsGLMode> {
        Binding(
            get: { config.effectiveG5GLMode },
            set: { config.g5GraphicsGLMode = $0 }
        )
    }

    private static func shortRAMLabel(_ mb: Int) -> String {
        if mb >= 1024 && mb % 1024 == 0 {
            return "\(mb / 1024) GB"
        }
        return "\(mb) MB"
    }

    // MARK: General

    private var generalPane: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Text("Name:").platinumText(.emphasis).frame(width: 82, alignment: .trailing)
                PlatinumTextField(text: $config.name, width: 280)
            }
            if canSwitchOSXHardware {
                HStack(spacing: 10) {
                    Text("Model:").platinumText(.emphasis).frame(width: 82, alignment: .trailing)
                    PlatinumPopUp(selection: osxModelBinding, options: [
                        (MachineFamily.powerMacOSX, "Power Mac G4 (OS X)"),
                        (MachineFamily.powerMacG5, "Power Mac G5 (970FX)"),
                    ], width: 220)
                }
            }
            HStack(spacing: 10) {
                Text("Memory:").platinumText(.emphasis).frame(width: 82, alignment: .trailing)
                if copland {
                    Text("32 MB, the tested Copland configuration").platinumText(.body)
                } else {
                    PlatinumPopUp(selection: $config.ramMB,
                                  options: memoryChoices.map { ($0, Self.shortRAMLabel($0)) }, width: 110)
                    if pippin {
                        Text("Save Flash:").platinumText(.emphasis).padding(.leading, 12)
                        Text("128 KB").platinumText(.body)
                    } else {
                        Text("Hard disk:").platinumText(.emphasis).padding(.leading, 12)
                        Text("\(config.diskSizeGB) GB").platinumText(.body)
                    }
                }
            }
            if config.machineFamily == .powerMacG5 {
                HStack(spacing: 10) {
                    Text("Processors:").platinumText(.emphasis).frame(width: 82, alignment: .trailing)
                    PlatinumPopUp(
                        selection: cpuCountBinding,
                        options: PowerMacG5Machine.cpuPresets.map { ($0, $0 == 1 ? "1 CPU" : "\($0) CPUs") },
                        width: 110
                    )
                    Text("Mac OS X 10.3 uses at most 2 CPUs.").platinumText(.detail)
                }
            }
            if config.machineFamily == .powerMacG4 {
                HStack(alignment: .top, spacing: 10) {
                    Text("Graphics card:").platinumText(.emphasis).frame(width: 82, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 4) {
                        PlatinumRadioGroup(selection: graphicsCard, options: [
                            (GraphicsCard.standard, "Standard"),
                            (GraphicsCard.atiRadeon, "ATI Radeon (3D acceleration)"),
                        ])
                        Text(cardExplanation).platinumText(.detail)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: 390, alignment: .leading)
                    }
                }
            } else if config.machineFamily == .powerMacG5 {
                HStack(alignment: .top, spacing: 10) {
                    Text("Graphics card:").platinumText(.emphasis).frame(width: 82, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 4) {
                        PlatinumPopUp(selection: graphicsCard, options: [
                            (GraphicsCard.standard, "Standard (64 MB VGA)"),
                            (GraphicsCard.atiRadeon9800, "ATI Radeon 9800 (AGP)"),
                            (GraphicsCard.atiRadeon7000, "ATI Radeon 7000 (AGP)"),
                        ], width: 250)
                        Text(cardExplanation).platinumText(.detail)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: 390, alignment: .leading)
                    }
                }
                if config.graphicsCard.isG5Card {
                    let _ = romRefreshToken
                    let resolved = G5GraphicsROM.resolveROMURL(for: config)
                    HStack(spacing: 10) {
                        Text("Card ROM:").platinumText(.emphasis).frame(width: 82, alignment: .trailing)
                        HStack(spacing: 6) {
                            Text(resolved?.lastPathComponent ?? "None chosen")
                                .platinumText(resolved == nil ? .detail : .body)
                                .lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: 160, alignment: .leading)
                                .help(resolved?.path ?? "")
                            PlatinumButton("Choose…", minWidth: 66, action: chooseG5ROM)
                            PlatinumButton("Download…", minWidth: 78) {
                                WindowManager.shared.presentG5GraphicsROMDownload(
                                    card: config.graphicsCard,
                                    machineName: config.name,
                                    parent: handle.window
                                ) { _ in
                                    errorMessage = nil
                                    config.g5GraphicsROMPath = nil
                                    romRefreshToken += 1
                                }
                            }
                            if config.g5GraphicsROMPath != nil {
                                PlatinumButton("Clear", minWidth: 50) {
                                    config.g5GraphicsROMPath = nil
                                    romRefreshToken += 1
                                }
                            }
                        }
                    }
                    if let romURL = resolved,
                       let label = try? G5GraphicsROM.validateROM(at: romURL, for: config.graphicsCard) {
                        Text(label).platinumText(.detail).padding(.leading, 92)
                            .id(romRefreshToken)
                    }
                    if config.graphicsCard == .atiRadeon9800 {
                        HStack(spacing: 10) {
                            Text("3D acceleration:").platinumText(.emphasis).frame(width: 82, alignment: .trailing)
                            PlatinumPopUp(
                                selection: g5GLModeBinding,
                                options: G5GraphicsGLMode.allCases.map { ($0, $0.label) },
                                width: 190
                            )
                        }
                    }
                }
            }
            if pippin {
                VStack(alignment: .leading, spacing: 9) {
                    PlatinumCheckbox("Play the Pippin's sound", isOn: $config.sound)
                        .padding(.leading, 92)
                    HStack(spacing: 6) {
                        let _ = romRefreshToken
                        Text("Boot ROM:").platinumText(.emphasis).frame(width: 82, alignment: .trailing)
                        let resolved = PippinMachine.resolveROMURL(for: config)
                        Text(resolved?.lastPathComponent ?? "Not configured (pippin.rom)")
                            .platinumText(resolved == nil ? .detail : .body)
                            .lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: 146, alignment: .leading)
                        PlatinumButton("Choose…", minWidth: 70, action: choosePippinROM)
                        PlatinumButton("Download…", minWidth: 82) {
                            WindowManager.shared.presentPippinROMDownload(machineName: config.name, parent: handle.window) { _ in
                                errorMessage = nil
                                config.pippinROMPath = nil
                                romRefreshToken += 1
                            }
                        }
                        if config.pippinROMPath?.isEmpty == false {
                            PlatinumButton("Clear", minWidth: 52) {
                                config.pippinROMPath = nil
                                romRefreshToken += 1
                            }
                        }
                    }
                    if let romURL = PippinMachine.resolveROMURL(for: config),
                       let label = try? PippinMachine.validateROM(at: romURL) {
                        Text(label).platinumText(.detail).padding(.leading, 92)
                            .id(romRefreshToken)
                    }
                }
                .padding(.top, 4)
            } else if !copland && !pippin {
                VStack(alignment: .leading, spacing: 7) {
                    PlatinumCheckbox("Use this computer's Internet connection", isOn: $config.networking)
                    PlatinumCheckbox("Play the Mac's sound", isOn: $config.sound)
                    if config.machineFamily == .powerMacG4 {
                        PlatinumCheckbox("PowerPC G4 processor (off for Mac OS 8.5–8.6)", isOn: $config.useG4CPU)
                    }
                    if !config.machineFamily.isOSXFamily {
                        PlatinumCheckbox("Right-click and scroll wheel in classic apps", isOn: $config.classicInputHelpers)
                    }
                    PlatinumCheckbox("Seamless mouse: move in and out freely", isOn: $config.tabletInput)
                    PlatinumCheckbox("Native classic mouse tracking", isOn: $config.legacyMouseTracking)
                    HStack(spacing: 8) {
                        Text("Mouse DPI:").platinumText(.small)
                        PlatinumTextField("Auto", text: $mouseDPIText, width: 76, alignment: .trailing)
                        Text("Auto (1000) or 100–100000").platinumText(.detail)
                    }
                    .disabled(!config.legacyMouseTracking)
                    if config.machineFamily.isOSXFamily {
                        Text("Turn off the seamless mouse to use a relative USB mouse.")
                            .platinumText(.detail)
                    } else {
                        Text("Turn off right-click and scrolling when USB Overdrive is installed in Mac OS 8.5–9.2.2 (68k / System 7 / Mac OS 8.1 use Control-click). Games can still capture the mouse.")
                            .platinumText(.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.leading, 92)
                .padding(.top, 4)
            }
        }
    }

    private var pippinVideoBinding: Binding<PippinVideoOut> {
        Binding(
            get: { config.effectivePippinVideoOut },
            set: { mode in
                config.pippinVideoOut = mode
                let dims = mode.dimensions
                config.width = dims.width
                config.height = dims.height
            }
        )
    }

    private func choosePippinROM() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a 4 MB Apple / Bandai Pippin Kinka boot ROM"
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                _ = try PippinMachine.validateROM(at: url)
                errorMessage = nil
                config.pippinROMPath = url.path
            } catch {
                errorMessage = error.localizedDescription
                NSSound.beep()
            }
        }
    }

    private var memoryChoices: [Int] {
        var choices = config.machineFamily.ramPresets
        if !choices.contains(config.ramMB) { choices.append(config.ramMB); choices.sort() }
        return choices
    }

    // MARK: Display

    @ViewBuilder
    private var displayPane: some View {
        if copland {
            Text("Copland runs at 640 × 480 with 256 colors in its own window. Use Control-+ and Control-− to scale it.")
                .platinumText(.body)
                .fixedSize(horizontal: false, vertical: true)
        } else if pippin {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 9) {
                GridRow {
                    Text("Video output:").platinumText(.emphasis).gridColumnAlignment(.trailing)
                    PlatinumPopUp(selection: pippinVideoBinding,
                                  options: PippinVideoOut.allCases.map { ($0, $0.label) },
                                  width: 210)
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    PlatinumCheckbox("Show the Pippin in a web browser", isOn: $config.useBrowserDisplay)
                }
            }
        } else {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 9) {
                if config.graphicsCard.isG5Card {
                    GridRow {
                        Text("Graphics card:").platinumText(.emphasis).gridColumnAlignment(.trailing)
                        Text("\(config.graphicsCard.label) (configured in General Information)")
                            .platinumText(.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !config.graphicsCard.isG5Card {
                    GridRow {
                        Text("Screen size:").platinumText(.emphasis).gridColumnAlignment(.trailing)
                        sizeControl
                    }
                }
                if config.graphicsCard == .standard && config.customResolution {
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        HStack(spacing: 6) {
                            PlatinumTextField(text: $widthText, width: 60, alignment: .trailing)
                            Text("×").platinumText(.body)
                            PlatinumTextField(text: $heightText, width: 60, alignment: .trailing)
                            PlatinumButton("Match This Display") {
                                guard let screen = NSScreen.main else { return }
                                widthText = String(VMConfig.clampedWidth(Int(screen.frame.width)))
                                heightText = String(VMConfig.clampedHeight(Int(screen.frame.height)))
                            }
                        }
                    }
                }
                if config.graphicsCard == .standard && !config.machineFamily.isOSXFamily {
                    GridRow {
                        Text("Colors:").platinumText(.emphasis)
                        PlatinumPopUp(selection: $config.depth, options: depthChoices.map { ($0.rawValue, $0.label) },
                                      width: 130)
                    }
                }
                if config.machineFamily == .quadra800 {
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        PlatinumCheckbox("Enhanced Quadra video (arbitrary resolutions)", isOn: enhancedFramebuffer)
                    }
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    PlatinumCheckbox("Show the Mac in a web browser", isOn: $config.useBrowserDisplay)
                }
            }
        }
    }

    private var cardExplanation: String {
        switch config.graphicsCard {
        case .standard:
            return config.machineFamily == .powerMacG5
                ? "Works immediately out of the box with all supported Mac OS X releases up to 3840 × 2160. CD starts also use the Standard card."
                : "Any screen size, following the window as you resize it, with Thousands or Millions of colors."
        case .atiRadeon:
            return "An emulated Radeon that uses Mac OS 9's own ATI drivers, so 3D games are drawn by this computer's GPU. Needs ATI's software in Mac OS, as in the Library's Deluxe Macs; without it the Mac starts at 640 × 480. Resizing the window changes the Mac’s resolution, up to 1920 × 1440. CD starts use the Standard card."
        case .atiRadeon9800:
            return "AGP ATI Radeon 9800 Pro for Quartz Extreme and OpenGL in Mac OS X 10.3.9–10.5. Download the verified Mac FCode ROM (after confirming copyright) or choose your own ROM file."
        case .atiRadeon7000:
            return "AGP ATI Radeon 7000 / VE (RV100) for Mac OS X. Download the verified Mac FCode ROM (after confirming copyright) or choose your own ROM file."
        }
    }

    private func chooseG5ROM() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose an Apple Mac FCode ROM file for this Radeon card"
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            config.g5GraphicsROMPath = url.path
            errorMessage = nil
            romRefreshToken += 1
        }
    }

    private var graphicsCard: Binding<GraphicsCard> {
        Binding(
            get: { config.graphicsCard },
            set: { card in
                config.graphicsCard = card
                if card == .atiRadeon {
                    let size = ATIDisplay.size(fitting: config.width, height: config.height)
                    config.width = size.width
                    config.height = size.height
                    config.customResolution = false
                } else if card == .atiRadeon9800 && config.g5GraphicsGLMode == nil {
                    config.g5GraphicsGLMode = .fast
                } else if card.isG5Card {
                    config.customResolution = false
                }
                romRefreshToken += 1
                coerceDepth()
            }
        )
    }

    private var enhancedFramebuffer: Binding<Bool> {
        Binding(
            get: { config.useEnhancedFramebuffer },
            set: { enabled in
                config.useEnhancedFramebuffer = enabled
                if !enabled {
                    config.customResolution = false
                    let standardSizes = Self.builtInQuadraSizes
                    let closest = standardSizes.min { lhs, rhs in
                        abs(lhs.width - config.width) + abs(lhs.height - config.height) <
                        abs(rhs.width - config.width) + abs(rhs.height - config.height)
                    } ?? standardSizes[0]
                    config.width = closest.width
                    config.height = closest.height
                    widthText = String(closest.width)
                    heightText = String(closest.height)
                }
                coerceDepth()
            }
        )
    }

    private enum SizeChoice: Hashable { case preset(ResolutionPreset), custom }

    private static let builtInQuadraSizes: [ResolutionPreset] = [
        ResolutionPreset(width: 640, height: 480),
        ResolutionPreset(width: 800, height: 600),
        ResolutionPreset(width: 1152, height: 870),
    ]

    private var sizeOptions: [(SizeChoice, String)] {
        if config.graphicsCard == .atiRadeon {
            var presets = ATIDisplay.fixedSizes
            if let screen = NSScreen.main,
               let exact = ATIDisplay.exactSize(width: Int(screen.frame.width), height: Int(screen.frame.height)),
               !presets.contains(where: { $0.width == exact.width && $0.height == exact.height }) {
                presets.append(ResolutionPreset(width: exact.width, height: exact.height))
            }
            let current = ResolutionPreset(width: config.width, height: config.height)
            if !presets.contains(current) { presets.append(current) }
            return presets.sorted { ($0.width, $0.height) < ($1.width, $1.height) }.map { (.preset($0), $0.label) }
        }
        if config.machineFamily == .quadra800 && !config.useEnhancedFramebuffer {
            var presets = Self.builtInQuadraSizes
            let current = ResolutionPreset(width: config.width, height: config.height)
            if !presets.contains(current) {
                presets.append(current)
                presets.sort { ($0.width, $0.height) < ($1.width, $1.height) }
            }
            return presets.map { (.preset($0), $0.label) }
        }
        var presets = ResolutionPreset.all
        if !config.customResolution {
            let current = ResolutionPreset(width: config.width, height: config.height)
            if !presets.contains(current) {
                presets.append(current)
                presets.sort { ($0.width, $0.height) < ($1.width, $1.height) }
            }
        }
        return presets.map { (SizeChoice.preset($0), $0.label) } + [(.custom, "Custom…")]
    }

    private var sizeControl: some View {
        let selection = Binding<SizeChoice>(
            get: {
                if config.graphicsCard == .standard && config.customResolution &&
                    !(config.machineFamily == .quadra800 && !config.useEnhancedFramebuffer) {
                    return .custom
                }
                return .preset(ResolutionPreset(width: config.width, height: config.height))
            },
            set: { choice in
                switch choice {
                case .preset(let preset):
                    config.customResolution = false
                    config.width = preset.width
                    config.height = preset.height
                    widthText = String(preset.width)
                    heightText = String(preset.height)
                case .custom:
                    config.customResolution = true
                }
                coerceDepth()
            }
        )
        return PlatinumPopUp(selection: selection, options: sizeOptions, width: 150)
    }

    private var depthChoices: [ColorDepth] {
        if config.machineFamily.isOSXFamily { return [.millions] }
        if config.machineFamily == .powerMacG4 { return [.thousands, .millions] }
        if config.useEnhancedFramebuffer || config.width < 1152 { return ColorDepth.allCases }
        return [.greys256]
    }

    private func coerceDepth() {
        let allowed = depthChoices
        guard let fallback = allowed.first else { return }
        if !allowed.contains(where: { $0.rawValue == config.depth }) {
            config.depth = fallback.rawValue
        }
    }

    // MARK: Controls (Pippin)

    private var controlsBinding: Binding<PippinControlConfig> {
        Binding(
            get: { config.effectivePippinControls },
            set: { config.pippinControls = $0 }
        )
    }

    @ViewBuilder
    private var controlsPane: some View {
        PippinControlsEditorView(controls: controlsBinding)
    }

    private func stopAllCaptures() {
        controllerManager.cancelGamepadCapture()
    }

    // MARK: Network

    @ViewBuilder
    private var networkPane: some View {
        if !config.machineFamily.supportsNetworking {
            Text(pippin ? "Networking is unavailable for Apple Pippin." : "Networking is unavailable for Copland.")
                .platinumText(.body)
        } else {
            PlatinumScrollView(line: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    PlatinumCheckbox("Enable Ethernet networking", isOn: $config.networking)

                if config.networking {
                    PlatinumGroupBox("Connection Mode") {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 10) {
                                Text("Mode:").platinumText(.emphasis)
                                PlatinumPopUp(
                                    selection: networkModeBinding,
                                    options: NetworkMode.allCases.map { ($0, $0.label) },
                                    width: 220
                                )
                                Spacer()
                            }
                            Text(config.effectiveNetworkMode.summary)
                                .platinumText(.detail)
                                .fixedSize(horizontal: false, vertical: true)

                            switch config.effectiveNetworkMode {
                            case .bridged:
                                bridgedModeControls
                            case .shared, .host:
                                vmnetSubnetControls
                            case .socket:
                                socketModeControls
                            case .user:
                                portForwardControls
                            }
                        }
                    }

                    PlatinumGroupBox("Retro Web Proxy") {
                        VStack(alignment: .leading, spacing: 5) {
                            PlatinumCheckbox("Retro Web Proxy (HTTPS \u{2192} HTTP)", isOn: $config.retroWebProxy)
                                .disabled(!config.usesSLIRPNetworking)
                            Text(config.usesSLIRPNetworking
                                 ? "Zero-config HTTP browsing + proxy 10.0.2.5:8080. Upgrades modern HTTPS sites and converts WebP/AVIF for classic browsers."
                                 : "Available only in Shared NAT (SLIRP) mode (currently \(config.effectiveNetworkMode.shortLabel)).")
                                .platinumText(.detail)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    PlatinumGroupBox("Ethernet Hardware") {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 10) {
                                Text("Adapter:").platinumText(.emphasis)
                                PlatinumPopUp(
                                    selection: nicModelBinding,
                                    options: NetworkNICModel.supportedModels(for: config.machineFamily)
                                        .map { ($0, $0.label) },
                                    width: 245
                                )
                                Spacer()
                            }
                            HStack(spacing: 8) {
                                Text("MAC Address:").platinumText(.emphasis)
                                PlatinumTextField(
                                    config.machineFamily == .quadra800 ? "Automatic (08:00:07:…)" : "Automatic",
                                    text: $macAddressText,
                                    width: 175
                                )
                                PlatinumButton("Generate", minWidth: 74) {
                                    macAddressText = NetworkMAC.randomUnicast(for: config.machineFamily)
                                    errorMessage = nil
                                }
                                if !macAddressText.isEmpty {
                                    PlatinumButton("Clear", minWidth: 54) {
                                        macAddressText = ""
                                        errorMessage = nil
                                    }
                                }
                            }
                            if config.machineFamily == .quadra800 {
                                Text("Quadra 800 enforces Apple\u{2019}s 08:00:07 OUI prefix on SONIC Ethernet.")
                                    .platinumText(.detail)
                            }
                        }
                    }
                }
                }
                .padding(.trailing, 4)
            }
        }
    }

    @ViewBuilder
    private var bridgedModeControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Interface:").platinumText(.small)
                PlatinumPopUp(
                    selection: bridgedInterfaceBinding,
                    options: bridgedInterfaceOptions,
                    width: 260
                )
                PlatinumButton("Refresh", minWidth: 66) {
                    refreshNetworkState()
                }
            }
            helperStatusBlock
        }
    }

    @ViewBuilder
    private var vmnetSubnetControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Subnet CIDR:").platinumText(.small)
                PlatinumTextField("192.168.64.1/24", text: $subnetCIDRText, width: 150)
                Text("Optional IPv4 CIDR").platinumText(.detail)
            }
            helperStatusBlock
        }
    }

    @ViewBuilder
    private var helperStatusBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Helper Service: \(helperManager.statusDescription)")
                    .platinumText(.detail)
                    .lineLimit(2)
                Spacer()
                if helperManager.status == .enabled {
                    PlatinumButton("Uninstall", minWidth: 72) {
                        helperManager.unregisterHelper()
                    }
                } else if ProcessInfo.processInfo.environment["CLASSICMAC_NETHELPER_SOCKET"] == nil {
                    PlatinumButton("Install Helper", minWidth: 96) {
                        helperManager.registerHelper()
                    }
                }
            }
            if let statusErr = helperManager.lastStatusMessage {
                Text(statusErr)
                    .platinumText(.detail)
                    .foregroundStyle(Platinum.errorText.color)
                    .fixedSize(horizontal: false, vertical: true)
            } else if ProcessInfo.processInfo.environment["CLASSICMAC_NETHELPER_SOCKET"] == nil &&
                      helperManager.status != .enabled {
                Text("Requires macOS background daemon approval (System Settings \u{2192} Login Items) for vmnet access.")
                    .platinumText(.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var socketModeControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Socket Role:").platinumText(.small)
                PlatinumPopUp(
                    selection: socketModeBinding,
                    options: NetworkSocketMode.allCases.map { ($0, $0.label) },
                    width: 190
                )
            }
            HStack(spacing: 8) {
                Text("Endpoint:").platinumText(.small)
                PlatinumTextField(
                    config.effectiveSocketMode == .mcast
                        ? NetworkSocketMode.defaultMulticastEndpoint
                        : NetworkSocketMode.defaultTCPEndpoint,
                    text: $socketEndpointText,
                    width: 185
                )
                Text("host:port").platinumText(.detail)
            }
        }
    }

    @ViewBuilder
    private var portForwardControls: some View {
        VStack(alignment: .leading, spacing: 5) {
            if portForwards.isEmpty {
                Text("No port forwards configured (guest sees gateway 10.0.2.2).")
                    .platinumText(.detail)
            } else {
                ForEach($portForwards) { $rule in
                    HStack(spacing: 8) {
                        Text("\(rule.normalizedProto.uppercased()) \(rule.effectiveHostAddress):\(rule.hostPort) \u{2192} guest:\(rule.guestPort)")
                            .platinumText(.small)
                        Spacer()
                        PlatinumTextField("Label", text: Binding(
                            get: { rule.label ?? "" },
                            set: { rule.label = $0.isEmpty ? nil : String($0.prefix(64)) }
                        ), width: 124)
                        PlatinumButton("Remove", minWidth: 64) {
                            portForwards.removeAll { $0.id == rule.id }
                        }
                    }
                }
            }
            HStack(spacing: 6) {
                PlatinumPopUp(
                    selection: $newForwardProto,
                    options: [("tcp", "TCP"), ("udp", "UDP")],
                    width: 68
                )
                PlatinumTextField("127.0.0.1", text: $newForwardHost, width: 96)
                PlatinumTextField("Host Port", text: $newForwardHostPort, width: 72, alignment: .trailing)
                Text("\u{2192}").platinumText(.small)
                PlatinumTextField("Guest", text: $newForwardGuestPort, width: 64, alignment: .trailing)
                PlatinumButton("Add", minWidth: 50) {
                    addPortForward()
                }
            }
        }
    }

    private var networkModeBinding: Binding<NetworkMode> {
        Binding(
            get: { config.effectiveNetworkMode },
            set: { newMode in
                config.networkMode = newMode == .user ? nil : newMode
                if newMode == .bridged && (config.networkInterface ?? "").isEmpty {
                    config.networkInterface = hostInterfaces.first(where: { $0.isUp })?.bsdName
                        ?? hostInterfaces.first?.bsdName
                        ?? "en0"
                }
                if newMode == .socket && socketEndpointText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    socketEndpointText = config.effectiveSocketMode == .mcast
                        ? NetworkSocketMode.defaultMulticastEndpoint
                        : NetworkSocketMode.defaultTCPEndpoint
                }
                errorMessage = nil
            }
        )
    }

    private var nicModelBinding: Binding<NetworkNICModel> {
        Binding(
            get: { config.networkNICModel ?? .auto },
            set: { newNIC in
                config.networkNICModel = newNIC == .auto ? nil : newNIC
                errorMessage = nil
            }
        )
    }

    private var socketModeBinding: Binding<NetworkSocketMode> {
        Binding(
            get: { config.effectiveSocketMode },
            set: { newSocketMode in
                let prevDefault = config.effectiveSocketMode == .mcast
                    ? NetworkSocketMode.defaultMulticastEndpoint
                    : NetworkSocketMode.defaultTCPEndpoint
                config.networkSocketMode = newSocketMode == .mcast ? nil : newSocketMode
                if socketEndpointText.isEmpty || socketEndpointText == prevDefault {
                    socketEndpointText = newSocketMode == .mcast
                        ? NetworkSocketMode.defaultMulticastEndpoint
                        : NetworkSocketMode.defaultTCPEndpoint
                }
                errorMessage = nil
            }
        )
    }

    private var bridgedInterfaceOptions: [(String, String)] {
        var options = hostInterfaces.map { ($0.bsdName, $0.pickerLabel) }
        if options.isEmpty {
            options.append(("en0", "en0 \u{2014} Built-in Interface"))
        }
        if let selected = config.networkInterface,
           !selected.isEmpty,
           !options.contains(where: { $0.0 == selected }) {
            options.append((selected, "\(selected) (Custom)"))
        }
        return options
    }

    private var bridgedInterfaceBinding: Binding<String> {
        Binding(
            get: {
                if let selected = config.networkInterface, !selected.isEmpty {
                    return selected
                }
                return hostInterfaces.first(where: { $0.isUp })?.bsdName
                    ?? hostInterfaces.first?.bsdName
                    ?? "en0"
            },
            set: { value in
                config.networkInterface = value
                errorMessage = nil
            }
        )
    }

    private func addPortForward() {
        guard let hPort = Int(newForwardHostPort.trimmingCharacters(in: .whitespacesAndNewlines)),
              let gPort = Int(newForwardGuestPort.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            errorMessage = "Enter numeric Host Port and Guest Port values (1\u{2013}65535)."
            NSSound.beep()
            return
        }
        let rule = NetworkPortForward(
            proto: newForwardProto,
            hostAddress: newForwardHost.trimmingCharacters(in: .whitespacesAndNewlines),
            hostPort: hPort,
            guestPort: gPort
        )
        var candidate = portForwards
        candidate.append(rule)
        if let err = NetworkPortForward.validate(candidate) {
            errorMessage = err
            NSSound.beep()
            return
        }
        portForwards = candidate
        newForwardHostPort = ""
        newForwardGuestPort = ""
        errorMessage = nil
    }

    private func refreshNetworkState() {
        helperManager.refreshStatus()
        DispatchQueue.global(qos: .userInitiated).async {
            let discovered = NetworkInterfaceDiscovery.bridgableInterfaces()
            DispatchQueue.main.async {
                hostInterfaces = discovered
                if config.effectiveNetworkMode == .bridged,
                   (config.networkInterface ?? "").isEmpty {
                    config.networkInterface = discovered.first(where: { $0.isUp })?.bsdName
                        ?? discovered.first?.bsdName
                        ?? "en0"
                }
            }
        }
    }

    // MARK: Sharing & Storage

    @ViewBuilder
    private var sharingPane: some View {
        if !config.machineFamily.supportsSharedFolder && !config.machineFamily.supportsExtraDisks && !config.machineFamily.supportsHardDisk {
            let message = pippin
                ? "Shared folders and additional hard drives are unavailable for Apple Pippin."
                : "Shared folders and additional hard drives are unavailable for Copland."
            Text(message).platinumText(.body)
        } else {
            PlatinumScrollView(line: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    if config.machineFamily.supportsHardDisk && !copland {
                        startupDiskGrowSection
                    }

                    PlatinumGroupBox("Shared Folder") {
                    if !config.machineFamily.supportsSharedFolder {
                        Text("Shared folders are unavailable for Mac OS X on Power Mac G4. Use HTTP, FTP, SMB, or disc images instead.")
                            .platinumText(.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Share a folder from this computer. It appears on the classic Mac's desktop as a disk.")
                                .platinumText(.small)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 10) {
                                PlatinumIcon("folder", size: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    if let path = config.sharedFolderPath, !path.isEmpty {
                                        Text(URL(fileURLWithPath: path).lastPathComponent).platinumText(.emphasis)
                                        Text(path).platinumText(.detail).lineLimit(1).truncationMode(.middle)
                                    } else {
                                        Text("No folder shared").platinumText(.emphasis)
                                    }
                                }
                                Spacer()
                            }
                            HStack(spacing: Platinum.buttonGap) {
                                PlatinumButton(config.hasSharedFolder ? "Choose Another…" : "Choose Folder…", action: chooseFolder)
                                if config.hasSharedFolder {
                                    PlatinumButton("Stop Sharing") { config.sharedFolderPath = nil }
                                }
                            }
                            if config.hasSharedFolder {
                                Text("Appears as the disk \u{201C}\(config.sharedVolumeName)\u{201D}." +
                                     (config.bootFromCD && config.cdImagePath?.isEmpty == false
                                      ? " Sharing is off while the Mac starts up from a CD." : ""))
                                    .platinumText(.detail)
                            }
                            if config.machineFamily == .powerMacG5 {
                                Text("Exposed over PCI-X (virtio-9p). Mac OS X guests require the osx9p VirtIO 9P kernel extension installed to mount shared folders.")
                                    .platinumText(.detail)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                if config.machineFamily.supportsExtraDisks {
                    PlatinumGroupBox("Additional Hard Drives") {
                        VStack(alignment: .leading, spacing: 7) {
                            let extraPaths = config.effectiveExtraDiskPaths
                            if extraPaths.isEmpty {
                                Text("Attach up to \(VMConfig.maxExtraDisks) extra hard drive images (.img, .dsk, .raw, or .qcow2) alongside the startup disk.")
                                    .platinumText(.detail)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                ForEach(Array(extraPaths.enumerated()), id: \.offset) { index, path in
                                    let exists = FileManager.default.isReadableFile(atPath: path)
                                    let fmt = VMConfig.diskFormat(for: path).uppercased()
                                    HStack(spacing: 8) {
                                        PlatinumIcon("disk", size: 16, dimmed: !exists)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(URL(fileURLWithPath: path).lastPathComponent)
                                                .platinumText(exists ? .emphasis : .disabled)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                                .help(path)
                                            Text("Drive \(index + 2) · \(fmt)" + (exists ? "" : " · Missing"))
                                                .platinumText(.detail)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 6)
                                        PlatinumButton("Remove", minWidth: 64) {
                                            removeExtraDisk(at: index)
                                        }
                                    }
                                }
                            }
                            HStack(spacing: Platinum.buttonGap) {
                                PlatinumButton("Add Disk Image…", minWidth: 112, action: addExtraDisk)
                                    .disabled(extraPaths.count >= VMConfig.maxExtraDisks)
                                Spacer()
                                Text("\(extraPaths.count)/\(VMConfig.maxExtraDisks) attached")
                                    .platinumText(.detail)
                            }
                        }
                    }
                }
                }
                .padding(.trailing, 4)
            }
        }
    }

    @ViewBuilder
    private var startupDiskGrowSection: some View {
        let options = Self.expandDiskPresets(largerThan: config.diskSizeGB)
        PlatinumGroupBox("Startup Hard Disk") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    PlatinumIcon("disk", size: 16)
                    Text("Current size: \(config.diskSizeGB) GB").platinumText(.emphasis)
                    Spacer()
                    if !options.isEmpty {
                        PlatinumPopUp(
                            selection: $expandDiskTargetGB,
                            options: options.map { ($0, "\($0) GB") },
                            width: 84
                        )
                        .disabled(running || isExpandingDisk)
                        PlatinumButton(isExpandingDisk ? "Expanding…" : "Expand Disk…", minWidth: 102) {
                            confirmExpandDisk()
                        }
                        .disabled(running || isExpandingDisk || expandDiskTargetGB <= config.diskSizeGB)
                    } else {
                        Text("Maximum preset reached").platinumText(.detail)
                    }
                }
                if let diskStatusMessage {
                    Text(diskStatusMessage)
                        .platinumText(.detail)
                        .foregroundStyle(diskStatusIsError ? Platinum.errorText.color : Platinum.dimText.color)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Growing the virtual disk never erases data. After starting up, use Disk Utility (Mac OS X) or Drive Setup to expand or partition the new space.")
                        .platinumText(.detail)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func confirmExpandDisk() {
        let targetGB = expandDiskTargetGB
        guard !running, targetGB > config.diskSizeGB else { return }
        WindowManager.shared.alert(
            .caution,
            "Expand \u{201C}\(config.name)\u{201D} startup disk to \(targetGB) GB?",
            informative: "This grows \(config.diskImageName) from \(config.diskSizeGB) GB to \(targetGB) GB. Shrinking is not supported. Inside the guest, open Disk Utility (Mac OS X) or a disk partitioning tool to use the additional space.",
            buttons: [
                PlatinumAlertButton("Expand Disk", role: .default) {
                    performExpandDisk(to: targetGB)
                },
                PlatinumAlertButton("Cancel", role: .cancel),
            ],
            parent: handle.window
        )
    }

    private func performExpandDisk(to targetGB: Int) {
        isExpandingDisk = true
        diskStatusIsError = false
        diskStatusMessage = "Expanding disk to \(targetGB) GB…"
        let diskURL = config.diskImageURL
        let vmID = original.id
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                QEMUManager.resizeDiskImage(at: diskURL, newSizeGB: targetGB)
            }.value
            isExpandingDisk = false
            switch result {
            case .success:
                config.diskSizeGB = targetGB
                let nextOptions = Self.expandDiskPresets(largerThan: targetGB)
                expandDiskTargetGB = nextOptions.first ?? targetGB
                if var stored = VMStore.shared.vms.first(where: { $0.id == vmID }) {
                    stored.diskSizeGB = targetGB
                    _ = VMStore.shared.save(stored)
                }
                diskStatusIsError = false
                diskStatusMessage = "Expanded startup disk to \(targetGB) GB. Start up the Mac and expand or add a partition to use the new space."
            case .failure(let message):
                diskStatusIsError = true
                diskStatusMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
                NSSound.beep()
            }
        }
    }

    private func addExtraDisk() {
        guard config.effectiveExtraDiskPaths.count < VMConfig.maxExtraDisks else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["img", "dsk", "raw", "qcow2"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "Choose an additional hard drive image (.img, .dsk, .raw, or .qcow2)"
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.path
        do {
            try VMConfig.validateExtraDiskPath(
                path,
                existingPaths: config.effectiveExtraDiskPaths,
                bootDiskURL: config.diskImageURL
            )
            var list = config.effectiveExtraDiskPaths
            list.append(path)
            config.extraDiskPaths = list
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            NSSound.beep()
        }
    }

    private func removeExtraDisk(at index: Int) {
        var list = config.effectiveExtraDiskPaths
        guard list.indices.contains(index) else { return }
        list.remove(at: index)
        config.extraDiskPaths = list.isEmpty ? nil : list
        errorMessage = nil
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder on this computer to share with your classic Mac"
        panel.prompt = "Share"
        if panel.runModal() == .OK, let url = panel.url {
            config.sharedFolderPath = url.path
        }
    }

    // MARK: Printing

    @ViewBuilder
    private var printingPane: some View {
        if !config.machineFamily.supportsPrinting {
            Text(pippin ? "Printing is unavailable for Apple Pippin." : "Printing is unavailable for Copland.")
                .platinumText(.body)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                PlatinumCheckbox("Enable virtual printer (off by default)", isOn: $config.printingEnabled)

                HStack(spacing: 10) {
                    Text("Printer:").platinumText(.emphasis)
                    PlatinumPopUp(selection: printerSelection, options: printerOptions, width: 280)
                }

                HStack(spacing: Platinum.buttonGap) {
                    PlatinumButton("Refresh Printers") {
                        refreshPrinters(announce: true)
                    }
                    PlatinumButton("Print Test Page") {
                        printTestPage()
                    }
                    .disabled(isPrintingTestPage)
                }

                if let printingStatusMessage {
                    Text(printingStatusMessage)
                        .platinumText(.small)
                        .foregroundStyle(printingStatusIsError ? Platinum.errorText.color : Platinum.dimText.color)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 3) {
                    if config.networking && !config.usesSLIRPNetworking {
                        Text("Note: Virtual Printing (10.0.2.4) uses SLIRP guestfwd and is inactive while Network mode is \(config.effectiveNetworkMode.shortLabel). Switch to Shared NAT (SLIRP) or turn off Ethernet networking to use Virtual Printing.")
                            .platinumText(.detail)
                            .foregroundStyle(Platinum.errorText.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Guest connection: 10.0.2.4 · LPD queue classicmac · IPP ipp://10.0.2.4:631/printers/classicmac · JetDirect 9100.")
                        .platinumText(.detail)
                        .fixedSize(horizontal: false, vertical: true)
                    if config.machineFamily == .powerMacG4 {
                        Text("Mac OS 9 automatically creates “ClassicMac Printer” on the desktop when enabled.")
                            .platinumText(.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if HostPrinterManager.ghostscriptPath() == nil {
                        Text("Tip: Install Ghostscript (brew install ghostscript) for Save as PDF and AirPrint or raster printers.")
                            .platinumText(.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private var printerSelection: Binding<String> {
        Binding(
            get: { config.printerName ?? "" },
            set: { value in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                config.printerName = trimmed.isEmpty ? nil : trimmed
                printingStatusMessage = nil
            }
        )
    }

    private var printerOptions: [(String, String)] {
        let defaultDisplay: String? = defaultPrinterQueue.flatMap { queue in
            printers.first(where: { $0.queueName == queue })?.displayName ?? queue
        }
        let defaultLabel = defaultDisplay.map { "System Default (\($0))" } ?? "System Default Printer"
        var options: [(String, String)] = [("", defaultLabel)]
        for printer in printers {
            let label = printer.isDefault ? "\(printer.displayName) (Default)" : printer.displayName
            options.append((printer.queueName, label))
        }
        if let saved = config.printerName,
           !saved.isEmpty,
           saved != HostPrinterManager.pdfTargetValue,
           !printers.contains(where: { $0.queueName == saved }) {
            options.append((saved, "\(saved) (Offline)"))
        }
        options.append((HostPrinterManager.pdfTargetValue, "Save as PDF (Printed PDFs)"))
        return options
    }

    private func refreshPrinters(announce: Bool = false) {
        DispatchQueue.global(qos: .userInitiated).async {
            let discovered = HostPrinterManager.availablePrinters()
            let defaultQueue = HostPrinterManager.defaultPrinterQueue()
            DispatchQueue.main.async {
                printers = discovered
                defaultPrinterQueue = defaultQueue
                if announce {
                    printingStatusIsError = false
                    printingStatusMessage = discovered.isEmpty
                        ? "No CUPS printers found. You can still use Save as PDF."
                        : "Found \(discovered.count) printer\(discovered.count == 1 ? "" : "s")."
                }
            }
        }
    }

    private func printTestPage() {
        isPrintingTestPage = true
        printingStatusMessage = "Sending test page…"
        printingStatusIsError = false
        let targetPrinter = config.printerName
        let pdfDir = HostPrinterManager.defaultPDFOutputDirectory(for: config)
        let targetLabel: String
        if targetPrinter == HostPrinterManager.pdfTargetValue {
            targetLabel = "Save as PDF"
        } else if let targetPrinter, !targetPrinter.isEmpty {
            targetLabel = targetPrinter
        } else {
            targetLabel = defaultPrinterQueue ?? "System Default Printer"
        }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""

        DispatchQueue.global(qos: .userInitiated).async {
            let ps = HostPrinterManager.generateTestPostScript(targetLabel: targetLabel, version: version)
            do {
                let result = try HostPrinterManager.submitJob(
                    data: ps,
                    jobName: "ClassicMac Test Page (\(targetLabel))",
                    targetPrinter: targetPrinter,
                    pdfOutputDir: pdfDir
                )
                DispatchQueue.main.async {
                    isPrintingTestPage = false
                    printingStatusIsError = false
                    if let url = result.savedPDFURL {
                        printingStatusMessage = "Saved test PDF: \(url.lastPathComponent)"
                    } else {
                        printingStatusMessage = "Sent test page to \(result.target)."
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    isPrintingTestPage = false
                    printingStatusIsError = true
                    printingStatusMessage = error.localizedDescription
                }
            }
        }
    }
}

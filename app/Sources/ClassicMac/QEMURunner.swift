import Foundation
import SwiftUI
import AppKit
import Darwin

enum CommandResult {
    case success(String)
    case failure(String)
}

// Thread-safe accumulator for subprocess output read on a background queue.
final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func string() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

// QEMU recognizes the Finder menu bar directly in guest VRAM and atomically
// hands its startup-only instruction clock back to real time. This bounded
// host fallback guarantees an unusual theme or unsupported guest never stays
// instruction-timed after startup.
final class BootClockHandoff: @unchecked Sendable {
    private let socketPath: String
    private let queue = DispatchQueue.global(qos: .userInitiated)
    private let lock = NSLock()
    private var workItem: DispatchWorkItem?
    private var cancelled = false

    init(socketPath: String) {
        self.socketPath = socketPath
    }

    func start(delay: TimeInterval = 15.0) {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return }
        workItem?.cancel()
        let path = socketPath
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isCancelled else { return }
            _ = HMPClient.command("classicmac-boot-complete",
                                  socketPath: path)
        }
        workItem = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let item = workItem
        workItem = nil
        lock.unlock()
        item?.cancel()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func run() {
        start()
    }
}

// Launches and tracks emulator processes, and builds qemu-img and
// qemu-system-m68k / qemu-system-ppc command lines from a VMConfig.
@MainActor
final class QEMUManager: ObservableObject {
    static let shared = QEMUManager()

    @Published private(set) var runningIDs: Set<UUID> = [] {
        didSet { updateRunningActivity() }
    }
    @Published private(set) var pausedIDs: Set<UUID> = []
    @Published private(set) var mutedIDs: Set<UUID> = []
    @Published private(set) var browserURLs: [UUID: URL] = [:]
    // The latest screen capture of each machine, refreshed while it runs and
    // kept after shutdown so the library shows what was last on screen.
    @Published private(set) var previews: [UUID: NSImage] = [:]
    @Published private(set) var coplandHaltedIDs: Set<UUID> = []
    /// The host renderer drawing each running ATI Mac's 3D ("" when 3D is off).
    @Published private(set) var atiRenderers: [UUID: String] = [:]
    @Published var lastError: AppError?
    @Published private(set) var pendingStopID: UUID?
    @Published var pendingMissingPippinROMVM: VMConfig?
    @Published var pendingMissingG5GraphicsROMVM: VMConfig?

    private var coplandControls: [UUID: Pipe] = [:]
    private var processes: [UUID: Process] = [:]
    private var browserServers: [UUID: BrowserDisplayServer] = [:]
    private var printServers: [UUID: PrintServer] = [:]
    private var webProxies: [UUID: RetroWebProxy] = [:]
    private var sessionLogWriters: [UUID: SessionLogWriter] = [:]
    private var netSessions: [UUID: NetHelperSession] = [:]
    private var qmpMonitors: [UUID: QMPEventMonitor] = [:]
    private var previewTimers: [UUID: Timer] = [:]
    private var lastPreviewGenerations: [UUID: UInt64] = [:]
    private var runningActivity: NSObjectProtocol?
    private var bootClockHandoffs: [UUID: BootClockHandoff] = [:]
    private var forcedStopWorkItems: [UUID: DispatchWorkItem] = [:]
    private var intentionalForceStopIDs: Set<UUID> = []
    private var osxRestartRequestedIDs: Set<UUID> = []
    private var osxShutdownTasks: [UUID: Task<Void, Never>] = [:]
    private var runningFamilies: [UUID: MachineFamily] = [:]
    private var runningNames: [UUID: String] = [:]
    private var activeConfigs: [UUID: VMConfig] = [:]
    private var activeSessionOverrides: [UUID: CLISessionOverrides] = [:]
    private var activeFullScreenLaunches: Set<UUID> = []
    var onMachineExited: ((UUID, Bool, String?) -> Void)?

    func activeConfig(for id: UUID) -> VMConfig? {
        activeConfigs[id]
    }

    private func updateRunningActivity() {
        if !runningIDs.isEmpty && runningActivity == nil {
            runningActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical],
                reason: "Running Classic Mac virtual machine"
            )
        } else if runningIDs.isEmpty, let activity = runningActivity {
            ProcessInfo.processInfo.endActivity(activity)
            runningActivity = nil
        }
    }

    func isRunning(_ id: UUID) -> Bool {
        runningIDs.contains(id)
    }

    func isPaused(_ id: UUID) -> Bool {
        pausedIDs.contains(id)
    }

    func isMuted(_ id: UUID) -> Bool {
        mutedIDs.contains(id)
    }

    private func isOSX(_ id: UUID) -> Bool {
        if let family = runningFamilies[id] {
            return family.isOSXFamily
        }
        return VMStore.shared.vms.first(where: { $0.id == id })?.machineFamily.isOSXFamily == true
    }

    static func monitorSocketURL(for id: UUID) -> URL {
        // Unix domain socket paths must fit in sockaddr_un (< 104 bytes on macOS),
        // so the long Application Support path cannot be used. Keep it short.
        AppPaths.runtimeSocketDir.appendingPathComponent("\(id.uuidString).sock")
    }

    static func qmpSocketURL(for id: UUID) -> URL {
        AppPaths.runtimeSocketDir.appendingPathComponent("\(id.uuidString).qmp.sock")
    }

    // SHUTDOWN event reasons after which the VM should boot right back up:
    // a restart chosen inside the guest, or the app's own Restart command
    // (system_reset over the monitor socket). VMs run with
    // -action reboot=shutdown, so both arrive as a clean exit + this reason.
    // Besides avoiding mac99's broken in-place reset, that boundary lets the
    // app inspect an installer-written disk before choosing the next boot.
    private static let relaunchReasons: Set<String> = ["guest-reset", "host-qmp-system-reset"]

    func start(_ config: VMConfig) {
        start(config, sessionOverrides: nil, fullScreen: false)
    }

    func start(_ config: VMConfig, sessionOverrides: CLISessionOverrides?, fullScreen: Bool) {
        let effectiveConfig: VMConfig
        if let sessionOverrides {
            do {
                effectiveConfig = try sessionOverrides.applying(to: config)
            } catch {
                lastError = AppError(
                    "Couldn't Start \u{201C}\(config.name)\u{201D}",
                    error.localizedDescription
                )
                return
            }
            activeSessionOverrides[config.id] = sessionOverrides
        } else {
            effectiveConfig = config
            activeSessionOverrides.removeValue(forKey: config.id)
        }
        if fullScreen {
            activeFullScreenLaunches.insert(config.id)
        } else {
            activeFullScreenLaunches.remove(config.id)
        }
        if let scale = sessionOverrides?.scaleMode?.guestDisplayScale {
            GuestWindows.shared.setSessionScaleMode(scale, for: config.id)
        } else {
            GuestWindows.shared.setSessionScaleMode(nil, for: config.id)
        }
        start(effectiveConfig, reusing: nil, openDisplay: true, fullScreen: fullScreen)
    }

    func startPreservingSession(_ config: VMConfig) {
        let overrides = activeSessionOverrides[config.id]
        let fullScreen = activeFullScreenLaunches.contains(config.id)
        start(config, sessionOverrides: overrides, fullScreen: fullScreen)
    }

    private func start(
        _ config: VMConfig,
        reusing browserServer: BrowserDisplayServer?,
        openDisplay: Bool,
        fullScreen: Bool = false
    ) {
        if runningIDs.contains(config.id) {
            return
        }
        guard AppPaths.qemuIsAvailable(for: config.machineFamily) else {
            lastError = AppError(
                "Couldn't Start \u{201C}\(config.name)\u{201D}",
                "This copy of ClassicMac is missing its emulation engine. Reinstall ClassicMac to fix this. (Developers: run scripts/build-qemu.sh, then scripts/bundle-qemu.sh.)"
            )
            return
        }
        if config.machineFamily == .pippin && PippinMachine.resolveROMURL(for: config) == nil {
            pendingMissingPippinROMVM = config
            return
        }
        if config.machineFamily == .powerMacG5 &&
            QEMUManager.effectiveGraphicsCard(for: config).isG5Card &&
            G5GraphicsROM.resolveROMURL(for: config) == nil {
            pendingMissingG5GraphicsROMVM = config
            return
        }
        if let preflightError = QEMUManager.preflight(config) {
            lastError = preflightError
            return
        }
        VMCheckpointStore.createPreRecoveryBackupIfNeeded(for: config)
        QEMUManager.applyQuadraBootPRAM(for: config)

        let displayServer: BrowserDisplayServer?
        if config.useBrowserDisplay {
            do {
                displayServer = try browserServer ?? BrowserDisplayServer.start(for: config)
            } catch {
                lastError = AppError(
                    "Couldn't Start \u{201C}\(config.name)\u{201D}",
                    "The local browser display could not be started. \(error.localizedDescription)"
                )
                return
            }
        } else {
            displayServer = nil
        }

        // Remove any stale sockets so QEMU can bind fresh ones.
        try? FileManager.default.removeItem(at: QEMUManager.monitorSocketURL(for: config.id))
        try? FileManager.default.removeItem(at: QEMUManager.qmpSocketURL(for: config.id))
        if let displayServer {
            try? FileManager.default.removeItem(at: displayServer.endpoint.vncSocketURL)
        }

        if QEMUManager.usesClassicMacDisplay(config) {
            activeConfigs[config.id] = config
            do {
                _ = try GuestWindows.shared.prepare(config)
            } catch {
                activeConfigs.removeValue(forKey: config.id)
                lastError = AppError(
                    "Couldn't Start \u{201C}\(config.name)\u{201D}",
                    "The Mac's screen could not be prepared. \(error.localizedDescription)"
                )
                return
            }
        }

        let netSession: NetHelperSession?
        if config.networking && config.machineFamily.supportsNetworking && config.effectiveNetworkMode.requiresPrivilegedHelper {
            do {
                netSession = try NetHelperSession.start(
                    for: config,
                    controlSocketPath: NetworkHelperManager.shared.activeControlSocketPath
                )
            } catch {
                if let displayServer {
                    if browserServers[config.id] === displayServer {
                        stopBrowserDisplay(for: config.id)
                    } else {
                        displayServer.stop()
                    }
                }
                GuestWindows.shared.machineStopped(config.id)
                activeConfigs.removeValue(forKey: config.id)
                lastError = AppError(
                    "Couldn't Start \u{201C}\(config.name)\u{201D}",
                    error.localizedDescription
                )
                return
            }
        } else {
            netSession = nil
        }

        let printServer: PrintServer?
        if config.printingEnabled && config.machineFamily.supportsPrinting && (config.usesSLIRPNetworking || !config.networking) {
            GuestPrinterProvisioner.ensurePrinterIfApplicable(for: config)
            let server = PrintServer(
                targetPrinter: config.printerName,
                pdfOutputDir: HostPrinterManager.defaultPDFOutputDirectory(for: config)
            )
            server.onError = { [weak self] error in
                Task { @MainActor [weak self] in
                    self?.lastError = AppError(
                        "Couldn't Print from \u{201C}\(config.name)\u{201D}",
                        error.localizedDescription
                    )
                }
            }
            do {
                try server.start()
                printServer = server
            } catch {
                if let displayServer {
                    if browserServers[config.id] === displayServer {
                        stopBrowserDisplay(for: config.id)
                    } else {
                        displayServer.stop()
                    }
                }
                netSession?.stop()
                GuestWindows.shared.machineStopped(config.id)
                activeConfigs.removeValue(forKey: config.id)
                lastError = AppError(
                    "Couldn't Start \u{201C}\(config.name)\u{201D}",
                    "The virtual printer could not be started. \(error.localizedDescription)"
                )
                return
            }
        } else {
            printServer = nil
        }

        let webProxy: RetroWebProxy?
        if config.usesRetroWebProxy {
            let proxy = RetroWebProxy()
            do {
                try proxy.start()
                webProxy = proxy
            } catch {
                printServer?.stop()
                if let displayServer {
                    if browserServers[config.id] === displayServer {
                        stopBrowserDisplay(for: config.id)
                    } else {
                        displayServer.stop()
                    }
                }
                netSession?.stop()
                GuestWindows.shared.machineStopped(config.id)
                activeConfigs.removeValue(forKey: config.id)
                lastError = AppError(
                    "Couldn't Start \u{201C}\(config.name)\u{201D}",
                    "The Retro Web Proxy could not be started. \(error.localizedDescription)"
                )
                return
            }
        } else {
            webProxy = nil
        }

        let process = Process()
        process.executableURL = AppPaths.qemuBinary(for: config.machineFamily)
        process.arguments = QEMUManager.buildArguments(
            for: config,
            printerPorts: printServer?.ports,
            dgramSockets: netSession?.sockets,
            webProxyPort: webProxy?.boundPort
        )
        process.currentDirectoryURL = config.folder
        intentionalForceStopIDs.remove(config.id)

        // The Quadra's SCSI CD driver notices live media changes, so publish
        // the bundled image to its running-window menu. Power Macs receive
        // Tools through a read-only Virtio disk at startup instead: Mac OS 9's
        // IDE driver accepts a live QEMU media change but never tells Finder
        // to mount it, which made the old Insert command look successful while
        // doing nothing in the guest.
        var environment = ProcessInfo.processInfo.environment
        environment["CLASSICMAC_VM_ID"] = config.id.uuidString
        if let webProxy, webProxy.boundPort != 0 {
            environment["CLASSICMAC_RETRO_WEB_PROXY"] = "1"
            environment["CLASSICMAC_RETRO_WEB_PROXY_PORT"] = String(webProxy.boundPort)
        } else {
            environment.removeValue(forKey: "CLASSICMAC_RETRO_WEB_PROXY")
            environment.removeValue(forKey: "CLASSICMAC_RETRO_WEB_PROXY_PORT")
        }
        if config.machineFamily == .quadra800, let toolsCD = AppPaths.toolsCD {
            environment["CLASSICMAC_TOOLS_CD"] = toolsCD.path
        } else {
            environment.removeValue(forKey: "CLASSICMAC_TOOLS_CD")
        }
        if config.machineFamily == .powerMac7500 {
            let control = CoplandMachine.controlPipe()
            coplandControls[config.id] = control
            process.standardInput = control
            process.standardOutput = FileHandle.nullDevice
            environment["CLASSICMAC_CONTROL"] = "1"
            environment["CLASSICMAC_MACHINE_NAME"] = config.name
            environment["CLASSICMAC_PREVIEW_PATH"] = Self.screenDumpURL(for: config.id).path
            environment["CLASSICMAC_STATUS_PATH"] = CoplandMachine.statusURL(for: config.id).path
            environment["DPPC_RTC"] = CoplandClock.initialDate(disk: config.diskImageURL)
            environment["CLASSICMAC_RTC_PATH"] = config.folder.appendingPathComponent("copland-rtc.bin").path
            try? FileManager.default.removeItem(at: CoplandMachine.statusURL(for: config.id))
        }
        process.environment = environment

        let sessionHeader = "=== ClassicMac session \(ISO8601DateFormatter().string(from: Date())) | family=\(config.machineFamily.rawValue) | ram=\(config.ramMB)MB ==="
        let sessionLog = SessionLogWriter(directory: config.folder, header: sessionHeader)
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        let capturedError = DataBox()
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty {
                capturedError.append(chunk)
                sessionLog?.append(chunk)
            }
        }

        process.terminationHandler = { [weak self] proc in
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            let message = capturedError.string()
            Task { @MainActor in
                guard let self = self else { return }
                let storeConfig = VMStore.shared.vms.first {
                    $0.id == config.id &&
                    $0.folder.standardizedFileURL.resolvingSymlinksInPath().path ==
                    config.folder.standardizedFileURL.resolvingSymlinksInPath().path
                }
                let savedConfig = storeConfig ?? VMStore.shared.loadBundleConfig(at: config.folder) ?? config
                var nextConfig = savedConfig
                let monitor = self.qmpMonitors.removeValue(forKey: config.id)
                self.runningIDs.remove(config.id)
                self.pausedIDs.remove(config.id)
                self.mutedIDs.remove(config.id)
                self.atiRenderers[config.id] = nil
                if self.pendingStopID == config.id {
                    self.pendingStopID = nil
                }
                self.processes.removeValue(forKey: config.id)
                if let pipe = self.coplandControls.removeValue(forKey: config.id) {
                    try? pipe.fileHandleForWriting.close()
                }
                self.coplandHaltedIDs.remove(config.id)
                try? FileManager.default.removeItem(at: CoplandMachine.statusURL(for: config.id))
                self.forcedStopWorkItems.removeValue(forKey: config.id)?.cancel()
                self.osxShutdownTasks.removeValue(forKey: config.id)?.cancel()
                self.runningFamilies.removeValue(forKey: config.id)
                self.runningNames.removeValue(forKey: config.id)
                self.activeConfigs.removeValue(forKey: config.id)
                let wasOSXRestartRequested = self.osxRestartRequestedIDs.remove(config.id) != nil
                self.stopBootClockHandoff(for: config.id)
                self.stopPreviewUpdates(for: config.id)
                self.lastPreviewGenerations.removeValue(forKey: config.id)
                self.printServers.removeValue(forKey: config.id)?.stop()
                self.webProxies.removeValue(forKey: config.id)?.stop()
                self.sessionLogWriters.removeValue(forKey: config.id)?.close()
                self.netSessions.removeValue(forKey: config.id)?.stop()
                MediaController.shared.clearUSBTransferState(for: config.id)
                let wasIntentionalForceStop = self.intentionalForceStopIDs.remove(config.id) != nil
                if displayServer != nil {
                    try? FileManager.default.removeItem(
                        at: BrowserDisplayEndpoint.vncSocketURL(for: config.id)
                    )
                }
                if let session = GuestWindows.shared.session(for: config.id),
                   let cgImage = session.snapshotImage() {
                    let finalImage = NSImage(
                        cgImage: cgImage,
                        size: NSSize(width: cgImage.width, height: cgImage.height)
                    )
                    if self.previews[config.id] == nil || MachinePreviewQuality.isUseful(finalImage) {
                        self.previews[config.id] = finalImage
                    }
                }
                self.persistPreview(config)
                let sessionOverrides = self.activeSessionOverrides[config.id]
                let relaunchFullScreen = self.activeFullScreenLaunches.contains(config.id)
                if !wasIntentionalForceStop,
                   config.machineFamily == .powerMac7500,
                   proc.terminationReason == .exit, proc.terminationStatus == 75 {
                    VMCheckpointStore.markStopped(in: config.folder, clean: true, reason: "copland-restart")
                    let relaunchConfig = (try? sessionOverrides?.applying(to: savedConfig)) ?? savedConfig
                    self.start(relaunchConfig, reusing: nil, openDisplay: true, fullScreen: relaunchFullScreen)
                    return
                }
                let failedExit = proc.terminationReason == .exit && proc.terminationStatus != 0
                let crashedBySignal = proc.terminationReason == .uncaughtSignal && !wasIntentionalForceStop
                if failedExit || crashedBySignal {
                    let failReason = crashedBySignal ? "signal-\(proc.terminationStatus)" : "exit-\(proc.terminationStatus)"
                    VMCheckpointStore.markStopped(in: config.folder, clean: false, reason: failReason)
                    monitor?.cancel()
                    self.activeSessionOverrides.removeValue(forKey: config.id)
                    self.activeFullScreenLaunches.remove(config.id)
                    self.stopBrowserDisplay(for: config.id)
                    GuestWindows.shared.machineStopped(config.id)
                    var logBody = message.trimmingCharacters(in: .whitespacesAndNewlines)
                    if crashedBySignal {
                        let sig = proc.terminationStatus
                        let sigName = String(cString: strsignal(sig))
                        let header = "Terminated by signal \(sig) (\(sigName))."
                        logBody = logBody.isEmpty ? header : "\(header)\n\(logBody)"
                    } else if logBody.isEmpty {
                        logBody = "Exited with status \(proc.terminationStatus)."
                    }
                    let errMessage = "The Mac stopped on its own. Try starting it again."
                    self.lastError = AppError(
                        "\u{201C}\(config.name)\u{201D} Shut Down Unexpectedly",
                        errMessage,
                        logURL: AppLog.write(logBody, machineName: config.name)
                    )
                    self.onMachineExited?(config.id, false, errMessage)
                    return
                }
                if wasIntentionalForceStop {
                    VMCheckpointStore.markStopped(in: config.folder, clean: false, reason: "force-stop")
                    monitor?.cancel()
                    self.activeSessionOverrides.removeValue(forKey: config.id)
                    self.activeFullScreenLaunches.remove(config.id)
                    self.stopBrowserDisplay(for: config.id)
                    GuestWindows.shared.machineStopped(config.id)
                    self.onMachineExited?(config.id, true, nil)
                    return
                }
                // An installer blesses the destination System Folder before
                // asking the Mac to restart or shut down. Once a clean CD run
                // reaches that point, make the saved startup choice follow the
                // newly bootable hard disk while leaving the disc inserted.
                if sessionOverrides?.hasMediaOrBootOverride != true,
                   proc.terminationReason == .exit && proc.terminationStatus == 0 {
                    nextConfig = QEMUManager.configurationForNextBoot(
                        afterSuccessfulRun: config,
                        savedConfiguration: savedConfig
                    )
                    if nextConfig != savedConfig {
                        _ = VMStore.shared.save(nextConfig)
                    }
                }
                // A restart (from inside the guest or via the app's Restart
                // command) exits QEMU cleanly with a reset reason; boot the
                // machine right back up so it behaves like a real reboot.
                let reason = await monitor?.shutdownReasonAfterExit(timeout: 2)
                monitor?.cancel()
                VMCheckpointStore.markStopped(
                    in: config.folder,
                    clean: true,
                    reason: reason ?? (wasOSXRestartRequested ? "osx-restart" : "clean-exit")
                )
                if wasOSXRestartRequested || (reason != nil && QEMUManager.relaunchReasons.contains(reason!)) {
                    // Settings can change while the shutdown event arrives.
                    // Always restart with the latest saved media and options.
                    let latestSaved = VMStore.shared.vms.first {
                        $0.id == config.id &&
                        $0.folder.standardizedFileURL.resolvingSymlinksInPath().path ==
                        config.folder.standardizedFileURL.resolvingSymlinksInPath().path
                    } ?? VMStore.shared.loadBundleConfig(at: config.folder) ?? nextConfig
                    let relaunchConfig = (try? sessionOverrides?.applying(to: latestSaved)) ?? latestSaved
                    self.start(
                        relaunchConfig,
                        reusing: displayServer,
                        openDisplay: !relaunchConfig.useBrowserDisplay,
                        fullScreen: relaunchFullScreen
                    )
                } else {
                    self.activeSessionOverrides.removeValue(forKey: config.id)
                    self.activeFullScreenLaunches.remove(config.id)
                    self.stopBrowserDisplay(for: config.id)
                    GuestWindows.shared.machineStopped(config.id)
                    self.onMachineExited?(config.id, true, nil)
                }
            }
        }

        do {
            try process.run()
        } catch {
            printServer?.stop()
            printServers.removeValue(forKey: config.id)
            webProxy?.stop()
            webProxies.removeValue(forKey: config.id)
            sessionLog?.close()
            sessionLogWriters.removeValue(forKey: config.id)
            netSession?.stop()
            netSessions.removeValue(forKey: config.id)
            GuestWindows.shared.machineStopped(config.id)
            activeConfigs.removeValue(forKey: config.id)
            coplandControls.removeValue(forKey: config.id)
            if let displayServer {
                if browserServers[config.id] === displayServer {
                    stopBrowserDisplay(for: config.id)
                } else {
                    displayServer.stop()
                }
            }
            lastError = AppError(
                "Couldn't Start \u{201C}\(config.name)\u{201D}",
                "The Mac could not be started. \(error.localizedDescription)"
            )
            return
        }

        processes[config.id] = process
        if let printServer {
            printServers[config.id] = printServer
        }
        if let webProxy {
            webProxies[config.id] = webProxy
        }
        if let sessionLog {
            sessionLogWriters[config.id] = sessionLog
        }
        if let netSession {
            netSessions[config.id] = netSession
        }
        runningFamilies[config.id] = config.machineFamily
        runningNames[config.id] = config.name
        activeConfigs[config.id] = config
        VMCheckpointStore.markStarted(in: config.folder)
        if let displayServer {
            browserServers[config.id] = displayServer
            browserURLs[config.id] = displayServer.url
        }
        runningIDs.insert(config.id)

        // The QEMU families report shutdown/restart intent and media tray
        // transitions over QMP; watch the event stream for this run.
        if config.machineFamily != .powerMac7500 {
            let monitor = QMPEventMonitor(
                socketPath: QEMUManager.qmpSocketURL(for: config.id).path
            )
            let vmID = config.id
            monitor.onTrayMoved = { _, _ in
                Task { @MainActor in
                    await MediaController.shared.refresh(vmID, running: true)
                }
            }
            monitor.start()
            qmpMonitors[config.id] = monitor
        }

        let bootingFromUserCD = config.bootFromCD &&
            config.cdImagePath?.isEmpty == false
        // ATI starts run in real time from power-on (no instruction clock).
        let acceleratedHardDiskBoot = config.machineFamily == .powerMacG4 &&
            !bootingFromUserCD && !config.useVirtioDisk && Self.effectiveGraphicsCard(for: config) == .standard
        if Self.effectiveGraphicsCard(for: config) == .atiRadeon {
            probeATIRenderer(for: config.id)
        }
        if acceleratedHardDiskBoot {
            startBootClockHandoff(for: config)
        }
        // Avoid copying three full framebuffers at 3, 6, and 9 seconds while
        // the CPU is busy starting Mac OS. QEMU's direct VRAM detector does
        // not need a screendump; ordinary library previews begin afterward.
        startPreviewUpdates(
            for: config,
            firstCaptureAfter: acceleratedHardDiskBoot ? 12.0 : 3.0
        )

        if openDisplay {
            if config.useBrowserDisplay {
                activate(config.id)
            } else if QEMUManager.usesClassicMacDisplay(config) {
                // The window opens at once on the startup screen.
                GuestWindows.shared.show(config.id, fullScreen: fullScreen)
            } else {
                // The native QEMU Cocoa window appears shortly after the
                // process spawns, so bring it forward twice as it settles.
                activate(config.id, afterDelay: 0.7)
                activate(config.id, afterDelay: 2.0)
            }
        }
    }

    // Returns the saved configuration that should be used on the next start.
    // A selected installer disc remains authoritative until a successful run
    // leaves a genuinely blessed HFS/HFS+ system on the hard disk.
    static func configurationForNextBoot(
        afterSuccessfulRun config: VMConfig,
        savedConfiguration: VMConfig? = nil
    ) -> VMConfig {
        let saved = savedConfiguration ?? config
        guard saved.machineFamily != .pippin,
              config.bootFromCD,
              config.cdImagePath?.isEmpty == false,
              saved.bootFromCD == config.bootFromCD,
              saved.cdImagePath == config.cdImagePath,
              MacDiskImage.hasBlessedSystemFolder(at: config.diskImageURL) else {
            return saved
        }
        var next = saved
        next.bootFromCD = false
        return next
    }

    // MARK: Machine display

    func qmpMonitor(for id: UUID) -> QMPEventMonitor? {
        qmpMonitors[id]
    }

    // Opens the optional VNC viewer or brings the native Cocoa window forward.
    func activate(_ id: UUID) {
        if GuestWindows.shared.session(for: id) != nil {
            GuestWindows.shared.show(id)
            return
        }
        if let url = browserURLs[id] {
            if !NSWorkspace.shared.open(url) {
                lastError = AppError(
                    "Couldn't Open the Mac's Screen",
                    "Open \(url.absoluteString) in a web browser on this Mac."
                )
            }
            return
        }

        guard let process = processes[id],
              let app = NSRunningApplication(
                processIdentifier: process.processIdentifier
              ) else { return }
        app.activate(from: .current, options: [])
    }

    private func activate(_ id: UUID, afterDelay delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.activate(id)
        }
    }

    private func stopBrowserDisplay(for id: UUID) {
        browserServers.removeValue(forKey: id)?.stop()
        browserURLs.removeValue(forKey: id)
    }

    // MARK: Screen previews

    /// Asks the running ATI card which host renderer draws its 3D
    /// (QOM x-gl-renderer on /machine/peripheral/ati0), once the monitor is up.
    private func probeATIRenderer(for id: UUID) {
        let socket = Self.monitorSocketURL(for: id).path
        Task.detached(priority: .utility) { [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let reply = HMPClient.command(
                    "qom-get /machine/peripheral/\(ATIDisplay.deviceID) x-gl-renderer", socketPath: socket) else {
                    continue
                }
                let renderer = ATIDisplay.rendererName(fromHMP: reply)
                await MainActor.run { [weak self] in
                    self?.atiRenderers[id] = renderer
                }
                return
            }
        }
    }

    static func screenDumpURL(for id: UUID) -> URL {
        AppPaths.runtimeSocketDir.appendingPathComponent("\(id.uuidString).screen.ppm")
    }

    private func startBootClockHandoff(for config: VMConfig) {
        stopBootClockHandoff(for: config.id)
        let handoff = BootClockHandoff(
            socketPath: QEMUManager.monitorSocketURL(for: config.id).path
        )
        bootClockHandoffs[config.id] = handoff
        handoff.start()
    }

    private func stopBootClockHandoff(for id: UUID) {
        bootClockHandoffs.removeValue(forKey: id)?.cancel()
    }

    private func startPreviewUpdates(
        for config: VMConfig,
        firstCaptureAfter delay: TimeInterval = 3.0
    ) {
        stopPreviewUpdates(for: config.id)
        let timer = Timer(timeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.capturePreview(config)
            }
        }
        timer.fireDate = Date().addingTimeInterval(delay)
        RunLoop.main.add(timer, forMode: .common)
        previewTimers[config.id] = timer
    }

    private func stopPreviewUpdates(for id: UUID) {
        previewTimers.removeValue(forKey: id)?.invalidate()
        try? FileManager.default.removeItem(at: QEMUManager.screenDumpURL(for: id))
    }

    // Asks the running machine to dump its screen, then decodes the result.
    // Fire-and-forget: a failed or missed capture just keeps the previous one.
    private func capturePreview(_ config: VMConfig) {
        guard runningIDs.contains(config.id) else { return }
        if config.machineFamily == .powerMac7500 {
            if let image = PPMImage.load(Self.screenDumpURL(for: config.id)) {
                previews[config.id] = image
            }
            let status = try? String(contentsOf: CoplandMachine.statusURL(for: config.id), encoding: .utf8)
            if status == "halted\n" { coplandHaltedIDs.insert(config.id) }
            else { coplandHaltedIDs.remove(config.id) }
            return
        }
        let mainVisible = WindowManager.shared.mainWindow.map {
            $0.isVisible && $0.occlusionState.contains(.visible)
        } ?? false
        let needsLivePreview = mainVisible || previews[config.id] == nil
        if let session = GuestWindows.shared.session(for: config.id) {
            guard needsLivePreview else { return }
            let generation = session.currentFrameGeneration
            if previews[config.id] != nil && lastPreviewGenerations[config.id] == generation {
                return
            }
            if let cgImage = session.snapshotImage() {
                previews[config.id] = NSImage(
                    cgImage: cgImage,
                    size: NSSize(width: cgImage.width, height: cgImage.height)
                )
                lastPreviewGenerations[config.id] = generation
            }
            return
        }
        guard needsLivePreview else { return }
        let socketPath = QEMUManager.monitorSocketURL(for: config.id).path
        let dumpURL = QEMUManager.screenDumpURL(for: config.id)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard HMPClient.send("screendump \(dumpURL.path)", socketPath: socketPath) else { return }
            // The dump is written asynchronously after the command; give the
            // emulator a moment before reading it back.
            usleep(400_000)
            guard let image = PPMImage.load(dumpURL) else { return }
            Task { @MainActor [weak self] in
                self?.previews[config.id] = image
            }
        }
    }

    // Keeps the machine's last screen inside its .classic package so the
    // library can show it across launches.
    private func persistPreview(_ config: VMConfig) {
        guard let image = previews[config.id], let bundle = config.bundleURL else { return }
        let destination = bundle.appendingPathComponent("preview.png")
        let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let tiffData = cgImage == nil ? image.tiffRepresentation : nil
        DispatchQueue.global(qos: .userInitiated).async {
            let rep: NSBitmapImageRep
            if let cgImage {
                rep = NSBitmapImageRep(cgImage: cgImage)
            } else if let tiffData, let tiffRep = NSBitmapImageRep(data: tiffData) {
                rep = tiffRep
            } else {
                return
            }
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            try? png.write(to: destination, options: .atomic)
        }
    }

    func requestStop(_ id: UUID) {
        guard runningIDs.contains(id) else { return }
        pendingStopID = id
    }

    func cancelStop() {
        pendingStopID = nil
    }

    @MainActor
    func forceStop(_ id: UUID) {
        intentionalForceStopIDs.insert(id)
        osxRestartRequestedIDs.remove(id)
        osxShutdownTasks.removeValue(forKey: id)?.cancel()
        forcedStopWorkItems.removeValue(forKey: id)?.cancel()
        if let monitor = qmpMonitors[id] {
            DispatchQueue.global(qos: .userInitiated).async {
                _ = try? monitor.execute("quit", timeout: 1.5)
            }
        }
        guard let process = processes[id] else { return }
        let pid = process.processIdentifier
        if process.isRunning {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak process] in
                if process?.isRunning == true {
                    process?.terminate()
                }
            }
        }
        guard pid > 0 else { return }
        let killWork = DispatchWorkItem { [weak self, weak process] in
            if process?.isRunning == true {
                kill(pid, SIGKILL)
            }
            Task { @MainActor [weak self] in
                self?.forcedStopWorkItems.removeValue(forKey: id)
            }
        }
        forcedStopWorkItems[id] = killWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: killWork)
    }

    @MainActor
    func stopAndWait(_ id: UUID, force: Bool, then completion: @escaping @MainActor () -> Void) {
        guard runningIDs.contains(id) else {
            completion()
            return
        }
        pendingStopID = nil
        if force {
            forceStop(id)
        } else {
            stop(id)
        }
        Task { @MainActor [weak self] in
            let escalateAt = Date().addingTimeInterval(16)
            let deadline = Date().addingTimeInterval(22)
            var escalated = force
            while let self, self.runningIDs.contains(id) {
                let now = Date()
                if !escalated && now >= escalateAt {
                    escalated = true
                    self.forceStop(id)
                }
                if now >= deadline {
                    break
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            completion()
        }
    }

    /// Shuts every running Mac down safely (for Quit), then calls back once
    /// they have all stopped, or after 25 seconds.
    func shutDownAll(force: Bool = false, then completion: @escaping () -> Void) {
        pendingStopID = nil
        for id in runningIDs {
            if force {
                forceStop(id)
            } else {
                stop(id)
            }
        }
        let forceStopAt = Date().addingTimeInterval(15)
        let deadline = Date().addingTimeInterval(25)
        var escalated = false
        func poll() {
            if runningIDs.isEmpty {
                completion()
                return
            }
            let now = Date()
            if !escalated && now >= forceStopAt {
                escalated = true
                for id in runningIDs {
                    forceStop(id)
                }
            }
            if now > deadline {
                for id in runningIDs {
                    intentionalForceStopIDs.insert(id)
                    forcedStopWorkItems.removeValue(forKey: id)?.cancel()
                    if let process = processes[id], process.isRunning, process.processIdentifier > 0 {
                        kill(process.processIdentifier, SIGKILL)
                    }
                }
                completion()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { poll() }
        }
        poll()
    }

    func confirmStop() {
        guard let id = pendingStopID else { return }
        pendingStopID = nil
        if isOSX(id) {
            stopOSX(id, action: .shutDown, interactive: true)
        } else {
            stop(id)
        }
    }

    func confirmForceStop() {
        guard let id = pendingStopID else { return }
        pendingStopID = nil
        forceStop(id)
    }

    func stopDirect(_ id: UUID) {
        if pendingStopID == id {
            pendingStopID = nil
        }
        stop(id)
    }

    private func stop(_ id: UUID) {
        guard let process = processes[id] else { return }
        if isOSX(id) {
            stopOSX(id, action: .shutDown, interactive: false)
            return
        }
        if runningFamilies[id] == .pippin {
            pausedIDs.remove(id)
            let socketPath = QEMUManager.monitorSocketURL(for: id).path
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                if !HMPClient.send("quit", socketPath: socketPath) {
                    Task { @MainActor [weak self] in
                        self?.forceStop(id)
                    }
                }
            }
            let fallback = DispatchWorkItem { [weak self] in
                self?.forceStop(id)
            }
            forcedStopWorkItems[id]?.cancel()
            forcedStopWorkItems[id] = fallback
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: fallback)
            return
        }
        if coplandControls[id] != nil {
            // Copland does not implement the ADB power-key dialog. Its own
            // Spaz > Shut Down command is the graceful path; the host command
            // is an explicitly confirmed power-off for a frozen preview.
            pausedIDs.remove(id)
            sendCopland("quit", to: id)
            let fallback = DispatchWorkItem { [weak self] in
                self?.forceStop(id)
            }
            forcedStopWorkItems[id]?.cancel()
            forcedStopWorkItems[id] = fallback
            DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: fallback)
            return
        }
        let socketPath = QEMUManager.monitorSocketURL(for: id).path
        let wasPaused = pausedIDs.remove(id) != nil

        // An immediate SIGTERM leaves a mounted HFS/HFS+ volume marked dirty.
        // Mac OS checks that volume on its next startup, adding several seconds
        // and risking data loss. The ADB power key opens the guest's native
        // one-button Shut Down dialog; Return confirms it and lets Mac OS flush
        // the disk before CUDA/PMU asks QEMU to exit.
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak process] in
            if wasPaused {
                _ = HMPClient.send("cont", socketPath: socketPath)
                usleep(100_000)
            }
            guard HMPClient.send("sendkey power", socketPath: socketPath) else {
                Task { @MainActor [weak self] in
                    self?.forceStop(id)
                }
                return
            }
            usleep(750_000)
            guard process?.isRunning == true,
                  HMPClient.send("sendkey ret", socketPath: socketPath) else {
                Task { @MainActor [weak self] in
                    if process?.isRunning == true {
                        self?.forceStop(id)
                    } else {
                        self?.forcedStopWorkItems.removeValue(forKey: id)?.cancel()
                    }
                }
                return
            }
        }

        // A crashed guest or an application blocking shutdown must not leave
        // the emulator stuck forever. This preserves the old forced-off
        // behavior as a bounded fallback, after giving Mac OS ample time to
        // finish an ordinary shutdown.
        let fallback = DispatchWorkItem { [weak self] in
            self?.forceStop(id)
        }
        forcedStopWorkItems[id]?.cancel()
        forcedStopWorkItems[id] = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: fallback)
    }

    private func stopOSX(_ id: UUID, action: OSXShutdownController.Action, interactive: Bool) {
        guard processes[id] != nil else { return }
        let wasPaused = pausedIDs.remove(id) != nil
        let socketPath = QEMUManager.monitorSocketURL(for: id).path
        let machineName = runningNames[id]
            ?? VMStore.shared.vms.first(where: { $0.id == id })?.name
            ?? "Mac OS X"
        let transport = OSXShutdownController.Transport.qemu(
            vmID: id,
            socketPath: socketPath,
            sessionProvider: { await MainActor.run { GuestWindows.shared.session(for: id) } }
        )
        osxShutdownTasks.removeValue(forKey: id)?.cancel()
        osxShutdownTasks[id] = Task { @MainActor [weak self] in
            let outcome = await OSXShutdownController.perform(
                action: action,
                wasPaused: wasPaused,
                transport: transport
            )
            guard let self else { return }
            self.osxShutdownTasks.removeValue(forKey: id)
            guard self.runningIDs.contains(id) else { return }
            switch outcome {
            case .confirmed:
                break
            case .unverified(let detail):
                if action == .restart {
                    self.osxRestartRequestedIDs.remove(id)
                }
                if interactive {
                    let verb = action == .restart ? "Restart" : "Shut Down"
                    self.lastError = AppError(
                        "Couldn't \(verb) \u{201C}\(machineName)\u{201D} Automatically",
                        "\(detail) Show the Mac window to \(verb.lowercased()) from the Apple menu, or choose Shut Down \u{2192} Force Stop."
                    )
                }
            case .monitorFailed:
                if action == .restart {
                    self.osxRestartRequestedIDs.remove(id)
                }
                if interactive {
                    self.lastError = AppError(
                        "Couldn't Control \u{201C}\(machineName)\u{201D}",
                        "The running Mac did not respond. If it stays unresponsive, choose Shut Down \u{2192} Force Stop."
                    )
                }
            }
        }
    }

    func pause(_ id: UUID) {
        guard runningIDs.contains(id) else { return }
        pausedIDs.insert(id)
        if coplandControls[id] != nil { sendCopland("pause", to: id); return }
        sendMonitor("stop", to: id, actionLabel: "Pause") { [weak self] in
            // Undo the optimistic state change so the UI matches reality.
            self?.pausedIDs.remove(id)
        }
    }

    func resume(_ id: UUID) {
        guard runningIDs.contains(id) else { return }
        pausedIDs.remove(id)
        if coplandControls[id] != nil { sendCopland("resume", to: id); return }
        sendMonitor("cont", to: id, actionLabel: "Resume") { [weak self] in
            self?.pausedIDs.insert(id)
        }
    }

    func reboot(_ id: UUID) {
        guard runningIDs.contains(id) else { return }
        if isOSX(id) {
            osxRestartRequestedIDs.insert(id)
            stopOSX(id, action: .restart, interactive: true)
            return
        }
        pausedIDs.remove(id)
        if coplandControls[id] != nil { sendCopland("restart", to: id); return }
        sendMonitor("system_reset", to: id, actionLabel: "Restart", onFailure: nil)
    }

    /// Immediately resets a running or hung guest via QMP/HMP `system_reset`,
    /// bypassing guest-side Apple menu / graceful shutdown automation.
    func forceReboot(_ id: UUID) {
        guard runningIDs.contains(id) else { return }
        pausedIDs.remove(id)
        osxShutdownTasks.removeValue(forKey: id)?.cancel()
        if isOSX(id) {
            osxRestartRequestedIDs.insert(id)
        }
        if coplandControls[id] != nil {
            sendCopland("restart", to: id)
            return
        }
        if let monitor = qmpMonitors[id] {
            Task { @MainActor [weak self] in
                let failed = await Task.detached(priority: .userInitiated) {
                    do {
                        _ = try monitor.execute("system_reset", timeout: 3.0)
                        return false
                    } catch {
                        return true
                    }
                }.value
                if failed {
                    self?.sendMonitor("system_reset", to: id, actionLabel: "Force Restart", onFailure: nil)
                }
            }
            return
        }
        sendMonitor("system_reset", to: id, actionLabel: "Force Restart", onFailure: nil)
    }

    /// Toggles live audio mute on a running QEMU guest without restarting.
    func toggleMute(_ id: UUID) {
        setMuted(!mutedIDs.contains(id), for: id)
    }

    func setMuted(_ muted: Bool, for id: UUID) {
        guard runningIDs.contains(id) else { return }
        if runningFamilies[id] == .powerMac7500 { return }
        let previous = mutedIDs.contains(id)
        if muted {
            mutedIDs.insert(id)
        } else {
            mutedIDs.remove(id)
        }
        let socketPath = QEMUManager.monitorSocketURL(for: id).path
        let cmd = muted ? "classicmac-mute on" : "classicmac-mute off"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if let reply = HMPClient.command(cmd, socketPath: socketPath) {
                let lower = reply.lowercased()
                if lower.contains("unknown command") || lower.contains("error") {
                    // Fallback for unpatched QEMU builds: send USB/ADB audio mute key.
                    _ = HMPClient.send("sendkey audiomute", socketPath: socketPath)
                }
            } else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if previous { self.mutedIDs.insert(id) } else { self.mutedIDs.remove(id) }
                }
            }
        }
    }

    /// Captures a crisp native PNG screenshot of the running guest framebuffer to Desktop.
    @discardableResult
    func takeScreenshot(for id: UUID, destinationDirectory: URL? = nil, onSaved: ((URL) -> Void)? = nil) -> Bool {
        guard runningIDs.contains(id) else { return false }
        let machineName = runningNames[id]
            ?? VMStore.shared.vms.first(where: { $0.id == id })?.name
            ?? "ClassicMac"
        let desktopDir = destinationDirectory
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let suggested = "ClassicMac Screenshot \(machineName) \(formatter.string(from: Date())).png"
        let outputURL = VMStore.uniqueFileURL(in: desktopDir, suggestedName: suggested)

        if let session = GuestWindows.shared.session(for: id),
           let cgImage = session.snapshotImage() {
            DispatchQueue.global(qos: .userInitiated).async {
                let rep = NSBitmapImageRep(cgImage: cgImage)
                guard let png = rep.representation(using: .png, properties: [:]) else { return }
                do {
                    try png.write(to: outputURL, options: .atomic)
                    Task { @MainActor in
                        GuestWindows.shared.showTransientStatus("Saved screenshot: \(outputURL.lastPathComponent)", for: id)
                        onSaved?(outputURL)
                    }
                } catch {
                    Task { @MainActor in
                        QEMUManager.shared.lastError = AppError("Couldn't Save Screenshot", error.localizedDescription)
                    }
                }
            }
            return true
        }

        // Fallback for non-ClassicMac-display sessions via HMP screendump.
        let socketPath = QEMUManager.monitorSocketURL(for: id).path
        let tempDump = AppPaths.runtimeSocketDir.appendingPathComponent("\(id.uuidString).shot.ppm")
        DispatchQueue.global(qos: .userInitiated).async {
            guard HMPClient.send("screendump \(tempDump.path)", socketPath: socketPath) else { return }
            usleep(400_000)
            defer { try? FileManager.default.removeItem(at: tempDump) }
            guard let nsImage = PPMImage.load(tempDump),
                  let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            do {
                try png.write(to: outputURL, options: .atomic)
                Task { @MainActor in
                    onSaved?(outputURL)
                }
            } catch {
                Task { @MainActor in
                    QEMUManager.shared.lastError = AppError("Couldn't Save Screenshot", error.localizedDescription)
                }
            }
        }
        return true
    }

    func forceQuitFrontmostApp(_ id: UUID) {
        guard runningIDs.contains(id), !pausedIDs.contains(id) else { return }
        sendMonitor(
            "sendkey meta_l-alt-esc 500",
            to: id,
            actionLabel: "Force Quit the Frontmost App",
            onFailure: nil
        )
    }

    func continueCopland(_ id: UUID) {
        guard coplandControls[id] != nil, !pausedIDs.contains(id) else { return }
        sendCopland("continue", to: id)
    }

    private func sendCopland(_ command: String, to id: UUID) {
        guard let pipe = coplandControls[id], processes[id]?.isRunning == true else { return }
        do { try pipe.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8)) }
        catch { lastError = AppError("Couldn't Control Copland", error.localizedDescription) }
    }

    // Sends a control command to the running machine. Failures (a dead or
    // unresponsive control socket) surface as an alert instead of silently
    // doing nothing.
    private func sendMonitor(_ command: String, to id: UUID, actionLabel: String, onFailure: (() -> Void)?) {
        let path = QEMUManager.monitorSocketURL(for: id).path
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let sent = HMPClient.send(command, socketPath: path)
            if !sent {
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    onFailure?()
                    self.lastError = AppError(
                        "Couldn't \(actionLabel) the Machine",
                        "The running Mac did not respond. If it stays unresponsive, use Shut Down and start it again."
                    )
                }
            }
        }
    }

    // MARK: Launch preflight

    // Checks everything QEMU will need before spawning it, so failures surface
    // as clear messages instead of a cryptic emulator exit. Returns nil when
    // the machine is ready to boot. Also repairs what it safely can (a deleted
    // Quadra PRAM is recreated from the seed).
    private static func preflight(_ config: VMConfig) -> AppError? {
        let fm = FileManager.default
        let title = "Couldn't Start \u{201C}\(config.name)\u{201D}"

        if config.machineFamily == .powerMac7500 {
            guard config.diskImageName == "disk.img" else {
                return AppError(title, "Copland requires disk.img inside its machine package.")
            }
            do { try CoplandMachine.validateFirmware(in: config.folder) }
            catch { return AppError(title, error.localizedDescription) }
        }
        if config.machineFamily == .pippin {
            guard let romURL = PippinMachine.resolveROMURL(for: config) else {
                return AppError(title, PippinError.missingROM.localizedDescription)
            }
            do {
                _ = try PippinMachine.validateROM(at: romURL)
                try PippinMachine.ensurePersistenceImages(for: config)
            } catch {
                return AppError(title, error.localizedDescription)
            }
        }
        if config.machineFamily.usesRetroBootProfile {
            do { try RetroProfile.prepare(config) }
            catch { return AppError(title, error.localizedDescription) }
        }
        let missing = AppPaths.missingFirmware(for: config.machineFamily)
        if !missing.isEmpty {
            return AppError(
                title,
                "Part of ClassicMac's emulation engine is missing or damaged. Reinstall ClassicMac to fix this.",
                logURL: AppLog.write("Missing firmware for \(config.machineFamily.label): \(missing.joined(separator: ", "))",
                                     machineName: config.name)
            )
        }

        if config.machineFamily.supportsHardDisk && config.machineFamily != .compact68k {
            guard fm.fileExists(atPath: config.diskImageURL.path) else {
                return AppError(
                    title,
                    "The machine's hard disk is missing from \u{201C}\(config.folder.lastPathComponent)\u{201D}. If you moved or edited the machine file, restore its disk image."
                )
            }
        }

        if config.machineFamily == .powerMacOSX {
            let flash = config.folder.appendingPathComponent("nvram.img")
            if !fm.fileExists(atPath: flash.path) {
                do {
                    try fm.copyItem(at: AppPaths.osxFirmwareDir.appendingPathComponent("macosx-flash-seed.img"), to: flash)
                } catch {
                    return AppError(title, "The Mac OS X startup memory could not be created.")
                }
            }
            let values = try? flash.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink == false, values?.fileSize == 16_384 else {
                return AppError(title, "The Mac OS X startup memory must be a 16 KB file named nvram.img.")
            }
            do {
                let nvramData = try OSXNVRAM.validate(at: flash)
                _ = try OSXNVRAM.rtcOffset(data: nvramData)
            } catch {
                return AppError(title, error.localizedDescription)
            }
        } else if config.machineFamily == .powerMacG5 {
            let flash = config.nvramImageURL
            if !fm.fileExists(atPath: flash.path) {
                do {
                    try Data(repeating: 0xFF, count: OSXNVRAM.byteCount).write(to: flash, options: .atomic)
                } catch {
                    return AppError(title, "The Power Mac G5 startup memory could not be created.")
                }
            }
            let values = try? flash.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink == false, values?.fileSize == OSXNVRAM.byteCount else {
                return AppError(title, "The Power Mac G5 startup memory must be a 16 KB file named nvram.img.")
            }
            let activeCard = effectiveGraphicsCard(for: config)
            if activeCard.isG5Card {
                guard let romURL = G5GraphicsROM.resolveROMURL(for: config) else {
                    return AppError(
                        title,
                        "\(activeCard.label) requires an Apple Mac FCode card ROM. Download it or choose a ROM file in Get Info → General Information, or switch to Standard graphics."
                    )
                }
                do {
                    _ = try G5GraphicsROM.validateROM(at: romURL, for: activeCard)
                } catch {
                    return AppError(
                        title,
                        "\(error.localizedDescription) Choose or download it again in Get Info → General Information."
                    )
                }
            }
        }

        if config.machineFamily.usesPRAMImage && !fm.fileExists(atPath: config.pramImageURL.path) {
            // A PRAM is tiny and recreatable; restore it rather than failing.
            if fm.fileExists(atPath: AppPaths.pramSeed.path) {
                try? fm.copyItem(at: AppPaths.pramSeed, to: config.pramImageURL)
            }
            if !fm.fileExists(atPath: config.pramImageURL.path) {
                return AppError(
                    title,
                    "Part of this machine's memory settings could not be restored. Try creating a new machine."
                )
            }
        }

        if let cdPath = config.cdImagePath, !cdPath.isEmpty {
            let cdPresent: Bool
            if HostOpticalDrive.isHostOpticalPath(cdPath) {
                cdPresent = cdPath == "/dev/cdrom" || fm.fileExists(atPath: cdPath)
            } else {
                cdPresent = fm.fileExists(atPath: cdPath)
            }
            if !cdPresent {
                return AppError(
                    title,
                    "The disc \u{201C}\(URL(fileURLWithPath: cdPath).lastPathComponent)\u{201D} could not be found. It may have been moved or deleted. Eject it in the machine's settings or choose it again."
                )
            }
        }

        if config.machineFamily.supportsExtraDisks {
            let bootStdPath = config.diskImageURL.standardizedFileURL.path
            for extraPath in config.effectiveExtraDiskPaths {
                let extraURL = URL(fileURLWithPath: extraPath)
                let extraStdPath = extraURL.standardizedFileURL.path
                if extraStdPath == bootStdPath {
                    return AppError(
                        title,
                        "The boot hard drive cannot also be attached as an additional hard drive."
                    )
                }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: extraPath, isDirectory: &isDir), !isDir.boolValue else {
                    return AppError(
                        title,
                        "The additional hard drive \u{201C}\(extraURL.lastPathComponent)\u{201D} could not be found. It may have been moved or removed in Get Info."
                    )
                }
            }
        }

        if let floppyPath = config.floppyImagePath,
           !floppyPath.isEmpty,
           !fm.fileExists(atPath: floppyPath) {
            return AppError(
                title,
                "The floppy disk \u{201C}\(URL(fileURLWithPath: floppyPath).lastPathComponent)\u{201D} could not be found. It may have been moved or deleted. Eject it in the machine's settings or choose it again."
            )
        }

        return nil
    }

    // Quadra 800 ROM selects the boot device from PRAM DefStartRec (0x78..0x7B)
    // rather than QEMU's -boot flag: SCSI ID 3 for CD, NuBus slot 0x0C sResource
    // 0xA0 for Virtio floppy, or SCSI ID 0 for the hard disk.
    static func applyQuadraBootPRAM(for config: VMConfig) {
        guard config.machineFamily == .quadra800,
              let handle = try? FileHandle(forUpdating: config.pramImageURL) else {
            return
        }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size >= 0x7C else {
            return
        }
        let bootBytes: [UInt8]
        if config.bootFromCD && config.cdImagePath?.isEmpty == false {
            bootBytes = [0xff, 0xff, 0xff, 0xdc]
        } else if config.bootFromFloppy && config.floppyImagePath?.isEmpty == false {
            bootBytes = [0x00, 0x00, 0x0c, 0xa0]
        } else {
            bootBytes = [0xff, 0xff, 0xff, 0xdf]
        }
        try? handle.seek(toOffset: 0x78)
        try? handle.write(contentsOf: Data(bootBytes))
    }

    // MARK: Argument construction

    nonisolated static func qemuEscape(_ s: String) -> String {
        s.replacingOccurrences(of: ",", with: ",,")
    }

    private static func cdDriveFormat(for path: String) -> String {
        HostOpticalDrive.isHostOpticalPath(path) ? "host_device" : "raw"
    }

    private static func cdBlockdevDriver(for path: String) -> String {
        HostOpticalDrive.isHostOpticalPath(path) ? "host_device" : "file"
    }

    struct PrinterForwardPorts: Equatable, Sendable {
        let lpd: UInt16
        let ipp: UInt16
        let raw: UInt16
    }

    private static func nicArgument(
        model: String,
        networking: Bool,
        mac: String? = nil,
        portForwards: [NetworkPortForward]? = nil,
        printerPorts: PrinterForwardPorts? = nil,
        webProxyPort: UInt16? = nil
    ) -> String {
        let macOpt = mac.map { ",mac=\($0)" } ?? ""
        let forwardTokens = (networking ? (portForwards ?? []) : [])
            .map { ",\($0.qemuHostfwdToken())" }
            .joined()
        let activeWebPort: UInt16? = (networking && webProxyPort != nil && webProxyPort != 0) ? webProxyPort : nil
        let webForward = activeWebPort.map {
            ",guestfwd=tcp:\(RetroWebProxy.guestAddress):\(RetroWebProxy.guestPort)-cmd:/usr/bin/nc 127.0.0.1 \($0)"
        } ?? ""
        guard let p = printerPorts else {
            return networking ? "user,model=\(model)\(macOpt)\(forwardTokens)\(webForward)" : "none"
        }
        let restrict = networking ? "" : ",restrict=on"
        return "user\(restrict),model=\(model)\(macOpt)\(forwardTokens)"
            + ",guestfwd=tcp:10.0.2.4:515-cmd:/usr/bin/nc 127.0.0.1 \(p.lpd)"
            + ",guestfwd=tcp:10.0.2.4:631-cmd:/usr/bin/nc 127.0.0.1 \(p.ipp)"
            + ",guestfwd=tcp:10.0.2.4:9100-cmd:/usr/bin/nc 127.0.0.1 \(p.raw)"
            + webForward
    }

    static func networkArguments(
        for config: VMConfig,
        dgramSockets: NetHelperDgramSockets? = nil,
        printerPorts: PrinterForwardPorts? = nil,
        webProxyPort: UInt16? = nil
    ) -> [String] {
        let nicModel = config.effectiveNICModel
        let mac = config.networkMACAddress
        let macOpt = mac.map { ",mac=\($0)" } ?? ""
        var args: [String] = []
        let effectiveWebProxyPort = config.usesRetroWebProxy ? webProxyPort : nil

        if !config.networking {
            args += ["-nic", nicArgument(model: nicModel, networking: false, mac: mac, printerPorts: printerPorts)]
        } else {
            switch config.effectiveNetworkMode {
            case .user:
                args += [
                    "-nic",
                    nicArgument(
                        model: nicModel,
                        networking: true,
                        mac: mac,
                        portForwards: config.networkPortForwards,
                        printerPorts: printerPorts,
                        webProxyPort: effectiveWebProxyPort
                    )
                ]
            case .socket:
                let modeKey = config.effectiveSocketMode.rawValue
                let endpoint = qemuEscape(config.effectiveSocketEndpoint)
                args += ["-nic", "socket,model=\(nicModel)\(macOpt),\(modeKey)=\(endpoint)"]
            case .bridged, .shared, .host:
                if let dgramSockets {
                    let qPath = qemuEscape(dgramSockets.qemuSocketPath)
                    let hPath = qemuEscape(dgramSockets.helperSocketPath)
                    let macaddrOpt = mac.map { ",macaddr=\($0)" } ?? ""
                    args += ["-netdev", "dgram,id=net0,local.type=unix,local.path=\(qPath),remote.type=unix,remote.path=\(hPath)"]
                    args += ["-net", "nic,model=\(nicModel),netdev=net0\(macaddrOpt)"]
                } else {
                    args += ["-nic", nicArgument(model: nicModel, networking: true, mac: mac, printerPorts: printerPorts, webProxyPort: effectiveWebProxyPort)]
                }
            }
        }

        if nicModel == "rtl8139" && (config.networking || printerPorts != nil) {
            args += ["-global", "rtl8139.romfile=", "-global", "rtl8139.tx-delay-ns=1000000"]
        }
        return args
    }

    static func buildArguments(
        for config: VMConfig,
        printerPorts: PrinterForwardPorts? = nil,
        dgramSockets: NetHelperDgramSockets? = nil,
        webProxyPort: UInt16? = nil
    ) -> [String] {
        let display = BrowserDisplayEndpoint(vmID: config.id)
        switch config.machineFamily {
        case .quadra800:
            return buildQuadraArguments(
                for: config,
                display: display,
                printerPorts: printerPorts,
                dgramSockets: dgramSockets,
                webProxyPort: webProxyPort
            )
        case .powerMacG4:
            return buildPowerMacArguments(
                for: config,
                display: display,
                printerPorts: printerPorts,
                dgramSockets: dgramSockets,
                webProxyPort: webProxyPort
            )
        case .powerMacOSX:
            return buildOSXArguments(
                for: config,
                display: display,
                printerPorts: printerPorts,
                dgramSockets: dgramSockets,
                webProxyPort: webProxyPort
            )
        case .powerMacG5:
            return buildG5Arguments(
                for: config,
                display: display,
                printerPorts: printerPorts,
                dgramSockets: dgramSockets,
                webProxyPort: webProxyPort
            )
        case .compact68k, .oldworldPpc, .windowsPC:
            return RetroProfile.arguments(config) + displayArguments(for: config, browser: display) + [
                "-monitor", "unix:\(qemuEscape(monitorSocketURL(for: config.id).path)),server=on,wait=off",
                "-qmp", "unix:\(qemuEscape(qmpSocketURL(for: config.id).path)),server=on,wait=off"
            ]
        case .powerMac7500:
            return CoplandMachine.arguments(for: config)
        case .pippin:
            let romURL = PippinMachine.resolveROMURL(for: config)
                ?? config.folder.appendingPathComponent("pippin.rom")
            var args = PippinMachine.arguments(
                for: config,
                romURL: romURL,
                displayArguments: displayArguments(for: config, browser: display),
                monitorSocketURL: QEMUManager.monitorSocketURL(for: config.id),
                qmpSocketURL: QEMUManager.qmpSocketURL(for: config.id)
            )
            if !args.contains("-rtc") {
                args += ["-rtc", "base=localtime"]
            }
            return args
        }
    }

    private static func buildOSXArguments(
        for config: VMConfig,
        display: BrowserDisplayEndpoint,
        printerPorts: PrinterForwardPorts? = nil,
        dgramSockets: NetHelperDgramSockets? = nil,
        webProxyPort: UInt16? = nil
    ) -> [String] {
        let firmware = AppPaths.osxFirmwareDir
        let name = qemuEscape(config.name)
        let disk = qemuEscape(config.diskImageURL.path)
        let flashURL = config.folder.appendingPathComponent("nvram.img")
        let flash = qemuEscape(flashURL.path)
        let rtcBase = OSXNVRAM.rtcBase(at: flashURL)
        let width = config.width / 8 * 8
        let height = config.height
        let bootCD = config.bootFromCD && config.cdImagePath?.isEmpty == false
        var cd = "if=ide,index=2,media=cdrom,id=cd0,readonly=on"
        if let path = config.cdImagePath, !path.isEmpty {
            cd += ",file=\(qemuEscape(path)),format=\(cdDriveFormat(for: path))"
        }
        let extraDisks = Array(config.effectiveExtraDiskPaths.prefix(VMConfig.maxExtraDisks))
        let osVersion = VMTemplateMetadata.load(from: config.folder)?.osVersion
        let tabletInset = usesOSXTabletInset(osVersion: osVersion)
        var args = [
            "-L", firmware.path, "-bios", firmware.appendingPathComponent("openbios-ppc-osx").path,
            "-name", name, "-accel", "tcg,tb-size=512", "-cpu", "7400",
            "-m", String(config.ramMB),
            "-M", "mac99,via=pmu,usb=off,audiodev=snd0",
            "-audiodev", config.sound ? "coreaudio,id=snd0,out.buffer-length=50000" : "none,id=snd0",
            "-rtc", rtcBase,
            "-global", "macio-nvram.osx-flash=on",
            "-drive", "if=none,id=osxnv,file=\(flash),format=raw",
            "-global", "macio-nvram.drive=osxnv",
            "-drive", "file=\(disk),format=raw,media=disk,index=0",
            "-drive", cd, "-boot", bootCD ? "d" : "c",
            "-vga", "std", "-global", "VGA.host-resize=on", "-global", "VGA.romfile=",
            "-global", "VGA.vgamem_mb=64", "-global", "VGA.xres=\(width)",
            "-global", "VGA.yres=\(height)", "-g", "\(width)x\(height)x32",
            "-prom-env", "output-device=ttya",
            "-device", "pci-ohci,id=osx-usb", "-device", "usb-kbd,bus=osx-usb.0",
            "-device", config.tabletInput
                ? (tabletInset ? "usb-tablet,bus=osx-usb.0,macosx-compat=on" : "usb-tablet,bus=osx-usb.0")
                : "usb-mouse,bus=osx-usb.0",
        ]
        if extraDisks.count >= 3 {
            args += ["-device", "usb-hub,id=osx-hub,bus=osx-usb.0"]
        }
        for (idx, extraPath) in extraDisks.enumerated() {
            let escapedExtra = qemuEscape(extraPath)
            let fmt = VMConfig.diskFormat(for: extraPath)
            switch idx {
            case 0:
                args += ["-drive", "file=\(escapedExtra),format=\(fmt),media=disk,index=1"]
            case 1:
                args += ["-drive", "file=\(escapedExtra),format=\(fmt),media=disk,index=3"]
            case 2:
                args += ["-drive", "file=\(escapedExtra),format=\(fmt),if=none,id=extra2"]
                args += ["-device", extraDisks.count >= 3
                    ? "usb-storage,bus=osx-usb.0,port=3.1,drive=extra2"
                    : "usb-storage,bus=osx-usb.0,drive=extra2"]
            case 3:
                args += ["-drive", "file=\(escapedExtra),format=\(fmt),if=none,id=extra3"]
                args += ["-device", "usb-storage,bus=osx-usb.0,port=3.2,drive=extra3"]
            default:
                break
            }
        }
        args += networkArguments(for: config, dgramSockets: dgramSockets, printerPorts: printerPorts, webProxyPort: webProxyPort)
        args += [
            "-serial", "none", "-action", "reboot=shutdown",
            "-monitor", "unix:\(qemuEscape(monitorSocketURL(for: config.id).path)),server=on,wait=off",
            "-qmp", "unix:\(qemuEscape(qmpSocketURL(for: config.id).path)),server=on,wait=off",
        ]
        if !bootCD {
            args += ["-global", "screamer.osx-codec=on"]
            args += ["-global", "screamer.dma-lead-us=0"]
            if !(osVersion?.hasPrefix("10.2") ?? false) {
                args += ["-global", "via-pmu.osx-sleep=on"]
            }
        }
        return args + displayArguments(for: config, browser: display)
    }

    static func usesOSXTabletInset(osVersion: String?) -> Bool {
        let trimmed = osVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.hasPrefix("10.4") || trimmed.hasPrefix("10.5")
    }

    private static func buildG5Arguments(
        for config: VMConfig,
        display: BrowserDisplayEndpoint,
        printerPorts: PrinterForwardPorts? = nil,
        dgramSockets: NetHelperDgramSockets? = nil,
        webProxyPort: UInt16? = nil
    ) -> [String] {
        let firmware = AppPaths.g5FirmwareDir
        let name = qemuEscape(config.name)
        let disk = qemuEscape(config.diskImageURL.path)
        let flashURL = config.nvramImageURL
        let flash = qemuEscape(flashURL.path)
        let rtcBase = OSXNVRAM.rtcBase(at: flashURL)
        let width = config.width / 8 * 8
        let height = config.height
        let bootCD = config.bootFromCD && config.cdImagePath?.isEmpty == false
        var cd = "if=ide,index=0,media=cdrom,id=cd0,readonly=on"
        if let path = config.cdImagePath, !path.isEmpty {
            cd += ",file=\(qemuEscape(path)),format=\(cdDriveFormat(for: path))"
        }
        let extraDisks = Array(config.effectiveExtraDiskPaths.prefix(VMConfig.maxExtraDisks))
        let osVersion = VMTemplateMetadata.load(from: config.folder)?.osVersion
        let tabletInset = usesOSXTabletInset(osVersion: osVersion)

        var args = [
            "-L", firmware.path,
            "-bios", firmware.appendingPathComponent("openbios-ppc64-g5").path,
            "-name", name,
            "-accel", "tcg,tb-size=512",
            "-M", "mac99,via=pmu",
            "-cpu", "970fx",
            "-smp", String(config.effectiveCPUCount),
            "-m", String(config.ramMB),
            "-audiodev", config.sound ? "coreaudio,id=snd0,out.buffer-length=50000" : "none,id=snd0",
            "-global", "macio-newworld.audiodev=snd0",
            "-rtc", rtcBase,
            "-drive", "if=mtd,index=0,file=\(flash),format=raw",
            "-drive", "file=\(disk),format=raw,if=none,id=sata0",
            "-device", "ide-hd,bus=sata.0,drive=sata0",
            "-drive", cd,
            "-boot", bootCD ? "d" : "c",
        ]
        for (idx, extraPath) in extraDisks.enumerated() {
            let escapedExtra = qemuEscape(extraPath)
            let fmt = VMConfig.diskFormat(for: extraPath)
            switch idx {
            case 0:
                args += ["-drive", "file=\(escapedExtra),format=\(fmt),if=none,id=sata1"]
                args += ["-device", "ide-hd,bus=sata.1,drive=sata1"]
            case 1:
                args += ["-drive", "file=\(escapedExtra),format=\(fmt),if=none,id=extra1"]
                args += ["-device", "ide-hd,bus=ide.2,unit=1,drive=extra1"]
            case 2, 3:
                let id = "extra\(idx)"
                args += ["-drive", "file=\(escapedExtra),format=\(fmt),if=none,id=\(id)"]
                args += ["-device", "usb-storage,bus=usb-bus.2,drive=\(id)"]
            default:
                break
            }
        }

        let g5ROMPath = G5GraphicsROM.resolveROMURL(for: config)?.path ?? config.g5GraphicsROMPath
        switch effectiveGraphicsCard(for: config) {
        case .atiRadeon9800:
            if let romPath = g5ROMPath, !romPath.isEmpty {
                args += [
                    "-vga", "none",
                    "-device", "ati-radeon9800,bus=pci.0,addr=0x10,gl=\(config.effectiveG5GLMode.rawValue),romfile=\(qemuEscape(romPath))",
                ]
            } else {
                args += ["-vga", "std", "-global", "VGA.host-resize=on", "-global", "VGA.vgamem_mb=64", "-g", "\(width)x\(height)x32"]
            }
        case .atiRadeon7000:
            if let romPath = g5ROMPath, !romPath.isEmpty {
                args += [
                    "-vga", "none",
                    "-device", "ati-vga,model=rv100,bus=pci.0,addr=0x10,agp=on,romfile=\(qemuEscape(romPath))",
                ]
            } else {
                args += ["-vga", "std", "-global", "VGA.host-resize=on", "-global", "VGA.vgamem_mb=64", "-g", "\(width)x\(height)x32"]
            }
        case .standard, .atiRadeon:
            // Standard VGA on G5 uses pc-bios vgabios-stdvga.bin + qemu_vga.ndrv;
            // passing -global VGA.romfile= causes Mac OS X 10.3.9 to panic.
            args += ["-vga", "std", "-global", "VGA.host-resize=on", "-global", "VGA.vgamem_mb=64", "-g", "\(width)x\(height)x32"]
        }

        args += ["-prom-env", "output-device=ttya"]
        if config.tabletInput {
            args += ["-device", tabletInset ? "usb-tablet,axis-inset=75" : "usb-tablet"]
        }
        if config.hasSharedFolder && !bootCD, let sharedPath = config.sharedFolderPath {
            args += [
                "-fsdev", "local,id=hostshare,path=\(qemuEscape(sharedPath)),security_model=none,macos_compat=on",
                "-device", "virtio-9p-pci,bus=pcix1,addr=0x2,fsdev=hostshare,mount_tag=\(qemuEscape(config.sharedVolumeName))",
            ]
        }
        args += networkArguments(for: config, dgramSockets: dgramSockets, printerPorts: printerPorts, webProxyPort: webProxyPort)
        args += [
            "-serial", "none",
            "-action", "reboot=shutdown",
            "-monitor", "unix:\(qemuEscape(monitorSocketURL(for: config.id).path)),server=on,wait=off",
            "-qmp", "unix:\(qemuEscape(qmpSocketURL(for: config.id).path)),server=on,wait=off",
        ]
        return args + displayArguments(for: config, browser: display)
    }

    private static func displayArguments(
        for config: VMConfig,
        browser display: BrowserDisplayEndpoint
    ) -> [String] {
        if config.useBrowserDisplay {
            return ["-display", display.qemuDisplay]
        }
        if usesClassicMacDisplay(config) {
            // ClassicMac draws the Mac's screen in its own Platinum window;
            // QEMU hands over the framebuffer and takes input on this socket.
            return ["-display", "classicmac,socket=\(qemuEscape(GuestDisplaySession.socketPath(for: config.id)))"]
        }
        if config.machineFamily.isOSXFamily {
            return ["-display", "cocoa,swap-opt-cmd=off"]
        }
        return [
            "-display",
            "cocoa,swap-opt-cmd=off\(inputHelperOptions(for: config))"
        ]
    }

    /// Whether this Mac's screen appears in ClassicMac's own window.
    static func usesClassicMacDisplay(_ config: VMConfig) -> Bool {
        guard !config.useBrowserDisplay,
              config.machineFamily != .powerMac7500,
              !UserDefaults.standard.bool(forKey: "ClassicMacUseQEMUWindow") else {
            return false
        }
        if config.machineFamily == .powerMacOSX {
            return AppPaths.osxSupportsClassicMacDisplay
        }
        if config.machineFamily == .powerMacG5 {
            return AppPaths.g5SupportsClassicMacDisplay
        }
        return true
    }

    // Extra Cocoa options for the classic input helpers (right-click as
    // Control+click, scroll wheel as arrow keys). Browser viewing implements
    // the same behavior in its local noVNC client.
    private static func inputHelperOptions(for config: VMConfig) -> String {
        config.classicInputHelpers
            ? ",right-click-ctrl=on,scroll-keys=on"
            : ""
    }

    // The dedicated Tools CD drive (id=tools0). It starts loaded when the
    // machine's settings ask for it; otherwise the Mac menu can fill its
    // empty tray while the machine is running.
    private static func toolsDriveSpec(
        for config: VMConfig,
        iface: String,
        index: Int? = nil,
        loadMedia: Bool = true
    ) -> String {
        var options = ["if=\(iface)"]
        if let index {
            options.append("index=\(index)")
        }
        options += ["media=cdrom", "id=tools0"]
        if loadMedia, config.toolsCDInserted, let toolsCD = AppPaths.toolsCD {
            options += ["file=\(qemuEscape(toolsCD.path))", "format=raw"]
        }
        options.append("readonly=on")
        return options.joined(separator: ",")
    }

    /// The card a start actually uses. Installer and CD starts stay on the
    /// standard card, as RetroBoot does: the CD route is qualified there.
    static func effectiveGraphicsCard(for config: VMConfig) -> GraphicsCard {
        let bootingFromUserCD = config.bootFromCD && config.cdImagePath?.isEmpty == false
        guard !bootingFromUserCD else { return .standard }
        switch config.machineFamily {
        case .powerMacG4:
            return config.graphicsCard == .atiRadeon ? .atiRadeon : .standard
        case .powerMacG5:
            return config.graphicsCard.isG5Card ? config.graphicsCard : .standard
        case .quadra800, .powerMacOSX, .powerMac7500, .pippin, .compact68k, .oldworldPpc, .windowsPC:
            return .standard
        }
    }

    // The Power Mac's display card and its boot framebuffer.
    static func graphicsCardArguments(for config: VMConfig, bootingFromUserCD: Bool) -> [String] {
        var args: [String] = []
        switch effectiveGraphicsCard(for: config) {
        case .standard:
            // Keep the host-resize registers available for the native window
            // and compatibility with the bundled qemu_vga.ndrv. Browser viewing
            // normally scales the configured framebuffer without changing it.
            // "-vga std" must be explicit: QEMU treats a -global for the VGA
            // driver as a user-configured display and would otherwise skip
            // creating the default one. 64 MB of VRAM covers 3840x2160 at
            // 32-bit (the default 16 MB tops out below 4K).
            args += ["-vga", "std"]
            args += ["-global", "VGA.host-resize=on"]
            args += ["-global", "VGA.vgamem_mb=64"]
            // Packed 1/2/4-bpp modes (ppcvid/vga-packed-depths.patch) let the
            // bundled qemu_vga.ndrv offer Black & White, 4 and 16 colors in
            // the Monitors control panel alongside 256/thousands/millions.
            args += ["-global", "VGA.packed-lowbpp=on"]
            // The optimized display path does not need QEMU to write-protect
            // and dirty-track each framebuffer page. Disabling those repeated
            // TCG traps is particularly important for QuickDraw's
            // framebuffer-heavy BitBlt and shape operations. Shadowed
            // low-color modes keep normal tracking.
            args += ["-global", "VGA.untracked-vram=on"]
            // Move the classic Mac cursor through QEXT and let Cocoa composite
            // it, avoiding framebuffer redraws for pointer motion. Older guest
            // drivers ignore the advertised feature and keep their software
            // cursor.
            args += ["-global", "VGA.hardware-cursor=on"]
            if !bootingFromUserCD && !config.useVirtioDisk {
                // Let QEMU recognize Finder directly in guest VRAM and perform
                // the clock handoff without full-frame screenshots or a VNC
                // client. BootClockHandoff above remains a 15-second fallback.
                args += ["-global", "VGA.classicmac-boot-handoff=on"]
            }
            // OpenBIOS sizes the framebuffer from -g at boot. QEMU's mac99
            // firmware interface names the classic direct-color modes 15 and
            // 32 bpp; the UI presents those as Thousands and Millions.
            let depth = config.depth == ColorDepth.millions.rawValue ? 32 : 15
            args += ["-g", "\(config.width)x\(config.height)x\(depth)"]
        case .atiRadeon:
            // The emulated R100 Radeon. No card ROM ("romfile=" is required:
            // QEMU's x86 vgabios-ati.bin is not bundled): the bundled OpenBIOS
            // builds its device node and boot mode. The emulated monitor's
            // EDID offers exactly the chosen size, which ClassicMac Display
            // (Tools) or RetroBoot Display (the Library's ATI-ready Macs)
            // selects during startup. "ati0" names the QOM status path.
            let size = ATIDisplay.size(fitting: config.width, height: config.height)
            var device = "ati-vga,id=\(ATIDisplay.deviceID),model=r100,vgamem_mb=32,romfile=,guest_hwcursor=on"
            if let hz = ATIDisplay.refresh(width: size.width, height: size.height) {
                device += ",xres=\(size.width),yres=\(size.height),refresh_rate=\(hz * 1000)"
            }
            args += ["-vga", "none", "-device", device]
            args += ["-prom-env", "classicmac-display=\(size.width)x\(size.height)"]
            args += ["-prom-env", "retroboot-display=\(size.width)x\(size.height)"]
            // ATI's driver starts every session at 640 x 480.
            args += ["-g", "\(ATIDisplay.startupSize.width)x\(ATIDisplay.startupSize.height)x32"]
        case .atiRadeon9800, .atiRadeon7000:
            break
        }
        return args
    }

    // qemu-system-ppc -M mac99: a New World Power Mac that boots Mac OS 8.5
    // through 9.2.2 (and early OS X) via the bundled OpenBIOS firmware, so no
    // Apple ROM is involved. Storage is IDE, networking is the sungem NIC.
    // Sound comes from the screamer (AWACS) device ported onto our QEMU build;
    // the guest driver attaches because the bundled OpenBIOS advertises the
    // davbus/awacs nodes.
    private static func buildPowerMacArguments(
        for config: VMConfig,
        display: BrowserDisplayEndpoint,
        printerPorts: PrinterForwardPorts? = nil,
        dgramSockets: NetHelperDgramSockets? = nil,
        webProxyPort: UInt16? = nil
    ) -> [String] {
        var args: [String] = []

        // Folder sharing needs the classicvirtio ndrvloader to run before the
        // OS: it installs the virtio NDRVs and then continues the normal boot.
        // Sharing stays inactive while booting an installer CD so the install
        // environment never sees the host folder. Tablet input uses the same
        // loader, but remains enabled. G3 compatibility starts also use the
        // loader so the Mac OS 8.5/8.6 ROM can reach a read-only Virtio mirror
        // before its IDE driver is active. Default G4/Mac OS 9 starts use the
        // ordinary IDE CD directly so Installer keeps its native source path.
        let bootingFromUserCD = config.bootFromCD && config.cdImagePath?.isEmpty == false
        let bootingG3CompatibilityCD = bootingFromUserCD && (!config.useG4CPU || config.useVirtioDisk)
        let deferToolsMedia = bootingFromUserCD
        let sharing = config.hasSharedFolder && !bootingFromUserCD
        let tablet = config.tabletInput
        let legacy = config.useVirtioDisk
        // On Power Macs the Tools HFS image is a read-only Virtio block disk.
        // It uses the same startup NDRV loader as folder sharing and mounts as
        // a normal desktop volume without relying on IDE hot-plug detection.
        let toolsViaVirtio = !deferToolsMedia && config.toolsCDInserted &&
            AppPaths.toolsCD != nil
        let extraDisks = Array(config.effectiveExtraDiskPaths.prefix(VMConfig.maxExtraDisks))
        let hasVirtioExtraDisks = legacy ? !extraDisks.isEmpty : extraDisks.count > 1
        let needsNdrvLoader = sharing || tablet || bootingG3CompatibilityCD ||
            toolsViaVirtio || config.useVirtioDisk || hasVirtioExtraDisks || effectiveGraphicsCard(for: config) == .atiRadeon

        let ati = effectiveGraphicsCard(for: config) == .atiRadeon
        // InputSprocket needs a real HID mouse; the seamless Virtio tablet only
        // updates the classic cursor. The engine selects HID for 3D games.
        // Standard VGA builds lack ATI's 60 Hz VBL interrupt, so pulse CUDA's
        // idle interrupt every 50 ms to avoid lost main-task wakeups.
        if legacy {
            args += ["-nodefaults", "-global", "cuda.idle-irq-ms=50"]
        } else {
            if !ati {
                args += ["-global", "cuda.idle-irq-ms=50"]
            }
            args += [
                "-device",
                config.classicInputHelpers
                    ? "usb-mouse,id=classicmac-game-mouse"
                    : "usb-mouse,id=classicmac-game-mouse,wheel-per-report=1"
            ]
        }

        // Input configuration. QEMU treats whichever pointing device the guest
        // touched last as "the mouse", and the cocoa display only releases the
        // cursor while that device is absolute.
        //
        // Mac OS 8.5 and 8.6 predate the KeyLargo PMU used by QEMU's default
        // mac99 profile, so all guests use the CUDA/ADB profile. Mac OS 9 can
        // opt into the faster 7400/G4 model; retail Mac OS 8.5 and 8.6 (ROM
        // 1.4/1.6) retain the original G3 identity advertised by OpenBIOS. The ADB
        // mouse is also a working captured fallback until the optional Virtio
        // tablet driver loads.
        // Large PowerPC games generate far more translated code than QEMU's
        // small default TCG cache can retain. Quake III reaches roughly
        // 195 MB during a single arena; a 512 MB cache prevents translation
        // churn across longer sessions and multiple maps.
        args += ["-accel", "tcg,tb-size=512"]
        if ati { args += ["-device", "classicmac-display-control"] }
        if !bootingFromUserCD && !ati && !legacy {
            // Mac OS 9 spends much of hard-disk startup polling timers for
            // hardware that mac99 does not expose. Instruction timing lets
            // those waits finish without sleeping on the host. The Finder
            // watcher above then invokes QEMU's atomic real-time handoff, so
            // applications, games, sound, and the system clock run normally.
            // The in-VRAM Finder detector belongs to the standard card, so
            // ATI starts run in real time from power-on, as on RetroBoot.
            args += ["-icount", "shift=4,sleep=off"]
        }
        args += ["-M", legacy ? "mac99,via=cuda,usb=off,audiodev=snd0" : "mac99,via=cuda,audiodev=snd0"]
        args += ["-cpu", config.useG4CPU ? "7400" : "g3"]
        args += ["-m", String(config.ramMB)]
        args += ["-L", AppPaths.pcBiosDir.path]
        // Native Cocoa is the default. The opt-in browser viewer instead uses
        // a private Unix VNC socket and a loopback-only WebSocket/noVNC page.
        args += displayArguments(for: config, browser: display)
        args += graphicsCardArguments(for: config, bootingFromUserCD: bootingFromUserCD)
        // Cached host I/O can complete a MacIO DBDMA command before the Mac OS
        // 9.2.x Installer arms its synchronous wait. Installer starts retain
        // the 1 ms safeguard that closes that race. A normal hard-disk start
        // completes immediately, avoiding thousands of main-loop timers on
        // the Finder boot path.
        let ideDMACompletionDelay = bootingFromUserCD ? 1_000_000 : 0
        args += [
            "-global",
            "macio-ide.dma-completion-delay-ns=\(ideDMACompletionDelay)"
        ]
        if !bootingFromUserCD && !legacy {
            args += ["-global", "macio-ide.pio-status-drain=on"]
        }
        // Route the OpenBIOS firmware console to the (disconnected) serial
        // port so the firmware text screens never appear. Together with the
        // bundled OpenBIOS's console background being repainted black (see
        // scripts/build-qemu.sh), the display stays black until the Mac OS
        // boot screen takes over.
        args += ["-prom-env", "output-device=ttya"]
        args += ["-name", qemuEscape(config.name)]

        // Audio through the screamer at 44.1 kHz. When sound is off, route to
        // the null backend so nothing touches the host audio device.
        if config.sound {
            args += ["-audiodev", "coreaudio,id=snd0,out.buffer-length=50000"]
        } else {
            args += ["-audiodev", "none,id=snd0"]
        }
        args += ["-rtc", "base=localtime"]

        // HMP monitor on a unix socket so the app can pause/resume/reboot.
        args += ["-monitor", "unix:\(qemuEscape(QEMUManager.monitorSocketURL(for: config.id).path)),server=on,wait=off"]

        // An in-place system reset hangs the mac99 machine (a longstanding
        // QEMU limitation: the guest never comes back, leaving a black
        // screen), so turn any reset request into a clean QEMU exit instead.
        // The QMP socket lets the app see why QEMU exited (SHUTDOWN event
        // reason); on a reset reason it relaunches the VM, which makes
        // Restart behave like a real reboot. A guest Shut Down still just
        // stops the machine.
        args += ["-action", "reboot=shutdown"]
        args += ["-qmp", "unix:\(qemuEscape(QEMUManager.qmpSocketURL(for: config.id).path)),server=on,wait=off"]

        let escapedDiskPath = qemuEscape(config.diskImageURL.path)
        if config.useVirtioDisk {
            // Pin the startup device: OpenBIOS reuses virtio0 for every
            // block device, so an auxiliary disk must not select the boot disk.
            args += ["-drive", "file=\(escapedDiskPath),format=raw,if=none,id=startup0"]
            if !bootingG3CompatibilityCD {
                args += ["-device", "virtio-blk-pci,drive=startup0,addr=0xf"]
            }
            if !bootingFromUserCD {
                args += ["-prom-env", "boot-device=/pci@f2000000/scsi@f/disk:\\\\:tbxi"]
            }
        } else {
            args += ["-drive", "file=\(escapedDiskPath),format=raw,media=disk"]
        }
        for (idx, extraPath) in extraDisks.enumerated() {
            let escapedExtra = qemuEscape(extraPath)
            let fmt = VMConfig.diskFormat(for: extraPath)
            if !legacy && idx == 0 {
                args += ["-drive", "file=\(escapedExtra),format=\(fmt),media=disk,index=1"]
            } else {
                let slot = legacy ? (0x15 + idx) : (0x15 + idx - 1)
                let id = "extra\(idx)"
                args += ["-drive", "file=\(escapedExtra),format=\(fmt),if=none,id=\(id)"]
                args += ["-device", "virtio-blk-pci,drive=\(id),addr=0x\(String(slot, radix: 16))"]
            }
        }

        // Keep a user-facing disc tray present on the optical IDE channel,
        // even when it starts empty, so the running window's Disc menu can
        // insert an image later. Give the primary optical position to a
        // selected startup disc; normal hard-disk starts reserve it for Tools.
        let userDiscIndex = bootingFromUserCD ? 2 : 3
        var userDisc = "if=ide,index=\(userDiscIndex),media=cdrom,id=cd0,readonly=on"
        let rawCDPath = config.cdImagePath
        let escapedCDPath = rawCDPath.map(qemuEscape)
        if let rawCDPath, let escapedCDPath, !escapedCDPath.isEmpty {
            userDisc += ",file=\(escapedCDPath),format=\(cdDriveFormat(for: rawCDPath))"
        }
        if !legacy || escapedCDPath?.isEmpty == false { args += ["-drive", userDisc] }
        if bootingG3CompatibilityCD {
            // Mac OS 8.5/8.6 cannot use mac99's KeyLargo IDE controller while
            // the ROM is starting. Mirror the selected disc read-only through
            // Virtio for startup while retaining the ordinary IDE source that
            // Installer needs after the system is running.
            let cdDriver = cdBlockdevDriver(for: rawCDPath!)
            args += [
                "-blockdev",
                "driver=\(cdDriver),node-name=classicmac-cd-file,filename=\(escapedCDPath!),read-only=on",
                "-blockdev",
                "driver=raw,node-name=classicmac-cd-boot,file=classicmac-cd-file,read-only=on",
                "-device",
                legacy ? "virtio-blk-pci,drive=classicmac-cd-boot,addr=0xf" : "virtio-blk-pci,drive=classicmac-cd-boot",
                "-prom-env",
                legacy ? "boot-device=/pci@f2000000/scsi@f/disk:\\\\:tbxi" : "boot-device=virtio0:\\\\:tbxi"
            ]
            if config.useVirtioDisk {
                // Keep the compatibility CD on the selected, explicit PCI path.
                args += ["-device", "virtio-blk-pci,drive=startup0,addr=0x10"]
            }
        } else if bootingFromUserCD {
            // Mac OS 9 on the default G4 profile starts and installs reliably
            // from KeyLargo IDE. Keeping the image on this one path avoids a
            // duplicate desktop volume and preserves Installer's native I/O.
            args += ["-boot", "d"]
        } else if legacy, let rawCDPath, let escapedCDPath, !escapedCDPath.isEmpty {
            // Mirror an inserted CD read-only through Virtio on the legacy
            // 8.5/8.6 profile, where KeyLargo IDE optical drives do not mount.
            let cdDriver = cdBlockdevDriver(for: rawCDPath)
            args += [
                "-blockdev",
                "driver=\(cdDriver),node-name=classicmac-cd-file,filename=\(escapedCDPath),read-only=on",
                "-blockdev",
                "driver=raw,node-name=classicmac-cd,file=classicmac-cd-file,read-only=on",
                "-device",
                "virtio-blk-pci,drive=classicmac-cd,addr=0x11"
            ]
        }

        // Keep the compatibility IDE tray present but empty. Mac OS 9 fails to
        // notice live changes to this QEMU IDE tray, so the actual Tools image
        // is exposed below through the reliable Virtio block path instead.
        let toolsDiscIndex = bootingFromUserCD ? 3 : 2
        if !legacy {
            args += ["-drive", toolsDriveSpec(
                for: config, iface: "ide", index: toolsDiscIndex, loadMedia: false
            )]
        }

        if toolsViaVirtio, let toolsCD = AppPaths.toolsCD {
            let escapedToolsPath = qemuEscape(toolsCD.path)
            args += [
                "-blockdev",
                "driver=file,node-name=classicmac-tools-file,filename=\(escapedToolsPath),read-only=on",
                "-blockdev",
                "driver=raw,node-name=classicmac-tools,file=classicmac-tools-file,read-only=on",
                "-device",
                legacy ? "virtio-blk-pci,drive=classicmac-tools,addr=0x10" : "virtio-blk-pci,drive=classicmac-tools"
            ]
        }

        // Networking (default: user-mode SLIRP through onboard sungem / rtl8139).
        args += networkArguments(for: config, dgramSockets: dgramSockets, printerPorts: printerPorts, webProxyPort: webProxyPort)

        // Shared folder via virtio-9p-pci and the classicvirtio ndrvloader.
        // The loader is placed in guest RAM by QEMU's generic loader device and
        // executed by OpenBIOS in place of the default boot command. Tablet
        // input uses the same loader to install the virtio-tablet-pci driver.
        if needsNdrvLoader {
            args += ["-device", "loader,addr=0x4000000,file=\(qemuEscape(AppPaths.ndrvLoader.path))"]
            args += ["-prom-env", "boot-command=init-program go"]
            let hasSungem = config.effectiveNICModel == "sungem" && (config.networking || printerPorts != nil)
            if tablet {
                // Automatic slot 18 shares Sungem's interrupt when ATI and
                // Tools are present. Mac OS 9 can stall during startup.
                // On the legacy 8.5/8.6 profile, skip slot 18 (rtl8139 IRQ 29)
                // and pin Tools/CD/9P/Tablet to 0x10/0x11/0x13/0x14.
                let tabletDevice: String
                if legacy {
                    tabletDevice = "virtio-tablet-pci,addr=0x14"
                } else if ati && toolsViaVirtio && hasSungem {
                    tabletDevice = "virtio-tablet-pci,addr=0x13"
                } else {
                    tabletDevice = "virtio-tablet-pci"
                }
                args += ["-device", tabletDevice]
            }
            if sharing {
                // Skip slot 18 (Sungem IRQ 29) on ATI when sharing is active too,
                // pinning virtio-9p-pci to 0x14 (IRQ 27).
                let shareDevice: String
                if legacy {
                    shareDevice = "virtio-9p-pci,addr=0x13,fsdev=share0,mount_tag=\(qemuEscape(config.sharedVolumeName))"
                } else if ati && hasSungem {
                    shareDevice = "virtio-9p-pci,addr=0x14,fsdev=share0,mount_tag=\(qemuEscape(config.sharedVolumeName))"
                } else {
                    shareDevice = "virtio-9p-pci,fsdev=share0,mount_tag=\(qemuEscape(config.sharedVolumeName))"
                }
                args += ["-device", shareDevice]
                let escapedPath = qemuEscape(config.sharedFolderPath!)
                args += ["-fsdev", "local,id=share0,security_model=none,path=\(escapedPath)"]
            }
        }

        return args
    }

    private static func buildQuadraArguments(
        for config: VMConfig,
        display: BrowserDisplayEndpoint,
        printerPorts: PrinterForwardPorts? = nil,
        dgramSockets: NetHelperDgramSockets? = nil,
        webProxyPort: UInt16? = nil
    ) -> [String] {
        var args: [String] = []

        let sharing = config.hasSharedFolder
        let tablet = config.tabletInput

        // The nubus-virtio-mmio card carries the classicvirtio folder-sharing,
        // tablet, and removable floppy drivers. Keep it present even when the
        // floppy starts empty so the running Mac menu can insert an image.
        let needsVirtioCard = sharing || tablet ||
            config.machineFamily.supportsFloppyDisk

        // Framebuffer selection.
        // - No virtio card + enhanced: machine creates the qfb (fb=qemu) and -g applies.
        // - Virtio card + enhanced: the virtio card must precede the framebuffer card,
        //   so the machine creates no framebuffer (fb=none) and we add nubus-qfb as
        //   a -device after nubus-virtio-mmio (its size comes from device options).
        // - Not enhanced: leave the built-in macfb (fb=mac default) and -g applies.
        var machine = "q800"
        let qfbAsDevice = needsVirtioCard && config.useEnhancedFramebuffer
        if config.useEnhancedFramebuffer {
            if needsVirtioCard {
                machine += ",fb=none"
            } else {
                machine += ",fb=qemu"
            }
        }
        // Route the Apple Sound Chip to a named audiodev so we can silence it.
        machine += ",audiodev=snd0"
        args += ["-M", machine]

        args += ["-m", String(config.ramMB)]
        args += ["-bios", AppPaths.quadraROM.path]
        args += ["-L", AppPaths.pcBiosDir.path]
        args += displayArguments(for: config, browser: display)
        // -g only applies to machine-created framebuffers; when the qfb is added as
        // a device its size is set via device options instead.
        if !qfbAsDevice {
            args += ["-g", "\(config.width)x\(config.height)x\(config.depth)"]
        }
        args += ["-name", qemuEscape(config.name)]

        // Audio. The Apple Sound Chip is patched (see qfb/asc-silence.patch) to
        // always feed the backend silence when idle, so a live CoreAudio backend
        // no longer hums/buzzes when the Mac is quiet. A generous output buffer
        // guards against underrun crackle at the ASC's low 22 kHz sample rate.
        // When sound is off we route to the null backend so nothing touches the
        // host audio device at all.
        if config.sound {
            args += ["-audiodev", "coreaudio,id=snd0,out.buffer-length=50000"]
        } else {
            args += ["-audiodev", "none,id=snd0"]
        }
        args += ["-rtc", "base=localtime"]

        // HMP monitor on a unix socket so the app can pause/resume/reboot.
        args += ["-monitor", "unix:\(qemuEscape(QEMUManager.monitorSocketURL(for: config.id).path)),server=on,wait=off"]

        // End the process at the reset boundary so the app can inspect the
        // hard disk's blessing and choose CD or disk for the relaunch. This is
        // also used for ordinary Quadra restarts, mirroring the mac99 path.
        args += ["-action", "reboot=shutdown"]
        args += ["-qmp", "unix:\(qemuEscape(QEMUManager.qmpSocketURL(for: config.id).path)),server=on,wait=off"]

        // PRAM (stores screen resolution + boot order across reboots).
        args += ["-drive", "file=\(qemuEscape(config.pramImageURL.path)),format=raw,if=mtd"]

        // Main SCSI hard disk at ID 0.
        args += ["-device", "scsi-hd,scsi-id=0,drive=hd0"]
        args += ["-drive", "file=\(qemuEscape(config.diskImageURL.path)),media=disk,format=raw,if=none,id=hd0"]

        // Additional SCSI hard disks at IDs 1, 2, 5, 6 (CD-ROM uses 3, Tools uses 4).
        let quadraScsiIDs = [1, 2, 5, 6]
        for (idx, extraPath) in config.effectiveExtraDiskPaths.prefix(quadraScsiIDs.count).enumerated() {
            let fmt = VMConfig.diskFormat(for: extraPath)
            let id = "extra\(idx)"
            args += ["-device", "scsi-hd,scsi-id=\(quadraScsiIDs[idx]),drive=\(id)"]
            args += ["-drive", "file=\(qemuEscape(extraPath)),media=disk,format=\(fmt),if=none,id=\(id)"]
        }

        // User-facing CD-ROM at SCSI ID 3. Keep its tray available even when
        // empty so the running window's Disc menu can insert an image.
        args += ["-device", "scsi-cd,scsi-id=3,drive=cd0"]
        var userDisc = "media=cdrom,if=none,id=cd0,readonly=on"
        if let cdPath = config.cdImagePath, !cdPath.isEmpty {
            userDisc += ",file=\(qemuEscape(cdPath)),format=\(cdDriveFormat(for: cdPath))"
            if config.bootFromCD {
                args += ["-boot", "d"]
            }
        }
        args += ["-drive", userDisc]

        // Dedicated second CD drive (SCSI ID 4) for the ClassicMac Tools CD;
        // see the Power Mac builder for the rationale.
        args += ["-device", "scsi-cd,scsi-id=4,drive=tools0"]
        args += ["-drive", toolsDriveSpec(for: config, iface: "none")]

        // Writable raw floppy images use the bundled classicvirtio block
        // driver. An empty optical-style backend lets QEMU create a drive with
        // no initial medium; the patched removable VirtIO device then reports
        // insert/eject capacity changes to classic Mac OS.
        var floppy = "if=none,id=fd0"
        if let floppyPath = config.floppyImagePath, !floppyPath.isEmpty {
            floppy += ",file=\(qemuEscape(floppyPath)),format=raw"
        } else {
            floppy += ",media=cdrom,readonly=off"
        }
        args += ["-drive", floppy]

        // Networking through the Quadra's built-in SONIC ethernet (dp8393x).
        args += networkArguments(for: config, dgramSockets: dgramSockets, printerPorts: printerPorts, webProxyPort: webProxyPort)

        // Shared folder via the classicvirtio NuBus virtio transport. The
        // nubus-virtio-mmio card must be created before the nubus-qfb framebuffer
        // so it lands in the earlier NuBus slot. The same card also provides
        // tablet input when enabled.
        if needsVirtioCard {
            args += ["-device", "nubus-virtio-mmio,romfile=\(qemuEscape(AppPaths.declROM.path))"]
            args += ["-device", "virtio-blk-device,drive=fd0,removable=on"]
            if qfbAsDevice {
                args += ["-device", "nubus-qfb,width=\(config.width),height=\(config.height),depth=\(config.depth)"]
            }
            if tablet {
                args += ["-device", "virtio-tablet-device"]
            }
            if sharing {
                args += ["-device", "virtio-9p-device,fsdev=share0,mount_tag=\(qemuEscape(config.sharedVolumeName))"]
                let escapedPath = qemuEscape(config.sharedFolderPath!)
                args += ["-fsdev", "local,id=share0,security_model=none,path=\(escapedPath)"]
            }
        }

        return args
    }

    // Returns the guaranteed-free USB bus and optional hub port for live
    // hot-plugging a `usb-storage` transfer disk without colliding with
    // `extraDiskPaths` or USB input devices.
    nonisolated static func usbTransferBusTarget(for config: VMConfig) -> (bus: String, port: String?)? {
        guard config.supportsUSBTransferDisk else { return nil }
        switch config.machineFamily {
        case .powerMacG4:
            return (bus: "usb-bus.0", port: nil)
        case .powerMacOSX:
            let extraCount = config.effectiveExtraDiskPaths.count
            if extraCount >= 3 {
                return (bus: "osx-usb.0", port: "3.3")
            }
            return (bus: "osx-usb.0", port: nil)
        case .powerMacG5:
            return (bus: "usb-bus.2", port: nil)
        default:
            return nil
        }
    }

    // MARK: qemu-img helpers

    nonisolated static func logicalDiskSizeBytes(at url: URL) -> UInt64? {
        let fmt = VMConfig.diskFormat(for: url.path)
        if fmt == "qcow2" {
            if case .success(let output) = runQemuImg(["info", "--output=json", url.path]),
               let data = output.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let virtualSize = (obj["virtual-size"] as? NSNumber)?.uint64Value {
                return virtualSize
            }
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.uint64Value
    }

    nonisolated static func resizeDiskImage(at url: URL, newSizeGB: Int) -> CommandResult {
        guard newSizeGB >= 1 else {
            return .failure("Choose a valid disk size larger than the current disk.")
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failure("The hard disk image could not be found.")
        }
        let targetBytes = UInt64(newSizeGB) * 1_073_741_824
        if let currentBytes = logicalDiskSizeBytes(at: url), targetBytes <= currentBytes {
            return .failure("Virtual disks can only be expanded to a size larger than their current capacity.")
        }
        let fmt = VMConfig.diskFormat(for: url.path)
        return runQemuImg(["resize", "-f", fmt, url.path, "\(newSizeGB)G"])
    }

    nonisolated static func createRawImage(at url: URL, sizeArgument: String) -> CommandResult {
        if FileManager.default.fileExists(atPath: url.path) {
            return .success("Image already exists")
        }
        // Raw images retain maximum compatibility with classic disk drivers.
        // Explicitly disable preallocation so even a 120 GB virtual disk only
        // consumes host storage as sectors are actually written.
        return runQemuImg([
            "create", "-f", "raw", "-o", "preallocation=off",
            url.path, sizeArgument
        ])
    }

    @discardableResult
    nonisolated static func runQemuImg(_ arguments: [String]) -> CommandResult {
        let binary = AppPaths.qemuImgBinary
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            return .failure("The disk tool is missing from this copy of ClassicMac. Reinstall ClassicMac to fix this.")
        }
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return .failure(error.localizedDescription)
        }
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        if process.terminationStatus == 0 {
            return .success(output)
        }
        return .failure(output)
    }
}

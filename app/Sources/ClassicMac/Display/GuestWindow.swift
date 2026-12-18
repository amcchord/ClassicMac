import AppKit
import Combine
import SwiftUI
import PlatinumKit

/// Each running Mac's screen in a Platinum document window: title bar with
/// close (shut down), zoom and WindowShade boxes, the guest screen, and a
/// toolbar of common commands along the bottom.
@MainActor
final class GuestWindows: ObservableObject {
    static let shared = GuestWindows()

    static let toolbarHeight: CGFloat = 30

    @Published private(set) var scaleModes: [UUID: GuestDisplayScale] = [:]
    @Published private(set) var fullScreenIDs: Set<UUID> = []
    @Published private(set) var transientStatuses: [UUID: String] = [:]
    private var transientStatusWorkItems: [UUID: DispatchWorkItem] = [:]

    func isFullScreen(_ id: UUID) -> Bool { fullScreenIDs.contains(id) }

    func showTransientStatus(_ message: String, for id: UUID, duration: TimeInterval = 3.0) {
        transientStatusWorkItems[id]?.cancel()
        transientStatuses[id] = message
        entries[id]?.fullScreenHost?.showTemporaryNotice(message, duration: duration)
        let work = DispatchWorkItem { [weak self] in
            self?.transientStatuses.removeValue(forKey: id)
            self?.transientStatusWorkItems.removeValue(forKey: id)
        }
        transientStatusWorkItems[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func activeGuestVMID() -> UUID? {
        guard let keyWindow = NSApp.keyWindow else { return nil }
        for (id, entry) in entries {
            if entry.window === keyWindow || entry.fullScreen === keyWindow {
                return id
            }
        }
        return nil
    }

    private final class Entry {
        let session: GuestDisplaySession
        var config: VMConfig
        var window: PlatinumWindow?
        var fullScreen: FullScreenWindow?
        var fullScreenHost: FullScreenHostView?
        var fullScreenContainer: GuestScreenContainerView?
        var fullScreenScreenObserver: NSObjectProtocol?
        var started = Date()
        var lastRequestedSize: CGSize?
        var resizeWork: DispatchWorkItem?
        /// Surface sizes the window has already asked the guest to leave.
        var reassertedSizes: [CGSize: Int] = [:]
        var observers: [NSObjectProtocol] = []
        init(session: GuestDisplaySession, config: VMConfig) {
            self.session = session
            self.config = config
        }
    }

    private var entries: [UUID: Entry] = [:]
    private var sessionScaleOverrides: [UUID: GuestDisplayScale] = [:]

    /// Whether ClassicMac draws the Mac's screen itself. Set the default
    /// ClassicMacUseQEMUWindow to use QEMU's own Cocoa window instead.
    static var isEnabled: Bool { !UserDefaults.standard.bool(forKey: "ClassicMacUseQEMUWindow") }

    func session(for id: UUID) -> GuestDisplaySession? { entries[id]?.session }
    func hasWindow(_ id: UUID) -> Bool { entries[id]?.window != nil }

    private func effectiveConfig(for id: UUID) -> VMConfig? {
        QEMUManager.shared.activeConfig(for: id)
            ?? entries[id]?.config
            ?? VMStore.shared.vms.first(where: { $0.id == id })
    }

    /// Starts (or reuses) the display session before QEMU launches, and
    /// returns its socket path.
    func prepare(_ config: VMConfig) throws -> String {
        let entry: Entry
        if let existing = entries[config.id] {
            existing.config = config
            entry = existing
        } else {
            entry = Entry(session: GuestDisplaySession(vmID: config.id, family: config.machineFamily), config: config)
        }
        entries[config.id] = entry
        entry.started = Date()
        try entry.session.start()
        return entry.session.socketPath
    }

    /// Shows the Mac's window, creating it on first use.
    func show(_ id: UUID, fullScreen: Bool = false) {
        guard let entry = entries[id], let config = effectiveConfig(for: id) else { return }
        if let full = entry.fullScreen {
            if let screen = entry.fullScreenContainer?.screenView {
                screen.scaleMode = scaleMode(for: id)
                screen.inputHelpers = config.classicInputHelpers
                screen.legacyMouseTracking = config.legacyMouseTracking
                screen.mouseDPI = config.mouseDPI
                screen.pippinVMID = config.machineFamily == .pippin ? config.id : nil
                screen.pippinControls = config.machineFamily == .pippin ? config.effectivePippinControls : nil
                screen.isPaused = QEMUManager.shared.isPaused(id)
            }
            full.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        if let window = entry.window {
            if fullScreen {
                NSApp.activate(ignoringOtherApps: true)
                toggleFullScreen(id)
                return
            }
            if window.state.isCollapsed { window.toggleCollapse() }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let screenSize = Self.initialScreenSize(for: config)
        var content = CGSize(width: screenSize.width, height: screenSize.height + Self.toolbarHeight)
        if let visible = NSScreen.main?.visibleFrame {
            let maxContent = PlatinumWindow.contentSize(forFrame: visible.size, kind: .document)
            content.width = min(content.width, maxContent.width)
            content.height = min(content.height, maxContent.height)
        }
        let session = entry.session
        let window = PlatinumWindow(title: config.name, kind: .document, boxes: .document, growable: true,
                                    contentSize: content) {
            GuestWindowContent(vmID: id, session: session, started: entry.started)
        }
        window.minSize = PlatinumWindow.frameSize(forContent: NSSize(width: 480, height: 320 + Self.toolbarHeight),
                                                  kind: .document)
        window.shouldClose = { [weak window] in
            if CLILaunchController.shared.isManaging(id) {
                CLILaunchController.shared.requestStopFromWindow()
                return false
            }
            // The close box asks Mac OS to shut down, like the power key.
            QEMUManager.shared.requestStop(id)
            _ = window
            return false
        }
        window.standardFrame = { [weak self] in self?.zoomFrame(for: id) }
        window.setFrameAutosaveName("ClassicMac Screen \(id.uuidString)")
        if !window.setFrameUsingName("ClassicMac Screen \(id.uuidString)") {
            window.center()
        }
        entry.window = window
        updateRefreshRate(id)
        entry.observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRefreshRate(id) }
            })
        entry.observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowResized(id) }
            })
        if fullScreen {
            NSApp.activate(ignoringOtherApps: true)
            toggleFullScreen(id)
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// The emulator stopped for good (not a restart): close the window.
    func machineStopped(_ id: UUID) {
        fullScreenIDs.remove(id)
        sessionScaleOverrides.removeValue(forKey: id)
        transientStatusWorkItems.removeValue(forKey: id)?.cancel()
        transientStatuses.removeValue(forKey: id)
        guard let entry = entries.removeValue(forKey: id) else { return }
        for observer in entry.observers { NotificationCenter.default.removeObserver(observer) }
        if let observer = entry.fullScreenScreenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        entry.fullScreen?.onDidExitFullScreen = nil
        entry.fullScreen?.close()
        entry.window?.shouldClose = nil
        entry.window?.close()
        entry.session.stop()
    }

    // MARK: Scale mode

    private static func scaleDefaultsKey(for id: UUID) -> String {
        "ClassicMacGuestScale.\(id.uuidString)"
    }

    func setSessionScaleMode(_ mode: GuestDisplayScale?, for id: UUID) {
        if let mode {
            sessionScaleOverrides[id] = mode
        } else {
            sessionScaleOverrides.removeValue(forKey: id)
        }
        if let container = entries[id]?.fullScreenContainer {
            container.screenView.scaleMode = scaleMode(for: id)
            container.needsLayout = true
        }
    }

    func scaleMode(for id: UUID) -> GuestDisplayScale {
        if let sessionOverride = sessionScaleOverrides[id] { return sessionOverride }
        if let cached = scaleModes[id] { return cached }
        if let raw = UserDefaults.standard.string(forKey: Self.scaleDefaultsKey(for: id)),
           let saved = GuestDisplayScale(rawValue: raw) {
            return saved
        }
        return followsWindow(id) ? .sharp : .fit
    }

    func setScaleMode(_ mode: GuestDisplayScale, for id: UUID) {
        sessionScaleOverrides.removeValue(forKey: id)
        scaleModes[id] = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.scaleDefaultsKey(for: id))
        if let container = entries[id]?.fullScreenContainer {
            container.screenView.scaleMode = mode
            container.needsLayout = true
        }
        if mode == .sharp && followsWindow(id) {
            windowResized(id)
        }
    }

    /// Match QEMU's frame interval to the display (8 ms on 120 Hz for ATI;
    /// capped at 60 Hz / 16 ms for Standard VGA, Quadra, and OS X).
    private func updateRefreshRate(_ id: UUID) {
        guard let entry = entries[id] else { return }
        let config = effectiveConfig(for: id)
        let isATI = config.map { QEMUManager.effectiveGraphicsCard(for: $0) == .atiRadeon } ?? false
        guard isATI else {
            entry.session.refreshInterval = 16
            return
        }
        let screen = entry.fullScreen?.screen ?? entry.window?.screen ?? NSScreen.main
        let fps = max(30, screen?.maximumFramesPerSecond ?? 60)
        entry.session.refreshInterval = UInt32(max(8, min(16, 1000 / fps)))
    }

    // MARK: Sizing

    private static func initialScreenSize(for config: VMConfig) -> CGSize {
        if config.machineFamily == .powerMac7500 { return CGSize(width: 640, height: 480) }
        if QEMUManager.effectiveGraphicsCard(for: config) == .atiRadeon {
            let size = ATIDisplay.size(fitting: config.width, height: config.height)
            return CGSize(width: size.width, height: size.height)
        }
        return CGSize(width: config.width, height: config.height)
    }

    /// Zoom: the largest whole-number scale of a fixed screen that fits, or
    /// for a resizable (Standard card) screen, the whole visible display.
    private func zoomFrame(for id: UUID) -> NSRect? {
        guard let entry = entries[id], let window = entry.window,
              let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return nil }
        let surface = entry.session.state.surfaceSize
        guard surface.width > 0 else { return nil }
        let mode = scaleMode(for: id)
        if followsWindow(id) && mode == .sharp {
            let rect = visible.insetBy(dx: 4, dy: 4)
            return NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
        }
        let maxContent = PlatinumWindow.contentSize(forFrame: visible.size, kind: .document)
        let factor: CGFloat
        switch mode {
        case .oneX:
            factor = 1
        case .twoX:
            factor = 2
        case .sharp, .fit:
            factor = max(1, floor(min(maxContent.width / surface.width,
                                      (maxContent.height - Self.toolbarHeight) / surface.height)))
        }
        let content = NSSize(width: min(maxContent.width, surface.width * factor),
                             height: min(maxContent.height, surface.height * factor + Self.toolbarHeight))
        let size = PlatinumWindow.frameSize(forContent: content, kind: .document)
        return NSRect(x: visible.midX - size.width / 2, y: visible.maxY - size.height, width: size.width, height: size.height)
    }

    /// Standard-card Power Macs, OS X guests, G5 Radeon 9800, and enhanced-video Quadras follow the window.
    static func followsWindow(for config: VMConfig) -> Bool {
        switch config.machineFamily {
        case .powerMacG4, .powerMacOSX:
            return true
        case .powerMacG5:
            let card = QEMUManager.effectiveGraphicsCard(for: config)
            if card == .atiRadeon7000 {
                let rom = G5GraphicsROM.resolveROMURL(for: config)?.path ?? config.g5GraphicsROMPath
                return rom?.isEmpty != false
            }
            return true
        case .quadra800:
            return config.useEnhancedFramebuffer
        case .powerMac7500, .pippin, .compact68k, .oldworldPpc, .windowsPC:
            return false
        }
    }

    func followsWindow(_ id: UUID) -> Bool {
        guard let config = effectiveConfig(for: id) else { return false }
        return Self.followsWindow(for: config)
    }

    private func autoResizesGuest(_ id: UUID) -> Bool {
        followsWindow(id) && scaleMode(for: id) == .sharp
    }

    private func wantedGuestSize(for id: UUID, viewSize: CGSize) -> CGSize? {
        guard let config = effectiveConfig(for: id) else { return nil }
        var width = Int(viewSize.width)
        if config.machineFamily == .powerMacG4 || config.machineFamily == .powerMacOSX || config.machineFamily == .powerMacG5 {
            width = width / 8 * 8
        }
        var height = Int(viewSize.height)
        if QEMUManager.effectiveGraphicsCard(for: config) == .atiRadeon {
            (width, height) = ATIDisplay.windowSize(width: width, height: height)
        }
        guard width >= VMConfig.minWidth, height >= VMConfig.minHeight else { return nil }
        return CGSize(width: width, height: height)
    }

    private func windowResized(_ id: UUID) {
        guard let entry = entries[id], let window = entry.window, autoResizesGuest(id),
              entry.fullScreen == nil, !window.state.isCollapsed else { return }
        entry.resizeWork?.cancel()
        let work = DispatchWorkItem { [weak self, weak window] in
            guard let self, let window, let entry = self.entries[id],
                  entry.fullScreen == nil, self.autoResizesGuest(id) else { return }
            let content = PlatinumWindow.contentSize(forFrame: window.frame.size, kind: .document)
            guard let size = self.wantedGuestSize(for: id, viewSize: CGSize(width: content.width, height: content.height - Self.toolbarHeight)),
                  size != entry.session.state.surfaceSize else { return }
            entry.lastRequestedSize = size
            entry.reassertedSizes.removeAll()
            entry.session.resize(width: Int(size.width), height: Int(size.height))
        }
        entry.resizeWork = work
        let live = window.inLiveResize || window.state.isGrowDragging
        DispatchQueue.main.asyncAfter(deadline: .now() + (live ? 0.35 : 0.1), execute: work)
    }

    /// The guest changed resolution. A screen that follows the window asks
    /// the guest to return to the window's size (Mac OS restores the size it
    /// last saved when the Finder starts), twice at most per size so a guest
    /// that cannot show it is never pestered; a fixed screen, or a size the
    /// guest insists on, gets a window that fits it pixel for pixel.
    func surfaceChanged(_ id: UUID, to size: CGSize) {
        guard let entry = entries[id], let window = entry.window, entry.fullScreen == nil,
              size.width > 0, !window.inLiveResize, !window.state.isGrowDragging,
              !window.state.isCollapsed else { return }
        let content = PlatinumWindow.contentSize(forFrame: window.frame.size, kind: .document)
        let rawContent = CGSize(width: content.width, height: content.height - Self.toolbarHeight)
        if let wanted = wantedGuestSize(for: id, viewSize: rawContent) {
            if size == wanted { return }
            if autoResizesGuest(id), entry.reassertedSizes[size, default: 0] < 2 {
                entry.reassertedSizes[size, default: 0] += 1
                entry.lastRequestedSize = wanted
                entry.session.resize(width: Int(wanted.width), height: Int(wanted.height))
                return
            }
        }
        guard size.width > rawContent.width || size.height > rawContent.height || autoResizesGuest(id) else { return }
        var frame = window.frame
        let newSize = PlatinumWindow.frameSize(forContent: NSSize(width: size.width, height: size.height + Self.toolbarHeight),
                                               kind: .document)
        if let visible = window.screen?.visibleFrame, newSize.width > visible.width || newSize.height > visible.height {
            return
        }
        frame.origin.y += frame.height - newSize.height
        frame.size = newSize
        window.setFrame(frame, display: true, animate: false)
    }

    // MARK: Full screen

    func toggleFullScreen(_ id: UUID) {
        guard let entry = entries[id] else { return }
        if let full = entry.fullScreen {
            if full.styleMask.contains(.fullScreen) {
                full.toggleFullScreen(nil)
            } else {
                if let observer = entry.fullScreenScreenObserver {
                    NotificationCenter.default.removeObserver(observer)
                    entry.fullScreenScreenObserver = nil
                }
                fullScreenIDs.remove(id)
                entry.fullScreen = nil
                entry.fullScreenHost = nil
                entry.fullScreenContainer = nil
                full.close()
                updateRefreshRate(id)
                entry.window?.makeKeyAndOrderFront(nil)
            }
            return
        }
        let targetScreen = entry.window?.screen ?? NSScreen.main
        let window = FullScreenWindow(contentRect: targetScreen?.frame ?? .zero, styleMask: [.titled, .closable],
                                      backing: .buffered, defer: false)
        if let targetScreen {
            window.setFrame(targetScreen.frame, display: false)
        }
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.backgroundColor = .black
        let config = effectiveConfig(for: id)
        let container = GuestScreenContainerView(session: entry.session)
        container.backgroundColor = .black
        let screen = container.screenView
        screen.useBlackBackground = true
        screen.scaleMode = scaleMode(for: id)
        screen.inputHelpers = config?.classicInputHelpers ?? true
        screen.legacyMouseTracking = config?.legacyMouseTracking ?? true
        screen.mouseDPI = config?.mouseDPI
        screen.pippinVMID = config?.machineFamily == .pippin ? config?.id : nil
        screen.pippinControls = config?.machineFamily == .pippin ? config?.effectivePippinControls : nil
        screen.isPaused = QEMUManager.shared.isPaused(id)
        screen.onToggleFullScreen = { [weak self] in self?.toggleFullScreen(id) }
        screen.onTakeScreenshot = {
            _ = QEMUManager.shared.takeScreenshot(for: id)
        }
        screen.onToggleMute = { [weak self] in
            QEMUManager.shared.toggleMute(id)
            let muted = QEMUManager.shared.isMuted(id)
            self?.showTransientStatus(muted ? "Sound muted" : "Sound unmuted", for: id, duration: 2.0)
        }
        screen.onDropFiles = { [weak self] urls in
            self?.handleDroppedFiles(urls, for: id)
        }

        let host = FullScreenHostView(container: container, session: entry.session)
        screen.onCaptureChanged = { [weak host] captured in
            host?.updateBanner(captured: captured)
        }
        screen.onFlagsChanged = { [weak window] flags in
            window?.updateOptionMenuReveal(flags: flags)
        }
        window.contentView = host
        window.onFullScreenResize = { [weak self] screenSize in
            guard let self, let entry = self.entries[id], self.autoResizesGuest(id) else { return }
            if let wanted = self.wantedGuestSize(for: id, viewSize: screenSize),
               wanted != entry.session.state.surfaceSize {
                entry.session.resize(width: Int(wanted.width), height: Int(wanted.height))
            }
        }
        window.onDidExitFullScreen = { [weak self] in
            guard let self, let entry = self.entries[id], entry.fullScreen === window else { return }
            if let observer = entry.fullScreenScreenObserver {
                NotificationCenter.default.removeObserver(observer)
                entry.fullScreenScreenObserver = nil
            }
            self.fullScreenIDs.remove(id)
            entry.fullScreen = nil
            entry.fullScreenHost = nil
            entry.fullScreenContainer = nil
            window.close()
            self.updateRefreshRate(id)
            entry.window?.makeKeyAndOrderFront(nil)
            self.windowResized(id)
        }
        entry.fullScreenScreenObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRefreshRate(id) }
            }
        entry.fullScreen = window
        entry.fullScreenHost = host
        entry.fullScreenContainer = container
        fullScreenIDs.insert(id)
        updateRefreshRate(id)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(screen)
        window.toggleFullScreen(nil)
    }

    // MARK: Drag and drop

    static let opticalImageExtensions: Set<String> = ["iso", "cdr", "toast", "dmg", "img"]
    static let usbDiskExtensions: Set<String> = ["img", "raw", "qcow2", "dmg"]

    func handleDroppedFiles(_ urls: [URL], for id: UUID) {
        guard !urls.isEmpty, let config = effectiveConfig(for: id) else { return }
        let manager = QEMUManager.shared
        let running = manager.isRunning(id)
        let paused = manager.isPaused(id)
        let parentWindow = entries[id]?.window

        if urls.count == 1,
           let url = urls.first,
           Self.opticalImageExtensions.contains(url.pathExtension.lowercased()),
           !url.hasDirectoryPath,
           config.machineFamily != .powerMac7500 {
            let ext = url.pathExtension.lowercased()
            let canShare = config.hasSharedFolder && config.sharedFolderPath.map {
                FileManager.default.fileExists(atPath: $0)
            } == true
            let canUSB = running && config.supportsUSBTransferDisk && Self.usbDiskExtensions.contains(ext)

            if canShare || canUSB {
                var buttons: [PlatinumAlertButton] = [
                    PlatinumAlertButton("Insert into Optical Drive", role: .default) { [weak self] in
                        self?.insertDroppedOptical(url, config: config, running: running, paused: paused)
                    }
                ]
                if canUSB {
                    buttons.append(PlatinumAlertButton("Attach as USB Transfer Disk") { [weak self] in
                        self?.attachDroppedUSBDisk(url, config: config, running: running, paused: paused)
                    })
                }
                if canShare {
                    buttons.append(PlatinumAlertButton("Copy to Shared Folder") { [weak self] in
                        self?.copyDroppedFiles([url], toSharedFolderOf: config)
                    })
                }
                buttons.append(PlatinumAlertButton("Cancel", role: .cancel))
                WindowManager.shared.alert(
                    .note,
                    "Use \u{201C}\(url.lastPathComponent)\u{201D} with \u{201C}\(config.name)\u{201D}?",
                    informative: "Choose whether to insert this image into the virtual optical drive or transfer it to the Mac.",
                    buttons: buttons,
                    parent: parentWindow,
                    width: 480
                )
            } else {
                insertDroppedOptical(url, config: config, running: running, paused: paused)
            }
            return
        }

        if config.hasSharedFolder,
           let sharedPath = config.sharedFolderPath,
           FileManager.default.fileExists(atPath: sharedPath) {
            copyDroppedFiles(urls, toSharedFolderOf: config)
        } else {
            let guidance: String
            if config.supportsUSBTransferDisk && !config.machineFamily.supportsSharedFolder {
                guidance = "Mac OS X on Power Mac G4 does not use Shared Folders. Open Media… to attach a live USB Transfer Disk, or drop a disc image (.iso, .cdr, .toast, .img) to insert it."
            } else {
                guidance = "Choose a Shared Folder in Get Info → Sharing & Storage (while shut down) so files dropped on this window copy straight to the Mac's desktop."
            }
            WindowManager.shared.alert(
                .note,
                "No Shared Folder Configured for \u{201C}\(config.name)\u{201D}",
                informative: guidance,
                buttons: [PlatinumAlertButton("OK", role: .default)],
                parent: parentWindow
            )
        }
    }

    private func insertDroppedOptical(_ url: URL, config: VMConfig, running: Bool, paused: Bool) {
        let vmID = config.id
        Task { [weak self] in
            let ok = await MediaController.shared.change(.disc, path: url.path, config: config, running: running, paused: paused)
            if ok {
                self?.showTransientStatus("Inserted \(url.lastPathComponent)", for: vmID)
            } else if let err = MediaController.shared.errors[vmID] {
                WindowManager.shared.presentError(AppError("Couldn't Insert Disc", err)) {}
            }
        }
    }

    private func attachDroppedUSBDisk(_ url: URL, config: VMConfig, running: Bool, paused: Bool) {
        let vmID = config.id
        Task { [weak self] in
            let ok = await MediaController.shared.attachUSBTransferDisk(path: url.path, config: config, running: running, paused: paused)
            if ok {
                self?.showTransientStatus("Attached USB disk \(url.lastPathComponent)", for: vmID)
            } else if let err = MediaController.shared.errors[vmID] {
                WindowManager.shared.presentError(AppError("Couldn't Attach USB Disk", err)) {}
            }
        }
    }

    private func copyDroppedFiles(_ urls: [URL], toSharedFolderOf config: VMConfig) {
        guard let sharedPath = config.sharedFolderPath else { return }
        let destDir = URL(fileURLWithPath: sharedPath, isDirectory: true)
        let vmID = config.id
        showTransientStatus("Copying \(urls.count) item\(urls.count == 1 ? "" : "s") to Shared Folder…", for: vmID, duration: 5.0)
        Task { [weak self] in
            let result: Result<Int, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let fm = FileManager.default
                    var copied = 0
                    for src in urls {
                        let target = VMStore.uniqueFileURL(in: destDir, suggestedName: src.lastPathComponent)
                        try fm.copyItem(at: src, to: target)
                        copied += 1
                    }
                    return .success(copied)
                } catch {
                    return .failure(error)
                }
            }.value
            switch result {
            case .success(let count):
                self?.showTransientStatus("Copied \(count) item\(count == 1 ? "" : "s") to “\(config.sharedVolumeName)”", for: vmID)
            case .failure(let error):
                WindowManager.shared.presentError(
                    AppError("Couldn't Copy Files to Shared Folder", error.localizedDescription)
                ) {}
            }
        }
    }
}

private final class FullScreenWindow: NSWindow, NSWindowDelegate {
    var onDidExitFullScreen: (() -> Void)?
    var onFullScreenResize: ((CGSize) -> Void)?
    private var didExit = false
    private var savedPresentationOptions: NSApplication.PresentationOptions?
    private var optionMenuRevealActive = false

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask,
                  backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        acceptsMouseMovedEvents = true
        delegate = self
    }

    func window(
        _ window: NSWindow,
        willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions
    ) -> NSApplication.PresentationOptions {
        [.fullScreen, .hideMenuBar, .hideDock]
    }

    func updateOptionMenuReveal(flags: NSEvent.ModifierFlags) {
        guard styleMask.contains(.fullScreen) else { return }
        let optionHeld = flags.contains(.option) && !flags.contains(.command) && !flags.contains(.control)
        if optionHeld && !optionMenuRevealActive {
            optionMenuRevealActive = true
            NSApp.presentationOptions = [.fullScreen, .autoHideMenuBar, .autoHideDock]
        } else if !optionHeld && optionMenuRevealActive {
            optionMenuRevealActive = false
            NSApp.presentationOptions = [.fullScreen, .hideMenuBar, .hideDock]
        }
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        savedPresentationOptions = NSApp.presentationOptions.subtracting([
            .fullScreen,
            .hideMenuBar,
            .hideDock,
            .autoHideMenuBar,
            .autoHideDock,
        ])
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        NSApp.presentationOptions = [.fullScreen, .hideMenuBar, .hideDock]
        if let screenSize = (screen ?? NSScreen.main)?.frame.size {
            onFullScreenResize?(screenSize)
        }
    }

    func windowDidResize(_ notification: Notification) {
        guard styleMask.contains(.fullScreen) else { return }
        onFullScreenResize?(frame.size)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        restorePresentationOptions()
        finishExit()
    }

    func windowWillClose(_ notification: Notification) {
        restorePresentationOptions()
        finishExit()
    }

    private func restorePresentationOptions() {
        optionMenuRevealActive = false
        let restored = (savedPresentationOptions ?? []).subtracting([
            .fullScreen,
            .hideMenuBar,
            .hideDock,
            .autoHideMenuBar,
            .autoHideDock,
        ])
        savedPresentationOptions = nil
        NSApp.presentationOptions = restored
    }

    private func finishExit() {
        guard !didExit else { return }
        didExit = true
        onDidExitFullScreen?()
    }
}

/// Hosts the full-screen guest screen alongside a non-interactive status pill
/// showing mouse capture state and the Control-Command-F exit hint.
@MainActor
private final class FullScreenHostView: NSView {
    private let container: GuestScreenContainerView
    private let session: GuestDisplaySession
    private let banner = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?
    private var subscriptions: Set<AnyCancellable> = []

    init(container: GuestScreenContainerView, session: GuestDisplaySession) {
        self.container = container
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        container.translatesAutoresizingMaskIntoConstraints = false
        addSubview(container)

        banner.font = PlatinumFont.small.nsFont()
        banner.textColor = .white
        banner.backgroundColor = NSColor.black.withAlphaComponent(0.75)
        banner.drawsBackground = true
        banner.alignment = .center
        banner.isBezeled = false
        banner.isEditable = false
        banner.isSelectable = false
        banner.wantsLayer = true
        banner.layer?.cornerRadius = 4
        banner.layer?.borderWidth = 1
        banner.layer?.borderColor = NSColor.white.withAlphaComponent(0.3).cgColor
        banner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(banner)

        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: leadingAnchor),
            container.trailingAnchor.constraint(equalTo: trailingAnchor),
            container.topAnchor.constraint(equalTo: topAnchor),
            container.bottomAnchor.constraint(equalTo: bottomAnchor),
            banner.centerXAnchor.constraint(equalTo: centerXAnchor),
            banner.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            banner.widthAnchor.constraint(greaterThanOrEqualToConstant: 240),
        ])

        QEMUManager.shared.$pausedIDs.sink { [weak self] pausedIDs in
            guard let self else { return }
            self.container.screenView.isPaused = pausedIDs.contains(self.session.vmID)
        }.store(in: &subscriptions)
        session.state.$pointerRelative.sink { [weak self] _ in
            guard let self else { return }
            self.updateBanner(captured: self.container.screenView.isMouseCaptured)
        }.store(in: &subscriptions)
        updateBanner(captured: false, showExitHint: true)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        hideWork?.cancel()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === banner ? container.screenView : hit
    }

    func showTemporaryNotice(_ message: String, duration: TimeInterval = 3.0) {
        hideWork?.cancel()
        banner.stringValue = "  \(message)  "
        banner.isHidden = false
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.updateBanner(captured: self.container.screenView.isMouseCaptured)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func updateBanner(captured: Bool, showExitHint: Bool = false) {
        hideWork?.cancel()
        if captured {
            banner.stringValue = "  The mouse is captured. Press Control-Option to release it. (Control-Command-F exits full screen)  "
            banner.isHidden = false
            return
        }
        if session.state.pointerRelative {
            banner.stringValue = "  Click the screen to capture the mouse. Press Control-Command-F to exit full screen.  "
            banner.isHidden = false
        } else if showExitHint {
            banner.stringValue = "  Control-Command-F exits full screen · Hold Option to reveal the macOS menu bar  "
            banner.isHidden = false
            let work = DispatchWorkItem { [weak self] in
                self?.banner.isHidden = true
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: work)
        } else {
            banner.isHidden = true
        }
    }
}

/// The window's content: the screen, the startup curtain, and the toolbar.
struct GuestWindowContent: View {
    let vmID: UUID
    let session: GuestDisplaySession
    let started: Date
    @ObservedObject private var state: GuestDisplayState
    @ObservedObject private var manager = QEMUManager.shared
    @ObservedObject private var store = VMStore.shared
    @ObservedObject private var windows = GuestWindows.shared
    @State private var captured = false
    @State private var curtainStart: Date

    init(vmID: UUID, session: GuestDisplaySession, started: Date) {
        self.vmID = vmID
        self.session = session
        self.started = started
        _state = ObservedObject(wrappedValue: MainActor.assumeIsolated { session.state })
        _curtainStart = State(initialValue: started)
    }

    private var config: VMConfig? {
        manager.activeConfig(for: vmID) ?? store.vms.first { $0.id == vmID }
    }
    private var paused: Bool { manager.isPaused(vmID) }
    private var scaleBinding: Binding<GuestDisplayScale> {
        Binding(
            get: { windows.scaleMode(for: vmID) },
            set: { windows.setScaleMode($0, for: vmID) }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                GuestScreen(session: session,
                            inputHelpers: config?.classicInputHelpers ?? true,
                            legacyMouseTracking: config?.legacyMouseTracking ?? true,
                            mouseDPI: config?.mouseDPI,
                            pippinVMID: config?.machineFamily == .pippin ? vmID : nil,
                            pippinControls: config?.machineFamily == .pippin ? config?.effectivePippinControls : nil,
                            scaleMode: windows.scaleMode(for: vmID),
                            isPaused: paused,
                            isSuspended: windows.isFullScreen(vmID),
                            onToggleFullScreen: { GuestWindows.shared.toggleFullScreen(vmID) },
                            onTakeScreenshot: { _ = QEMUManager.shared.takeScreenshot(for: vmID) },
                            onToggleMute: {
                                QEMUManager.shared.toggleMute(vmID)
                                let muted = QEMUManager.shared.isMuted(vmID)
                                GuestWindows.shared.showTransientStatus(muted ? "Sound muted" : "Sound unmuted", for: vmID, duration: 2.0)
                            },
                            onDropFiles: { urls in GuestWindows.shared.handleDroppedFiles(urls, for: vmID) },
                            onCaptureChanged: { captured = $0 })
                if !state.revealed {
                    StartupCurtain(started: curtainStart, screenSize: state.surfaceSize)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
                if paused {
                    Text("Paused")
                        .platinumText(.emphasis)
                        .padding(.horizontal, 12)
                        .frame(height: 22)
                        .background(Platinum.face.color)
                        .overlay(Rectangle().stroke(Color.black, lineWidth: 1))
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.35), value: state.revealed)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            toolbar
        }
        .onChange(of: state.bootCount) { _, _ in curtainStart = Date() }
        .onChange(of: state.surfaceSize) { _, size in GuestWindows.shared.surfaceChanged(vmID, to: size) }
    }

    private var toolbar: some View {
        PlatinumPlacardBar {
            ViewThatFits(in: .horizontal) {
                toolbarButtons(compact: false)
                toolbarButtons(compact: true)
            }
        }
    }

    private func toolbarButtons(compact: Bool) -> some View {
        let muted = manager.isMuted(vmID)
        return HStack(spacing: 6) {
            PlatinumBevelButton(compact ? nil : "Shut Down…", icon: "power") {
                if NSEvent.modifierFlags.contains(.option) {
                    manager.forceStop(vmID)
                } else {
                    manager.requestStop(vmID)
                }
            }
                .help("Shut Down… (Hold Option to Force Shut Down)")
                .accessibilityLabel("Shut Down…")
            PlatinumBevelButton("Restart") {
                if NSEvent.modifierFlags.contains(.option) {
                    manager.forceReboot(vmID)
                } else {
                    manager.reboot(vmID)
                }
            }
                .help("Restart (Hold Option to Force Restart)")
            PlatinumBevelButton(paused ? "Resume" : "Pause") {
                if paused { manager.resume(vmID) } else { manager.pause(vmID) }
            }
            if config?.machineFamily == .pippin {
                PlatinumBevelButton(compact ? nil : "Controls…", icon: "preferences") {
                    WindowManager.shared.presentSettings(for: vmID, initialPane: .controls)
                }
                .help("Controls…")
                .accessibilityLabel("Controls…")
            }
            if config?.machineFamily != .powerMac7500 {
                PlatinumBevelButton(compact ? nil : "Media…", icon: "cd") { MediaController.shared.present(for: vmID) }
                    .help("Media…")
                    .accessibilityLabel("Media…")
                PlatinumBevelButton(compact ? nil : "Paste Text…", icon: "clipboard") { PasteTextController.shared.present(for: vmID) }
                    .disabled(paused || !state.revealed)
                    .help("Paste Text…")
                    .accessibilityLabel("Paste Text…")
                if config?.sound == true {
                    PlatinumBevelButton(compact ? nil : (muted ? "Unmute" : "Mute"), icon: muted ? "speaker_mute" : "sound") {
                        manager.toggleMute(vmID)
                        let nowMuted = manager.isMuted(vmID)
                        windows.showTransientStatus(nowMuted ? "Sound muted" : "Sound unmuted", for: vmID, duration: 2.0)
                    }
                    .help("Mute / Unmute Sound (⌥⌘M)")
                    .accessibilityLabel(muted ? "Unmute" : "Mute")
                }
            }
            Spacer(minLength: 6)
            if !compact {
                Text(status)
                    .platinumText(.detail)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            PlatinumPopUp(selection: scaleBinding,
                          options: GuestDisplayScale.allCases.map { ($0, $0.label) },
                          width: compact ? 88 : 102)
                .help("Screen Scale")
            PlatinumBevelButton(compact ? nil : "Full Screen", icon: "display") { GuestWindows.shared.toggleFullScreen(vmID) }
                .padding(.trailing, 14)
                .help("Full Screen")
                .accessibilityLabel("Full Screen")
        }
    }

    private var status: String {
        if let transient = windows.transientStatuses[vmID] { return transient }
        if captured { return "The mouse is captured. Press Control-Option to release it." }
        if state.revealed && state.pointerRelative { return "Click the screen to capture the mouse for this game." }
        if !state.revealed { return "Starting up…" }
        var parts: [String] = []
        if manager.isMuted(vmID) {
            parts.append("Muted")
        }
        if let config, QEMUManager.effectiveGraphicsCard(for: config) == .atiRadeon {
            if let renderer = manager.atiRenderers[vmID], !renderer.isEmpty {
                parts.append("ATI Radeon, 3D on \(renderer)")
            } else {
                parts.append("ATI Radeon")
            }
        }
        if state.surfaceSize.width > 0 {
            parts.append("\(Int(state.surfaceSize.width)) × \(Int(state.surfaceSize.height))")
        }
        return parts.joined(separator: " · ")
    }
}

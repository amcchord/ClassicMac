import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PlatinumKit

/// The Media window: the discs, Tools volume and floppy a Mac starts with or
/// has inserted, the startup choice, and recently used images.
struct MediaDrawerView: View {
    @Binding var config: VMConfig
    let isRunning: Bool
    var isPaused = false
    @ObservedObject private var controller = MediaController.shared
    @ObservedObject private var recents = MediaRecents.shared
    @State private var recentSelection: String?
    @State private var opticalDrives: [HostOpticalDrive] = []
    @State private var selectedOpticalPath = ""
    @State private var isScanningOpticalDrives = false

    private enum StartupMedia: Hashable { case hardDisk, cd, floppy }

    private var busy: Bool { controller.busyIDs.contains(config.id) }
    private var snapshot: MediaSnapshot? { controller.snapshots[config.id] }
    private var liveEngine: Bool { isRunning && MediaController.supportsLiveControl(for: config.machineFamily) }

    private func isLive(_ device: MediaDevice) -> Bool {
        guard liveEngine else { return false }
        if config.machineFamily == .powerMacG4 && device == .tools {
            return false
        }
        if let drive = snapshot?[device] {
            return drive.removable
        }
        switch device {
        case .disc:
            return !(config.machineFamily == .powerMacG4 && config.useVirtioDisk)
        case .tools, .floppy:
            return config.machineFamily == .quadra800
        }
    }

    private var startupSelection: Binding<StartupMedia> {
        Binding(
            get: {
                if config.bootFromCD { return .cd }
                if config.machineFamily == .quadra800 && config.bootFromFloppy { return .floppy }
                return .hardDisk
            },
            set: { next in
                switch next {
                case .hardDisk:
                    config.bootFromCD = false
                    config.bootFromFloppy = false
                case .cd:
                    config.bootFromCD = true
                    config.bootFromFloppy = false
                case .floppy:
                    config.bootFromCD = false
                    config.bootFromFloppy = true
                }
            }
        )
    }

    var body: some View {
        PlatinumScrollView(line: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    PlatinumIcon("cd", size: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Media for \u{201C}\(config.name)\u{201D}").platinumText(.emphasis)
                        Text(guidance).platinumText(.small).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                status
                PlatinumGroupBox("CD") {
                    VStack(alignment: .leading, spacing: 8) {
                        drive(.disc, icon: "cd")
                        physicalOpticalDriveRow
                    }
                }
                if !config.machineFamily.isOSXFamily && config.machineFamily != .pippin {
                    PlatinumGroupBox("ClassicMac Tools") {
                        VStack(alignment: .leading, spacing: 6) {
                            drive(.tools, icon: "cd")
                            Text(config.machineFamily == .powerMacG4
                                 ? "Classic Mac utilities. Tools mounts at startup; while the Mac starts from an installer CD it waits for the first hard-disk startup."
                                 : "Classic Mac utilities, including StuffIt Expander and Disk Copy.")
                                .platinumText(.detail).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if config.machineFamily.supportsFloppyDisk {
                    PlatinumGroupBox("Floppy Disk") {
                        VStack(alignment: .leading, spacing: 6) {
                            drive(.floppy, icon: "disk")
                            Text("Floppy images are writable. Eject waits for the Mac to finish writing.")
                                .platinumText(.detail)
                        }
                    }
                }
                if config.supportsUSBTransferDisk {
                    usbTransferDiskSection
                }
                if config.machineFamily.supportsExtraDisks && !config.effectiveExtraDiskPaths.isEmpty {
                    PlatinumGroupBox("Additional Hard Drives") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(config.effectiveExtraDiskPaths.enumerated()), id: \.offset) { idx, path in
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
                                        Text("Drive \(idx + 2) · \(fmt)" + (exists ? "" : " · Missing"))
                                            .platinumText(.detail)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                            Text("Additional hard drives are managed in Get Info \u{2192} Sharing & Storage while shut down.")
                                .platinumText(.detail)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if config.machineFamily.supportsHardDisk {
                    HStack(alignment: .top, spacing: 10) {
                        Text("Start up from:").platinumText(.emphasis)
                        if config.machineFamily == .quadra800 {
                            PlatinumRadioGroup(selection: startupSelection, options: [
                                (.hardDisk, "Hard disk", true),
                                (.cd, "CD", config.cdImagePath?.isEmpty == false),
                                (.floppy, "Floppy", config.floppyImagePath?.isEmpty == false),
                            ])
                            .disabled(busy)
                        } else {
                            PlatinumRadioGroup(selection: $config.bootFromCD, options: [
                                (false, "Hard disk", true),
                                (true, "CD", config.cdImagePath?.isEmpty == false),
                            ])
                            .disabled(busy)
                        }
                        Spacer(minLength: 0)
                    }
                }
                if !visibleRecents.isEmpty {
                    recentsSection
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Platinum.face.color)
        .onAppear { refreshOpticalDrives() }
        .task(id: "\(config.id):\(isRunning)") {
            guard MediaController.supportsLiveControl(for: config.machineFamily) else { return }
            while !Task.isCancelled {
                await controller.refresh(config.id, running: isRunning)
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        if busy {
            HStack(spacing: 8) {
                Text(controller.messages[config.id] ?? "Updating media…").platinumText(.small)
                PlatinumProgressBar(value: nil).frame(width: 140)
            }
        } else if let pending = controller.pendingForceChanges[config.id],
                  let error = controller.errors[config.id] {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    PlatinumIcon("caution", size: 16)
                    Text(error).platinumText(.small).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Platinum.buttonGap) {
                    PlatinumButton(pending.path == nil ? "Force Eject" : "Force Replace") {
                        change(pending.device, path: pending.path, force: true)
                    }
                    PlatinumButton("Cancel") {
                        controller.clearPendingForce(for: config.id)
                    }
                }
                .padding(.leading, 22)
            }
        } else if let error = controller.errors[config.id] {
            HStack(spacing: 6) {
                PlatinumIcon("caution", size: 16)
                Text(error).platinumText(.small).fixedSize(horizontal: false, vertical: true)
            }
        } else if let message = controller.messages[config.id] {
            Text(message).platinumText(.detail)
        }
    }

    private var visibleRecents: [RecentMedia] {
        recents.items.filter {
            if config.machineFamily.isOSXFamily || config.machineFamily == .pippin { return $0.device == .disc }
            return $0.device != .floppy || config.machineFamily.supportsFloppyDisk
        }
    }

    private var recentsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent images:").platinumText(.emphasis)
            PlatinumList(visibleRecents, selection: $recentSelection, rowHeight: 18,
                         onDoubleClick: { item in insertRecent(item) }) { item, _ in
                HStack(spacing: 6) {
                    PlatinumIcon(item.device == .floppy ? "disk" : "cd", size: 16, dimmed: !item.available)
                    Text(item.name).platinumText(item.available ? .emphasis : .disabled)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(item.available ? item.device.label : "Missing").platinumText(.detail)
                }
                .padding(.horizontal, 4)
                .help(item.path)
            }
            .frame(height: 94)
            HStack(spacing: Platinum.buttonGap) {
                let item = visibleRecents.first { $0.id == recentSelection }
                PlatinumButton(item?.available == false ? "Locate…" : "Insert") {
                    if let item { insertRecent(item) }
                }
                .disabled(item == nil || busy)
                PlatinumButton("Remove from List") {
                    if let item { recents.forget(item) }
                }
                .disabled(item == nil)
                Spacer()
                PlatinumButton("Clear List") { recents.clear() }
            }
        }
    }

    private func insertRecent(_ item: RecentMedia) {
        if item.available {
            change(item.device, path: item.path)
        } else {
            choose(item.device, replacingRecent: item)
        }
    }

    private var guidance: String {
        if !isRunning { return "Choose what is inserted when this Mac starts up." }
        if !MediaController.supportsLiveControl(for: config.machineFamily) {
            return "Changes are saved for the next startup. Shut down and start the Mac to use them."
        }
        if isPaused { return "Resume the Mac before changing live media so it can finish disk activity." }
        if snapshot == nil { return "Waiting for the Mac's drives. You can change media once startup finishes." }
        if config.machineFamily == .quadra800 {
            return "Changes go straight to the Mac's drives. Eject a floppy before inserting another."
        }
        if config.machineFamily == .powerMacG4 {
            return "CD changes go straight to the running drive (eject mounted discs from the Mac desktop first for a clean unmount). ClassicMac Tools applies on next startup."
        }
        return "Disc changes go straight to the running drive. Eject mounted discs from the Mac desktop first for a clean unmount."
    }

    @ViewBuilder
    private func drive(_ device: MediaDevice, icon: String) -> some View {
        let savedPath = device.path(in: config)
        let runningDrive = snapshot?[device]
        let runningPath = runningDrive?.inserted == true ? runningDrive?.path : nil
        let checking = liveEngine && snapshot == nil
        let deviceLive = isLive(device)
        let showLiveState = liveEngine && snapshot != nil && (deviceLive || runningDrive != nil)
        let displayedPath = showLiveState ? runningPath : savedPath
        let isPhysicalDrive = displayedPath.map { HostOpticalDrive.isHostOpticalPath($0) } ?? false
        let available = displayedPath.map { path in
            if HostOpticalDrive.isHostOpticalPath(path) {
                return opticalDrives.contains(where: { $0.devicePath == path }) || FileManager.default.fileExists(atPath: path)
            }
            return FileManager.default.isReadableFile(atPath: path)
        } ?? true
        let liveBlocked = deviceLive && (isPaused || snapshot == nil)
        let canEject = deviceLive ? (runningDrive?.inserted == true) : (savedPath != nil)
        let isInsertedNow = deviceLive ? (runningPath != nil) : (savedPath != nil)
        HStack(alignment: .center, spacing: 10) {
            PlatinumIcon(icon, size: 16, dimmed: displayedPath == nil)
            VStack(alignment: .leading, spacing: 1) {
                Text(checking ? "Checking…"
                     : displayedPath.map { displayName(for: $0) } ?? "Nothing inserted")
                    .platinumText(displayedPath == nil ? .disabled : .emphasis)
                    .lineLimit(1).truncationMode(.middle)
                    .help(displayedPath ?? "")
                if deviceLive, let runningDrive, runningDrive.inserted {
                    if runningDrive.trayOpen {
                        Text("Ejected in Mac OS (tray open) \u{2014} ready to eject or replace.")
                            .platinumText(.detail).lineLimit(1).truncationMode(.middle)
                    } else if runningDrive.locked {
                        Text("Mounted in Mac OS")
                            .platinumText(.detail).lineLimit(1).truncationMode(.middle)
                    }
                }
                if isRunning && ((!deviceLive && (config.machineFamily != .powerMacG4 || device != .tools || snapshot != nil)) || (deviceLive && snapshot != nil && runningPath != savedPath)) {
                    Text("Next startup: \(savedPath.map { displayName(for: $0) } ?? "nothing")")
                        .platinumText(.detail).lineLimit(1).truncationMode(.middle)
                }
                if !available {
                    Text(isPhysicalDrive ? "This physical drive is not connected. Refresh or choose another disc." : "This image is missing. Choose it again.")
                        .platinumText(.detail)
                }
            }
            Spacer(minLength: 6)
            if device == .tools {
                PlatinumButton(savedPath == nil ? "Insert" : "Reinsert") { change(.tools, path: AppPaths.toolsCD?.path) }
                    .disabled(AppPaths.toolsCD == nil || busy || liveBlocked)
            } else {
                PlatinumButton(!isInsertedNow ? "Choose…" : "Replace…") { choose(device) }
                    .disabled(busy || liveBlocked || (deviceLive && device == .floppy && runningDrive?.inserted == true))
            }
            PlatinumButton("Eject") { change(device, path: nil) }
                .disabled(!canEject || busy || liveBlocked)
        }
    }

    private var discLiveBlocked: Bool {
        isLive(.disc) && (isPaused || snapshot == nil)
    }

    @ViewBuilder
    private var usbTransferDiskSection: some View {
        let attachedPath = controller.usbTransferPaths[config.id]
        let usbBlocked = !isRunning || isPaused || busy
        PlatinumGroupBox("USB Transfer Disk") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 10) {
                    PlatinumIcon("usb", size: 16, dimmed: attachedPath == nil)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(attachedPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Not attached")
                            .platinumText(attachedPath == nil ? .disabled : .emphasis)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(attachedPath ?? "")
                        Text(isRunning
                             ? (attachedPath == nil ? "Ready to hot-plug a writable USB disk." : "Attached live over USB.")
                             : "Start up this Mac to hot-plug a writable USB transfer disk.")
                            .platinumText(.detail)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if attachedPath == nil {
                        PlatinumButton("Attach…", minWidth: 72, action: chooseUSBTransferDisk)
                            .disabled(usbBlocked)
                        PlatinumButton("New 256 MB…", minWidth: 96, action: createBlankUSBTransferDisk)
                            .disabled(usbBlocked)
                    } else {
                        PlatinumButton("Eject", minWidth: 64) {
                            let vmID = config.id
                            Task {
                                _ = await controller.detachUSBTransferDisk(for: vmID, running: isRunning, paused: isPaused)
                            }
                        }
                        .disabled(usbBlocked)
                    }
                }
                Text("Hot-plugs a writable .img/.raw/.qcow2 disk while running without restarting. Eject the disk inside Mac OS before clicking Eject.")
                    .platinumText(.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func chooseUSBTransferDisk() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["img", "raw", "qcow2", "dmg"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "Choose a writable disk image to hot-plug over USB (.img, .raw, or .qcow2)."
        panel.prompt = "Attach"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let current = config
        Task {
            _ = await controller.attachUSBTransferDisk(path: url.path, config: current, running: isRunning, paused: isPaused)
        }
    }

    private func createBlankUSBTransferDisk() {
        let panel = NSSavePanel()
        panel.title = "Create Blank USB Transfer Disk"
        panel.message = "Creates a sparse 256 MB raw disk image and attaches it live via USB. Initialize it in Mac OS once attached."
        panel.nameFieldStringValue = "Transfer Disk.img"
        panel.allowedContentTypes = [UTType(filenameExtension: "img") ?? .data]
        panel.directoryURL = AppPaths.mediaDir
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let current = config
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                QEMUManager.createRawImage(at: url, sizeArgument: "256M")
            }.value
            switch result {
            case .success:
                _ = await controller.attachUSBTransferDisk(path: url.path, config: current, running: isRunning, paused: isPaused)
            case .failure(let msg):
                WindowManager.shared.presentError(AppError("Couldn't Create Transfer Disk", msg)) {}
            }
        }
    }

    @ViewBuilder
    private var physicalOpticalDriveRow: some View {
        HStack(spacing: 8) {
            if opticalDrives.isEmpty {
                Text(isScanningOpticalDrives ? "Scanning for physical CD/DVD drives…" : "No physical CD/DVD drive detected.")
                    .platinumText(.detail)
                Spacer(minLength: 6)
                PlatinumButton("Refresh Drives", minWidth: 96) {
                    refreshOpticalDrives()
                }
                .disabled(busy || isScanningOpticalDrives)
            } else {
                PlatinumPopUp(
                    selection: $selectedOpticalPath,
                    options: opticalDrives.map { ($0.devicePath, $0.label) },
                    width: 248
                )
                .disabled(busy || discLiveBlocked)
                PlatinumButton("Use Physical Drive") {
                    if !selectedOpticalPath.isEmpty {
                        change(.disc, path: selectedOpticalPath)
                    }
                }
                .disabled(selectedOpticalPath.isEmpty || busy || discLiveBlocked)
                Spacer(minLength: 0)
                PlatinumButton("Refresh", minWidth: 64) {
                    refreshOpticalDrives()
                }
                .disabled(busy || isScanningOpticalDrives)
            }
        }
    }

    private func displayName(for path: String) -> String {
        if HostOpticalDrive.isHostOpticalPath(path) {
            if let match = opticalDrives.first(where: { $0.devicePath == path }) {
                return match.label
            }
            return "Physical Drive (\(URL(fileURLWithPath: path).lastPathComponent))"
        }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    private func refreshOpticalDrives() {
        guard !isScanningOpticalDrives else { return }
        isScanningOpticalDrives = true
        Task {
            let detected = await Task.detached(priority: .userInitiated) {
                HostOpticalDrive.detect()
            }.value
            opticalDrives = detected
            if let current = config.cdImagePath,
               detected.contains(where: { $0.devicePath == current }) {
                selectedOpticalPath = current
            } else if !detected.contains(where: { $0.devicePath == selectedOpticalPath }) {
                selectedOpticalPath = detected.first?.devicePath ?? ""
            }
            isScanningOpticalDrives = false
        }
    }

    private func choose(_ device: MediaDevice, replacingRecent: RecentMedia? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = isRunning && !isLive(device) ? "Use Next Startup" : "Insert"
        let extensions = device == .floppy
            ? ["img", "dsk", "ima", "raw"]
            : (config.machineFamily == .pippin ? ["iso", "bin", "cue", "toast", "cdr", "img", "raw"] : ["iso", "toast", "cdr", "img", "raw"])
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        panel.message = device == .floppy
            ? "Choose a writable raw floppy image (.img, .dsk, .ima or .raw)."
            : (config.machineFamily == .pippin
               ? "Choose a Pippin disc image (.iso, .bin, .cue, .toast, .cdr or .img)."
               : "Choose an uncompressed CD image (.iso, .toast, .cdr or .img).")
        if let replacingRecent { panel.nameFieldStringValue = replacingRecent.name }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        change(device, path: url.path, replacingRecent: replacingRecent)
    }

    private func change(_ device: MediaDevice, path: String?, replacingRecent: RecentMedia? = nil, force: Bool = false) {
        let vmID = config.id
        let fallback = config
        Task {
            if await controller.change(device, path: path, config: fallback, running: isRunning, paused: isPaused, force: force) {
                let effectivePath = controller.resolvedPaths[vmID] ?? path
                let latest = VMStore.shared.vms.first(where: { $0.id == vmID }) ?? fallback
                var updated = device.setting(path: effectivePath, in: latest)
                if updated.machineFamily == .pippin && device == .disc {
                    updated.bootFromCD = effectivePath?.isEmpty == false
                }
                config = updated
                if let replacingRecent { recents.forget(replacingRecent) }
            }
        }
    }
}

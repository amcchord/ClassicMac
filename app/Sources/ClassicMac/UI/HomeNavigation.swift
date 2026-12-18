import AppKit
import SwiftUI
import PlatinumKit

/// Which half of the main window is showing.
enum HomeSection: CaseIterable {
    case macs, software

    var title: String {
        switch self {
        case .macs: return "Macs"
        case .software: return "Software"
        }
    }
}

@MainActor
final class HomeNavigation: ObservableObject {
    static let shared = HomeNavigation()
    @Published var section: HomeSection = .macs
    /// The Mac in "Runs on".
    @Published var targetID: UUID?
    @Published var query = ""
}

/// The Macs software can be checked against.
struct RunsOnPopUp: View {
    let width: CGFloat
    @ObservedObject private var navigation = HomeNavigation.shared
    @ObservedObject private var store = VMStore.shared

    var body: some View {
        PlatinumPopUp(selection: $navigation.targetID, options: options, width: width)
    }

    private var options: [(UUID?, String)] {
        var options: [(UUID?, String)] = [(nil, "Any Mac")]
        for vm in store.vms where GardenTarget(vm: vm, osVersion: store.templateOSVersion(for: vm)) != nil {
            options.append((vm.id, vm.name))
        }
        return options
    }
}

/// Puts a downloaded disc image into a running Mac.
@MainActor
enum GardenDisc {
    /// The Mac selected on the Macs tab if it is running, or else the first one
    /// that is.
    static func mac(_ store: VMStore, _ manager: QEMUManager) -> VMConfig? {
        let running = store.vms.filter {
            manager.isRunning($0.id) && !manager.isPaused($0.id) &&
                MediaController.supportsLiveControl(for: $0.machineFamily)
        }
        return running.first { $0.id == store.selectedID } ?? running.first
    }

    static func insert(_ file: URL, in vm: VMConfig) {
        Task {
            let inserted = await MediaController.shared.change(.disc, path: file.path, config: vm, running: true, paused: false)
            if !inserted, let message = MediaController.shared.errors[vm.id] {
                GardenModel.shared.lastError = AppError("The Disc Could Not Be Inserted", message)
            }
        }
    }
}

/// The two tabs across the top of the main window.
struct HomeTabs: View {
    @Binding var section: HomeSection

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(HomeSection.allCases, id: \.self) { item in
                HomeTab(title: item.title, selected: item == section) { section = item }
            }
            Spacer(minLength: 0)
        }
        .background(alignment: .bottom) {
            PixelCanvas { p, r in p.hline(0, 0, r.w, Platinum.gray73) }.frame(height: 1)
        }
    }
}

private struct HomeTab: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .platinumText(.emphasis)
                .fixedSize()
                .frame(minWidth: 64)
                .padding(.horizontal, 12)
                .frame(height: 22)
                .background {
                    PixelCanvas { p, r in
                        p.fill(1, 1, r.w - 2, r.h - 1, selected ? Platinum.face : Platinum.grayCE)
                        p.hline(2, 0, r.w - 4, Platinum.gray73)
                        p.vline(0, 2, r.h - 2, Platinum.gray73)
                        p.vline(r.w - 1, 2, r.h - 2, Platinum.gray73)
                        p.pixel(1, 1, Platinum.gray73)
                        p.pixel(r.w - 2, 1, Platinum.gray73)
                        if selected {
                            p.hline(2, 1, r.w - 4, Platinum.white)
                            p.vline(1, 2, r.h - 2, Platinum.white)
                        } else {
                            p.hline(0, r.h - 1, r.w, Platinum.gray73)
                        }
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Which Macs see the Garden Downloads folder as a disk.
struct LinkedMacsBox: View {
    @ObservedObject private var model = GardenModel.shared
    @ObservedObject private var store = VMStore.shared
    @ObservedObject private var manager = QEMUManager.shared

    var body: some View {
        PlatinumGroupBox("Show Garden Downloads On") {
            VStack(alignment: .leading, spacing: 8) {
                PlatinumScrollView(line: 24) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(store.vms) { vm in linkRow(vm) }
                    }
                }
                .frame(height: min(CGFloat(max(store.vms.count, 1)) * 24, 96))
                Text("It appears as a disk on the Mac's desktop. Open downloads there with StuffIt Expander.")
                    .platinumText(.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func linkRow(_ vm: VMConfig) -> some View {
        let state = GardenLink.state(for: vm, pending: model.pendingLinks.contains(vm.id))
        return HStack(spacing: 8) {
            PlatinumIcon(vm.machineFamily.iconName, size: 16)
            Text(vm.name).platinumText(.small).lineLimit(1)
            Spacer(minLength: 6)
            switch state {
            case .unavailable:
                Text("Not available").platinumText(.detail)
            case .notLinked:
                PlatinumButton("Link") { model.link(vm.id) }
            case .usesOtherFolder(let name):
                Text("Shares \u{201C}\(name)\u{201D}").platinumText(.detail).lineLimit(1)
            case .nextStartup:
                Text("After its next startup").platinumText(.detail)
                PlatinumButton("Unlink") { model.unlink(vm.id) }
            case .linked:
                PlatinumButton("Unlink") { model.unlink(vm.id) }
                    .disabled(manager.isRunning(vm.id))
            }
        }
        .frame(height: 20)
        .padding(.trailing, 4)
    }
}

/// The linked Macs and the folder itself.
struct LinkedMacsDialog: View {
    static let size = NSSize(width: 420, height: 236)
    let handle: DialogHandle

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LinkedMacsBox()
            Spacer(minLength: 0)
            HStack {
                PlatinumButton("Show Folder", action: showFolder)
                Spacer()
                PlatinumButton("Done", role: .default) { handle.close() }
            }
        }
        .padding(Platinum.dialogMargin)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Platinum.face.color)
    }

    private func showFolder() {
        do {
            try GardenFolder.create()
            NSWorkspace.shared.open(GardenFolder.url)
        } catch {
            GardenModel.shared.lastError = AppError("The Garden Downloads Folder Could Not Be Opened", error.localizedDescription)
        }
    }
}

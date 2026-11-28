import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PlatinumKit

/// Guided 5-step Apple / Bandai Pippin setup wizard:
/// Notice -> Boot ROM -> Game & Console -> Controls -> Download/Create & Start.
@MainActor
struct PippinSetupWizardView: View {
    static let size = NSSize(width: 660, height: 560)

    enum Step: Int, CaseIterable {
        case welcome = 1
        case rom = 2
        case game = 3
        case controls = 4
        case finish = 5

        var title: String {
            switch self {
            case .welcome:  return "Set Up Apple / Bandai Pippin"
            case .rom:      return "Pippin Boot ROM (4 MB)"
            case .game:     return "Choose a Pippin Game & Settings"
            case .controls: return "Keyboard & Controller Mapping"
            case .finish:   return "Preparing Your Pippin Console"
            }
        }
    }

    enum DiscSource: String, CaseIterable, Identifiable {
        case archiveOrg
        case localFile
        case none

        var id: String { rawValue }
    }

    let handle: DialogHandle
    @ObservedObject private var store = VMStore.shared

    @State private var step: Step
    @State private var copyrightAcknowledged: Bool
    @State private var romURL: URL?
    @State private var romLabel: String?
    @State private var romDownloadPhase: PippinROMDownloader.DownloadPhase?
    @State private var isDownloadingROM = false
    @State private var romDownloadTask: Task<Void, Never>?

    @State private var discSource: DiscSource = .archiveOrg
    @State private var catalogEntries: [PippinGameEntry] = []
    @State private var isLoadingCatalog = false
    @State private var catalogError: String?
    @State private var selectedGameID: String?
    @State private var searchText = ""
    @State private var regionFilter: PippinGameRegion = .all
    @State private var localDiscURL: URL?

    @State private var machineName = "Apple Pippin"
    @State private var nameEditedByUser = false
    @State private var ramMB = PippinMachine.defaultRAMMB
    @State private var videoOut: PippinVideoOut = .ntsc
    @State private var videoEditedByUser = false
    @State private var saveFolder = AppPaths.defaultLibraryDir

    @State private var controls: PippinControlConfig = .defaultConfig

    @State private var isCreating = false
    @State private var gamePhase: PippinGameDownloader.Phase?
    @State private var gameStatusOverride: String?
    @State private var createTask: Task<Void, Never>?
    @State private var createdVM: VMConfig?
    @State private var errorMessage: String?

    init(handle: DialogHandle) {
        self.handle = handle
        let envStep = ProcessInfo.processInfo.environment["CLASSICMAC_UI_PIPPIN_WIZARD_STEP"]
        let initialStep: Step = switch envStep {
        case "rom": .rom
        case "game": .game
        case "controls": .controls
        case "ready": .finish
        default: .welcome
        }
        _step = State(initialValue: initialStep)
        _copyrightAcknowledged = State(initialValue: initialStep != .welcome)
        if initialStep == .finish {
            _createdVM = State(initialValue: VMConfig(
                name: "Super Marathon (USA)",
                machineFamily: .pippin,
                ramMB: 13,
                cdImagePath: "/tmp/Super Marathon (USA) (Pippin).iso",
                bootFromCD: true,
                pippinVideoOut: .ntsc,
                bundleURL: AppPaths.defaultLibraryDir.appendingPathComponent("Super Marathon (USA).classic", isDirectory: true)
            ))
        }
    }

    private var filteredGames: [PippinGameEntry] {
        catalogEntries.filter { $0.matches(query: searchText, region: regionFilter) }
    }

    private var selectedGame: PippinGameEntry? {
        filteredGames.first { $0.id == selectedGameID } ?? filteredGames.first
    }

    private var validName: Bool {
        (try? MachineTemplateInstaller.normalizedName(machineName)) != nil
    }

    private var hasValidROM: Bool {
        guard let romURL else { return false }
        return (try? PippinMachine.validateROM(at: romURL)) != nil
    }

    private var canProceedFromGameStep: Bool {
        guard validName else { return false }
        switch discSource {
        case .archiveOrg: return selectedGame != nil
        case .localFile:  return localDiscURL != nil
        case .none:       return true
        }
    }

    private var createButtonTitle: String {
        switch discSource {
        case .archiveOrg:
            if let game = selectedGame, game.isInstalledLocally {
                return "Create Pippin"
            }
            return "Download & Create"
        case .localFile, .none:
            return "Create Pippin"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerView
            stepBreadcrumb
            PlatinumSeparator()

            Group {
                switch step {
                case .welcome:  welcomeStep
                case .rom:      romStep
                case .game:     gameStep
                case .controls: controlsStep
                case .finish:   finishStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if let errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    PlatinumIcon("stop", size: 16)
                    Text(errorMessage)
                        .platinumText(.small)
                        .foregroundStyle(Platinum.errorText.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            PlatinumSeparator()
            footerView
        }
        .padding(14)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Platinum.face.color)
        .onAppear {
            detectExistingROM()
            if (step == .game || step == .finish), catalogEntries.isEmpty {
                loadGameCatalogIfNeeded()
            }
            handle.window?.shouldClose = {
                cancelBackgroundTasks()
                return true
            }
        }
        .onDisappear {
            cancelBackgroundTasks()
            handle.window?.shouldClose = nil
        }
    }

    // MARK: Header & Footer

    private var headerView: some View {
        HStack(spacing: 12) {
            PlatinumIcon("apple_pippin", size: 32, scale: 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(step == .finish && createdVM != nil ? "Apple Pippin is Ready!" : step.title)
                    .platinumText(.large)
                Text("Step \(step.rawValue) of \(Step.allCases.count) · Archive.org ROM, game library, console & controls")
                    .platinumText(.detail)
            }
            Spacer(minLength: 0)
        }
    }

    private var stepBreadcrumb: some View {
        HStack(spacing: 6) {
            ForEach(Step.allCases, id: \.self) { item in
                let label: String = switch item {
                case .welcome:  "1. Notice"
                case .rom:      "2. Boot ROM"
                case .game:     "3. Game & Settings"
                case .controls: "4. Controls"
                case .finish:   "5. Finish"
                }
                Text(label)
                    .platinumText(item == step ? .emphasis : .detail)
                    .foregroundStyle(item == step ? Color.black : Platinum.dimText.color)
                if item != .finish {
                    Text("·").platinumText(.detail)
                }
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var footerView: some View {
        HStack(spacing: Platinum.buttonGap) {
            if step == .finish {
                if isCreating {
                    Spacer()
                    PlatinumButton("Cancel", role: .cancel) {
                        cancelCreateAndReturn()
                    }
                } else if let vm = createdVM {
                    PlatinumButton("Done") {
                        handle.close()
                    }
                    Spacer()
                    PlatinumButton("Start Pippin", role: .default, minWidth: 110) {
                        startCreatedPippin(vm)
                    }
                } else {
                    PlatinumButton("← Back") {
                        errorMessage = nil
                        step = .controls
                    }
                    Spacer()
                    PlatinumButton("Close", role: .cancel) {
                        handle.close()
                    }
                }
            } else {
                PlatinumButton("Cancel", role: .cancel) {
                    cancelBackgroundTasks()
                    handle.close()
                }
                .disabled(isDownloadingROM || isCreating)
                Spacer()
                if step.rawValue > 1 {
                    PlatinumButton("← Back") {
                        errorMessage = nil
                        step = Step(rawValue: step.rawValue - 1) ?? .welcome
                    }
                    .disabled(isDownloadingROM)
                }
                if step == .controls {
                    PlatinumButton(createButtonTitle, role: .default, minWidth: 128) {
                        beginCreateWorkflow()
                    }
                } else {
                    PlatinumButton("Continue →", role: .default, minWidth: 98) {
                        advanceStep()
                    }
                    .disabled(!canContinueCurrentStep)
                }
            }
        }
    }

    private var canContinueCurrentStep: Bool {
        switch step {
        case .welcome:  return copyrightAcknowledged
        case .rom:      return hasValidROM && !isDownloadingROM
        case .game:     return canProceedFromGameStep
        case .controls: return true
        case .finish:   return false
        }
    }

    // MARK: Step 1 — Welcome & Copyright Notice

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("This wizard creates an Apple / Bandai Pippin console with the 4 MB Kinka boot ROM, an optional game or software disc, and keyboard/controller mappings.")
                .platinumText(.body)
                .fixedSize(horizontal: false, vertical: true)

            PlatinumGroupBox("Copyright & Software License Notice") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Boot Firmware (Kinka 1.3)")
                        .platinumText(.emphasis)
                    Text("The Apple / Bandai Pippin boot ROM (Kinka 1.3, 1996) is copyrighted firmware owned by Apple Inc. and Bandai Co., Ltd. ClassicMac does not bundle or redistribute firmware; when requested, it downloads directly from the Internet Archive (archive.org) and verifies SHA-256.")
                        .platinumText(.small)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Pippin Game & Software Discs")
                        .platinumText(.emphasis)
                        .padding(.top, 2)
                    Text("Pippin CD titles remain copyrighted works of their respective publishers and authors. ClassicMac does not host, mirror, or redistribute game discs. Selecting a title downloads directly from public Archive.org collections over HTTPS, verifies SHA-1 and CRC-32 checksums, and converts raw 2352-byte CD images into standard 2048-byte ISOs.")
                        .platinumText(.small)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            PlatinumCheckbox(
                "I understand these copyright notices and confirm I am responsible for my legal right to use the Pippin boot ROM and any downloaded software discs.",
                isOn: $copyrightAcknowledged
            )
            Spacer(minLength: 0)
        }
    }

    // MARK: Step 2 — Boot ROM

    private var romStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pippin requires a 4 MB Kinka boot ROM (stored in ClassicMac’s ROMs folder so you only need to set it up once).")
                .platinumText(.body)
                .fixedSize(horizontal: false, vertical: true)

            PlatinumGroupBox("Boot ROM Status") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        PlatinumIcon(hasValidROM ? "note" : "wrench", size: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(hasValidROM
                                 ? (romLabel ?? "Pippin Boot ROM (4 MB) — Verified")
                                 : "No 4 MB Pippin Boot ROM Installed Yet")
                                .platinumText(.emphasis)
                            Text(romURL?.path ?? AppPaths.pippinROM.path)
                                .platinumText(.detail)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                    }

                    HStack(spacing: Platinum.buttonGap) {
                        PlatinumButton(hasValidROM ? "Re-download Kinka 1.3…" : "Download Kinka 1.3 ROM (Archive.org)",
                                       role: hasValidROM ? .normal : .default,
                                       minWidth: 210) {
                            startROMDownload()
                        }
                        .disabled(isDownloadingROM)

                        PlatinumButton("Choose Local ROM…", minWidth: 132) {
                            chooseLocalROM()
                        }
                        .disabled(isDownloadingROM)
                    }
                }
            }

            if let romDownloadPhase {
                VStack(alignment: .leading, spacing: 6) {
                    Text(romPhaseText(romDownloadPhase)).platinumText(.small)
                    PlatinumProgressBar(value: romPhaseProgress(romDownloadPhase))
                }
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: Step 3 — Game & Console Settings

    private var gameStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Disc source:").platinumText(.emphasis)
                PlatinumPopUp(selection: $discSource, options: [
                    (.archiveOrg, "Download from Archive.org"),
                    (.localFile, "Use Local Disc Image (.iso / .bin / .cue)"),
                    (.none, "Start Without a Disc"),
                ], width: 280)
                Spacer()
                if discSource == .archiveOrg {
                    PlatinumButton("Refresh") { loadGameCatalog(force: true) }
                        .disabled(isLoadingCatalog)
                }
            }

            if discSource == .archiveOrg {
                HStack(spacing: 8) {
                    PlatinumTextField("Search games, software, region…", text: $searchText)
                    PlatinumPopUp(selection: $regionFilter,
                                  options: PippinGameRegion.allCases.map { ($0, $0.label) },
                                  width: 118)
                }

                if isLoadingCatalog && catalogEntries.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Loading Apple / Bandai Pippin disc catalog from archive.org…").platinumText(.small)
                        PlatinumProgressBar(value: nil).frame(width: 300)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.vertical, 10)
                } else if let catalogError, catalogEntries.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(catalogError).platinumText(.small).foregroundStyle(Platinum.errorText.color)
                        HStack(spacing: 8) {
                            PlatinumButton("Retry") { loadGameCatalog(force: true) }
                            PlatinumButton("Use Local Disc Image") { discSource = .localFile }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    PlatinumList(filteredGames, selection: $selectedGameID, rowHeight: 34) { game, _ in
                        PippinGameRow(entry: game, installed: game.isInstalledLocally)
                    }
                    .frame(maxHeight: .infinity)
                    .onChange(of: selectedGameID) { _, _ in applySelectedGameDefaults() }
                }

                if let game = selectedGame {
                    Text("\(game.sourceLabel) · \(game.formattedArchiveSize) ZIP → converted automatically to 2048-byte ISO in Media folder.")
                        .platinumText(.detail)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else if discSource == .localFile {
                PlatinumGroupBox("Local Pippin Disc Image") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            PlatinumIcon("cd", size: 24, dimmed: localDiscURL == nil)
                            Text(localDiscURL?.lastPathComponent ?? "No disc image selected")
                                .platinumText(localDiscURL == nil ? .detail : .body)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            PlatinumButton("Choose Disc…") { chooseLocalDisc() }
                        }
                        Text("Supports .iso, .img, .toast, .cdr, .bin, and .cue. Raw 2352-byte Mode 1/2 .bin/.cue files are automatically converted to a 2048-byte .iso.")
                            .platinumText(.small)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            } else {
                PlatinumGroupBox("No Disc Selected") {
                    Text("Your Pippin console will start cleanly to the animated Insert CD splash screen. You can download a game later or attach an ISO in Media at any time.")
                        .platinumText(.small)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            PlatinumGroupBox("Console Settings") {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                    GridRow {
                        Text("Name:").platinumText(.emphasis).gridColumnAlignment(.trailing)
                        PlatinumTextField("Apple Pippin", text: Binding(
                            get: { machineName },
                            set: { next in
                                machineName = next
                                nameEditedByUser = true
                            }
                        ), width: 240)
                        Text("Memory:").platinumText(.emphasis)
                        PlatinumPopUp(selection: $ramMB,
                                      options: PippinMachine.ramPresets.map { ($0, $0 == PippinMachine.defaultRAMMB ? "\($0) MB (Default)" : "\($0) MB") },
                                      width: 130)
                    }
                    GridRow {
                        Text("Video:").platinumText(.emphasis)
                        PlatinumPopUp(selection: Binding(
                            get: { videoOut },
                            set: { next in
                                videoOut = next
                                videoEditedByUser = true
                            }
                        ), options: PippinVideoOut.allCases.map { ($0, $0.label) }, width: 170)
                        Text("Save in:").platinumText(.emphasis)
                        HStack(spacing: 6) {
                            Text(saveFolder.lastPathComponent)
                                .platinumText(.small)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(saveFolder.path)
                                .frame(maxWidth: 96, alignment: .leading)
                            PlatinumButton("Choose…", minWidth: 68) { chooseSaveFolder() }
                        }
                    }
                }
            }
        }
    }

    // MARK: Step 4 — Controls

    private var controlsStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Review or customize your keyboard and USB/Bluetooth controller bindings for AppleJack. You can also adjust these anytime in Get Info → Controls while playing.")
                .platinumText(.small)
                .fixedSize(horizontal: false, vertical: true)
            PippinControlsEditorView(controls: $controls)
        }
    }

    // MARK: Step 5 — Progress & Ready

    private var finishStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            if isCreating {
                VStack(alignment: .leading, spacing: 10) {
                    Text(gamePhaseHeadline).platinumText(.emphasis)
                    PlatinumProgressBar(value: gamePhaseFraction)
                    Text(gamePhaseDetail).platinumText(.small)
                    Text("Partial Archive.org downloads are cached in Caches so you can resume if interrupted.")
                        .platinumText(.detail)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 10)
            } else if let vm = createdVM {
                PlatinumGroupBox("Ready to Play") {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                        GridRow {
                            Text("Console:").platinumText(.emphasis).gridColumnAlignment(.trailing)
                            Text(vm.name).platinumText(.body)
                        }
                        GridRow {
                            Text("Hardware:").platinumText(.emphasis)
                            Text("PowerPC 603 · \(vm.ramMB) MB RAM · \(vm.effectivePippinVideoOut.label) · 128 KB Save Flash")
                                .platinumText(.body)
                        }
                        GridRow {
                            Text("Boot ROM:").platinumText(.emphasis)
                            Text(romLabel ?? "Pippin Kinka 1.3 (4 MB)").platinumText(.body)
                        }
                        GridRow {
                            Text("Disc:").platinumText(.emphasis)
                            Text(vm.cdImagePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "None (boot to Insert CD screen)")
                                .platinumText(.body)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        GridRow {
                            Text("Controls:").platinumText(.emphasis)
                            Text("Keyboard (\(vm.effectivePippinControls.keyboardMappingEnabled ? "On" : "Off")) · Controller (\(vm.effectivePippinControls.gamepadEnabled ? "On" : "Off"))")
                                .platinumText(.body)
                        }
                    }
                }
                Text("Click Start Pippin to power on your console now, or Done to keep it in your ClassicMac library.")
                    .platinumText(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private var gamePhaseHeadline: String {
        if let gameStatusOverride { return gameStatusOverride }
        switch gamePhase {
        case .connecting:
            return "Connecting to archive.org…"
        case .downloading:
            return "Downloading \(selectedGame?.displayName ?? "Pippin Disc")…"
        case .verifying:
            return "Verifying SHA-1 integrity…"
        case .extracting:
            return "Extracting and converting disc to 2048-byte ISO…"
        case nil:
            return "Creating Pippin console…"
        }
    }

    private var gamePhaseFraction: Double? {
        switch gamePhase {
        case .connecting, nil:
            return nil
        case .downloading(let done, let total, _, _),
             .verifying(let done, let total),
             .extracting(let done, let total):
            guard total > 0 else { return nil }
            return min(1.0, max(0.0, Double(done) / Double(total)))
        }
    }

    private var gamePhaseDetail: String {
        switch gamePhase {
        case .downloading(let done, let total, let speed, let eta):
            var parts: [String] = []
            if total > 0 {
                let d = ByteCountFormatter.string(fromByteCount: done, countStyle: .file)
                let t = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                parts.append("\(d) of \(t)")
            }
            if let speed { parts.append(TransferMeter.formatSpeed(speed)) }
            if let eta { parts.append(TransferMeter.formatETA(eta)) }
            return parts.joined(separator: " · ")
        case .verifying(let done, let total), .extracting(let done, let total):
            guard total > 0 else { return "" }
            let pct = Int((Double(done) / Double(total) * 100.0).rounded())
            return "\(pct)%"
        case .connecting, nil:
            return ""
        }
    }

    // MARK: Actions

    private func advanceStep() {
        errorMessage = nil
        guard let next = Step(rawValue: step.rawValue + 1) else { return }
        step = next
        if next == .game {
            loadGameCatalogIfNeeded()
        }
    }

    private func detectExistingROM() {
        if FileManager.default.isReadableFile(atPath: AppPaths.pippinROM.path),
           let label = try? PippinMachine.validateROM(at: AppPaths.pippinROM) {
            romURL = AppPaths.pippinROM
            romLabel = label
        }
    }

    private func chooseLocalROM() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ["rom", "bin"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "Choose a 4 MB Apple / Bandai Pippin Kinka boot ROM"
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let label = try PippinMachine.validateROM(at: url)
                errorMessage = nil
                romURL = url
                romLabel = label
            } catch {
                errorMessage = error.localizedDescription
                NSSound.beep()
            }
        }
    }

    private func startROMDownload() {
        guard !isDownloadingROM else { return }
        errorMessage = nil
        isDownloadingROM = true
        romDownloadPhase = .connecting
        romDownloadTask = Task {
            do {
                let installed = try await PippinROMDownloader.downloadKinka13 { phase in
                    Task { @MainActor in
                        romDownloadPhase = phase
                    }
                }
                let label = (try? PippinMachine.validateROM(at: installed)) ?? "Pippin Kinka 1.3 (4 MB)"
                await MainActor.run {
                    isDownloadingROM = false
                    romDownloadPhase = nil
                    romDownloadTask = nil
                    romURL = installed
                    romLabel = label
                }
            } catch is CancellationError {
                await MainActor.run {
                    isDownloadingROM = false
                    romDownloadPhase = nil
                    romDownloadTask = nil
                }
            } catch {
                await MainActor.run {
                    isDownloadingROM = false
                    romDownloadPhase = nil
                    romDownloadTask = nil
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func romPhaseText(_ phase: PippinROMDownloader.DownloadPhase) -> String {
        switch phase {
        case .connecting:
            return "Connecting to archive.org…"
        case .downloading(let rec, let tot):
            let r = ByteCountFormatter.string(fromByteCount: rec, countStyle: .file)
            let t = ByteCountFormatter.string(fromByteCount: tot, countStyle: .file)
            return "Downloading Kinka 1.3 ROM… (\(r) of \(t))"
        case .verifying:
            return "Verifying SHA-256 checksum…"
        }
    }

    private func romPhaseProgress(_ phase: PippinROMDownloader.DownloadPhase) -> Double? {
        switch phase {
        case .connecting, .verifying: return nil
        case .downloading(let rec, let tot):
            return tot > 0 ? min(1.0, max(0.0, Double(rec) / Double(tot))) : nil
        }
    }

    private func loadGameCatalogIfNeeded() {
        guard catalogEntries.isEmpty, !isLoadingCatalog else { return }
        loadGameCatalog(force: false)
    }

    private func loadGameCatalog(force: Bool) {
        if !force && !catalogEntries.isEmpty { return }
        isLoadingCatalog = true
        catalogError = nil
        Task {
            do {
                let items = try await PippinGameCatalog.fetch()
                await MainActor.run {
                    isLoadingCatalog = false
                    catalogEntries = items
                    if selectedGameID == nil || !items.contains(where: { $0.id == selectedGameID }) {
                        selectedGameID = items.first?.id
                    }
                    applySelectedGameDefaults()
                }
            } catch {
                await MainActor.run {
                    isLoadingCatalog = false
                    catalogError = error.localizedDescription
                }
            }
        }
    }

    private func applySelectedGameDefaults() {
        guard discSource == .archiveOrg, let game = selectedGame else { return }
        if !nameEditedByUser {
            machineName = game.displayName
        }
        if !videoEditedByUser {
            videoOut = game.suggestedVideoOut
        }
    }

    private func chooseLocalDisc() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        var types: [UTType] = [.diskImage]
        for ext in ["iso", "bin", "cue", "toast", "cdr"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        panel.allowedContentTypes = types
        panel.message = "Choose a Pippin disc image (.iso, .bin, .cue, .toast, or .cdr)"
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            localDiscURL = url
            if !nameEditedByUser {
                machineName = url.deletingPathExtension().lastPathComponent
            }
        }
    }

    private func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = saveFolder
        panel.message = "Choose where to save this Pippin console"
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            saveFolder = url
        }
    }

    private func beginCreateWorkflow() {
        errorMessage = nil
        step = .finish
        isCreating = true
        createdVM = nil
        gamePhase = nil
        gameStatusOverride = nil

        let chosenName: String
        do {
            chosenName = try MachineTemplateInstaller.normalizedName(machineName)
        } catch {
            isCreating = false
            errorMessage = error.localizedDescription
            step = .game
            return
        }

        let currentSource = discSource
        let currentGame = selectedGame
        let currentLocal = localDiscURL
        let chosenRAM = ramMB
        let chosenVideo = videoOut
        let chosenROMPath = romURL?.path
        let chosenControls = controls
        let chosenFolder = saveFolder

        createTask = Task {
            do {
                var finalCDPath: String?
                switch currentSource {
                case .archiveOrg:
                    guard let entry = currentGame else {
                        throw PippinError.invalidDiscImage("Choose a Pippin game from the list.")
                    }
                    let isoURL = try await PippinGameDownloader.downloadAndExtract(entry) { phase in
                        Task { @MainActor in
                            gamePhase = phase
                        }
                    }
                    finalCDPath = isoURL.path
                case .localFile:
                    guard let src = currentLocal else {
                        throw PippinError.invalidDiscImage("Choose a local Pippin disc image.")
                    }
                    let ext = src.pathExtension.lowercased()
                    if ext == "bin" || ext == "cue" || PippinMachine.isRaw2352CDImage(at: src) {
                        let baseName = src.deletingPathExtension().lastPathComponent
                        let dest = AppPaths.mediaDir.appendingPathComponent("\(baseName) (Pippin).iso")
                        let converted = try await PippinGameDownloader.convertLocalDisc(from: src, to: dest) { phase in
                            Task { @MainActor in
                                gamePhase = phase
                            }
                        }
                        finalCDPath = converted.path
                    } else {
                        finalCDPath = src.path
                    }
                case .none:
                    finalCDPath = nil
                }

                await MainActor.run {
                    gamePhase = nil
                    gameStatusOverride = "Creating Pippin console bundle…"
                }

                let dims = chosenVideo.dimensions
                let vmConfig = VMConfig(
                    name: chosenName,
                    machineFamily: .pippin,
                    ramMB: chosenRAM,
                    diskSizeGB: 0,
                    width: dims.width,
                    height: dims.height,
                    depth: ColorDepth.thousands.rawValue,
                    useEnhancedFramebuffer: false,
                    cdImagePath: finalCDPath,
                    bootFromCD: finalCDPath != nil,
                    networking: false,
                    sound: true,
                    useG4CPU: false,
                    pippinVideoOut: chosenVideo,
                    flashImageName: "flash.img",
                    pippinROMPath: chosenROMPath,
                    pippinControls: chosenControls,
                    bundleURL: store.uniqueBundleURL(in: chosenFolder, name: chosenName)
                )

                await MainActor.run {
                    guard let created = store.createVM(vmConfig) else {
                        isCreating = false
                        gameStatusOverride = nil
                        errorMessage = "Could not create the Pippin console bundle."
                        return
                    }
                    store.selectedID = created.id
                    createdVM = created
                    isCreating = false
                    gameStatusOverride = nil
                    createTask = nil
                }
            } catch is CancellationError {
                await MainActor.run {
                    isCreating = false
                    gamePhase = nil
                    gameStatusOverride = nil
                    createTask = nil
                    step = .game
                }
            } catch {
                await MainActor.run {
                    isCreating = false
                    gamePhase = nil
                    gameStatusOverride = nil
                    createTask = nil
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func startCreatedPippin(_ vm: VMConfig) {
        cancelBackgroundTasks()
        store.selectedID = vm.id
        handle.close()
        WindowManager.shared.showMain()
        QEMUManager.shared.start(vm)
    }

    private func cancelCreateAndReturn() {
        createTask?.cancel()
        createTask = nil
    }

    private func cancelBackgroundTasks() {
        romDownloadTask?.cancel()
        romDownloadTask = nil
        createTask?.cancel()
        createTask = nil
    }
}

private struct PippinGameRow: View {
    let entry: PippinGameEntry
    let installed: Bool

    var body: some View {
        HStack(spacing: 8) {
            PlatinumIcon("cd", size: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.displayName).platinumText(.emphasis).lineLimit(1)
                Text("\(entry.region.shortLabel) · \(entry.sourceLabel)")
                    .platinumText(.detail)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(installed ? "Ready · \(entry.formattedArchiveSize)" : entry.formattedArchiveSize)
                .platinumText(.detail)
        }
        .padding(.horizontal, 6)
    }
}

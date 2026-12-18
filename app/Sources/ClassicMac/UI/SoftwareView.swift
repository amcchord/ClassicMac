import AppKit
import SwiftUI
import WebKit
import PlatinumKit

/// The Software tab: a search field over the Macintosh Garden's own pages, with
/// downloads going to the shared folder.
struct SoftwareView: View {
    @ObservedObject private var browser = GardenBrowser.shared
    @ObservedObject private var navigation = HomeNavigation.shared
    @ObservedObject private var store = VMStore.shared
    @ObservedObject private var manager = QEMUManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Macintosh Garden:").platinumText(.emphasis)
                PlatinumTextField("Search the whole site", text: $navigation.query) { search() }
                PlatinumButton("Search") { search() }
            }
            HStack(spacing: 6) {
                PlatinumBevelButton("Back") { browser.webView.goBack() }.disabled(!browser.canGoBack)
                PlatinumBevelButton("Forward") { browser.webView.goForward() }.disabled(!browser.canGoForward)
                PlatinumBevelButton("Home") { browser.goHome() }
                PlatinumBevelButton("-") { browser.changeZoom(by: -0.1) }
                    .accessibilityLabel("Make text smaller")
                PlatinumBevelButton("+") { browser.changeZoom(by: 0.1) }
                    .accessibilityLabel("Make text bigger")
                Spacer(minLength: 6)
                Text("Runs on:").platinumText(.small)
                RunsOnPopUp(width: 160)
                PlatinumButton("Link Macs…") { WindowManager.shared.presentLinkedMacs() }
            }
            PlatinumWell {
                GardenWebView(webView: browser.webView)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            statusBar.frame(height: 22)
        }
        .onAppear { browser.start() }
    }

    private func search() { browser.search(navigation.query) }

    // MARK: Status

    @ViewBuilder
    private var statusBar: some View {
        HStack(spacing: 8) {
            if let transfer = browser.transfers.first {
                Text(progressText(transfer)).platinumText(.small).lineLimit(1).truncationMode(.middle)
                PlatinumProgressBar(value: transfer.fraction).frame(width: 160)
                Spacer(minLength: 0)
                PlatinumButton("Stop") { browser.stop(transfer) }
            } else if let message = browser.message {
                Text(message).platinumText(.small).lineLimit(1).truncationMode(.middle).help(message)
                Spacer(minLength: 0)
                if let file = browser.lastFile {
                    if GardenFolder.isDiscImage(file), let vm = GardenDisc.mac(store, manager) {
                        PlatinumButton("Insert CD") { GardenDisc.insert(file, in: vm) }
                            .help("Insert in \u{201C}\(vm.name)\u{201D}")
                    }
                    PlatinumButton("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
            } else if let info = browser.pageInfo {
                compatibility(info)
                Spacer(minLength: 0)
            } else {
                Text(browser.isLoading ? "Loading…" : "Click a title's download link to put it in Garden Downloads.")
                    .platinumText(.detail).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
    }

    private func progressText(_ transfer: GardenBrowser.Transfer) -> String {
        let done = ByteCountFormatter.string(fromByteCount: transfer.received, countStyle: .file)
        let more = browser.transfers.count > 1 ? " (\(browser.transfers.count - 1) more)" : ""
        return "Getting \u{201C}\(transfer.name)\u{201D}: \(done)\(more)"
    }

    @ViewBuilder
    private func compatibility(_ info: GardenPageInfo) -> some View {
        if let vm = store.vms.first(where: { $0.id == navigation.targetID }),
           let target = GardenTarget(vm: vm, osVersion: store.templateOSVersion(for: vm)) {
            let verdict = info.verdict(for: target)
            PlatinumIcon(verdict == .no ? "caution" : "note", size: 16)
            Text(sentence(verdict, name: vm.name)).platinumText(.emphasis).lineLimit(1)
        }
        Text(info.summary).platinumText(.detail).lineLimit(1)
    }

    private func sentence(_ verdict: GardenPageInfo.Verdict, name: String) -> String {
        switch verdict {
        case .all: return "Should run on \u{201C}\(name)\u{201D}"
        case .partly: return "Some downloads should run on \u{201C}\(name)\u{201D}"
        case .no: return "Probably won't run on \u{201C}\(name)\u{201D}"
        }
    }
}

/// Holds the one shared web view, which keeps its page while tabs change.
private struct GardenWebView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView {
        let holder = NSView()
        attach(to: holder)
        return holder
    }

    func updateNSView(_ holder: NSView, context: Context) {
        if webView.superview !== holder { attach(to: holder) }
    }

    private func attach(to holder: NSView) {
        webView.removeFromSuperview()
        webView.frame = holder.bounds
        webView.autoresizingMask = [.width, .height]
        holder.addSubview(webView)
    }
}

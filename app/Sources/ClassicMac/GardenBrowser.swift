import AppKit
import Combine
import WebKit

/// The Macintosh Garden's own website, shown in the Software tab. The person
/// does the browsing: ClassicMac loads only the pages they open, and a file
/// they click goes to Garden Downloads instead of the Downloads folder.
@MainActor
final class GardenBrowser: NSObject, ObservableObject {
    static let shared = GardenBrowser()

    struct Transfer: Identifiable {
        let id: ObjectIdentifier
        let name: String
        let partial: URL
        let download: WKDownload
        let observation: NSKeyValueObservation
        var received: Int64 = 0
        var fraction: Double?
    }

    @Published private(set) var isLoading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var pageInfo: GardenPageInfo?
    @Published private(set) var transfers: [Transfer] = []
    /// The last file saved, offered in the status bar.
    @Published private(set) var lastFile: URL?
    @Published private(set) var message: String?
    @Published var zoom: Double {
        didSet {
            webView.pageZoom = zoom
            UserDefaults.standard.set(zoom, forKey: Self.zoomKey)
        }
    }

    let webView: WKWebView
    private var subscriptions = Set<AnyCancellable>()
    private var started = false
    private var lastUpgrade: URL?

    nonisolated static let home = URL(string: "https://macintoshgarden.org/")!
    private static let zoomKey = "ClassicMac.GardenZoom"
    static let zoomRange = 0.5...2.0

    private override init() {
        let configuration = WKWebViewConfiguration()
        configuration.applicationNameForUserAgent = "ClassicMac"
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 700, height: 400), configuration: configuration)
        let saved = UserDefaults.standard.double(forKey: Self.zoomKey)
        zoom = Self.zoomRange.contains(saved) ? saved : 1
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.pageZoom = zoom
        webView.publisher(for: \.isLoading).receive(on: RunLoop.main)
            .sink { [weak self] value in self?.isLoading = value }.store(in: &subscriptions)
        webView.publisher(for: \.canGoBack).receive(on: RunLoop.main)
            .sink { [weak self] value in self?.canGoBack = value }.store(in: &subscriptions)
        webView.publisher(for: \.canGoForward).receive(on: RunLoop.main)
            .sink { [weak self] value in self?.canGoForward = value }.store(in: &subscriptions)
    }

    func start() {
        guard !started else { return }
        started = true
        goHome()
    }

    func goHome() { webView.load(URLRequest(url: Self.home)) }

    func search(_ text: String) {
        started = true
        webView.load(URLRequest(url: Self.searchURL(for: text) ?? Self.home))
    }

    func changeZoom(by step: Double) {
        zoom = min(max(((zoom + step) * 10).rounded() / 10, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
    }

    func stop(_ transfer: Transfer) {
        forget(transfer.download)
        transfer.download.cancel { _ in }
        try? FileManager.default.removeItem(at: transfer.partial)
        message = "Stopped \u{201C}\(transfer.name)\u{201D}."
    }

    /// The site's own search page, the same address its search box leads to.
    nonisolated static func searchURL(for text: String) -> URL? {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var plain = CharacterSet.alphanumerics
        plain.insert(charactersIn: "-_.~")
        guard !query.isEmpty, let encoded = query.addingPercentEncoding(withAllowedCharacters: plain) else { return nil }
        return URL(string: "https://macintoshgarden.org/search/node/\(encoded)")
    }

    /// The Garden spreads its files over mirrors on its own domains.
    nonisolated static func isGardenHost(_ host: String) -> Bool {
        let host = host.lowercased()
        return ["mac.gdn", "macintoshgarden.org", "macintosh.garden"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private nonisolated static let softwareExtensions: Set<String> = [
        "sit", "sitx", "hqx", "bin", "cpt", "sea", "zip", "img", "image", "dsk", "dc42", "iso", "toast", "cdr",
        "cue", "dmg", "smi", "gz", "tgz", "tar", "bz2", "7z", "rar", "lha", "pit", "moof",
    ]

    /// Whether a response is a file to keep. A missing file's error page or a
    /// page about a download still shows as a page.
    nonisolated static func isSoftware(url: URL?, status: Int, mimeType: String?, disposition: String?, canShow: Bool) -> Bool {
        guard (200..<300).contains(status) else { return false }
        if disposition?.lowercased().hasPrefix("attachment") == true { return true }
        if mimeType?.lowercased() == "text/html" { return false }
        return !canShow || softwareExtensions.contains(url?.pathExtension.lowercased() ?? "")
    }

    private func forget(_ download: WKDownload) {
        transfers.removeAll { $0.id == ObjectIdentifier(download) }
    }

    private func report(_ id: ObjectIdentifier, received: Int64, total: Int64) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        transfers[index].received = received
        transfers[index].fraction = total > 0 ? min(Double(received) / Double(total), 1) : nil
    }

    private func readPage() {
        pageInfo = nil
        guard let page = webView.url, Self.isGardenHost(page.host ?? ""),
              ["apps", "games"].contains(page.pathComponents.dropFirst().first ?? ""),
              page.pathComponents.count == 3 else { return }
        // Reads the page already on screen; asks the site for nothing.
        let script = """
        (() => {
          const line = (document.body.innerText || '').match(/Architecture:\\s*([^\\n]+)/);
          const files = [...document.querySelectorAll('.note.download')].map(note => {
            const text = (note.innerText || '').replace(/\\s+/g, ' ');
            const at = text.lastIndexOf(' For ');
            return at < 0 ? '' : text.slice(at + 5);
          });
          return { architecture: line ? line[1] : '', files: files };
        })()
        """
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.webView.url == page, case .success(let value) = result,
                  let answer = value as? [String: Any] else { return }
            self.pageInfo = GardenPageInfo(architecture: answer["architecture"] as? String ?? "",
                                           files: answer["files"] as? [String] ?? [])
        }
    }

    private func showFailure(_ error: Error) {
        let error = error as NSError
        // Leaving a page, or a page turning into a download, isn't a failure.
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain" && error.code == 102 { return }
        message = "The page could not be opened. \(error.localizedDescription)"
    }
}

extension GardenBrowser: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        guard mainFrame else { return .allow }
        let scheme = url.scheme?.lowercased() ?? ""
        let inGarden = Self.isGardenHost(url.host ?? "")
        if scheme == "http", inGarden, navigationAction.request.httpMethod == "GET",
           var secure = URLComponents(url: url, resolvingAgainstBaseURL: true) {
            secure.scheme = "https"
            // Once per page: a site that sends HTTPS back to HTTP would loop.
            if let address = secure.url, address != lastUpgrade {
                lastUpgrade = address
                webView.load(URLRequest(url: address))
                return .cancel
            }
        }
        if scheme == "ftp" {
            message = "ClassicMac can't use FTP links. Choose the title's www link instead."
            return .cancel
        }
        guard scheme == "http" || scheme == "https" else { return scheme == "about" ? .allow : .cancel }
        if navigationAction.shouldPerformDownload { return scheme == "https" ? .download : .cancel }
        // Other sites open in the person's browser, except a mirror's files.
        if !inGarden, navigationAction.navigationType == .linkActivated,
           !Self.softwareExtensions.contains(url.pathExtension.lowercased()) {
            NSWorkspace.shared.open(url)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard navigationResponse.isForMainFrame else { return .allow }
        let response = navigationResponse.response
        let http = response as? HTTPURLResponse
        return Self.isSoftware(url: response.url, status: http?.statusCode ?? 200, mimeType: response.mimeType,
                               disposition: http?.value(forHTTPHeaderField: "Content-Disposition"),
                               canShow: navigationResponse.canShowMIMEType) ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        pageInfo = nil
        message = nil
        lastUpgrade = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { readPage() }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showFailure(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    /// A link that asks for a new window opens in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(navigationAction.request)
        return nil
    }
}

extension GardenBrowser: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        guard let url = response.url, DownloadableMachine.secureURL(url),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            message = "Choose a secure HTTPS download link."
            return nil
        }
        let original = url.lastPathComponent
        let source = [suggestedFilename, original].first { GardenFolder.isSafeName($0) } ?? "Download"
        let name = GardenFolder.guestFileName(for: source)
        let destination = GardenFolder.url.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) {
            lastFile = destination
            message = "\u{201C}\(name)\u{201D} is already in Garden Downloads."
            return nil
        }
        guard !transfers.contains(where: { $0.name == name }) else { return nil }
        do {
            try GardenFolder.create()
            try FileManager.default.createDirectory(at: GardenFolder.partialsDir, withIntermediateDirectories: true)
        } catch {
            message = "Garden Downloads can't be written to. \(error.localizedDescription)"
            return nil
        }
        let partial = GardenFolder.partialsDir.appendingPathComponent(UUID().uuidString)
        let id = ObjectIdentifier(download)
        let gate = GardenProgressGate()
        let observation = download.progress.observe(\.completedUnitCount) { @Sendable [weak self] progress, _ in
            guard gate.shouldReport() else { return }
            let received = progress.completedUnitCount
            let total = progress.totalUnitCount
            Task { @MainActor [weak self] in self?.report(id, received: received, total: total) }
        }
        message = nil
        transfers.append(Transfer(id: id, name: name, partial: partial, download: download, observation: observation))
        return partial
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let transfer = transfers.first(where: { $0.id == ObjectIdentifier(download) }) else { return }
        forget(download)
        let destination = GardenFolder.url.appendingPathComponent(transfer.name)
        do {
            try GardenFolder.store(transfer.partial, as: destination)
            lastFile = destination
            message = "\u{201C}\(transfer.name)\u{201D} is in Garden Downloads."
        } catch {
            try? FileManager.default.removeItem(at: transfer.partial)
            message = "\u{201C}\(transfer.name)\u{201D} could not be saved. \(error.localizedDescription)"
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        // Unknown here means it was stopped or never started.
        guard let transfer = transfers.first(where: { $0.id == ObjectIdentifier(download) }) else { return }
        forget(download)
        try? FileManager.default.removeItem(at: transfer.partial)
        message = "\u{201C}\(transfer.name)\u{201D} could not be downloaded. \(error.localizedDescription)"
    }
}

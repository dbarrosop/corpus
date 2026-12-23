import AppKit
import WebKit

@MainActor
final class BrowserSession: NSObject, WKNavigationDelegate, WKUIDelegate {
    enum LinkTarget { case backgroundTab, foregroundTab, beside }

    let webView: WKWebView
    let adaptiveDarkMode: AdaptiveDarkMode
    let context: BrowserContext
    let appLinks = AppLinks()
    weak var network: NetworkRecorder?
    var onVisit: ((URL) -> Void)?
    var onNavigation: (() -> Void)?
    var onPopup: ((WKWebViewConfiguration, Bool) -> WKWebView?)?
    var onClosePopup: (() -> Void)?
    var onDownload: (() -> Void)?
    let isPopup: Bool
    var openerTabID: UUID?
    var onChange: (() -> Void)?
    var onOpen: ((URL, LinkTarget) -> Void)?
    var lastVisible = ContinuousClock.now
    var receivedInput = false
    var openedPopup = false
    private var backgroundClick: ContinuousClock.Instant?
    private var pendingGET = false
    private(set) var finishedGET = false
    private var changePending = false
    private var observations: [NSKeyValueObservation] = []
    private let message = NSTextField(wrappingLabelWithString: "")
    private let retry = NSButton(title: "Reload Page", target: nil, action: nil)
    private(set) var requestedURL: URL?

    var currentURL: URL? { webView.url ?? requestedURL }
    var address: String { currentURL?.absoluteString ?? "" }
    var title: String {
        if let title = webView.title, !title.isEmpty { return title }
        return webView.url?.host ?? requestedURL?.host ?? "New Tab"
    }

    init(url: URL?, context: BrowserContext = BrowserContext(.standard), popup: WKWebViewConfiguration? = nil,
         adaptiveDarkModeEnabled: Bool = false) {
        self.context = context
        isPopup = popup != nil
        let config = context.configuration(popup: popup)
        adaptiveDarkMode = AdaptiveDarkMode(configuration: config, defaultEnabled: adaptiveDarkModeEnabled)
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.isInspectable = false
        webView.navigationDelegate = self
        webView.uiDelegate = self
        context.extensions?.opened(webView)
        webView.allowsBackForwardNavigationGestures = true
        webView.underPageBackgroundColor = .textBackgroundColor

        message.alignment = .center
        message.textColor = .secondaryLabelColor
        message.translatesAutoresizingMaskIntoConstraints = false
        webView.addSubview(message)
        retry.target = self
        retry.action = #selector(reload)
        retry.isHidden = true
        retry.translatesAutoresizingMaskIntoConstraints = false
        webView.addSubview(retry)
        NSLayoutConstraint.activate([
            retry.centerXAnchor.constraint(equalTo: webView.centerXAnchor),
            retry.topAnchor.constraint(equalTo: message.bottomAnchor, constant: 12),
            message.centerXAnchor.constraint(equalTo: webView.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: webView.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: webView.widthAnchor, multiplier: 0.8)
        ])
        message.stringValue = "Search or enter an address with ⌘L"
        message.isHidden = isPopup
        watch(\.title)
        watch(\.url)
        watch(\.canGoBack)
        watch(\.canGoForward)
        watch(\.estimatedProgress)
        watch(\.isLoading)
        if let url { load(url) }
    }

    private func watch<T>(_ path: KeyPath<WKWebView, T>) {
        observations.append(webView.observe(path) { [weak self] _, _ in
            // WebKit's UI properties change on the main thread. Loading,
            // URL, progress and history often all change in the same turn.
            MainActor.assumeIsolated {
                guard let self, !self.changePending else { return }
                self.changePending = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.changePending = false
                    self.context.extensions?.changed(self.webView)
                    self.onChange?()
                }
            }
        })
    }

    func load(_ url: URL) {
        guard url.isWebAddress else { return }
        requestedURL = url
        message.isHidden = true
        webView.load(URLRequest(url: url))
        onChange?()
    }

    func recordInput(_ event: NSEvent) {
        receivedInput = true
        appLinks.recordInput(event)
        // window.open() can arrive without the modifiers of its triggering click.
        let flags = event.modifierFlags
        backgroundClick = event.type == .leftMouseDown && flags.contains(.command)
            && flags.isDisjoint(with: [.shift, .option]) ? .now : nil
    }

    func toggleAdaptiveDarkMode() {
        adaptiveDarkMode.toggle()
        onChange?()
    }

    @objc func reload() {
        if webView.url != nil { webView.reload() }
        else if let requestedURL { load(requestedURL) }
    }

    func find(_ text: String, backwards: Bool = false, completion: @escaping @MainActor (Bool) -> Void) {
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.wraps = true
        config.caseSensitive = false
        webView.find(text, configuration: config) { result in completion(result.matchFound) }
    }

    func close() {
        appLinks.reset()
        network?.close()
        context.extensions?.closed(webView)
        observations.removeAll()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        onChange = nil
        onOpen = nil
        onVisit = nil
        onNavigation = nil
        onPopup = nil
        onClosePopup = nil
        onDownload = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        do { try await context.prepare() } catch {
            message.stringValue = "Content blocking could not start. Check the rules in Profiles."
            message.isHidden = false
            return .cancel
        }
        let dataDownload = ["blob", "data"].contains(url.scheme?.lowercased() ?? "")
        if action.shouldPerformDownload {
            guard url.isWebAddress || dataDownload, webView.window != nil, action.sourceFrame.isMainFrame else { return .cancel }
            return .download
        }
        if action.targetFrame?.isMainFrame == false {
            // Inline extension UI (e.g. the passkey picker) uses extension
            // subframes. WebKit enforces web_accessible_resources. Never allow
            // privileged extension URLs in a normal top-level browser view.
            if #available(macOS 15.4, *), url.scheme == "webkit-extension",
               webView.configuration.webExtensionController?.extensionContext(for: url)?.isLoaded == true {
                return .allow
            }
            let internalFrame = ["about", "data", "blob"].contains(url.scheme?.lowercased() ?? "")
            return url.isWebAddress || internalFrame ? .allow : .cancel
        }
        guard url.isWebAddress || url.absoluteString == "about:blank" else {
            appLinks.request(url, action: action, in: webView)
            return .cancel
        }
        if action.navigationType == .linkActivated,
           action.modifierFlags.contains(.command) || action.buttonNumber == 2 {
            backgroundClick = nil
            if url.isWebAddress {
                let flags = action.modifierFlags
                if flags.contains(.option) { onOpen?(url, .beside) }
                else if flags.contains(.command), !flags.contains(.shift) { onOpen?(url, .backgroundTab) }
                else { onOpen?(url, .foregroundTab) }
            }
            return .cancel
        }
        if action.targetFrame?.isMainFrame == true {
            context.extensions?.prepareNavigation(to: url, in: webView)
            network?.willNavigate(action.request)
            pendingGET = action.request.httpMethod == "GET" && action.request.httpBody == nil
                && action.request.httpBodyStream == nil && action.navigationType != .formSubmitted
                && action.navigationType != .formResubmitted
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame { network?.response(response.response) }
        let header = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
        let attachment = header?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("attachment") == true
        if attachment || !response.canShowMIMEType {
            return webView.window != nil && response.isForMainFrame ? .download : .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        context.downloads.start(download)
        onDownload?()
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        context.downloads.start(download)
        onDownload?()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard action.targetFrame == nil, webView.window != nil, let url = action.request.url else { return nil }
        guard url.isWebAddress || url.absoluteString == "about:blank" else {
            appLinks.request(url, action: action, in: webView)
            return nil
        }
        // Returning a new view with WebKit's exact configuration preserves
        // opener/postMessage, form POST data and the profile's cookie store.
        let flags = action.modifierFlags
        let recentClick = backgroundClick.map { $0.duration(to: .now) < .seconds(1) } ?? false
        backgroundClick = nil
        let inBackground = !flags.contains(.shift) && (flags.contains(.command) || recentClick)
        return onPopup?(configuration, inBackground)
    }

    func webViewDidClose(_ webView: WKWebView) {
        if isPopup { onClosePopup?() }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        finishedGET = false
        retry.isHidden = true
        network?.started()
        onNavigation?()
        message.isHidden = true
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        receivedInput = false
        backgroundClick = nil
        appLinks.reset()
        network?.committed()
        adaptiveDarkMode.didCommit(webView.url)
        requestedURL = webView.url
        onChange?()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        network?.finished()
        finishedGET = pendingGET
        pendingGET = false
        if let url = webView.url, url.isWebAddress { onVisit?(url) }
        Favicons.shared.refresh(from: webView, isPrivate: context.profile.isPrivate)
        onChange?()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        network?.close()
        finishedGET = false
        onNavigation?()
        message.stringValue = "The web process stopped. Press ⌘R to reload this page."
        message.isHidden = false
        retry.isHidden = requestedURL == nil && webView.url == nil
        if webView.window != nil {
            NSAccessibility.post(element: webView, notification: .announcementRequested,
                                 userInfo: [.announcement: message.stringValue, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        onChange?()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        network?.finished(error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        network?.finished(error: error)
        let failure = error as NSError
        if failure.code == NSURLErrorCancelled || (failure.domain == "WebKitErrorDomain" && failure.code == 102) { return }
        message.stringValue = error.localizedDescription
        message.isHidden = false
        onChange?()
    }
}

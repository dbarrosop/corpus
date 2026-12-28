import AppKit

@MainActor
final class BrowserSession: NSObject {
    enum LinkTarget { case backgroundTab, foregroundTab, beside }

    let webView = BrowserView()
    let adaptiveDarkMode: AdaptiveDarkMode
    let context: BrowserContext
    let appLinks = AppLinks()
    weak var network: NetworkRecorder?
    var onVisit: ((URL) -> Void)?
    var onNavigation: (() -> Void)?
    var onPopup: ((Bool) -> BrowserView?)?
    var onClosePopup: (() -> Void)?
    var onDownload: (() -> Void)?
    let isPopup: Bool
    var openerTabID: UUID?
    var onChange: (() -> Void)?
    var onOpen: ((URL, LinkTarget) -> Void)?
    var hibernationScroll = CGPoint.zero
    var lastVisible = ContinuousClock.now
    var receivedInput = false
    var openedPopup = false
    private var click: (ContinuousClock.Instant, LinkTarget)?
    private var pendingGET = false
    private(set) var finishedGET = false
    private var changePending = false
    private var closed = false
    private var started = false
    private let overlay = NSView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let retry = NSButton(title: "Reload Page", target: nil, action: nil)
    private(set) var requestedURL: URL?

    var currentURL: URL? { webView.url ?? requestedURL }
    var address: String { currentURL?.absoluteString ?? "" }
    var title: String {
        if let title = webView.title, !title.isEmpty { return title }
        return currentURL?.host ?? "New Tab"
    }

    init(url: URL?, context: BrowserContext = BrowserContext(.standard), popup: Bool = false,
         adaptiveDarkModeEnabled: Bool = false) {
        self.context = context
        isPopup = popup
        adaptiveDarkMode = AdaptiveDarkMode(view: webView, defaultEnabled: adaptiveDarkModeEnabled)
        super.init()
        installHandlers()
        bind()
        // A related popup receives its actual Chromium browser from
        // OnAfterCreated. Never replace a form POST or OAuth opener with a GET.
        started = popup || webView.start(in: context.store)
        overlay.frame = webView.bounds
        overlay.autoresizingMask = [.width, .height]
        overlay.wantsLayer = true
        overlay.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        webView.addSubview(overlay)
        message.alignment = .center
        message.textColor = .secondaryLabelColor
        message.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(message)
        retry.target = self
        retry.action = #selector(reload)
        retry.isHidden = true
        retry.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(retry)
        NSLayoutConstraint.activate([
            retry.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            retry.topAnchor.constraint(equalTo: message.bottomAnchor, constant: 12),
            message.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: overlay.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: overlay.widthAnchor, multiplier: 0.8)
        ])
        message.stringValue = started ? "Search or enter an address with ⌘L" : "Chromium could not start this page."
        overlay.isHidden = isPopup
        if let url { load(url) }
    }

    private func bind() {
        webView.changed = { [weak self] in self?.changed() }
        webView.titleChanged = { [weak self] title in
            self?.webView.title = title == "about:blank" ? nil : title
            self?.changed()
        }
        webView.addressChanged = { [weak self] value in
            guard let self else { return }
            if let url = URL(string: value), url.isWebAddress {
                webView.url = url
                requestedURL = url
            } else if value == "about:blank" { webView.url = nil }
            changed()
        }
        webView.progressChanged = { [weak self] value in
            self?.webView.estimatedProgress = value
            self?.changed()
        }
        webView.beforeNavigation = { [weak self] address, method, gesture, form in
            guard let self, !closed, let url = URL(string: address) else { return false }
            guard url.isWebAddress else {
                if gesture && method == "GET" { requestAppLink(url) }
                return false
            }
            guard context.rulesValid else { fail("Check blocking rules in Profiles."); return false }
            var request = URLRequest(url: url)
            request.httpMethod = method
            pendingGET = method == "GET" && !form
            finishedGET = false
            network?.willNavigate(request)
            network?.started()
            onNavigation?()
            return true
        }
        webView.responded = { [weak self] address, code, sent, headers in
            guard let network = self?.network, let url = URL(string: address),
                  let response = HTTPURLResponse(url: url, statusCode: Int(code), httpVersion: nil, headerFields: headers)
            else { return }
            network.response(response, requestHeaders: sent)
        }
        webView.committed = { [weak self] address in
            guard let self, let url = URL(string: address), url.isWebAddress else { return }
            receivedInput = false
            click = nil
            appLinks.reset()
            overlay.isHidden = true
            webView.url = url
            webView.didCommit()
            network?.committed()
            adaptiveDarkMode.didCommit(url)
            requestedURL = url
            changed()
        }
        webView.loaded = { [weak self] address, status in
            guard let self, !closed, let url = URL(string: address), url.isWebAddress, status > 0 else { return }
            network?.finished()
            finishedGET = pendingGET
            pendingGET = false
            adaptiveDarkMode.documentReady()
            webView.restorePosition()
            onVisit?(webView.url ?? url)
            Favicons.shared.refresh(from: webView, isPrivate: context.profile.isPrivate)
            changed()
        }
        webView.failed = { [weak self] error, crashed in
            if crashed {
                self?.network?.close()
                self?.onNavigation?()
            }
            self?.fail(error)
        }
        webView.opened = { [weak self] address, background in
            guard let self, webView.window != nil, let url = URL(string: address) else { return }
            guard url.isWebAddress else { requestAppLink(url); return }
            let target = linkTarget(background)
            DispatchQueue.main.async { [weak self] in self?.onOpen?(url, target) }
        }
        webView.popup = { [weak self] address, background in
            guard let self, webView.window != nil else { return nil }
            let target = linkTarget(background)
            if !address.isEmpty && address != "about:blank" {
                guard let url = URL(string: address) else { return nil }
                guard url.isWebAddress else { requestAppLink(url); return nil }
                if target == .beside {
                    DispatchQueue.main.async { [weak self] in self?.onOpen?(url, .beside) }
                    return nil
                }
            }
            return onPopup?(target == .backgroundTab)
        }
        webView.didClose = { [weak self] in
            guard let self, isPopup else { return }
            onClosePopup?()
        }
    }

    private func changed() {
        guard !changePending, !closed else { return }
        changePending = true
        DispatchQueue.main.async { [weak self] in
            self?.changePending = false
            self?.onChange?()
        }
    }

    private func fail(_ error: String) {
        finishedGET = false
        network?.finished(error: WorkspaceError(error))
        message.stringValue = error
        overlay.isHidden = false
        retry.isHidden = requestedURL == nil
        changed()
    }

    func load(_ url: URL) {
        guard !closed, url.isWebAddress else { return }
        requestedURL = url
        guard context.rulesValid else { fail("Check blocking rules in Profiles."); return }
        guard started else { fail("Chromium could not start this page."); return }
        finishedGET = false
        overlay.isHidden = true
        webView.navigate(url.absoluteString)
        onChange?()
    }

    func recordInput(_ event: NSEvent) {
        receivedInput = true
        appLinks.recordInput(event)
        click = nil
        if event.type == .otherMouseDown && event.buttonNumber == 2 { click = (.now, .foregroundTab) }
        let flags = event.modifierFlags
        guard event.type == .leftMouseDown, flags.contains(.command) else { return }
        click = (.now, flags.contains(.option) ? .beside : flags.contains(.shift) ? .foregroundTab : .backgroundTab)
    }

    private func linkTarget(_ background: Bool) -> LinkTarget {
        defer { click = nil }
        if let (time, target) = click, time.duration(to: .now) < .seconds(1) { return target }
        return background ? .backgroundTab : .foregroundTab
    }

    func toggleAdaptiveDarkMode() {
        adaptiveDarkMode.toggle()
        onChange?()
    }

    @objc func reload() {
        if !overlay.isHidden, let requestedURL { load(requestedURL) }
        else if webView.url != nil { webView.reload() }
        else if let requestedURL { load(requestedURL) }
    }

    func find(_ text: String, backwards: Bool = false, completion: @escaping @MainActor (Bool) -> Void) {
        webView.find(text, backwards: backwards, completion: completion)
    }

    func close() {
        guard !closed else { return }
        closed = true
        resetHandlers()
        network?.close()
        webView.close()
        onChange = nil
        onOpen = nil
        onVisit = nil
        onNavigation = nil
        onPopup = nil
        onClosePopup = nil
        onDownload = nil
    }
}

import AppKit

@MainActor
final class BrowserSession: NSObject {
    enum LinkTarget { case backgroundTab, foregroundTab, beside }

    let webView = BrowserView()
    let adaptiveDarkMode: AdaptiveDarkMode
    let context: BrowserContext
    let appLinks = AppLinks()
    var onVisit: ((URL) -> Void)?
    var onNavigation: (() -> Void)?
    var onPopup: ((Bool) -> BrowserView?)?
    var onSiteClose: (() -> Void)?
    private var closeReply: ((Bool) -> Void)?
    private(set) weak var closeWindow: NSWindow?
    var closing: Bool { closeReply != nil }
    var onDownload: (() -> Void)?
    var onExtensionReview: ((String) -> Void)?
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
    private var pendingURL: URL?
    private(set) var retryURL: URL?
    private(set) var finishedGET = false
    private var changePending = false
    private var closed = false
    private var started = false
    private let overlay = NSView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let retry = NSButton(title: "Reload Page", target: nil, action: nil)
    private(set) var requestedURL: URL?

    var currentURL: URL? { retryURL ?? webView.url ?? requestedURL }
    var address: String { currentURL?.absoluteString ?? "" }
    var title: String {
        if retryURL == nil, let title = webView.title, !title.isEmpty { return title }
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
        showBlankPage()
        if let url { load(url) }
    }

    private func showBlankPage() {
        message.stringValue = started ? "Search or enter an address with ⌘L" : "Chromium could not start this page."
        retry.isHidden = true
        overlay.isHidden = isPopup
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
                // Store listing changes via pushState don't get an OnLoadEnd.
                let changedPage = webView.url?.host == url.host && webView.url?.path != url.path
                webView.didChangeAddress(url)
                webView.url = url
                requestedURL = url
                if changedPage { prepareStoreButton(on: url) }
            }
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
            if gesture, method == "GET", !form, reviewStoreRequest(url) { return false }
            pendingURL = url
            pendingGET = method == "GET" && !form
            finishedGET = false
            onNavigation?()
            return true
        }
        webView.committed = { [weak self] address in
            guard let self, !closed else { return }
            // The initial blank document may commit after load() queued a
            // real URL for an asynchronous profile. It is not a navigation.
            if address == "about:blank", webView.url == nil && retryURL == nil { return }
            let url = URL(string: address)
            guard address == "about:blank" || url?.isWebAddress == true else { return }
            receivedInput = false
            click = nil
            appLinks.reset()
            retryURL = nil
            if address == "about:blank" {
                pendingURL = nil
                pendingGET = false
                finishedGET = false
                webView.title = nil
                webView.url = nil
                showBlankPage()
                onNavigation?()
            } else if let url {
                // Check the final destination, including server redirects.
                if !context.profile.askLocation { context.store.revokeLocationGrant(url.absoluteString) }
                overlay.isHidden = true
                webView.url = url
            }
            webView.didCommit()
            adaptiveDarkMode.didCommit(webView.url)
            requestedURL = webView.url
            changed()
        }
        webView.loaded = { [weak self] address, status in
            guard let self, !closed, let url = URL(string: address), url.isWebAddress, status > 0 else { return }
            pendingURL = nil
            finishedGET = pendingGET
            pendingGET = false
            adaptiveDarkMode.documentReady()
            prepareStoreButton(on: url)
            webView.restorePosition()
            onVisit?(webView.url ?? url)
            Favicons.shared.refresh(from: webView, isPrivate: context.profile.isPrivate)
            changed()
        }
        webView.aborted = { [weak self] address in
            guard let self, pendingURL?.absoluteString == address else { return }
            pendingURL = nil
            pendingGET = false
            webView.navigationFailed()
            changed()
        }
        webView.failed = { [weak self] error, address, crashed in
            guard let self, !closed else { return }
            webView.navigationFailed()
            let target = address.flatMap(URL.init(string:))
            // A failed provisional load doesn't change the committed page.
            // Never fabricate a GET for a failed POST or form transaction.
            let canRetry = pendingGET && target?.isWebAddress == true && pendingURL == target
            pendingURL = nil
            pendingGET = false
            if crashed {
                webView.closeDevTools()
                onNavigation?()
                NSAccessibility.post(element: webView, notification: .announcementRequested,
                                     userInfo: [.announcement: error, .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
            if !crashed && !canRetry {
                // Chromium can replace the previous document with its internal
                // error page. Neither the old URL nor a failed POST is a GET
                // we can offer to reload, duplicate or save to the session.
                requestedURL = nil
                webView.url = nil
                webView.title = nil
                adaptiveDarkMode.didCommit(nil)
            }
            fail(error, retry: canRetry ? target : nil)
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
            guard let self, !closed else { return }
            if closing { resolveClose(true) }
            else { onSiteClose?() }
        }
        webView.closeCancelled = { [weak self] in
            guard let self, closing else { return }
            // Continue(false) resumes the renderer asynchronously. Trying
            // another close before its unload reply reaches CEF can coalesce
            // both requests and strand the second one. Round-trip to the
            // renderer without running page JavaScript before allowing retry.
            webView.command("Runtime.getIsolateId") { [weak self] _ in self?.resolveClose(false) }
        }
    }

    /// Return true only if teardown may proceed synchronously. An inactive
    /// pane still needs the workspace window for its beforeunload sheet.
    func tryClose(in window: NSWindow?, deferred: @escaping (Bool) -> Void) -> Bool {
        // An untouched new-tab placeholder has no site to unload. A real
        // popup can host a script-created document even at about:blank.
        if !isPopup && currentURL == nil && !overlay.isHidden { return true }
        closeWindow = window ?? webView.window
        closeReply = deferred
        guard webView.tryCloseBrowser() else { return false }
        closeReply = nil
        closeWindow = nil
        return true
    }

    private func resolveClose(_ accepted: Bool) {
        let reply = closeReply
        closeReply = nil
        closeWindow = nil
        reply?(accepted)
    }

    private func changed() {
        guard !changePending, !closed else { return }
        changePending = true
        DispatchQueue.main.async { [weak self] in
            self?.changePending = false
            self?.onChange?()
        }
    }

    private func fail(_ error: String, retry target: URL? = nil) {
        finishedGET = false
        retryURL = target
        message.stringValue = error
        overlay.isHidden = false
        let canReload = currentURL != nil
        retry.title = canReload ? "Reload Page" : "Go Back"
        retry.action = canReload ? #selector(reload) : #selector(backFromError)
        retry.isHidden = !canReload && !webView.canGoBack
        changed()
    }

    func load(_ url: URL) {
        guard !closed, url.isWebAddress else { return }
        retryURL = nil
        requestedURL = url
        guard context.rulesValid else { fail("Check blocking rules in Profiles.", retry: url); return }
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

    @objc private func backFromError() { webView.goBack() }

    @objc func reload() {
        if let retryURL { load(retryURL) }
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
        webView.close()
        onChange = nil
        onOpen = nil
        onVisit = nil
        onNavigation = nil
        onPopup = nil
        onSiteClose = nil
        closeReply = nil
        closeWindow = nil
        onDownload = nil
        onExtensionReview = nil
    }
}

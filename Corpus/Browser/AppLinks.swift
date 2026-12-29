import AppKit

/// A web page can request a handoff, but only the user can authorize one.
@MainActor
final class AppLinks {
    private var activation: ContinuousClock.Instant?
    private weak var sheet: NSWindow?

    var applicationForURL: (URL) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) }
    var open: @MainActor (URL, URL) async throws -> Void = { url, application in
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        configuration.allowsRunningApplicationSubstitution = false
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: application, configuration: configuration)
    }

    // Require native input in this pane in addition to Chromium’s user gesture.
    func recordInput(_ event: NSEvent) {
        // Return, Space and keypad Enter can all activate a focused control.
        let activationKey = event.type == .keyDown && !event.isARepeat && [36, 49, 76].contains(event.keyCode)
        activation = event.type == .leftMouseDown || activationKey ? .now : nil
    }

    func reset() {
        activation = nil
        if let sheet { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
        sheet = nil
    }

    static func appScheme(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty, scheme.count <= 64,
              url.user == nil, url.password == nil, !url.isFileURL,
              !["http", "https", "ws", "wss", "file", "filesystem", "ftp", "smb", "afp", "nfs",
                "ssh", "telnet", "javascript", "vbscript", "data", "blob", "about", "view-source",
                "applewebdata", "safari-extension", "safari-web-extension", "chrome", "devtools"].contains(scheme),
              !scheme.hasPrefix("chrome-"),
              !scheme.hasPrefix("webkit-"), !scheme.hasPrefix("x-webkit-"), !scheme.hasPrefix("x-apple") else { return nil }
        return scheme
    }

    func consumeActivation(within interval: Duration = .seconds(2)) -> Bool {
        guard let activation, activation.duration(to: .now) <= interval else { return false }
        self.activation = nil
        return true
    }

    func request(_ url: URL, in view: BrowserView) {
        guard let scheme = Self.appScheme(for: url), let window = view.window,
              let page = view.url, let host = page.host, BrowserPrompts.allowRequest(page, in: view),
              consumeActivation() else { return }

        // The callback may contain a sign-in code. Never display it, log it or
        // include it in a lookup, and send it only to the app the user approved.
        guard let lookup = URL(string: "\(scheme)://"), let application = applicationForURL(lookup),
              Bundle(url: application)?.bundleIdentifier != Bundle.main.bundleIdentifier else {
            showError("No application is available to open \(scheme): links.", in: window)
            return
        }
        let name = application.deletingPathExtension().lastPathComponent
        let alert = NSAlert()
        alert.messageText = "Open \(name)?"
        alert.informativeText = "\(host) wants to open a \(scheme): link in \(name). The full link will be shared with the app outside CorpusLab."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Open")
        sheet = alert.window
        alert.beginSheetModal(for: window) { [weak self, weak view, weak window] response in
            guard response == .alertSecondButtonReturn else { return }
            Task { [weak self, weak view, weak window] in
                guard let self, let view, let window, view.window === window, window.isVisible,
                      self.sheet === alert.window, view.url == page, !view.isHiddenOrHasHiddenAncestor else { return }
                self.sheet = nil
                do { try await self.open(url, application) }
                catch {
                    if view.window === window, view.url == page, BrowserPrompts.canPrompt(window) {
                        self.showError("Could not open \(name).", in: window)
                    }
                }
            }
        }
    }

    private func showError(_ message: String, in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        sheet = alert.window
        alert.beginSheetModal(for: window, completionHandler: nil)
    }
}

extension BrowserSession {
    // The bridge calls this only for top-level, user-initiated GETs.
    func requestAppLink(_ url: URL) {
        appLinks.request(url, in: webView)
    }
}

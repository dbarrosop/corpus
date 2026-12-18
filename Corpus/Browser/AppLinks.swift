import AppKit
import WebKit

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

    // JavaScript buttons that assign location appear as .other, not .linkActivated.
    // Require a recent native click or activation key in this pane for either path.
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
                "applewebdata", "safari-extension", "safari-web-extension", "chrome-extension"].contains(scheme),
              !scheme.hasPrefix("webkit-"), !scheme.hasPrefix("x-webkit-"), !scheme.hasPrefix("x-apple") else { return nil }
        return scheme
    }

    func request(_ url: URL, action: WKNavigationAction, in view: WKWebView) {
        let frame = action.sourceFrame
        guard let activation, activation.duration(to: .now) <= .seconds(2),
              action.navigationType == .linkActivated || action.navigationType == .other,
              action.targetFrame?.isMainFrame != false, !action.shouldPerformDownload,
              action.request.httpMethod == "GET", let scheme = Self.appScheme(for: url),
              let window = view.window, !window.isMiniaturized, !view.isHiddenOrHasHiddenAncestor,
              BrowserPrompts.allowRequest(frame.securityOrigin, frame: frame, in: view),
              let page = view.url, let host = page.host else { return }
        self.activation = nil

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
        alert.informativeText = "\(host) wants to open a \(scheme): link in \(name). The full link will be shared with the app outside Corpus."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Open")
        sheet = alert.window
        alert.beginSheetModal(for: window) { [weak self, weak view, weak window] response in
            guard response == .alertSecondButtonReturn else { return }
            Task { [weak self, weak view, weak window] in
                guard let self, let view, let window, view.window === window, window.isVisible,
                      view.url == page, view.navigationDelegate != nil else { return }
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

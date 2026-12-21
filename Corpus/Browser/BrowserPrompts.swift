import AppKit
import WebKit

@MainActor
enum BrowserPrompts {
    static func canPrompt(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return window.isVisible && window.attachedSheet == nil
    }

    static func authenticate(_ challenge: URLAuthenticationChallenge, window: NSWindow?) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        let method = space.authenticationMethod
        guard method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest else {
            // In particular, do not manufacture a credential from serverTrust.
            return (.performDefaultHandling, nil)
        }
        guard let window, canPrompt(window), challenge.previousFailureCount < 3,
              space.protocol == "https" || isLoopback(space.host) else {
            return (.cancelAuthenticationChallenge, nil)
        }
        let prompt = NSAlert()
        prompt.messageText = "Sign in to \(space.protocol ?? "")://\(space.host):\(space.port)"
        prompt.informativeText = challenge.previousFailureCount == 0
            ? "This site requires HTTP authentication. Corpus will not save your password."
            : "Authentication failed. Check your username and password."
        let user = NSTextField()
        user.placeholderString = "Username"
        let password = NSSecureTextField()
        password.placeholderString = "Password"
        let fields = NSStackView(views: [user, password])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.frame = NSRect(x: 0, y: 0, width: 300, height: 58)
        user.widthAnchor.constraint(equalToConstant: 300).isActive = true
        password.widthAnchor.constraint(equalToConstant: 300).isActive = true
        user.nextKeyView = password
        prompt.accessoryView = fields
        prompt.addButton(withTitle: "Sign In")
        prompt.addButton(withTitle: "Cancel")
        prompt.window.initialFirstResponder = user
        guard await prompt.beginSheetModal(for: window) == .alertFirstButtonReturn else {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(user: user.stringValue, password: password.stringValue, persistence: .none))
    }

    static func isLoopback(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
    }

    static func confirmChatGPT(_ pages: [URL]) -> Bool {
        let alert = NSAlert()
        alert.messageText = pages.count == 1 ? "Share this URL with ChatGPT?" : "Share \(pages.count) URLs with ChatGPT?"
        alert.informativeText = "ChatGPT will receive each full address, which may contain private information. "
            + "Corpus won’t send the page contents."
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 380, height: 44 * min(pages.count, 5))
        guard let addresses = scroll.documentView as? NSTextView else { return false }
        addresses.isEditable = false
        addresses.font = .systemFont(ofSize: 12)
        addresses.string = pages.map(\.absoluteString).joined(separator: "\n\n")
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: pages.count == 1 ? "Share URL" : "Share URLs")
        return alert.runModal() == .alertSecondButtonReturn
    }

    static func allowRequest(_ origin: WKSecurityOrigin, frame: WKFrameInfo, in view: WKWebView) -> Bool {
        guard canPrompt(view.window), frame.isMainFrame, let url = view.url, url.isWebAddress,
              origin.protocol == url.scheme, origin.host == url.host,
              origin.protocol == "https" || isLoopback(origin.host) else { return false }
        let defaultPort = origin.protocol == "https" ? 443 : 80
        return (url.port ?? defaultPort) == (origin.port == 0 ? defaultPort : origin.port)
    }

    static func scriptDialog(_ message: String, frame: WKFrameInfo) -> NSAlert {
        let alert = NSAlert()
        let origin = frame.securityOrigin
        alert.messageText = origin.host.isEmpty ? "Web page" : "\(origin.protocol)://\(origin.host) says"
        alert.informativeText = String(message.prefix(2000))
        alert.addButton(withTitle: "OK")
        return alert
    }
}

extension BrowserSession {
    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await BrowserPrompts.authenticate(challenge, window: webView.window)
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        guard BrowserPrompts.allowRequest(origin, frame: frame, in: webView) else { return .deny }
        let settings = context.profile
        switch type {
        case .camera: return settings.askCamera ? .prompt : .deny
        case .microphone: return settings.askMicrophone ? .prompt : .deny
        case .cameraAndMicrophone: return settings.askCamera && settings.askMicrophone ? .prompt : .deny
        @unknown default: return .deny
        }
    }

    #if compiler(>=6.4)
    @available(macOS 27, *)
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo) async -> WKPermissionDecision {
        context.profile.askLocation && BrowserPrompts.allowRequest(origin, frame: frame, in: webView) ? .prompt : .deny
    }
    #endif

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        guard let window = webView.window, BrowserPrompts.canPrompt(window) else { return nil }
        let panel = NSOpenPanel()
        panel.message = "Choose files to share with \(frame.securityOrigin.host)"
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = !parameters.allowsDirectories
        guard await panel.beginSheetModal(for: window) == .OK else { return nil }
        return panel.urls
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        guard let window = webView.window, BrowserPrompts.canPrompt(window) else { return }
        _ = await BrowserPrompts.scriptDialog(message, frame: frame).beginSheetModal(for: window)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard let window = webView.window, BrowserPrompts.canPrompt(window) else { return false }
        let prompt = BrowserPrompts.scriptDialog(message, frame: frame)
        prompt.addButton(withTitle: "Cancel")
        return await prompt.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt message: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        guard let window = webView.window, BrowserPrompts.canPrompt(window) else { return nil }
        let prompt = BrowserPrompts.scriptDialog(message, frame: frame)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = defaultText ?? ""
        prompt.accessoryView = field
        prompt.window.initialFirstResponder = field
        prompt.addButton(withTitle: "Cancel")
        guard await prompt.beginSheetModal(for: window) == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }
}

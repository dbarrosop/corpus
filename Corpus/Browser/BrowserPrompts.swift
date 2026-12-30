import AppKit
import AVFoundation
import CoreLocation
import UniformTypeIdentifiers

@MainActor
final class BrowserPrompts {
    private weak var session: BrowserSession?
    private weak var sheet: NSWindow?
    private var permission: SitePermission?
    private var authServer = ""
    private var attempts = 0

    init(_ session: BrowserSession) { self.session = session }

    static func canPrompt(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && window.attachedSheet == nil
    }

    private var window: NSWindow? {
        guard let view = session?.webView, !view.isHiddenOrHasHiddenAncestor,
              Self.canPrompt(view.window), permission == nil else { return nil }
        return view.window
    }

    func reset() {
        attempts = 0
        permission?.finish(.dismiss)
        if let sheet { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
        sheet = nil
    }

    func authenticate(_ address: String, host: String, port: Int, reply: @escaping ChromiumAuthReply) {
        guard let window, let url = URL(string: address), url.isWebAddress,
              let scheme = url.scheme, let server = url.host,
              server == host || server == "[\(host)]", (url.port ?? (scheme == "https" ? 443 : 80)) == port,
              scheme == "https" || Self.isLoopback(host) else { return reply(nil, nil) }
        let authority = "\(scheme)://\(server):\(port)"
        if authServer != authority { attempts = 0; authServer = authority }
        guard attempts < 3 else { return reply(nil, nil) }
        let prompt = NSAlert()
        prompt.messageText = "Sign in to \(authority)"
        prompt.informativeText = attempts == 0
            ? "This site requires HTTP authentication. CorpusLab will not save your password."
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
        sheet = prompt.window
        prompt.beginSheetModal(for: window) { [weak self, weak window] response in
            guard let self, self.sheet === prompt.window, response == .alertFirstButtonReturn,
                  let window, self.session?.webView.window === window else { return reply(nil, nil) }
            self.attempts += 1
            reply(user.stringValue, password.stringValue)
        }
    }

    static func isLoopback(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
    }

    static func confirmChatGPT(_ pages: [URL]) -> Bool {
        let alert = NSAlert()
        alert.messageText = pages.count == 1 ? "Share this URL with ChatGPT?" : "Share \(pages.count) URLs with ChatGPT?"
        alert.informativeText = "ChatGPT will receive each full address, which may contain private information. "
            + "CorpusLab won’t send the page contents."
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

    static func allowRequest(_ origin: URL, in view: BrowserView) -> Bool {
        guard canPrompt(view.window), !view.isHiddenOrHasHiddenAncestor,
              let url = view.url, url.isWebAddress, origin.isWebAddress,
              let host = origin.host, origin.scheme == url.scheme, host == url.host,
              origin.scheme == "https" || isLoopback(host) else { return false }
        let defaultPort = origin.scheme == "https" ? 443 : 80
        return (url.port ?? defaultPort) == (origin.port ?? defaultPort)
    }

    func requestPermission(_ address: String, access: ChromiumPermission, id: UInt64,
                           reply: @escaping ChromiumPermissionReply) {
        guard let session, let window, let origin = URL(string: address), let page = session.webView.url else {
            return reply(.dismiss)
        }
        let request = SitePermission(session: session, origin: origin, page: page, access: access, id: id) {
            [weak self] decision in
            self?.permission = nil
            reply(decision)
        }
        guard request.isAllowed, let host = origin.host else { return reply(.dismiss) }
        let prompt = NSAlert()
        let resource: String
        switch access {
        case .camera: resource = "camera"
        case .microphone: resource = "microphone"
        case [.camera, .microphone]: resource = "camera and microphone"
        case .location: resource = "location"
        default: return reply(.dismiss)
        }
        let site = origin.port.map { "\(host):\($0)" } ?? host
        prompt.messageText = "Allow \(site) to access your \(resource)?"
        prompt.addButton(withTitle: "Don’t Allow")
        prompt.addButton(withTitle: "Allow")
        sheet = prompt.window
        permission = request
        prompt.beginSheetModal(for: window) { [weak request] response in
            guard let request else { return }
            if response == .alertSecondButtonReturn { request.requestSystemAccess() }
            else { request.finish(response == .alertFirstButtonReturn ? .deny : .dismiss) }
        }
    }

    func dismissPermission(_ id: UInt64) {
        guard let permission, permission.access == .location, permission.id == id else { return }
        // Chromium has already withdrawn the request, e.g. during navigation.
        permission.withdraw()
        self.permission = nil
        if let sheet { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
    }

    func chooseFiles(_ multiple: Bool, directories: Bool, filters: [String], reply: @escaping ChromiumFilesReply) {
        guard let window, let page = session?.webView.url, page.isWebAddress else { return reply([]) }
        let panel = NSOpenPanel()
        // CEF does not identify the requesting frame. Don't attribute an iframe's upload to its parent.
        panel.message = directories ? "Choose a folder to share with this page" : "Choose files to share with this page"
        panel.allowsMultipleSelection = multiple
        panel.canChooseDirectories = directories
        panel.canChooseFiles = !directories
        if !directories {
            panel.allowedContentTypes = filters.compactMap { filter in
                switch filter {
                case "image/*": .image
                case "audio/*": .audio
                case "video/*": .movie
                default: filter.hasPrefix(".") ? UTType(filenameExtension: String(filter.dropFirst())) : UTType(mimeType: filter)
                }
            }
        }
        sheet = panel
        panel.beginSheetModal(for: window) { [weak self, weak window] response in
            guard let self, let window, response == .OK, self.sheet === panel,
                  let view = self.session?.webView, view.window === window, !view.isHiddenOrHasHiddenAncestor,
                  view.url == page else { return reply([]) }
            reply(panel.urls.map(\.path))
        }
    }

    func scriptDialog(_ kind: ChromiumDialog, origin: String, message: String, initial: String,
                      reply: @escaping ChromiumDialogReply) {
        let leaving = kind == .leave || kind == .reload
        if leaving, let session {
            let profile = session.context.profile
            if (session.webView.capturingCamera && !profile.askCamera)
                || (session.webView.capturingMicrophone && !profile.askMicrophone) {
                return reply(true, "") // Don't let beforeunload prevent capture revocation.
            }
        }
        let owner: NSWindow?
        if kind == .leave, let session, session.closing {
            owner = session.closeWindow
            if owner?.isMiniaturized == true { owner?.deminiaturize(nil) }
            // Never silently approve a destructive close behind another sheet.
            guard Self.canPrompt(owner) else { return reply(false, "") }
        } else {
            owner = window
        }
        guard let window = owner else { return reply(leaving, "") }
        let prompt = NSAlert()
        let source = origin.isEmpty ? "Web page" : origin
        prompt.messageText = leaving ? "\(kind == .reload ? "Reload" : "Leave") \(source)?" : "\(source) says"
        prompt.informativeText = leaving ? "Changes you made may not be saved." : String(message.prefix(2000))
        prompt.addButton(withTitle: leaving ? (kind == .reload ? "Reload" : "Leave") : "OK")
        if kind != .alert { prompt.addButton(withTitle: "Cancel") }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        if kind == .prompt {
            field.stringValue = initial
            prompt.accessoryView = field
            prompt.window.initialFirstResponder = field
        }
        sheet = prompt.window
        prompt.beginSheetModal(for: window) { [weak self] response in
            let accepted = self?.sheet === prompt.window && response == .alertFirstButtonReturn
            reply(accepted, accepted ? field.stringValue : "")
        }
    }
}

/// The site, profile and foreground window must still match after both the sheet
/// and macOS privacy prompts. A closed tab must not hold a CEF callback open.
@MainActor
private final class SitePermission: NSObject, @preconcurrency CLLocationManagerDelegate {
    private weak var session: BrowserSession?
    private weak var window: NSWindow?
    private let origin: URL
    private let page: URL
    let access: ChromiumPermission
    let id: UInt64
    private var reply: ChromiumPermissionReply?
    private var location: CLLocationManager?

    init(session: BrowserSession, origin: URL, page: URL, access: ChromiumPermission, id: UInt64,
         reply: @escaping ChromiumPermissionReply) {
        self.session = session
        window = session.webView.window
        self.origin = origin
        self.page = page
        self.access = access
        self.id = id
        self.reply = reply
    }

    var isAllowed: Bool {
        guard reply != nil, let session, let window, window.isKeyWindow, NSApp.isActive,
              session.webView.window === window, session.webView.url == page,
              BrowserPrompts.allowRequest(origin, in: session.webView) else { return false }
        let profile = session.context.profile
        return (!access.contains(.camera) || profile.askCamera)
            && (!access.contains(.microphone) || profile.askMicrophone)
            && (!access.contains(.location) || profile.askLocation)
    }

    func requestSystemAccess() {
        Task {
            guard isAllowed else { return finish(.dismiss) }
            if access == .location {
                let manager = CLLocationManager()
                location = manager
                manager.delegate = self
                if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
                else { locationManagerDidChangeAuthorization(manager) }
                return
            }
            if access.contains(.camera) {
                guard await AVCaptureDevice.requestAccess(for: .video), isAllowed else { return finish(.dismiss) }
            }
            if access.contains(.microphone) {
                guard await AVCaptureDevice.requestAccess(for: .audio) else { return finish(.dismiss) }
            }
            finish(isAllowed ? .allow : .dismiss)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager.authorizationStatus != .notDetermined else { return }
        finish(manager.authorizationStatus == .authorizedAlways && isAllowed ? .allow : .dismiss)
    }

    func withdraw() {
        reply = nil
        location?.delegate = nil
        location = nil
    }

    func finish(_ decision: ChromiumPermissionDecision) {
        let completion = reply
        withdraw()
        completion?(decision)
    }
}

extension BrowserSession {
    func installHandlers() {
        let prompts = BrowserPrompts(self)
        webView.authenticate = prompts.authenticate
        webView.requestPermission = prompts.requestPermission
        webView.dismissPermission = prompts.dismissPermission
        webView.chooseFiles = prompts.chooseFiles
        webView.scriptDialog = prompts.scriptDialog
        webView.resetDialogs = prompts.reset
        webView.captureChanged = { [weak self] in
            guard let self else { return }
            stopCapture(camera: !context.profile.askCamera, microphone: !context.profile.askMicrophone)
        }
        webView.beginDownload = { [weak self] transfer, name, source, mimeType in
            guard let self, webView.window != nil else { return transfer.cancel() }
            if let url = URL(string: source), reviewStoreRequest(url, filename: name, mimeType: mimeType) {
                return transfer.cancel()
            }
            context.downloads.start(transfer, suggestedFilename: name)
            onDownload?()
        }
    }

    func resetHandlers() {
        appLinks.reset()
        webView.resetDialogs?()
        webView.resetDialogs = nil
        webView.authenticate = nil
        webView.requestPermission = nil
        webView.dismissPermission = nil
        webView.chooseFiles = nil
        webView.scriptDialog = nil
        webView.captureChanged = nil
        webView.beginDownload = nil
    }

    func stopCapture(camera: Bool, microphone: Bool) {
        // CEF reports device use but has no per-track stop API. Unload the
        // capturing document only if an active device was disabled.
        if (camera && webView.capturingCamera) || (microphone && webView.capturingMicrophone) {
            webView.reload()
        }
    }
}

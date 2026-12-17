import AppKit
import WebKit

/// Only live WebKit views from this profile appear in its virtual window.
/// Never hand out WorkspaceController, shell panes or another profile's tabs.
@available(macOS 15.4, *)
@MainActor
final class ExtensionWindow: NSObject, WKWebExtensionWindow {
    var panes: [ExtensionTab] = []
    weak var active: ExtensionTab?

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { panes }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { active }

    func tab(_ view: WKWebView) -> ExtensionTab? { panes.first { $0.view === view } }
}

@available(macOS 15.4, *)
@MainActor
final class ExtensionTab: NSObject, WKWebExtensionTab {
    weak var view: WKWebView?
    weak var owner: ExtensionWindow?
    private var lastURL: URL?
    private var lastTitle: String?
    private var loading = false

    func changes(in view: WKWebView) -> WKWebExtension.TabChangedProperties {
        var changed: WKWebExtension.TabChangedProperties = []
        if lastURL != view.url { lastURL = view.url; changed.insert(.URL) }
        if lastTitle != view.title { lastTitle = view.title; changed.insert(.title) }
        if loading != view.isLoading { loading = view.isLoading; changed.insert(.loading) }
        return changed
    }

    init(view: WKWebView, owner: ExtensionWindow) {
        self.view = view
        self.owner = owner
    }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { owner }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { owner?.panes.firstIndex(of: self) ?? NSNotFound }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { view }
    func isSelected(for context: WKWebExtensionContext) -> Bool { owner?.active === self }
}

@available(macOS 15.4, *)
extension ExtensionHost: WKWebExtensionControllerDelegate, NSWindowDelegate {
    func opened(_ view: WKWebView) {
        guard view.configuration.webExtensionController === controller, window.tab(view) == nil else { return }
        let tab = ExtensionTab(view: view, owner: window)
        window.panes.append(tab)
        if window.panes.count == 1 { controller.didOpenWindow(window) }
        else { controller.didOpenTab(tab) }
    }

    func changed(_ view: WKWebView) {
        guard let tab = window.tab(view) else { return }
        let changes = tab.changes(in: view)
        if !changes.isEmpty { controller.didChangeTabProperties(changes, for: tab) }
    }

    func focus(_ view: WKWebView?) {
        let next = view.flatMap(window.tab)
        let previous = window.active
        guard previous !== next else { return }
        if next == nil { dismissExtensionUI() } else { dismissPopup() }
        window.active = next
        if let next {
            controller.didFocusWindow(window)
            controller.didActivateTab(next, previousActiveTab: previous)
        } else { controller.didFocusWindow(nil) }
    }

    func closed(_ view: WKWebView) {
        guard let tab = window.tab(view) else { return }
        if window.active === tab { focus(nil) }
        window.panes.removeAll { $0 === tab }
        controller.didCloseTab(tab, windowIsClosing: window.panes.isEmpty)
        if window.panes.isEmpty { controller.didCloseWindow(window) }
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openWindowsFor context: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        window.panes.isEmpty ? [] : [window]
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                focusedWindowFor context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        window.active == nil ? nil : window
    }

    // WebKit denies unhandled runtime permission prompts. Native messaging
    // is different: it can route to the .appex handler without these methods.
    func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any,
                                toApplicationWithIdentifier identifier: String?, for context: WKWebExtensionContext,
                                replyHandler: @escaping (Any?, Error?) -> Void) {
        replyHandler(nil, WorkspaceError("Native messaging is disabled."))
    }

    func webExtensionController(_ controller: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
                                for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        completionHandler(WorkspaceError("Native messaging is disabled."))
    }

    static func isProtonAccountURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == "account.proton.me"
            && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for context: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, Error?) -> Void) {
        guard controller === self.controller, context.isLoaded, window.active != nil,
              packages.contains(where: { $0.installation.isProtonPass && loaded[$0.id] === context }),
              let url = configuration.url else {
            completionHandler(nil, WorkspaceError("Extension tab creation is unavailable."))
            return
        }
        if controller.extensionContext(for: url) === context {
            // Proton opens its settings as an extension URL via tabs.create().
            // Keep it out of normal tabs, session history and developer tools.
            showExtensionPage(url, in: context)
            completionHandler(nil, nil)
        } else if Self.isProtonAccountURL(url), let view = openAccountTab?(url), let tab = window.tab(view) {
            completionHandler(tab, nil)
        } else {
            completionHandler(nil, WorkspaceError("Only Proton account pages can open in this profile."))
        }
    }

    func prepareAction(_ id: String, for tab: ExtensionTab) async throws -> WKWebExtensionContext? {
        guard let context = loaded[id], window.active === tab else { return nil }
        // On cold startup WebKit can terminate the popup's web process if
        // Proton navigates it before its background worker has finished loading.
        if context.webExtension.hasBackgroundContent,
           packages.contains(where: { $0.id == id && $0.installation.isProtonPass }) {
            try await context.loadBackgroundContent()
        }
        guard loaded[id] === context, context.isLoaded, window.active === tab else { return nil }
        return context
    }

    func performAction(_ id: String) async throws {
        guard let tab = window.active, tab.view?.window?.isKeyWindow == true,
              let context = try await prepareAction(id, for: tab), tab.view?.window?.isKeyWindow == true,
              let action = context.action(for: tab), action.isEnabled else { return }
        dismissPopup()
        if action.presentsPopup { pendingAction = context }
        context.performAction(for: tab)
    }

    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        defer { pendingAction = nil }
        guard pendingAction === context, context.isLoaded,
              let view = window.active?.view, view.window?.isKeyWindow == true,
              let popover = action.popupPopover else {
            completionHandler(WorkspaceError("Open the extension from the active browser tab."))
            return
        }
        popup = popover
        popover.behavior = .transient
        popover.show(relativeTo: NSRect(x: view.bounds.midX, y: view.isFlipped ? 0 : view.bounds.maxY, width: 1, height: 1),
                     of: view, preferredEdge: .maxY)
        completionHandler(nil)
    }

    func showOptions(_ id: String) {
        guard let context = loaded[id], let url = context.optionsPageURL else { return }
        showExtensionPage(url, in: context)
    }

    private func showExtensionPage(_ url: URL, in context: WKWebExtensionContext) {
        guard let configuration = context.webViewConfiguration else { return }
        dismissExtensionUI()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = "Extension — \(context.webExtension.displayName ?? context.uniqueIdentifier)"
        panel.isReleasedWhenClosed = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        panel.contentView = view
        panel.delegate = self
        optionsPanel = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        view.load(URLRequest(url: url))
    }

    func windowWillClose(_ notification: Notification) {
        if let panel = notification.object as? NSPanel, panel === optionsPanel {
            panel.contentView = nil
            optionsPanel = nil
        }
    }

    private func dismissPopup() {
        pendingAction = nil
        popup?.close()
        popup = nil
    }

    func dismissExtensionUI() {
        dismissPopup()
        optionsPanel?.close()
        optionsPanel = nil
    }
}

import AppKit
import SwiftUI
import WebKit

extension WorkspaceController {
    private func needsChatGPTConfirmation(_ page: URL) -> Bool {
        profile.isPrivate || page.restorationAddress != page || BrowserPrompts.isLoopback(page.host ?? "")
    }

    struct ChatGPTPage: Equatable {
        let tab: UUID
        let pane: UUID
        let url: URL
    }

    func chatGPTPages(in tabs: [Tab]) -> [ChatGPTPage] {
        tabs.compactMap { tab in
            guard let page = browserAddress(for: tab.current), page.isWebAddress else { return nil }
            return ChatGPTPage(tab: tab.id, pane: tab.focus, url: page)
        }
    }

    func explainTabsInChatGPT(_ ids: Set<UUID>, confirm: @MainActor ([URL]) -> Bool = BrowserPrompts.confirmChatGPT) -> Bool {
        let pages = chatGPTPages(in: session.tabs(matching: ids))
        guard !pages.isEmpty else { return false }
        let urls = pages.map(\.url)
        if urls.contains(where: needsChatGPTConfirmation) {
            guard confirm(urls), chatGPTPages(in: session.tabs(matching: ids)) == pages else { return false }
        }
        var links: [UUID: URL] = [:]
        for page in pages {
            guard let link = Address.chatGPTExplanation(for: page.url) else { return false }
            links[page.tab] = link
        }
        openBrowserSplits(links)
        return true
    }

    func explainInChatGPT(_ id: UUID, confirm: @MainActor (URL) -> Bool = { BrowserPrompts.confirmChatGPT([$0]) }) {
        func sourceURL() -> URL? {
            guard let (group, tab) = session.location(of: id) else { return nil }
            let workspace = session.workspaces[group]
            guard workspace.effectiveProfileID == profile.id, let pane = workspace.tabs[tab].root.pane(id) else { return nil }
            return browserAddress(for: pane)
        }

        guard let page = sourceURL(), let link = Address.chatGPTExplanation(for: page) else { return }
        // Query strings, fragments and sign-in links can carry credentials.
        // Recheck the page after the confirmation's nested event loop.
        if needsChatGPTConfirmation(page) {
            guard confirm(page), sourceURL() == page else { return }
        }
        if session.tab?.focus != id { selectPane(id) }
        openLink(link, beside: .right)
    }
}

extension WorkspaceWindowController {
    @objc func findInPage() {
        guard let browser = model.browser else { return }
        window?.makeKeyAndOrderFront(nil)
        if developerPanel?.mode == .maximized { developerPanel?.restore() }
        workspace.findBar.show(browser)
    }
    @objc func findNext() { repeatFind(backwards: false) }
    @objc func findPrevious() { repeatFind(backwards: true) }

    private func repeatFind(backwards: Bool) {
        if workspace.findBar.isHidden { findInPage() }
        else { workspace.findBar.search(backwards: backwards) }
    }

    @objc func toggleBookmark() {
        let profile = model.profile
        guard !profile.isPrivate, let url = model.browser?.webView.url?.restorationAddress else { return }
        if let saved = model.library.bookmark(url, in: profile) {
            model.library.remove(saved)
        } else {
            guard let name = NamePrompt.ask("Bookmark \(url.absoluteString)", value: url.host ?? "", accept: "Save") else { return }
            model.library.add(url, kind: .bookmark, in: profile, label: name.isEmpty ? nil : name)
        }
        model.onUpdate?(.status)
    }

    @objc func showPrivate() { model.activateProfile(.ephemeral) }
    @objc func showProfiles() { showLibrary(.profiles) }
    @objc func showBookmarks() { showLibrary(.bookmarks) }
    @objc func showHistory() { showLibrary(.history) }
    @objc func showDownloads() { showLibrary(.downloads) }

    func showLibrary(_ section: LibrarySection, focus: Bool = true) {
        let panel = libraryPanel ?? makePanel(title: "Browser Library", size: NSSize(width: 520, height: 560))
        libraryPanel = panel
        let view = BrowserLibraryView(model: model, close: { [weak panel, weak self] in
            panel?.orderOut(nil)
            self?.window?.makeKeyAndOrderFront(nil)
        }, section: section)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.minSize]
        panel.contentView = host
        if focus { panel.makeKeyAndOrderFront(nil) }
        else { panel.orderFront(nil) }
    }

    func makePanel(title: String, size: NSSize) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = title
        panel.center()
        return panel
    }

    @objc func toggleInspection() {
        guard let web = model.browser?.webView else { return }
        if web.isInspectable { web.isInspectable = false; return }
        let alert = NSAlert()
        alert.messageText = "Allow Safari Web Inspector for this pane?"
        alert.informativeText = "Inspector can read and modify this page. In Safari, enable developer features under Settings → Advanced, then choose Develop → this Mac → Corpus. This pane stays inspectable until you disable it or close it."
        alert.addButton(withTitle: "Allow Inspection")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { web.isInspectable = true }
    }

    @objc func showDOM() {
        guard let web = model.browser?.webView else { return }
        let script = "document.documentElement.outerHTML"
        web.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self, weak web] result in
            guard let self, let web, model.browser?.webView === web else { return }
            guard case .success(let value) = result, let text = value as? String else {
                NSSound.beep()
                return
            }
            let panel = makePanel(title: "Page DOM · \(web.url?.host ?? "Page")", size: NSSize(width: 820, height: 600))
            let scroll = NSTextView.scrollableTextView()
            guard let source = scroll.documentView as? NSTextView else { return }
            source.isEditable = false
            source.isRichText = false
            source.usesFindBar = true
            source.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            source.string = text
            panel.contentView = scroll
            sourcePanel?.close()
            sourcePanel = panel
            panel.makeKeyAndOrderFront(nil)
        }
    }
}

import AppKit
import SwiftUI
import WebKit

extension WorkspaceWindowController {
    @objc func findInPage() {
        guard let browser = model.browser else { return }
        window?.makeKeyAndOrderFront(nil)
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

    private func makePanel(title: String, size: NSSize) -> NSPanel {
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
        // Read a bounded snapshot in an isolated content world. This is a
        // text viewer, not a JavaScript console or a native message bridge.
        let script = "document.documentElement.outerHTML.slice(0, 2000000)"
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

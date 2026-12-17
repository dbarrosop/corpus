import AppKit
import WebKit

@MainActor
final class NavigationToolbar: NSObject, NSToolbarDelegate, NSTextFieldDelegate {
    private let model: WorkspaceController
    private let field = NSTextField()
    private let suggestions = AddressSuggestions()
    private let progress = NSProgressIndicator()
    private let bar = NSToolbar(identifier: "Corpus.Navigation")
    private let back = NSToolbarItem(itemIdentifier: .init("Back"))
    private let forward = NSToolbarItem(itemIdentifier: .init("Forward"))
    private let refresh = NSToolbarItem(itemIdentifier: .init("Refresh"))
    private let address = NSToolbarItem(itemIdentifier: .init("Address"))
    private let sidebar = NSToolbarItem(itemIdentifier: .init("Sidebar"))
    private let split = NSMenuToolbarItem(itemIdentifier: .init("Split"))
    private let bookmark = NSToolbarItem(itemIdentifier: .init("Bookmark"))
    private let library = NSToolbarItem(itemIdentifier: .init("Library"))
    private let downloads = NSToolbarItem(itemIdentifier: .init("Downloads"))
    var openLibrary: ((LibrarySection) -> Void)?
    var onBookmark: (() -> Void)?
    private var items: [NSToolbarItem] { [sidebar, back, forward, refresh, address, bookmark, library, downloads, split] }

    init(model: WorkspaceController) {
        self.model = model
        super.init()
        configure(sidebar, "sidebar.left", "Toggle Sidebar", #selector(toggleSidebar))
        configure(back, "chevron.left", "Back", #selector(goBack))
        configure(forward, "chevron.right", "Forward", #selector(goForward))
        configure(refresh, "arrow.clockwise", "Reload", #selector(reloadOrStop))
        configure(split, "rectangle.split.2x1", "Split Pane", nil)
        configure(bookmark, "star", "Bookmark Page", #selector(saveBookmark))
        configure(library, "books.vertical", "Browser Library", #selector(showLibrary))
        configure(downloads, "arrow.down.circle", "Downloads", #selector(showDownloads))
        split.showsIndicator = true
        let menu = NSMenu()
        for (index, label) in ["Browser Right", "Browser Below", "Terminal Right", "Terminal Below"].enumerated() {
            if index == 2 { menu.addItem(.separator()) }
            let item = menu.addItem(withTitle: label, action: #selector(splitPane(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
        }
        split.menu = menu

        suggestions.onChoose = { [weak self] url in self?.navigate(to: url) }
        field.placeholderString = "Search or enter an address"
        field.bezelStyle = .roundedBezel
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.usesSingleLineMode = true
        field.target = self
        field.action = #selector(submit)
        field.delegate = self
        field.setAccessibilityLabel("Address and search")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        progress.setAccessibilityLabel("Page loading progress")
        progress.isIndeterminate = false
        progress.style = .bar
        progress.controlSize = .mini
        progress.maxValue = 1
        progress.isHidden = true
        let container = NSView()
        container.addSubview(field)
        container.addSubview(progress)
        field.translatesAutoresizingMaskIntoConstraints = false
        progress.translatesAutoresizingMaskIntoConstraints = false
        let preferred = container.widthAnchor.constraint(equalToConstant: 680)
        preferred.priority = .defaultLow
        NSLayoutConstraint.activate([
            preferred, container.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
            container.heightAnchor.constraint(equalToConstant: 28),
            field.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            field.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            progress.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            progress.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            progress.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            progress.heightAnchor.constraint(equalToConstant: 2)
        ])
        address.view = container
        address.label = "Address"
        address.visibilityPriority = .high
        bar.displayMode = .iconOnly
        bar.delegate = self
    }

    private func configure(_ item: NSToolbarItem, _ icon: String, _ label: String, _ action: Selector?) {
        item.label = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
        item.target = self
        item.action = action
        item.autovalidates = false
        item.isBordered = true
    }

    func attach(to window: NSWindow) {
        window.titleVisibility = .hidden
        window.toolbarStyle = .unifiedCompact
        window.toolbar = bar
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        items.map(\.itemIdentifier) + [.flexibleSpace]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [sidebar.itemIdentifier, back.itemIdentifier, forward.itemIdentifier, refresh.itemIdentifier,
         .flexibleSpace, address.itemIdentifier, .flexibleSpace, bookmark.itemIdentifier, library.itemIdentifier,
         downloads.itemIdentifier, split.itemIdentifier]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        items.first { $0.itemIdentifier == id }
    }

    func update(forceAddress: Bool = false) {
        let session = model.browser
        let loading = session?.webView.isLoading == true
        let url = session?.webView.url
        let saved = url.flatMap { model.library.bookmark($0, in: model.profile) } != nil
        bookmark.isEnabled = !model.profile.isPrivate && url?.isWebAddress == true
        bookmark.toolTip = saved ? "Remove Bookmark" : "Bookmark Page"
        bookmark.image = NSImage(systemSymbolName: saved ? "star.fill" : "star", accessibilityDescription: bookmark.toolTip)
        back.isEnabled = session?.webView.canGoBack == true
        forward.isEnabled = session?.webView.canGoForward == true
        refresh.isEnabled = session != nil
        refresh.toolTip = loading ? "Stop" : "Reload"
        refresh.image = NSImage(systemSymbolName: loading ? "xmark" : "arrow.clockwise", accessibilityDescription: refresh.toolTip)
        split.isEnabled = model.session.tab != nil
        progress.isHidden = !loading
        progress.doubleValue = session?.webView.estimatedProgress ?? 0
        field.isEditable = session != nil
        field.isSelectable = session != nil
        field.alignment = session == nil ? .center : .natural
        field.isBezeled = session != nil
        field.drawsBackground = session != nil
        if forceAddress || field.currentEditor() == nil {
            suggestions.dismiss()
            field.stringValue = session?.address ?? model.session.tab.map(model.title(for:)) ?? "Corpus"
        }
    }

    func dismissSuggestions() { suggestions.dismiss() }

    func focusAddress() {
        suggestions.dismiss()
        guard model.browser != nil else { return }
        field.window?.makeFirstResponder(field)
        field.selectText(nil)
    }

    @objc private func saveBookmark() { onBookmark?() }
    @objc private func showLibrary() { openLibrary?(.bookmarks) }
    @objc private func showDownloads() { openLibrary?(.downloads) }
    @objc private func toggleSidebar() { model.toggleSidebar() }
    @objc private func goBack() { model.browser?.webView.goBack() }
    @objc private func goForward() { model.browser?.webView.goForward() }
    @objc private func reloadOrStop() {
        guard let browser = model.browser else { return }
        if browser.webView.isLoading { browser.webView.stopLoading() }
        else { browser.reload() }
    }
    @objc private func splitPane(_ item: NSMenuItem) {
        model.split(item.tag.isMultiple(of: 2) ? .right : .below, browser: item.tag < 2)
    }

    @objc private func submit() {
        guard let url = Address.resolve(field.stringValue, engine: model.settings.searchEngine) else {
            NSSound.beep()
            return
        }
        navigate(to: url)
    }

    private func navigate(to url: URL) {
        suggestions.dismiss()
        guard let browser = model.browser else { return }
        field.window?.makeFirstResponder(browser.webView)
        browser.load(url)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText(),
              model.settings.suggestHistory, model.browser != nil else { suggestions.dismiss(); return }
        suggestions.show(model.library.suggestions(for: editor.string, in: model.profile), below: field)
    }

    func controlTextDidEndEditing(_ notification: Notification) { suggestions.dismiss() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if let completion = suggestions.completion {
            switch commandSelector {
            case #selector(NSResponder.moveDown(_:)): suggestions.move(1)
            case #selector(NSResponder.moveUp(_:)): suggestions.move(-1)
            case #selector(NSResponder.insertNewline(_:)):
                guard let url = suggestions.selection else { return false }
                navigate(to: url)
            case #selector(NSResponder.insertTab(_:)):
                textView.insertText(completion.absoluteString,
                                    replacementRange: NSRange(location: 0, length: textView.string.utf16.count))
                suggestions.dismiss()
            case #selector(NSResponder.cancelOperation(_:)): suggestions.dismiss()
            default: return false
            }
            return true
        }
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        field.window?.makeFirstResponder(model.browser?.webView)
        update(forceAddress: true)
        return true
    }
}

import AppKit
import WebKit

@MainActor
final class NavigationToolbar: NSObject, NSToolbarDelegate, NSTextFieldDelegate {
    private let model: WorkspaceController
    private let editor = AddressEditor()
    private var field: NSTextField { editor.field }
    private let suggestions = AddressSuggestions()
    private let progress = NSProgressIndicator()
    private lazy var tabs = CompactTabStrip(model: model, editor: editor, progress: progress)
    private let bar = NSToolbar(identifier: "Corpus.Navigation")
    private let back = NSToolbarItem(itemIdentifier: .init("Back"))
    private let forward = NSToolbarItem(itemIdentifier: .init("Forward"))
    private let address = NSToolbarItem(itemIdentifier: .init("Address"))
    private let sidebar = NSToolbarItem(itemIdentifier: .init("Sidebar"))
    private let workspace = NSToolbarItem(itemIdentifier: .init("Workspace"))
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let split = NSMenuToolbarItem(itemIdentifier: .init("Split"))
    private let darkMode = NSToolbarItem(itemIdentifier: .init("AdaptiveDarkMode"))
    private let bookmark = NSToolbarItem(itemIdentifier: .init("Bookmark"))
    private let library = NSToolbarItem(itemIdentifier: .init("Library"))
    private let downloads = NSToolbarItem(itemIdentifier: .init("Downloads"))
    var openLibrary: ((LibrarySection) -> Void)?
    var onBookmark: (() -> Void)?
    private weak var actionHost: (any BrowserExtensions)?
    private var actions: [(id: String, item: NSToolbarItem)] = []
    private var items: [NSToolbarItem] {
        let browsing = AdaptiveDarkMode.isSupported ? [darkMode, bookmark] : [bookmark]
        return [sidebar, workspace, back, forward, address] + actions.map(\.item) + browsing + [library, downloads, split]
    }

    init(model: WorkspaceController) {
        self.model = model
        super.init()
        configure(sidebar, "sidebar.left", "Toggle Sidebar", #selector(toggleSidebar))
        picker.isBordered = false
        picker.font = .systemFont(ofSize: 13, weight: .medium)
        picker.lineBreakMode = .byTruncatingTail
        picker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        picker.widthAnchor.constraint(lessThanOrEqualToConstant: 136).isActive = true
        picker.setAccessibilityLabel("Switch Workspace")
        picker.target = self
        picker.action = #selector(switchWorkspace)
        workspace.view = picker
        workspace.label = "Workspace"
        workspace.visibilityPriority = .high
        updateWorkspacePicker()
        configure(back, "chevron.left", "Back", #selector(goBack))
        configure(forward, "chevron.right", "Forward", #selector(goForward))
        configure(split, "rectangle.split.2x1", "Split Pane", nil)
        configure(darkMode, "moon", "Adaptive Dark Mode for This Site", #selector(toggleAdaptiveDarkMode))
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

        tabs.onEdit = { [weak self] in self?.focusAddress() }
        suggestions.onChoose = { [weak self] match, flags in self?.choose(match, flags: flags) }
        field.placeholderString = "Search or enter URL"
        field.alignment = .left
        field.isBezeled = false
        field.drawsBackground = false
        field.usesSingleLineMode = true
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 14)
        field.cell?.isScrollable = true
        field.target = self
        field.action = #selector(submitAddress)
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
        address.view = tabs
        address.label = "Tabs and Address"
        address.visibilityPriority = .high
        // Tabs sit directly on the title bar. A glass capsule behind the
        // whole strip would put the address pill inside a second pill.
        address.isBordered = false
        workspace.isBordered = false
        bar.displayMode = .iconOnly
        bar.delegate = self
    }

    private func configure(_ item: NSToolbarItem, _ icon: String, _ label: String, _ action: Selector?) {
        item.label = label
        item.toolTip = label
        item.image = Self.symbol(icon, label)
        item.target = self
        item.action = action
        item.autovalidates = false
        item.isBordered = false
    }

    /// Borderless toolbar glyphs: light and small so the bar reads as
    /// chrome around the tabs, not a row of buttons.
    private static func symbol(_ name: String, _ label: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
    }

    func attach(to window: NSWindow) {
        window.titleVisibility = .hidden
        window.toolbarStyle = .unifiedCompact
        window.toolbar = bar
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        items.map(\.itemIdentifier)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        items.map(\.itemIdentifier)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        items.first { $0.itemIdentifier == id }
    }

    @available(macOS 15.4, *)
    private func bindActions(to host: ExtensionHost?) {
        if actionHost !== host {
            (actionHost as? ExtensionHost)?.onActionsChanged = nil
            actionHost = host
            host?.onActionsChanged = { [weak self] in self?.updateActions() }
        }
        updateActions()
    }

    @available(macOS 15.4, *)
    private func updateActions() {
        let host = actionHost as? ExtensionHost
        let current: [(ExtensionPackage, WKWebExtension.Action)] = host?.packages.compactMap { package in
            guard let tab = host?.window.active, tab.view === model.browser?.webView,
                  let action = host?.loaded[package.id]?.action(for: tab) else { return nil }
            return (package, action)
        } ?? []

        // Keep the native items (and popup anchors) stable during icon,
        // badge and tab changes. AppKit handles narrow windows via overflow.
        if actions.map(\.id) != current.map({ $0.0.id }) {
            for entry in actions { bar.removeItem(identifier: entry.item.itemIdentifier) }
            actions = current.map { package, _ in
                let item = NSToolbarItem(itemIdentifier: .init("Extension.\(package.id)"))
                item.label = package.name
                item.target = self
                item.action = #selector(invokeExtension(_:))
                item.autovalidates = false
                item.isBordered = false
                return (package.id, item)
            }
            if let index = bar.items.firstIndex(of: address) {
                for (offset, entry) in actions.enumerated() {
                    bar.insertItem(withItemIdentifier: entry.item.itemIdentifier, at: index + 1 + offset)
                }
            }
        }
        for (entry, (package, action)) in zip(actions, current) {
            let item = entry.item
            let title = action.label.isEmpty ? package.name : action.label
            let badge = action.badgeText
            item.label = package.name
            item.toolTip = badge.isEmpty ? title : "\(title) (\(badge))"
            item.image = action.icon(for: .init(width: 18, height: 18))
                ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: package.name)
            item.isEnabled = action.isEnabled
            if #available(macOS 26, *) {
                item.badge = badge.isEmpty ? nil : .text(badge)
            }
        }
    }

    @objc private func invokeExtension(_ item: NSToolbarItem) {
        guard #available(macOS 15.4, *), let host = actionHost as? ExtensionHost,
              let tab = host.window.active, let entry = actions.first(where: { $0.item === item }) else { return }
        dismissSuggestions()
        Task {
            guard host.window.active === tab else { return }
            do { try await host.performAction(entry.id, from: item) }
            catch { NSApp.presentError(error) }
        }
    }

    func updateWorkspacePicker() {
        let session = model.session
        // Build menu items directly: addItem(withTitle:) on NSPopUpButton
        // drops duplicates, but two workspaces can have the same name.
        if picker.numberOfItems != session.workspaces.count ||
            zip(picker.itemArray, session.workspaces).contains(where: { item, group in
                item.representedObject as? UUID != group.id || item.title != group.name ||
                    item.subtitle != session.profile(for: group).name
            }) {
            picker.removeAllItems()
            for group in session.workspaces {
                let profile = session.profile(for: group)
                let item = NSMenuItem(title: group.name, action: nil, keyEquivalent: "")
                item.representedObject = group.id
                item.subtitle = profile.name
                if profile.isPrivate {
                    item.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: "Private")
                }
                picker.menu?.addItem(item)
            }
        }
        if picker.indexOfSelectedItem != session.workspaceIndex { picker.selectItem(at: session.workspaceIndex) }
        picker.toolTip = session.workspace.name + " · " + model.profile.name
    }

    @objc private func switchWorkspace() {
        guard let id = picker.selectedItem?.representedObject as? UUID, id != model.session.selectedWorkspace else { return }
        model.select(id)
    }

    func update(forceAddress: Bool = false) {
        let session = model.browser
        // Page loading progress updates frequently. Only re-resolve WebKit
        // actions on pane changes or explicit extension notifications.
        if #available(macOS 15.4, *), forceAddress || actionHost !== session?.context.extensions {
            bindActions(to: session?.context.extensions as? ExtensionHost)
        }
        let loading = session?.webView.isLoading == true
        let url = session?.webView.url
        if AdaptiveDarkMode.isSupported {
            let mode = session?.adaptiveDarkMode
            let active = mode?.canToggle == true && mode?.isEnabled == true
            let action = active ? "Disable" : "Enable"
            let label = "\(action) Adaptive Dark Mode for \(mode?.host ?? "This Site")"
            darkMode.isEnabled = mode?.canToggle == true
            darkMode.image = Self.symbol(active ? "moon.fill" : "moon", label)
            darkMode.toolTip = "\(label) (⇧⌘L)"
        }
        let saved = url.flatMap { model.library.bookmark($0, in: model.profile) } != nil
        bookmark.isEnabled = !model.profile.isPrivate && url?.isWebAddress == true
        bookmark.toolTip = saved ? "Remove Bookmark" : "Bookmark Page"
        bookmark.image = Self.symbol(saved ? "star.fill" : "star", bookmark.toolTip ?? "")
        back.isEnabled = session?.webView.canGoBack == true
        forward.isEnabled = session?.webView.canGoForward == true
        split.isEnabled = model.session.tab != nil
        progress.isHidden = !loading
        progress.doubleValue = session?.webView.estimatedProgress ?? 0
        tabs.needsLayout = true
        if forceAddress || field.currentEditor() == nil {
            editor.isHidden = true
            dismissSuggestions()
            field.stringValue = session?.address ?? model.session.tab.map(model.title(for:)) ?? "Corpus"
        }
    }

    func showTabShortcuts(_ show: Bool) {
        guard model.showsTabShortcuts != show else { return }
        model.showsTabShortcuts = show
        // SwiftUI observes the flag. Refresh only the AppKit strip, not the address editor.
        tabs.needsLayout = true
    }

    func dismissSuggestions() {
        editor.inlineSuffix = nil
        suggestions.dismiss()
    }

    func repositionSuggestions() {
        suggestions.position(below: editor)
    }

    func dismissIfOutside(_ point: NSPoint) {
        guard !editor.isHidden, !editor.bounds.contains(editor.convert(point, from: nil)) else { return }
        // Don't interrupt a tab drag; selection changes end editing themselves.
        guard !tabs.bounds.contains(tabs.convert(point, from: nil)) else { return }
        field.window?.makeFirstResponder(nil)
        update(forceAddress: true)
    }

    func handleReturn(_ flags: NSEvent.ModifierFlags) -> Bool {
        guard !editor.isHidden, let text = field.currentEditor() as? NSTextView, !text.hasMarkedText() else {
            return false
        }
        submit(text.string, flags: flags)
        return true
    }

    func focusAddress() {
        dismissSuggestions()
        guard let window = tabs.window else { return }
        if field.currentEditor() == nil { field.stringValue = model.browser?.address ?? "" }
        editor.isHidden = false
        tabs.needsLayout = true
        tabs.layoutSubtreeIfNeeded()
        // selectText(_:) on the field starts a second edit session, ending
        // the first one and dismissing the overlay. Select in-place instead.
        guard window.makeFirstResponder(field), let text = field.currentEditor() as? NSTextView else {
            editor.isHidden = true
            return
        }
        text.selectAll(nil)
    }

    @objc private func toggleAdaptiveDarkMode() { model.browser?.toggleAdaptiveDarkMode() }
    @objc private func saveBookmark() { onBookmark?() }
    @objc private func showLibrary() { openLibrary?(.bookmarks) }
    @objc private func showDownloads() { openLibrary?(.downloads) }
    @objc private func toggleSidebar() { model.toggleSidebar() }
    @objc private func goBack() { model.browser?.webView.goBack() }
    @objc private func goForward() { model.browser?.webView.goForward() }
    @objc private func splitPane(_ item: NSMenuItem) {
        model.split(item.tag.isMultiple(of: 2) ? .right : .below, browser: item.tag < 2)
    }

    @objc private func submitAddress() { submit(field.stringValue, flags: []) }

    private func choose(_ match: AddressMatch, flags: NSEvent.ModifierFlags) {
        dismissSuggestions()
        field.window?.makeFirstResponder(model.active?.view)
        editor.isHidden = true
        if flags.contains(.option) {
            model.openPane(.browser(match.url), beside: .right)
        } else if flags.contains(.command) {
            model.newBrowser(match.url)
        } else if case .tab(let pane, _) = match.source {
            model.focusBrowserPane(pane)
        } else if let browser = model.browser {
            browser.load(match.url)
        } else {
            model.newBrowser(match.url)
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let text = field.currentEditor() as? NSTextView, !text.hasMarkedText() else {
            dismissSuggestions()
            return
        }
        let results = model.addressResults(for: text.string)
        editor.inlineSuffix = results.inlineSuffix
        tabs.layoutSubtreeIfNeeded()
        suggestions.show(results.rows, query: text.string, below: editor)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        dismissSuggestions()
        editor.isHidden = true
        field.stringValue = model.browser?.address ?? ""
    }

    private func submit(_ text: String, flags: NSEvent.ModifierFlags) {
        if let match = suggestions.selection, !match.isTyped {
            choose(match, flags: flags)
        } else if let url = Address.resolve(text, engine: model.settings.searchEngine) {
            choose(AddressMatch(url: url, label: nil, source: .address), flags: flags)
        } else { NSSound.beep() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            guard !suggestions.rows.isEmpty else { return false }
            editor.inlineSuffix = nil
            suggestions.move(commandSelector == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            submit(textView.string, flags: NSApp.currentEvent?.modifierFlags ?? [])
        case #selector(NSResponder.insertTab(_:)):
            guard let completion = suggestions.completion else { return false }
            textView.insertText(completion.absoluteString,
                                replacementRange: NSRange(location: 0, length: textView.string.utf16.count))
            dismissSuggestions()
        case #selector(NSResponder.moveRight(_:)):
            guard let suffix = editor.completion else { return false }
            textView.insertText(suffix, replacementRange: textView.selectedRange())
        case #selector(NSResponder.cancelOperation(_:)):
            field.window?.makeFirstResponder(model.active?.view)
            update(forceAddress: true)
        default: return false
        }
        return true
    }
}

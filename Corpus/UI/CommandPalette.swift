import AppKit

struct PaletteItem {
    let title: String
    let detail: String
    let symbol: String
    let run: @MainActor () -> Void

    static func matches(_ items: [PaletteItem], query: String) -> [PaletteItem] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return items }
        var prefixes: [PaletteItem] = []
        var others: [PaletteItem] = []
        for item in items {
            let title = item.title.lowercased()
            let text = title + " " + item.detail.lowercased()
            guard terms.allSatisfy({ text.contains($0) }) else { continue }
            if title.hasPrefix(terms[0]) { prefixes.append(item) }
            else { others.append(item) }
        }
        return prefixes + others
    }
}

extension WorkspaceWindowController {
    func paletteItems(in menu: NSMenu) -> [PaletteItem] {
        var items: [PaletteItem] = []
        for group in model.session.workspaces {
            let profile = model.session.profile(for: group)
            guard profile.isPrivate == model.profile.isPrivate else { continue }
            let workspaceID = group.id
            items.append(PaletteItem(title: group.name, detail: "Workspace · " + profile.name, symbol: "folder") {
                [weak model] in model?.select(workspaceID)
            })
            for tab in group.tabs {
                let id = tab.id
                let hosts = tab.root.panes.compactMap { pane -> String? in
                    if case .browser(let url) = pane.content { return url?.host }
                    return nil
                }
                let detail = ([group.name] + hosts).joined(separator: " · ")
                items.append(PaletteItem(title: model.title(for: tab), detail: detail,
                                         symbol: tab.current.content.isBrowser ? "globe" : "terminal") {
                    [weak model] in model?.select(workspaceID, tab: id)
                })
            }
        }
        // Use the real menu targets and validation, including dynamic Pin
        // and Zoom titles, instead of maintaining a second action registry.
        for section in menu.items.compactMap(\.submenu) {
            for item in section.items where item.target === self {
                guard let action = item.action, action != #selector(showPalette),
                      !item.title.hasPrefix("Select Tab "), validateMenuItem(item) else { continue }
                items.append(PaletteItem(title: item.title, detail: section.title, symbol: "command") {
                    [weak self] in
                    guard let self, self.validateMenuItem(item) else { return }
                    NSApp.sendAction(action, to: self, from: item)
                })
            }
        }
        return items
    }

    @objc func showPalette() {
        guard let window, let menu = NSApp.mainMenu else { return }
        let palette = commandPalette ?? CommandPalette()
        commandPalette = palette
        palette.present(paletteItems(in: menu), above: window)
    }
}

final class CommandPalette: NSPanel, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private let input = NSTextField()
    private let table = NSTableView()
    private let empty = NSTextField(labelWithString: "No matches")
    private var items: [PaletteItem] = []
    private var matches: [PaletteItem] = []
    private weak var ownerWindow: NSWindow?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 580, height: 380),
                   styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        delegate = self
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        contentView = background
        input.placeholderString = "Search tabs, workspaces and commands"
        input.bezelStyle = .roundedBezel
        input.usesSingleLineMode = true
        input.font = .systemFont(ofSize: 17)
        input.delegate = self
        input.target = self
        input.action = #selector(choose)
        input.setAccessibilityLabel("Command palette")
        input.frame = NSRect(x: 12, y: 330, width: 556, height: 36)
        background.addSubview(input)
        let scroll = NSScrollView(frame: NSRect(x: 8, y: 8, width: 564, height: 312))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let column = NSTableColumn(identifier: .init("Match"))
        column.width = scroll.contentSize.width
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.rowHeight = 32
        table.style = .sourceList
        table.backgroundColor = .clear
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(choose)
        scroll.documentView = table
        background.addSubview(scroll)
        empty.frame = NSRect(x: 24, y: 275, width: 520, height: 24)
        empty.textColor = .secondaryLabelColor
        background.addSubview(empty)
    }

    func present(_ items: [PaletteItem], above window: NSWindow) {
        ownerWindow = window
        self.items = items
        input.stringValue = ""
        filter()
        let frame = window.frame
        setFrameTopLeftPoint(NSPoint(x: frame.midX - self.frame.width / 2, y: frame.maxY - min(100, frame.height * 0.15)))
        makeKeyAndOrderFront(nil)
        table.sizeLastColumnToFit()
        makeFirstResponder(input)
    }

    private func filter() {
        matches = PaletteItem.matches(items, query: input.stringValue)
        empty.isHidden = !matches.isEmpty
        table.reloadData()
        if !matches.isEmpty { select(0) }
    }

    private func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let item = matches[row]
        let image = NSImageView(image: NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil) ?? NSImage())
        image.contentTintColor = .secondaryLabelColor
        let title = NSTextField(labelWithString: item.title)
        title.lineBreakMode = .byTruncatingTail
        let detail = NSTextField(labelWithString: item.detail)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.widthAnchor.constraint(lessThanOrEqualToConstant: 205).isActive = true
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [image, title, spacer, detail])
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        return stack
    }

    func controlTextDidChange(_ notification: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            guard !matches.isEmpty else { return true }
            let delta = selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            select((table.selectedRow + delta + matches.count) % matches.count)
        case #selector(NSResponder.insertNewline(_:)): choose()
        case #selector(NSResponder.cancelOperation(_:)): dismiss()
        default: return false
        }
        return true
    }

    @objc private func choose() {
        guard matches.indices.contains(table.selectedRow) else { NSSound.beep(); return }
        let item = matches[table.selectedRow]
        dismiss()
        item.run()
    }

    private func dismiss() {
        orderOut(nil)
        ownerWindow?.makeKeyAndOrderFront(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        // WebKit can return an unconsumed key down to the new key window.
        // Ignore only the Escape we sent to the page, never the user's next key.
        if event === (ownerWindow as? WorkspaceWindow)?.pageEscape { return }
        super.sendEvent(event)
    }

    func windowDidResignKey(_ notification: Notification) { orderOut(nil) }
    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        items = []
        matches = []
        table.reloadData()
    }
}

import AppKit

// NSOutlineView identifies nodes by reference, including workspaces with the same name.
final class PaletteItem: NSObject {
    enum Kind { case workspace, tab(PaletteItem), command }

    let kind: Kind
    let title: String
    let detail: String
    let symbol: String
    let current: Bool
    let run: @MainActor () -> Void

    init(_ kind: Kind, title: String, detail: String, symbol: String, current: Bool = false,
         run: @escaping @MainActor () -> Void) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.current = current
        self.run = run
    }

    var parent: PaletteItem? {
        if case .tab(let workspace) = kind { return workspace }
        return nil
    }

    static func matches(_ items: [PaletteItem], query: String) -> [PaletteItem] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return items }
        var prefixes: [PaletteItem] = []
        var others: [PaletteItem] = []
        for item in items {
            let title = item.title.lowercased()
            let context = switch item.kind {
            case .workspace: "workspace"
            case .tab(let workspace): workspace.title
            case .command: ""
            }
            let text = title + " " + item.detail.lowercased() + " " + context.lowercased()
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
            let workspace = PaletteItem(.workspace, title: group.name, detail: profile.name, symbol: "folder.fill") {
                [weak model] in model?.select(workspaceID)
            }
            items.append(workspace)
            for tab in group.tabs {
                let id = tab.id
                let hosts = tab.root.panes.compactMap { pane -> String? in
                    if case .browser(let url) = pane.content { return url?.host }
                    return nil
                }
                let symbol = tab.isSplit ? "rectangle.split.2x1" : tab.current.content.isBrowser ? "globe" : "terminal"
                let current = model.session.selectedWorkspace == workspaceID && group.selection == id
                items.append(PaletteItem(.tab(workspace), title: model.title(for: tab),
                                         detail: hosts.joined(separator: " · "), symbol: symbol, current: current) {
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
                items.append(PaletteItem(.command, title: item.title, detail: section.title, symbol: "command") {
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

final class CommandPalette: NSPanel, NSTextFieldDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate, NSWindowDelegate {
    private let input = NSTextField()
    private let table = NSOutlineView()
    private let empty = NSTextField(labelWithString: "No matches")
    private var items: [PaletteItem] = []
    private var roots: [PaletteItem] = []
    private var children: [PaletteItem: [PaletteItem]] = [:]

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
                   styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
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
        let search = NSImageView()
        search.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        search.symbolConfiguration = .init(pointSize: 16, weight: .medium)
        search.contentTintColor = .secondaryLabelColor
        search.frame = NSRect(x: 18, y: 382, width: 22, height: 22)
        background.addSubview(search)
        input.placeholderString = "Search tabs, workspaces and commands"
        input.isBezeled = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.usesSingleLineMode = true
        input.font = .systemFont(ofSize: 17)
        input.delegate = self
        input.target = self
        input.action = #selector(choose)
        input.setAccessibilityLabel("Command palette")
        input.frame = NSRect(x: 48, y: 381, width: 556, height: 23)
        background.addSubview(input)
        let separator = NSBox()
        separator.boxType = .separator
        separator.frame = NSRect(x: 0, y: 366, width: 620, height: 1)
        background.addSubview(separator)

        let scroll = NSScrollView(frame: NSRect(x: 8, y: 8, width: 604, height: 350))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let column = NSTableColumn(identifier: .init("Match"))
        column.width = scroll.contentSize.width
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.outlineTableColumn = column
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.style = .inset
        table.indentationPerLevel = 24
        table.rowHeight = 34
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.refusesFirstResponder = true
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(choose)
        scroll.documentView = table
        background.addSubview(scroll)
        empty.frame = NSRect(x: 24, y: 315, width: 560, height: 24)
        empty.textColor = .secondaryLabelColor
        background.addSubview(empty)
    }

    func present(_ items: [PaletteItem], above window: NSWindow) {
        self.items = items
        input.stringValue = ""
        filter()
        let frame = window.frame
        setFrameTopLeftPoint(NSPoint(x: frame.midX - self.frame.width / 2, y: frame.maxY - min(100, frame.height * 0.15)))
        // Screen coordinates alone don't determine the Space. Attach before
        // taking focus, including when reusing a panel last shown on a desktop.
        if parent !== window {
            parent?.removeChildWindow(self)
            window.addChildWindow(self, ordered: .above)
        }
        makeKeyAndOrderFront(nil)
        table.sizeLastColumnToFit()
        makeFirstResponder(input)
    }

    private func filter() {
        let matches = PaletteItem.matches(items, query: input.stringValue)
        roots.removeAll()
        children.removeAll()
        // Keep a matching tab under its workspace even when the workspace
        // itself didn't match. Return should still open the best actual hit.
        for item in matches {
            let root = item.parent ?? item
            if children[root] == nil {
                roots.append(root)
                children[root] = []
            }
            if item !== root { children[root]?.append(item) }
        }
        empty.isHidden = !matches.isEmpty
        table.reloadData()
        table.expandItem(nil, expandChildren: true)
        if let first = matches.first {
            table.scrollRowToVisible(0)
            select(table.row(forItem: first))
        }
    }

    private var selectedItem: PaletteItem? {
        table.selectedRow < 0 ? nil : table.item(atRow: table.selectedRow) as? PaletteItem
    }

    private func select(_ row: Int) {
        guard row >= 0 else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func rows(under item: Any?) -> [PaletteItem] {
        guard let item = item as? PaletteItem else { return roots }
        return children[item] ?? []
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        rows(under: item).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        rows(under: item)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !rows(under: item).isEmpty
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? PaletteItem else { return nil }
        let cell = outlineView.makeView(withIdentifier: PaletteCell.id, owner: self) as? PaletteCell ?? PaletteCell()
        cell.configure(item, count: children[item]?.count ?? 0)
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        guard let item = item as? PaletteItem else { return nil }
        let row = PaletteRow()
        row.isLastChild = item.parent.map { children[$0]?.last === item }
        return row
    }

    func controlTextDidChange(_ notification: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            let count = table.numberOfRows
            guard count > 0 else { return true }
            let delta = selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            select((table.selectedRow + delta + count) % count)
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveRight(_:)):
            guard input.stringValue.isEmpty, let item = selectedItem else { return false }
            if selector == #selector(NSResponder.moveLeft(_:)) {
                if let parent = item.parent { select(table.row(forItem: parent)) }
                else { table.collapseItem(item) }
            } else if let first = children[item]?.first {
                if table.isItemExpanded(item) { select(table.row(forItem: first)) }
                else { table.expandItem(item) }
            }
        case #selector(NSResponder.insertNewline(_:)): choose()
        case #selector(NSResponder.cancelOperation(_:)): dismiss()
        default: return false
        }
        return true
    }

    @objc private func choose() {
        guard let item = selectedItem else { NSSound.beep(); return }
        dismiss()
        item.run()
    }

    private func dismiss() {
        let owner = parent
        orderOut(nil)
        owner?.makeKeyAndOrderFront(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        // Chromium can return an unconsumed key down to the new key window.
        // Ignore only the Escape we sent to the page, never the user's next key.
        if event === (parent as? WorkspaceWindow)?.pageEscape { return }
        super.sendEvent(event)
    }

    func windowDidResignKey(_ notification: Notification) { orderOut(nil) }
    override func orderOut(_ sender: Any?) {
        parent?.removeChildWindow(self)
        super.orderOut(sender)
        items = []
        roots = []
        children = [:]
        table.reloadData()
    }
}

private final class PaletteCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("PaletteCell")
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private let check = NSImageView()

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        for label in [title, detail] {
            label.usesSingleLineMode = true
            label.lineBreakMode = .byTruncatingTail
        }
        detail.alignment = .right
        detail.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: 11)
        count.textColor = .secondaryLabelColor
        count.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        count.alignment = .center
        check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Current tab")
        check.contentTintColor = .controlAccentColor
        check.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        for view in [icon, title, detail, count, check] { addSubview(view) }
    }
    required init?(coder: NSCoder) { nil }

    func configure(_ item: PaletteItem, count tabCount: Int) {
        let folder = if case .workspace = item.kind { true } else { false }
        icon.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: folder ? 14 : 13, weight: .regular)
        icon.contentTintColor = folder ? .controlAccentColor : .secondaryLabelColor
        title.stringValue = item.title
        title.font = .systemFont(ofSize: 13, weight: folder ? .semibold : .regular)
        detail.stringValue = item.detail
        count.isHidden = !folder || tabCount == 0
        count.stringValue = String(tabCount)
        count.setAccessibilityLabel(tabCount == 1 ? "1 tab" : "\(tabCount) tabs")
        check.isHidden = !item.current
        toolTip = item.title
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        func place(_ view: NSView, leading: CGFloat, width: CGFloat, height: CGFloat) {
            view.frame = NSRect(x: leading, y: floor(bounds.midY - height / 2), width: max(0, width), height: height)
        }
        place(icon, leading: 2, width: 18, height: 18)
        let badgeWidth = max(20, count.intrinsicContentSize.width + 8)
        let badgeLeft = bounds.width - badgeWidth - 10
        place(count, leading: badgeLeft, width: badgeWidth, height: count.intrinsicContentSize.height)
        place(check, leading: badgeLeft, width: badgeWidth, height: 16)
        let trailing = badgeLeft - 9
        let width = min(180, ceil(detail.intrinsicContentSize.width) + 4)
        place(detail, leading: trailing - width, width: width, height: detail.intrinsicContentSize.height)
        place(title, leading: 28, width: trailing - width - 40, height: title.intrinsicContentSize.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !count.isHidden else { return }
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        let badge = NSRect(x: count.frame.minX, y: bounds.midY - 8, width: count.frame.width, height: 16)
        NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6).fill()
    }
}

private final class PaletteRow: NSTableRowView {
    var isLastChild: Bool?

    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 7, yRadius: 7).fill()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        // The vertical guide sits below the parent folder, outside the indented cell.
        guard let last = isLastChild, let cell = view(atColumn: 0) as? NSView else { return }
        let guide = cell.frame.minX - 13.5
        let middle = bounds.midY + 0.5
        let path = NSBezierPath()
        path.move(to: NSPoint(x: guide, y: isFlipped ? bounds.minY : bounds.maxY))
        if !last {
            path.line(to: NSPoint(x: guide, y: isFlipped ? bounds.maxY : bounds.minY))
            path.move(to: NSPoint(x: guide, y: middle))
        } else {
            path.appendArc(from: NSPoint(x: guide, y: middle), to: NSPoint(x: guide + 10, y: middle), radius: 4)
        }
        path.line(to: NSPoint(x: guide + 10, y: middle))
        NSColor.labelColor.withAlphaComponent(0.18).setStroke()
        path.stroke()
    }
}

import AppKit
import WebKit

/// The selected tab is the address field, not a second row of controls.
/// Always keep it visible and build only as many siblings as fit.
struct CompactTabLayout {
    let visible: Range<Int>
    let activeWidth: CGFloat
    let siblingWidth: CGFloat
    let overflow: Bool
    let startX: CGFloat
    let controlsX: CGFloat

    init(width: CGFloat, count: Int, selected: Int, center: CGFloat? = nil) {
        let minimum: CGFloat = 88
        let reserved: CGFloat = 164
        let available = max(0, width - 28) // New Tab
        overflow = count > 1 && available < reserved + CGFloat(count - 1) * minimum
        let space = max(0, available - (overflow ? 28 : 0))
        let siblings = min(max(0, count - 1), max(0, Int((space - reserved) / minimum)))
        let length = min(count, siblings + 1)
        let start = min(max(0, selected - length / 2), count - length)
        visible = start..<(start + length)

        // Cap both kinds of tab. Leave spare room around the group instead
        // of stretching the address to fill a wide window.
        activeWidth = count == 0 ? 0 : min(208, space - CGFloat(siblings) * minimum)
        siblingWidth = siblings == 0 ? 0 : min(152, floor((space - activeWidth) / CGFloat(siblings)))
        let tabsWidth = activeWidth + CGFloat(siblings) * siblingWidth
        let ideal = (center ?? width / 2) - (count == 0 ? 14 : tabsWidth / 2)
        startX = max(0, min(floor(ideal), space - tabsWidth))
        controlsX = startX + tabsWidth
    }
}

private extension Tab {
    var toolbarSymbol: String {
        if isPinned { return "pin.fill" }
        if isSplit { return "rectangle.split.2x1" }
        return current.content.isBrowser ? "globe" : "terminal"
    }
}

final class CompactTabStrip: NSView {
    private let model: WorkspaceController
    private let selected: CompactTabView
    private var siblings: [UUID: CompactTabView] = [:]
    private let add = NSButton()
    private let more = NSButton()

    init(model: WorkspaceController, field: NSTextField, progress: NSProgressIndicator) {
        self.model = model
        selected = CompactTabView(model: model, field: field, progress: progress)
        super.init(frame: NSRect(x: 0, y: 0, width: 580, height: 28))
        addSubview(selected)
        configure(add, symbol: "plus", label: "New Tab (⌘T) · Option-click for Terminal", action: #selector(newTab))
        configure(more, symbol: "chevron.down", label: "Show All Tabs", action: #selector(showTabs))
        // A preferred width makes AppKit overflow the entire toolbar at
        // narrow sizes. With only a minimum the strip takes the free space.
        NSLayoutConstraint.activate([widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
                                     heightAnchor.constraint(equalToConstant: 28)])
    }
    required init?(coder: NSCoder) { nil }

    private func configure(_ button: NSButton, symbol: String, label: String, action: Selector) {
        button.isBordered = false
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        button.refusesFirstResponder = true
        addSubview(button)
    }

    override func layout() {
        super.layout()
        let group = model.session.workspace
        let index = group.selectedIndex ?? 0
        // The workspace picker and extension buttons needn't have equal widths.
        let center = window.map { convert(NSPoint(x: $0.frame.width / 2, y: 0), from: nil).x }
        let layout = CompactTabLayout(width: bounds.width, count: group.tabs.count, selected: index, center: center)
        more.isHidden = !layout.overflow
        more.frame = NSRect(x: layout.controlsX, y: 0, width: 28, height: bounds.height)
        add.frame = more.frame.offsetBy(dx: layout.overflow ? 28 : 0, dy: 0)
        let visible = group.tabs[layout.visible]
        for (id, view) in siblings where id == group.selection || !visible.contains(where: { $0.id == id }) {
            view.removeFromSuperview()
            siblings[id] = nil
        }
        selected.isHidden = visible.isEmpty
        var offset = layout.startX
        for tab in visible {
            let item: CompactTabView
            if tab.id == group.selection {
                item = selected
            } else if let existing = siblings[tab.id] {
                item = existing
            } else {
                item = CompactTabView(model: model)
                siblings[tab.id] = item
                addSubview(item)
            }
            let width = item === selected ? layout.activeWidth : layout.siblingWidth
            item.frame = NSRect(x: offset, y: 0, width: width, height: bounds.height)
            item.update(tab)
            offset += width
        }
    }

    @objc private func newTab() {
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true { model.newTerminal() }
        else { model.newBrowser() }
    }

    func tabsMenu() -> NSMenu {
        let menu = NSMenu()
        let workspace = model.session.workspace
        for tab in workspace.tabs {
            let item = menu.addItem(withTitle: model.title(for: tab), action: #selector(selectTab(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: tab.toolbarSymbol, accessibilityDescription: nil)
            item.target = self
            item.representedObject = tab.id
            item.state = tab.id == workspace.selection ? .on : .off
        }
        return menu
    }

    @objc private func showTabs() {
        tabsMenu().popUp(positioning: nil, at: NSPoint(x: more.frame.minX, y: bounds.minY), in: self)
    }

    @objc private func selectTab(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { model.select(model.session.selectedWorkspace, tab: id) }
    }
}

/// Keep the editor mounted when the selection changes. The other cells are
/// ordinary buttons, so a background tab never needs a live web view.
private final class CompactTabView: NSView {
    private let model: WorkspaceController
    private let field: NSTextField?
    private let progress: NSProgressIndicator?
    private let button = NSButton()
    private let close = NSButton()
    private var id: UUID?
    private var title: String?
    private var symbol: String?
    private var pinned = false
    private var hovered = false {
        didSet {
            if field != nil, let tab = model.session.tab { update(tab) }
            else { needsDisplay = true; needsLayout = true }
        }
    }

    init(model: WorkspaceController, field: NSTextField? = nil, progress: NSProgressIndicator? = nil) {
        self.model = model
        self.field = field
        self.progress = progress
        super.init(frame: .zero)
        if let field { addSubview(field) }
        if let progress { addSubview(progress) }
        for control in [button, close] {
            control.isBordered = false
            control.refusesFirstResponder = true
            control.target = self
            addSubview(control)
        }
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.lineBreakMode = .byTruncatingTail
        button.imagePosition = field == nil ? .imageLeading : .imageOnly
        button.imageHugsTitle = true
        button.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        button.action = field == nil ? #selector(select) : #selector(activateIcon)
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")
        close.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        close.imagePosition = .imageOnly
        close.action = #selector(closeTab)
        close.toolTip = "Close Tab"
        // Inactive tabs reveal their close control across the whole row.
        // On the selected tab, only the icon itself should reveal Reload.
        let target: NSView = field == nil ? self : button
        target.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                             owner: self))
    }
    required init?(coder: NSCoder) { nil }

    func update(_ tab: Tab) {
        let title = model.title(for: tab)
        let browser = field == nil ? nil : model.browser
        let loading = browser?.webView.isLoading == true
        let icon = loading ? "stop.fill" : (browser != nil && hovered ? "arrow.clockwise" : tab.toolbarSymbol)
        let action = browser == nil ? nil : (loading ? "Stop Loading" : "Reload Page")
        guard id != tab.id || self.title != title || symbol != icon || pinned != tab.isPinned ||
                button.toolTip != (action ?? title) else { return }
        id = tab.id
        self.title = title
        pinned = tab.isPinned
        symbol = icon
        button.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        button.title = field == nil ? " " + title : ""
        button.toolTip = action ?? title
        button.setAccessibilityLabel(action ?? ((pinned ? "Pinned tab: " : "Tab: ") + title))
        close.setAccessibilityLabel("Close " + title)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        close.isHidden = pinned || (field == nil && !hovered)
        close.frame = NSRect(x: bounds.maxX - 25, y: bounds.midY - 10, width: 20, height: 20)
        if let field {
            button.frame = NSRect(x: 4, y: 0, width: 24, height: bounds.height)
            let height = field.intrinsicContentSize.height
            field.frame = NSRect(x: 28, y: floor((bounds.height - height) / 2),
                                 width: max(0, bounds.width - 56), height: height)
            progress?.frame = NSRect(x: 10, y: 1, width: max(0, bounds.width - 20), height: 2)
        } else {
            let inset: CGFloat = close.isHidden ? 6 : 27
            button.frame = NSRect(x: 6, y: 0, width: max(0, bounds.width - 6 - inset), height: bounds.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if field != nil || hovered {
            let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12)
            (field == nil ? NSColor.labelColor.withAlphaComponent(0.08) : .controlBackgroundColor).setFill()
            pill.fill()
            if field != nil {
                NSColor.separatorColor.setStroke()
                pill.stroke()
            }
        } else {
            NSColor.separatorColor.setFill()
            NSRect(x: bounds.maxX - 1, y: 7, width: 1, height: bounds.height - 14).fill()
        }
    }

    override func mouseDown(with event: NSEvent) { select() }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    @objc private func select() {
        if let field {
            if field.isEditable { field.selectText(nil) }
            else { window?.makeFirstResponder(model.active?.view) }
        } else if let id { model.select(model.session.selectedWorkspace, tab: id) }
    }

    @objc private func activateIcon() {
        guard id == model.session.tab?.id else { return }
        guard let browser = model.browser else { select(); return }
        if browser.webView.isLoading { browser.webView.stopLoading() }
        else { browser.reload() }
    }

    @objc private func closeTab() {
        if let id, !pinned { model.closeTab(id) }
    }
}

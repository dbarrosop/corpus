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

    init(width: CGFloat, count: Int, selected: Int, center: CGFloat? = nil, editing: Bool = false) {
        // While typing, give the editor priority over extra siblings. Hidden
        // tabs remain available through the normal overflow menu.
        let minimum: CGFloat = 88
        let reserved: CGFloat = editing ? 400 : 164
        let available = max(0, width - 28) // New Tab
        overflow = count > 1 && available < reserved + CGFloat(count - 1) * minimum
        let space = max(0, available - (overflow ? 28 : 0))
        let siblings = min(max(0, count - 1), max(0, Int((space - reserved) / minimum)))
        let length = min(count, siblings + 1)
        let start = min(max(0, selected - length / 2), count - length)
        visible = start..<(start + length)

        // Prefer a centred group while editing. Only shift it off centre
        // when there isn't room for the editor and its visible neighbours.
        let midpoint = center ?? width / 2
        let balanced = 2 * min(midpoint, space - midpoint)
        let required = reserved + CGFloat(siblings) * minimum
        let budget = editing ? min(space, max(required, balanced)) : space
        activeWidth = count == 0 ? 0 : min(editing ? 600 : 208, budget - CGFloat(siblings) * minimum)
        siblingWidth = siblings == 0 ? 0 : min(152, floor((budget - activeWidth) / CGFloat(siblings)))
        let tabsWidth = activeWidth + CGFloat(siblings) * siblingWidth
        let ideal = midpoint - (count == 0 ? 14 : tabsWidth / 2)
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
    private var insertionX: CGFloat? { didSet { needsDisplay = true } }

    init(model: WorkspaceController, field: NSTextField, progress: NSProgressIndicator) {
        self.model = model
        selected = CompactTabView(model: model, field: field, progress: progress)
        super.init(frame: NSRect(x: 0, y: 0, width: 580, height: 28))
        addSubview(selected)
        configure(add, symbol: "plus", label: "New Tab (⌘T) · Option-click for Terminal", action: #selector(newTab))
        configure(more, symbol: "chevron.down", label: "Show All Tabs", action: #selector(showTabs))
        // A preferred width makes AppKit overflow the entire toolbar at
        // narrow sizes. With only a minimum the strip takes the free space.
        NotificationCenter.default.addObserver(self, selector: #selector(faviconsChanged),
                                               name: Favicons.didChange, object: nil)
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
        let layout = CompactTabLayout(width: bounds.width, count: group.tabs.count, selected: index,
                                      center: center, editing: selected.isEditingAddress)
        more.isHidden = !layout.overflow
        if layout.overflow {
            let hiddenAlert = model.alert(in: group, excluding: layout.visible)
            more.contentTintColor = hiddenAlert?.color
            more.setAccessibilityLabel(hiddenAlert == nil ? "Show All Tabs" : "Show All Tabs, unread terminal activity")
        }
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

    func focusAddress() {
        layoutSubtreeIfNeeded()
        selected.focusAddress()
    }

    // Only commit on release. Until then the cells (including the address
    // editor) stay in place and the line previews a legal insertion point.
    fileprivate func reorder(_ source: CompactTabView, event: NSEvent) {
        insertionX = nil
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.insetBy(dx: 0, dy: -12).contains(point), let id = source.id else { return }
        let peers = subviews.compactMap { $0 as? CompactTabView }
            .filter { !$0.isHidden && $0.pinned == source.pinned }
            .sorted { $0.frame.minX < $1.frame.minX }
        let after = point.x > source.frame.midX
        let anchor = after ? peers.last { $0.frame.midX <= point.x } : peers.first { $0.frame.midX >= point.x }
        guard let anchor, anchor !== source, let target = anchor.id else { return }
        if event.type == .leftMouseUp {
            model.moveTab(id, to: model.session.selectedWorkspace, relativeTo: target, after: after)
        } else {
            insertionX = after ? anchor.frame.maxX : anchor.frame.minX
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let insertionX else { return }
        NSColor.controlAccentColor.setFill()
        NSRect(x: insertionX - 1, y: 3, width: 2, height: bounds.height - 6).fill()
    }

    @objc private func faviconsChanged() { needsLayout = true }

    @objc private func newTab() {
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true { model.newTerminal() }
        else { model.newBrowser() }
    }

    func tabsMenu() -> NSMenu {
        let menu = NSMenu()
        let workspace = model.session.workspace
        for tab in workspace.tabs {
            let item = menu.addItem(withTitle: model.title(for: tab), action: #selector(selectTab(_:)), keyEquivalent: "")
            if let alert = model.alert(in: tab) {
                item.image = NSImage(systemSymbolName: alert.symbol, accessibilityDescription: alert.label)
                item.subtitle = alert.label
            } else if !tab.isSplit, !tab.isPinned, let site = Favicons.shared.image(for: tab.current.content.pageURL) {
                item.image = site.sized(16)
            } else {
                item.image = NSImage(systemSymbolName: tab.toolbarSymbol, accessibilityDescription: nil)
            }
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
    private let badge = NSImageView()
    private var alert: TerminalAlert?
    private(set) var id: UUID?
    private var press: NSPoint?
    private var dragging = false
    private var title: String?
    private var symbol: String?
    private(set) var pinned = false
    private weak var site: NSImage?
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
        badge.isHidden = true
        badge.setAccessibilityElement(false)
        addSubview(badge)
        for control in [button, close] {
            control.isBordered = false
            control.refusesFirstResponder = true
            control.target = self
            addSubview(control)
        }
        button.font = .systemFont(ofSize: 12, weight: .regular)
        // A dynamic color so the tint follows light/dark switches.
        if field == nil {
            button.contentTintColor = NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(white: 1, alpha: 0.68) : NSColor(white: 0, alpha: 0.62)
            }
        }
        button.lineBreakMode = .byTruncatingTail
        button.imagePosition = field == nil ? .imageLeading : .imageOnly
        button.imageHugsTitle = true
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
        let shortcut = model.tabShortcutSymbol(for: tab)
        let icon = shortcut ?? (loading ? "stop.fill" : (browser != nil && hovered ? "arrow.clockwise" : tab.toolbarSymbol))
        let action = browser == nil ? nil : (loading ? "Stop Loading" : "Reload Page")
        let site = tab.isSplit || tab.isPinned ? nil : Favicons.shared.image(for: tab.current.content.pageURL)
        let alert = model.alert(in: tab)
        guard id != tab.id || self.title != title || symbol != icon || pinned != tab.isPinned || site !== self.site ||
                self.alert != alert || button.toolTip != (action ?? title) else { return }
        if self.alert != alert {
            self.alert = alert
            badge.isHidden = alert == nil
            badge.image = alert.flatMap { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil) }
            badge.contentTintColor = alert?.color
            badge.toolTip = alert?.label
        }
        id = tab.id
        self.title = title
        pinned = tab.isPinned
        symbol = icon
        self.site = site
        button.symbolConfiguration = .init(pointSize: shortcut == nil ? 12 : 14, weight: .regular)
        button.image = favicon(for: tab, symbol: icon) ?? NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        button.title = field == nil ? " " + title : ""
        button.toolTip = action ?? title
        let label = action ?? ((pinned ? "Pinned tab: " : "Tab: ") + title)
        button.setAccessibilityLabel(label + (alert.map { ", " + $0.label } ?? ""))
        close.setAccessibilityLabel("Close " + title)
        needsLayout = true
    }

    /// Shortcut, Reload and Stop symbols take precedence over a site's icon.
    private func favicon(for tab: Tab, symbol: String) -> NSImage? {
        guard let site, symbol == tab.toolbarSymbol else { return nil }
        return site.sized(14)
    }

    override func layout() {
        super.layout()
        close.isHidden = pinned || (field == nil && !hovered)
        close.frame = NSRect(x: bounds.maxX - 25, y: bounds.midY - 10, width: 20, height: 20)
        let inset: CGFloat = close.isHidden ? 6 : 27
        let badgeWidth: CGFloat = badge.isHidden ? 0 : 18
        badge.frame = NSRect(x: bounds.maxX - inset - 16, y: bounds.midY - 7, width: 14, height: 14)
        if let field {
            button.frame = NSRect(x: 4, y: 0, width: 24, height: bounds.height)
            let height = field.intrinsicContentSize.height
            field.frame = NSRect(x: 28, y: floor((bounds.height - height) / 2),
                                 width: max(0, bounds.width - 56 - badgeWidth), height: height)
            progress?.frame = NSRect(x: 12, y: 1, width: max(0, bounds.width - 24), height: 2)
        } else {
            button.frame = NSRect(x: 6, y: 0, width: max(0, bounds.width - 6 - inset - badgeWidth), height: bounds.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 2, dy: 1)
        let pill = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        if field != nil {
            // The address: a quiet inset well rather than a bordered capsule.
            let editing = isEditingAddress
            NSColor.labelColor.withAlphaComponent(editing ? 0.06 : 0.1).setFill()
            pill.fill()
            if editing {
                NSColor.controlAccentColor.withAlphaComponent(0.6).setStroke()
                pill.lineWidth = 1.5
                pill.stroke()
            }
        } else if hovered {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            pill.fill()
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    // Track the tab body and icon together, but leave the close button
    // and text selection in an active address editor to AppKit.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === close || (isEditingAddress && hit !== button) { return hit }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        press = event.locationInWindow
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, dragging || abs(event.locationInWindow.x - press.x) >= 4 else { return }
        dragging = true
        alphaValue = 0.55
        (superview as? CompactTabStrip)?.reorder(self, event: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard let press else { return }
        self.press = nil
        if dragging {
            dragging = false
            alphaValue = 1
            (superview as? CompactTabStrip)?.reorder(self, event: event)
        } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
            if field != nil, button.frame.contains(convert(press, from: nil)) { activateIcon() }
            else { select() }
        }
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    var isEditingAddress: Bool { field?.currentEditor() != nil }

    func focusAddress() {
        guard let field, field.isEditable else { return }
        field.window?.makeFirstResponder(field)
        field.selectText(nil)
        // AppKit doesn't send controlTextDidBeginEditing until the first edit.
        superview?.needsLayout = true
        needsDisplay = true
    }

    @objc private func select() {
        if let field {
            if field.isEditable { focusAddress() }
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

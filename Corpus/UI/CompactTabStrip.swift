import AppKit
import WebKit

/// Editing overlays the strip, never changing which tabs fit or where they sit.
struct CompactTabLayout {
    let visible: Range<Int>
    let activeWidth: CGFloat
    let siblingWidth: CGFloat
    let overflow: Bool
    let startX: CGFloat
    let controlsX: CGFloat

    init(width: CGFloat, count: Int, selected: Int, center: CGFloat? = nil) {
        let minimum: CGFloat = 88
        let reserved: CGFloat = 184
        let available = max(0, width - 28) // New Tab
        overflow = count > 1 && available < reserved + CGFloat(count - 1) * minimum
        let space = max(0, available - (overflow ? 28 : 0))
        let siblings = min(max(0, count - 1), max(0, Int((space - reserved) / minimum)))
        let length = min(count, siblings + 1)
        let start = min(max(0, selected - length / 2), count - length)
        visible = start..<(start + length)

        let midpoint = center ?? width / 2
        activeWidth = count == 0 ? 0 : min(264, space - CGFloat(siblings) * minimum)
        siblingWidth = siblings == 0 ? 0 : min(152, floor((space - activeWidth) / CGFloat(siblings)))
        let tabsWidth = activeWidth + CGFloat(siblings) * siblingWidth
        let ideal = midpoint - (count == 0 ? 14 : tabsWidth / 2)
        startX = max(0, min(floor(ideal), space - tabsWidth))
        controlsX = startX + tabsWidth
    }
}

/// A display-only label. Editing and copying always use the original URL.
enum CompactAddress {
    static func label(for url: URL, width: CGFloat) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: 13)
        let host = url.host ?? url.absoluteString
        let port = url.port.map { ":\($0)" } ?? ""
        let http = url.scheme?.lowercased() == "http"
        let label = NSMutableAttributedString(string: host + port, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor
        ])
        if http {
            label.insert(NSAttributedString(string: "http://", attributes: [
                .font: font, .foregroundColor: NSColor.systemOrange
            ]), at: 0)
            if label.size().width > width {
                // Truncating a long host from the left can hide the scheme.
                label.addAttribute(.foregroundColor, value: NSColor.systemOrange, range: NSRange(0..<label.length))
            }
        }

        // If space is tight, drop leading directories, never the origin
        // or the port. Don't decode escapes that could look like separators.
        let path = url.path(percentEncoded: true)
        guard url.isWebAddress, path.count > 1 else { return label }
        let remaining = width - label.size().width
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        func fits(_ text: String) -> Bool { (text as NSString).size(withAttributes: attributes).width <= remaining }
        var tail = ""
        if fits(path) {
            tail = path
        } else {
            for part in path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).reversed() {
                let candidate = "/" + part + tail
                guard fits("/…" + candidate) else { break }
                tail = candidate
            }
            if !tail.isEmpty && tail != "/" { tail = "/…" + tail } else { tail = "" }
        }
        label.append(NSAttributedString(string: tail, attributes: attributes))
        return label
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
    private let editor: NSView
    var onEdit: (() -> Void)?
    private var siblings: [UUID: CompactTabView] = [:]
    private let add = NSButton()
    private let more = NSButton()
    private var insertionX: CGFloat? { didSet { needsDisplay = true } }

    init(model: WorkspaceController, editor: NSView, progress: NSProgressIndicator) {
        self.model = model
        self.editor = editor
        selected = CompactTabView(model: model, progress: progress)
        super.init(frame: NSRect(x: 0, y: 0, width: 580, height: 28))
        addSubview(selected)
        editor.isHidden = true
        selected.onEdit = { [weak self] in self?.onEdit?() }
        configure(add, symbol: "plus", label: "New Tab (⌘T) · Option-click for Terminal", action: #selector(newTab))
        configure(more, symbol: "chevron.down", label: "Show All Tabs", action: #selector(showTabs))
        addSubview(editor)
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
                                      center: center)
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
                addSubview(item, positioned: .below, relativeTo: editor)
            }
            let width = item === selected ? layout.activeWidth : layout.siblingWidth
            item.frame = NSRect(x: offset, y: 0, width: width, height: bounds.height)
            item.update(tab)
            offset += width
        }
        let width = min(680, bounds.width)
        let left = min(max(0, selected.frame.midX - width / 2), bounds.width - width)
        editor.frame = NSRect(x: floor(left), y: 0, width: width, height: bounds.height)
    }

    // Only commit on release. Until then the cells stay in place and
    // the line previews a legal insertion point.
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

/// The active cell shows the location. The field editor lives separately so
/// selection, drag targets and tab geometry survive address edits.
private final class CompactTabView: NSView {
    private let model: WorkspaceController
    var onEdit: (() -> Void)?
    private let address: NSTextField?
    private let reload = NSButton()
    private let progress: NSProgressIndicator?
    private let button = NSButton()
    private let close = NSButton()
    private let badge = NSImageView()
    private var alert: TerminalAlert?
    private(set) var id: UUID?
    private var press: NSPoint?
    private var dragging = false
    private var title: String?
    private var location: URL?
    private var symbol: String?
    private(set) var pinned = false
    private weak var site: NSImage?
    private var hovered = false {
        didSet { needsDisplay = true; needsLayout = true }
    }

    init(model: WorkspaceController, progress: NSProgressIndicator? = nil) {
        self.model = model
        self.progress = progress
        address = progress == nil ? nil : NSTextField(labelWithString: "")
        super.init(frame: .zero)
        if let address, let progress {
            address.usesSingleLineMode = true
            address.lineBreakMode = .byTruncatingHead
            address.alignment = .left
            addSubview(address)
            addSubview(progress)
            reload.isBordered = false
            reload.refusesFirstResponder = true
            reload.symbolConfiguration = .init(pointSize: 12, weight: .regular)
            reload.imagePosition = .imageOnly
            reload.target = self
            reload.action = #selector(reloadPage)
            addSubview(reload)
        }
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
        if address == nil {
            button.contentTintColor = NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(white: 1, alpha: 0.68) : NSColor(white: 0, alpha: 0.62)
            }
        }
        button.lineBreakMode = .byTruncatingTail
        button.imagePosition = address == nil ? .imageLeading : .imageOnly
        button.imageHugsTitle = true
        button.action = #selector(select)
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")
        close.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        close.imagePosition = .imageOnly
        close.action = #selector(closeTab)
        close.toolTip = "Close Tab"
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }
    required init?(coder: NSCoder) { nil }

    func update(_ tab: Tab) {
        let title = model.title(for: tab)
        let browser = address == nil ? nil : model.browser
        let loading = browser?.webView.isLoading == true
        let shortcut = model.tabShortcutSymbol(for: tab)
        let icon = shortcut ?? tab.toolbarSymbol
        let url = browser?.currentURL
        let action = browser == nil ? nil : (loading ? "Stop Loading" : "Reload Page")
        let site = tab.isSplit || tab.isPinned ? nil : Favicons.shared.image(for: tab.current.content.pageURL)
        let alert = model.alert(in: tab)
        guard id != tab.id || self.title != title || symbol != icon || pinned != tab.isPinned || site !== self.site ||
                self.alert != alert || location != url || (address != nil && reload.toolTip != action) else { return }
        location = url
        if let address {
            address.toolTip = url?.absoluteString
            address.setAccessibilityLabel(browser == nil ? "Terminal" : "Address")
            address.setAccessibilityValue(url?.absoluteString ?? title)
            reload.isHidden = browser == nil || (!loading && url == nil)
            reload.toolTip = action
            reload.image = NSImage(systemSymbolName: loading ? "stop.fill" : "arrow.clockwise", accessibilityDescription: action)
        }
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
        button.title = address == nil ? " " + title : ""
        button.toolTip = browser == nil ? title : "Edit Address (⌘L)"
        let label = (pinned ? "Pinned tab: " : "Tab: ") + title
        button.setAccessibilityLabel(label + (alert.map { ", " + $0.label } ?? ""))
        close.setAccessibilityLabel("Close " + title)
        needsLayout = true
    }

    /// Keep the favicon independent of the reload/stop control.
    private func favicon(for tab: Tab, symbol: String) -> NSImage? {
        guard let site, symbol == tab.toolbarSymbol else { return nil }
        return site.sized(14)
    }

    override func layout() {
        super.layout()
        close.isHidden = pinned || !hovered
        let right = bounds.maxX - 5
        let reloadWidth: CGFloat = address == nil || reload.isHidden ? 0 : 22
        reload.frame = NSRect(x: right - 22, y: bounds.midY - 11, width: 22, height: 22)
        close.frame = NSRect(x: right - reloadWidth - 20, y: bounds.midY - 10, width: 20, height: 20)
        let end = right - reloadWidth - (close.isHidden ? 0 : 21)
        let badgeWidth: CGFloat = badge.isHidden ? 0 : 18
        badge.frame = NSRect(x: end - 16, y: bounds.midY - 7, width: 14, height: 14)
        if let address {
            button.frame = NSRect(x: 4, y: 0, width: 24, height: bounds.height)
            let width = max(0, end - 30 - badgeWidth)
            let display: NSAttributedString
            if let location {
                display = CompactAddress.label(for: location, width: width - 4)
            } else {
                let blank = model.browser != nil
                display = NSAttributedString(string: blank ? "Search or enter URL" : title ?? "Terminal",
                    attributes: [.font: NSFont.systemFont(ofSize: 13),
                                 .foregroundColor: blank ? NSColor.secondaryLabelColor : NSColor.labelColor])
            }
            if address.attributedStringValue != display { address.attributedStringValue = display }
            let height = address.intrinsicContentSize.height
            address.frame = NSRect(x: 28, y: floor((bounds.height - height) / 2), width: width, height: height)
            progress?.frame = NSRect(x: 12, y: 1, width: max(0, bounds.width - 24), height: 2)
        } else {
            button.frame = NSRect(x: 6, y: 0, width: max(0, end - 6 - badgeWidth), height: bounds.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 2, dy: 1)
        let pill = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        if address != nil {
            NSColor.labelColor.withAlphaComponent(0.09).setFill()
            pill.fill()
        } else if hovered {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            pill.fill()
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    // Only the explicit controls own clicks. Dragging the label or icon
    // always reorders, while the separate editor supports text selection.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === close || hit === reload ? hit : self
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
        guard press != nil else { return }
        press = nil
        if dragging {
            dragging = false
            alphaValue = 1
            (superview as? CompactTabStrip)?.reorder(self, event: event)
        } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
            select()
        }
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    @objc private func select() {
        if address != nil {
            if model.browser != nil { onEdit?() }
            else { window?.makeFirstResponder(model.active?.view) }
        } else if let id { model.select(model.session.selectedWorkspace, tab: id) }
    }

    @objc private func reloadPage() {
        guard id == model.session.tab?.id, let browser = model.browser else { return }
        if browser.webView.isLoading { browser.webView.stopLoading() }
        else { browser.reload() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let id else { return nil }
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "Duplicate Tab", action: #selector(duplicateTab(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = id
        return menu
    }

    @objc private func duplicateTab(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        Task { [model] in await model.duplicateTabs([id]) }
    }

    @objc private func closeTab() {
        if let id, !pinned { model.closeTab(id) }
    }
}

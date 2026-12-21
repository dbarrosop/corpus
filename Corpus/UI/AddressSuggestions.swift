import AppKit

/// Results never take focus from the main window's field editor.
final class AddressSuggestions: NSPanel {
    var onChoose: ((AddressMatch, NSEvent.ModifierFlags) -> Void)?
    private(set) var rows: [AddressMatch] = []
    private var buttons: [AddressRow] = []
    private var index: Int?
    private let footer = NSTextField(labelWithString: "↑↓  Choose      ⇥  Complete      ⌘↩  New tab      ⌥↩  Split right")
    private let rowHeight: CGFloat = 38
    var selection: AddressMatch? { index.map { rows[$0] } }
    var completion: URL? {
        if let selection, !selection.isTyped { return selection.url }
        return rows.first(where: { !$0.isTyped })?.url
    }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        contentView = background
        footer.font = .systemFont(ofSize: 11)
        footer.textColor = .labelColor.withAlphaComponent(0.72)
        footer.alignment = .center
        background.addSubview(footer)
    }

    override var canBecomeKey: Bool { false }

    func show(_ matches: [AddressMatch], query: String, below editor: AddressEditor) {
        guard !matches.isEmpty, let window = editor.window, window.isVisible,
              window.firstResponder === editor.field.currentEditor(), let contentView else { dismiss(); return }
        rows = matches
        index = matches.first?.isTyped == true ? 0 : nil
        while buttons.count < rows.count {
            let button = AddressRow(frame: .zero)
            button.tag = buttons.count
            button.target = self
            button.action = #selector(choose(_:))
            contentView.addSubview(button)
            buttons.append(button)
        }
        for (row, button) in buttons.enumerated() {
            if rows.indices.contains(row) {
                button.configure(rows[row], query: query)
                button.selected = row == index
                button.isHidden = false
            } else { button.clear() }
        }
        position(below: editor)
        if parent == nil { window.addChildWindow(self, ordered: .above) }
        orderFront(nil)
    }

    func position(below editor: AddressEditor) {
        guard !rows.isEmpty, let window = editor.window else { return }
        let anchor = window.convertToScreen(editor.convert(editor.bounds, to: nil))
        let width = min(window.frame.width - 16, max(440, anchor.width))
        let height = CGFloat(rows.count) * rowHeight + 36
        let left = max(window.frame.minX + 8, min(anchor.midX - width / 2, window.frame.maxX - width - 8))
        setFrame(NSRect(x: left, y: anchor.minY - height - 4, width: width, height: height), display: true)
        footer.frame = NSRect(x: 8, y: 7, width: width - 16, height: 16)
        for row in rows.indices {
            buttons[row].frame = NSRect(x: 6, y: height - 6 - CGFloat(row + 1) * rowHeight,
                                        width: width - 12, height: rowHeight)
        }
    }

    func move(_ step: Int) {
        guard !rows.isEmpty else { return }
        if let index { buttons[index].selected = false }
        let next = ((index ?? (step > 0 ? -1 : 0)) + step + rows.count) % rows.count
        index = next
        buttons[next].selected = true
        NSAccessibility.post(element: buttons[next], notification: .announcementRequested,
                             userInfo: [.announcement: buttons[next].accessibilityLabel() ?? "",
                                        .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func dismiss() {
        guard !rows.isEmpty else { return }
        parent?.removeChildWindow(self)
        orderOut(nil)
        index = nil
        rows.removeAll()
        for button in buttons { button.clear() }
    }

    @objc private func choose(_ button: NSButton) {
        guard rows.indices.contains(button.tag) else { return }
        onChoose?(rows[button.tag], NSApp.currentEvent?.modifierFlags ?? [])
    }
}

private final class AddressRow: NSButton {
    private let actionLabel = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    var selected = false {
        didSet {
            actionLabel.textColor = selected ? .labelColor : .secondaryLabelColor
            setAccessibilitySelected(selected)
            needsDisplay = true
        }
    }
    private var hovered = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        refusesFirstResponder = true
        icon.setAccessibilityElement(false)
        addSubview(icon)
        actionLabel.font = .systemFont(ofSize: 12, weight: .medium)
        actionLabel.lineBreakMode = .byTruncatingTail
        actionLabel.usesSingleLineMode = true
        actionLabel.alignment = .right
        actionLabel.setAccessibilityElement(false)
        addSubview(actionLabel)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    func configure(_ match: AddressMatch, query: String) {
        let symbol: String = switch match.source {
        case .search: "magnifyingglass"
        case .address: "arrow.right"
        case .tab: "macwindow"
        case .history: "clock"
        case .bookmark: "star"
        }
        let favicon = match.isTyped ? nil : Favicons.shared.image(for: match.url)
        icon.image = favicon?.sized(16) ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = favicon == nil ? .secondaryLabelColor : nil
        let main = match.label ?? match.displayAddress
        let text = NSMutableAttributedString(string: main, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor
        ])
        if !match.isTyped && main != match.displayAddress {
            text.append(NSAttributedString(string: "   " + match.displayAddress, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor.withAlphaComponent(0.72)
            ]))
        }
        if !match.isTyped, !query.isEmpty {
            let range = (text.string as NSString).range(of: query, options: .caseInsensitive)
            if range.location != NSNotFound {
                text.addAttributes([.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                    .foregroundColor: NSColor.labelColor], range: range)
            }
        }
        attributedTitle = text
        actionLabel.stringValue = match.action
        toolTip = match.isTyped ? main : match.url.absoluteString
        setAccessibilityLabel(text.string + ", " + match.action)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 11, y: bounds.midY - 8, width: 16, height: 16)
        let width = min(bounds.width * 0.46, ceil(actionLabel.intrinsicContentSize.width) + 12)
        actionLabel.frame = NSRect(x: bounds.width - width - 12, y: bounds.midY - 8, width: width, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        if selected || hovered || isHighlighted {
            let color: NSColor = selected ? .controlAccentColor : .labelColor
            color.withAlphaComponent(selected ? 0.15 : 0.07).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        let rect = NSRect(x: 38, y: bounds.midY - ceil(attributedTitle.size().height / 2),
                          width: max(0, actionLabel.frame.minX - 48), height: 18)
        attributedTitle.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    func clear() {
        isHidden = true
        hovered = false
        title = ""
        icon.image = nil
        actionLabel.stringValue = ""
        toolTip = nil
        setAccessibilityLabel(nil)
    }
}

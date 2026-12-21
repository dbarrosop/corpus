import AppKit

/// Floats over the titlebar tabs without resizing them. Keeping the native
/// field editor in the main window preserves AppKit editing and menu routing.
final class AddressEditor: NSView {
    let field = NSTextField()
    private let icon = NSImageView()
    private let hint = NSTextField(labelWithString: "")
    var inlineSuffix: String? {
        didSet {
            guard inlineSuffix != oldValue else { return }
            hint.stringValue = inlineSuffix ?? ""
            needsLayout = true
        }
    }

    var completion: String? {
        guard let inlineSuffix, let text = field.currentEditor() as? NSTextView, !text.hasMarkedText(),
              text.selectedRange() == NSRange(location: text.string.utf16.count, length: 0) else { return nil }
        return inlineSuffix
    }

    init() {
        super.init(frame: .zero)
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        addSubview(icon)
        addSubview(field)
        hint.textColor = .tertiaryLabelColor
        hint.isHidden = true
        hint.setAccessibilityElement(false)
        addSubview(hint)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
            name: NSTextView.didChangeSelectionNotification, object: nil)
    }
    required init?(coder: NSCoder) { nil }

    @objc private func selectionChanged(_ notification: Notification) {
        if inlineSuffix != nil, notification.object as? NSTextView === field.currentEditor() { needsLayout = true }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === hint ? field : hit
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 10, y: bounds.midY - 8, width: 16, height: 16)
        let height = field.intrinsicContentSize.height
        field.frame = NSRect(x: 32, y: floor(bounds.midY - height / 2), width: max(0, bounds.width - 44), height: height)
        // Paint a suggestion beside the caret, never into the user's draft,
        // selection, undo stack, or input method's marked text.
        hint.isHidden = true
        guard completion != nil, let text = field.currentEditor() as? NSTextView, let window else { return }
        let caret = text.firstRect(forCharacterRange: text.selectedRange(), actualRange: nil)
        let left = ceil(convert(window.convertFromScreen(caret), from: nil).maxX)
        hint.font = field.font
        let width = hint.intrinsicContentSize.width
        guard left >= field.frame.minX, left + width <= field.frame.maxX else { return }
        hint.frame = NSRect(x: left - 1, y: field.frame.minY, width: width, height: height)
        hint.isHidden = false
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.65).setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }
}

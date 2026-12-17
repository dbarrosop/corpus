import AppKit

final class FindBar: NSView, NSSearchFieldDelegate {
    private let field = NSSearchField()
    private let result = NSTextField(labelWithString: "")
    private weak var browser: BrowserSession?
    private var generation = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        // A floating HUD card over the page's top-right corner.
        let material = NSVisualEffectView(frame: bounds)
        material.material = .popover
        material.blendingMode = .withinWindow
        material.state = .active
        material.autoresizingMask = [.width, .height]
        material.wantsLayer = true
        material.layer?.cornerRadius = 10
        material.layer?.cornerCurve = .continuous
        material.layer?.masksToBounds = true
        material.layer?.borderWidth = 1
        material.layer?.borderColor = NSColor.separatorColor.cgColor
        addSubview(material)
        wantsLayer = true
        shadow = NSShadow()
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        field.controlSize = .regular
        field.focusRingType = .none
        field.placeholderString = "Find in page"
        field.setAccessibilityLabel("Find in page")
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = self
        result.textColor = .secondaryLabelColor
        result.font = .systemFont(ofSize: 11)
        let previous = NSButton(image: NSImage(systemSymbolName: "chevron.up", accessibilityDescription: "Previous")!,
                                target: self, action: #selector(previousMatch))
        let next = NSButton(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Next")!,
                            target: self, action: #selector(nextMatch))
        let done = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Done")!,
                            target: self, action: #selector(finish))
        done.toolTip = "Done (Esc)"
        for button in [previous, next, done] {
            button.isBordered = false
            button.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
            button.contentTintColor = .secondaryLabelColor
            button.widthAnchor.constraint(equalToConstant: 22).isActive = true
        }
        let stack = NSStackView(views: [field, result, previous, next, done])
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { nil }

    func show(_ browser: BrowserSession) {
        self.browser = browser
        isHidden = false
        superview?.needsLayout = true
        superview?.layoutSubtreeIfNeeded()
        window?.makeFirstResponder(field)
        field.selectText(nil)
    }

    func dismiss() {
        guard !isHidden else { return }
        generation += 1
        browser?.find("") { _ in }
        browser = nil
        isHidden = true
        superview?.needsLayout = true
        field.stringValue = ""
        result.stringValue = ""
    }

    func search(backwards: Bool) {
        generation += 1
        let query = field.stringValue
        browser?.find(query, backwards: backwards) { [weak self, generation] found in
            guard let self, self.generation == generation else { return }
            self.result.stringValue = query.isEmpty || found ? "" : "Not found"
            if !query.isEmpty && !found {
                NSAccessibility.post(element: self.field, notification: .announcementRequested,
                                     userInfo: [.announcement: "Not found", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
        }
    }

    @objc private func finish() {
        let view = browser?.webView
        dismiss()
        window?.makeFirstResponder(view)
    }
    @objc private func nextMatch() { search(backwards: false) }
    @objc private func previousMatch() { search(backwards: true) }

    func controlTextDidChange(_ notification: Notification) { search(backwards: false) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) { finish(); return true }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            search(backwards: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
            return true
        }
        return false
    }
}

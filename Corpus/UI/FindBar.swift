import AppKit

final class FindBar: NSView, NSSearchFieldDelegate {
    private let field = NSSearchField()
    private let result = NSTextField(labelWithString: "")
    private weak var browser: BrowserSession?
    private var generation = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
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
        let done = NSButton(title: "Done", target: self, action: #selector(finish))
        let stack = NSStackView(views: [field, result, previous, next, done])
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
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

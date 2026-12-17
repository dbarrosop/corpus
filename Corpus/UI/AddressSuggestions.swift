import AppKit

/// A non-key child window keeps the field editor, selection and IME in
/// the address bar while the user moves through possible destinations.
final class AddressSuggestions: NSPanel {
    var onChoose: ((URL) -> Void)?
    private var urls: [URL] = []
    private var buttons: [NSButton] = []
    private var index: Int?
    var selection: URL? { index.map { urls[$0] } }
    var completion: URL? { selection ?? urls.first }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 9
        background.layer?.masksToBounds = true
        contentView = background
    }

    override var canBecomeKey: Bool { false }

    func show(_ urls: [URL], below field: NSTextField) {
        guard !urls.isEmpty, let window = field.window, window.isVisible,
              window.firstResponder === field.currentEditor(), let contentView else { dismiss(); return }
        self.urls = urls
        index = nil
        let anchor = window.convertToScreen(field.convert(field.bounds, to: nil))
        let rowHeight: CGFloat = 30
        let height = CGFloat(urls.count) * rowHeight + 8
        // The compact tab may only show a host. Keep matches readable
        // without expanding the toolbar or pushing adjacent tabs aside.
        let width = min(window.frame.width, max(400, anchor.width))
        let left = max(window.frame.minX, min(anchor.midX - width / 2, window.frame.maxX - width))
        setFrame(NSRect(x: left, y: anchor.minY - height - 4, width: width, height: height), display: false)
        while buttons.count < urls.count {
            let button = NSButton(title: "", target: self, action: #selector(choose(_:)))
            button.image = NSImage(systemSymbolName: "clock", accessibilityDescription: "History")
            button.imagePosition = .imageLeading
            button.tag = buttons.count
            button.bezelStyle = .accessoryBarAction
            button.setButtonType(.pushOnPushOff)
            button.alignment = .left
            button.lineBreakMode = .byTruncatingTail
            button.font = .systemFont(ofSize: 13)
            button.refusesFirstResponder = true
            contentView.addSubview(button)
            buttons.append(button)
        }
        for (row, button) in buttons.enumerated() {
            button.state = .off
            button.isHidden = row >= urls.count
            guard !button.isHidden else { continue }
            button.title = "  " + urls[row].absoluteString
            button.toolTip = urls[row].absoluteString
            button.frame = NSRect(x: 4, y: height - 4 - CGFloat(row + 1) * rowHeight,
                                  width: anchor.width - 8, height: rowHeight)
        }
        if parent == nil { window.addChildWindow(self, ordered: .above) }
        orderFront(nil)
    }

    func move(_ step: Int) {
        guard !urls.isEmpty else { return }
        if let index { buttons[index].state = .off }
        let next = ((index ?? (step > 0 ? -1 : 0)) + step + urls.count) % urls.count
        buttons[next].state = .on
        index = next
        NSAccessibility.post(element: buttons[next], notification: .announcementRequested,
                             userInfo: [.announcement: urls[next].absoluteString, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func dismiss() {
        guard !urls.isEmpty else { return }
        parent?.removeChildWindow(self)
        orderOut(nil)
        index = nil
        urls.removeAll()
        for button in buttons {
            button.title = ""
            button.toolTip = nil
        }
    }

    @objc private func choose(_ button: NSButton) {
        guard urls.indices.contains(button.tag) else { return }
        onChoose?(urls[button.tag])
    }
}

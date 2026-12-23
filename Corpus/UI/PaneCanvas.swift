import AppKit

/// The split tree is value state. Keep its leaves as flat siblings so a
/// divider drag or insertion never reparents the remaining native views.
@MainActor
final class PaneCanvas: NSView {
    override var isFlipped: Bool { true }
    private var frames: [UUID: PaneFrame] = [:]
    private var handles: [UUID: ResizeHandle] = [:]
    private var root: LayoutNode?
    private let empty = EmptyCanvasView()
    static let divider: CGFloat = WorkspaceView.gutter
    var onResize: ((UUID, Double) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(empty)
    }
    required init?(coder: NSCoder) { nil }

    func show(_ tab: Tab?, live: [UUID: LivePane]) {
        root = tab?.root
        empty.isHidden = tab != nil
        let panes = tab?.root.panes ?? []
        let ids = Set(panes.map(\.id))
        // A reconnect can swap the PTY view while keeping the same pane ID.
        for id in frames.keys.filter({ !ids.contains($0) || live[$0]?.view.superview !== frames[$0] }) {
            if !ids.contains(id) { live[id]?.setVisible(false) }
            frames.removeValue(forKey: id)?.removeFromSuperview()
        }
        for pane in panes where frames[pane.id] == nil {
            guard let instance = live[pane.id] else { continue }
            let frame = PaneFrame(id: pane.id, view: instance.view)
            frame.setAccessibilityElement(true)
            frame.setAccessibilityRole(.group)
            frame.setAccessibilityLabel(pane.content.isBrowser ? "Browser pane" : "Terminal pane")
            addSubview(frame)
            frames[pane.id] = frame
        }
        handles.values.forEach { $0.removeFromSuperview() }
        handles.removeAll()
        if let root { addHandles(root) }
        highlight(tab?.focus)
        needsLayout = true
        layoutSubtreeIfNeeded()
        for id in ids { live[id]?.setVisible(true) }
    }

    func highlight(_ id: UUID?) {
        for (pane, frame) in frames {
            frame.highlighted = frames.count > 1 && pane == id
            frame.setAccessibilitySelected(pane == id)
        }
    }

    private func addHandles(_ node: LayoutNode) {
        guard case let .split(id, direction, _, first, second) = node else { return }
        let handle = ResizeHandle(sideBySide: direction == .right)
        handle.drag = { [weak self, weak handle] point in
            guard let self, let region = handle?.region else { return }
            let extent = direction == .right ? region.width : region.height
            let offset = direction == .right ? point.x - region.minX : point.y - region.minY
            let fraction = (offset - Self.divider / 2) / max(1, extent - Self.divider)
            self.root = self.root?.resizing(id, to: fraction)
            self.onResize?(id, fraction)
            self.needsLayout = true
        }
        addSubview(handle)
        handles[id] = handle
        addHandles(first)
        addHandles(second)
    }

    override func layout() {
        super.layout()
        if let root { place(root, in: bounds) }
        empty.frame = bounds
    }

    private func place(_ node: LayoutNode, in rect: NSRect) {
        switch node {
        case .leaf(let pane):
            frames[pane.id]?.frame = rect
        case let .split(id, direction, fraction, first, second):
            let edge: CGRectEdge = direction == .right ? .minXEdge : .minYEdge
            let length = direction == .right ? rect.width : rect.height
            let available = max(0, length - Self.divider)
            let minimum = min(90, available * 0.3)
            let position = max(minimum, min(available - minimum, (fraction * available).rounded()))
            let (leading, rest) = rect.divided(atDistance: position, from: edge)
            let (divider, trailing) = rest.divided(atDistance: min(Self.divider, length), from: edge)
            handles[id]?.region = rect
            handles[id]?.setAccessibilityValueDescription("\(Int(fraction * 100)) percent")
            handles[id]?.frame = divider
            place(first, in: leading)
            place(second, in: trailing)
        }
    }
}

/// A pane is a rounded card floating on the window material. Every pane
/// has the same faint edge; the focused one gets a short accent pill on its
/// top edge. Both are layers above the content so pages and terminals can't
/// paint over them.
final class PaneFrame: NSView {
    let id: UUID
    private let ring = CALayer()
    private let marker = FocusMarker()
    var highlighted = false { didSet { if highlighted != oldValue { updateMarker() } } }

    init(id: UUID, view: NSView) {
        self.id = id
        // A live view survives its container. Keep its viewport until the canvas
        // places it, rather than sending two resize events on every tab switch.
        super.init(frame: NSRect(origin: .zero, size: view.frame.size))
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        ring.cornerRadius = 10
        ring.cornerCurve = .continuous
        ring.borderWidth = 1
        ring.zPosition = 100
        ring.actions = ["borderColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(ring)
        // Added after the content view, so it stays above pages and terminals.
        marker.alphaValue = 0
        addSubview(marker)
        updateColors()
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        ring.frame = bounds
        let width = min(56, max(24, bounds.width * 0.12))
        marker.frame = NSRect(x: bounds.midX - width / 2, y: bounds.maxY - 4, width: width, height: 3)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateMarker() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            marker.animator().alphaValue = highlighted ? 1 : 0
        }
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ring.borderColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
        }
        updateMarker()
    }
}

/// The focused pane's accent pill.
private final class FocusMarker: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = NSColor.controlAccentColor.cgColor
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Shown when the workspace has no tabs.
private final class EmptyCanvasView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        let icon = NSImageView(image: NSImage(systemSymbolName: "square.on.square.dashed", accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 40, weight: .ultraLight)
        icon.contentTintColor = .tertiaryLabelColor
        let title = NSTextField(labelWithString: "Nothing open in this workspace")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = .secondaryLabelColor
        let hints = NSStackView(views: [hint("⌘T", "New Tab"), hint("⌥⌘T", "New Terminal"), hint("⌘K", "Command Palette")])
        hints.spacing = 18
        let stack = NSStackView(views: [icon, title, hints])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(18, after: title)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: centerXAnchor),
                                     stack.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { nil }

    private func hint(_ keys: String, _ label: String) -> NSView {
        let key = NSTextField(labelWithString: keys)
        key.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        key.textColor = .secondaryLabelColor
        key.alignment = .center
        let badge = NSView()
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 5
        badge.layer?.borderWidth = 1
        badge.layer?.borderColor = NSColor.separatorColor.cgColor
        key.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(key)
        NSLayoutConstraint.activate([key.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 6),
                                     key.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -6),
                                     key.topAnchor.constraint(equalTo: badge.topAnchor, constant: 2),
                                     key.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -2)])
        let text = NSTextField(labelWithString: label)
        text.font = .systemFont(ofSize: 12)
        text.textColor = .tertiaryLabelColor
        let row = NSStackView(views: [badge, text])
        row.spacing = 6
        return row
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class ResizeHandle: NSView {
    let sideBySide: Bool
    var region = NSRect.zero
    var drag: ((NSPoint) -> Void)?

    /// Draw a small capsule while the pointer is over the divider.
    var showsGrabber = true
    private var hovered = false { didSet { needsDisplay = true } }

    init(sideBySide: Bool) {
        self.sideBySide = sideBySide
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(sideBySide ? "Resize left and right panes" : "Resize top and bottom panes")
        setAccessibilityOrientation(sideBySide ? .vertical : .horizontal)
    }
    required init?(coder: NSCoder) { nil }

    override func accessibilityPerformIncrement() -> Bool { adjust(24) }
    override func accessibilityPerformDecrement() -> Bool { adjust(-24) }

    private func adjust(_ amount: CGFloat) -> Bool {
        guard let drag else { return false }
        drag(NSPoint(x: frame.midX + (sideBySide ? amount : 0), y: frame.midY + (sideBySide ? 0 : amount)))
        superview?.layoutSubtreeIfNeeded()
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: sideBySide ? .resizeLeftRight : .resizeUpDown)
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        guard showsGrabber, hovered else { return }
        let length: CGFloat = 32
        let rect = sideBySide
            ? NSRect(x: bounds.midX - 1.5, y: bounds.midY - length / 2, width: 3, height: length)
            : NSRect(x: bounds.midX - length / 2, y: bounds.midY - 1.5, width: length, height: 3)
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        guard let superview else { return }
        drag?(superview.convert(event.locationInWindow, from: nil))
    }
}

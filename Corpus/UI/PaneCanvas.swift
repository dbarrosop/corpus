import AppKit

/// The split tree is value state. Keep its leaves as flat siblings so a
/// divider drag or insertion never reparents the remaining native views.
@MainActor
final class PaneCanvas: NSView {
    override var isFlipped: Bool { true }
    private var frames: [UUID: PaneFrame] = [:]
    private var handles: [UUID: ResizeHandle] = [:]
    private var root: LayoutNode?
    private let empty = NSTextField(labelWithString: "⌘T  New Tab      ⌥⌘T  New Terminal")
    var onResize: ((UUID, Double) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        empty.textColor = .secondaryLabelColor
        empty.sizeToFit()
        addSubview(empty)
    }
    required init?(coder: NSCoder) { nil }

    func show(_ tab: Tab?, live: [UUID: LivePane]) {
        root = tab?.root
        empty.isHidden = tab != nil
        let panes = tab?.root.panes ?? []
        let ids = Set(panes.map(\.id))
        for id in frames.keys.filter({ !ids.contains($0) }) {
            live[id]?.setVisible(false)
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
            let fraction = (offset - 2.5) / max(1, extent - 5)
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
        empty.setFrameOrigin(NSPoint(x: bounds.midX - empty.frame.width / 2, y: bounds.midY))
    }

    private func place(_ node: LayoutNode, in rect: NSRect) {
        switch node {
        case .leaf(let pane):
            frames[pane.id]?.frame = rect
        case let .split(id, direction, fraction, first, second):
            let edge: CGRectEdge = direction == .right ? .minXEdge : .minYEdge
            let length = direction == .right ? rect.width : rect.height
            let available = max(0, length - 5)
            let minimum = min(90, available * 0.3)
            let position = max(minimum, min(available - minimum, (fraction * available).rounded()))
            let (leading, rest) = rect.divided(atDistance: position, from: edge)
            let (divider, trailing) = rest.divided(atDistance: min(5, length), from: edge)
            handles[id]?.region = rect
            handles[id]?.setAccessibilityValueDescription("\(Int(fraction * 100)) percent")
            handles[id]?.frame = divider
            place(first, in: leading)
            place(second, in: trailing)
        }
    }
}

final class PaneFrame: NSView {
    let id: UUID
    var highlighted = false { didSet { needsDisplay = true } }

    init(id: UUID, view: NSView) {
        self.id = id
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = 7
        view.frame = bounds.insetBy(dx: 2, dy: 2)
        view.autoresizingMask = [.width, .height]
        addSubview(view)
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        (highlighted ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        path.lineWidth = highlighted ? 2 : 0.5
        path.stroke()
    }
}

final class ResizeHandle: NSView {
    let sideBySide: Bool
    var region = NSRect.zero
    var drag: ((NSPoint) -> Void)?

    init(sideBySide: Bool) {
        self.sideBySide = sideBySide
        super.init(frame: .zero)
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
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        guard let superview else { return }
        drag?(superview.convert(event.locationInWindow, from: nil))
    }
}

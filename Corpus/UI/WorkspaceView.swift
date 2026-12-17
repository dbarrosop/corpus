import AppKit
import SwiftUI

/// One continuous translucent surface runs under the toolbar, the sidebar
/// and the gutters between panes. Pane contents float on it as cards.
final class WorkspaceView: NSView {
    static let gutter: CGFloat = 8

    let canvas = PaneCanvas()
    let findBar = FindBar(frame: NSRect(x: 0, y: 0, width: 420, height: 40))
    private let background = NSVisualEffectView()
    private let tint = TintView()
    private let sidebar = NSView()
    private let divider = ResizeHandle(sideBySide: true)
    private let model: WorkspaceController

    init(model: WorkspaceController) {
        self.model = model
        super.init(frame: NSRect(x: 0, y: 0, width: 1200, height: 780))
        background.material = .sidebar
        background.blendingMode = .behindWindow
        background.state = .followsWindowActiveState
        background.autoresizingMask = [.width, .height]
        background.frame = bounds
        addSubview(background)
        // The behind-window material alone takes on the wallpaper's hue and
        // washes out text. A neutral wash keeps a hint of depth with contrast.
        tint.wantsLayer = true
        tint.autoresizingMask = [.width, .height]
        tint.frame = bounds
        addSubview(tint)
        let host = NSHostingView(rootView: Sidebar(model: model))
        host.sizingOptions = []
        host.frame = sidebar.bounds
        host.autoresizingMask = [.width, .height]
        sidebar.addSubview(host)
        addSubview(sidebar)
        addSubview(canvas)
        addSubview(findBar)
        addSubview(divider)
        divider.showsGrabber = false
        divider.setAccessibilityLabel("Resize sidebar")
        divider.drag = { [weak self] point in
            guard let self else { return }
            model.resizeSidebar(min(400, max(205, point.x)))
            self.needsLayout = true
        }
        canvas.onResize = { id, fraction in model.resize(id, fraction: fraction) }
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        background.frame = bounds
        tint.frame = bounds
        let top = safeAreaInsets.top
        let height = max(0, bounds.height - top)
        let hidden = model.session.sidebarHidden
        let width = hidden ? 0 : min(400, max(205, model.session.sidebarWidth), bounds.width * 0.5)
        let gutter = Self.gutter
        sidebar.isHidden = hidden
        divider.isHidden = hidden
        sidebar.frame = NSRect(x: 0, y: 0, width: width, height: height)
        divider.setAccessibilityValueDescription("\(Int(width)) points")
        divider.frame = NSRect(x: width - 2, y: 0, width: gutter, height: height)
        let left = hidden ? gutter : width + 2
        let available = max(0, bounds.width - left - gutter)
        canvas.frame = NSRect(x: left, y: gutter, width: available, height: max(0, height - gutter * 1.5))
        // The find bar floats over the top-right corner of the page.
        let barWidth = min(420, max(0, available - 24))
        findBar.frame = NSRect(x: canvas.frame.maxX - barWidth - 12, y: canvas.frame.maxY - findBar.frame.height - 12,
                               width: barWidth, height: findBar.frame.height)
    }
}

private final class TintView: NSView {
    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = (dark ? NSColor(white: 0.06, alpha: 0.86) : NSColor(white: 0.93, alpha: 0.72)).cgColor
    }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

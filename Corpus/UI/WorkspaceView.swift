import AppKit
import SwiftUI

/// One continuous translucent surface runs under the toolbar, the sidebar
/// and the gutters between panes. Pane contents float on it as cards.
final class WorkspaceView: NSView {
    static let gutter: CGFloat = 8

    let canvas = PaneCanvas()
    private(set) var developerTools: DeveloperTools?
    private(set) var developerToolsTip: NSView?
    private let toolsDivider = ResizeHandle(sideBySide: false)
    private var toolsHeight: CGFloat = 370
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
        addSubview(toolsDivider)
        toolsDivider.isHidden = true
        toolsDivider.setAccessibilityLabel("Resize Developer Tools")
        toolsDivider.drag = { [weak self] point in
            guard let self, developerTools?.mode == .docked else { return }
            let proposed = point.y - Self.gutter * 1.5
            toolsHeight = dockHeight(proposed, available: canvas.frame.maxY - Self.gutter)
            needsLayout = true
        }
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

    func showDeveloperToolsTip(openSettings: @escaping () -> Void) {
        let tip = NSHostingView(rootView: DeveloperToolsTip { [weak self] shouldOpen in
            self?.dismissDeveloperToolsTip()
            if shouldOpen { openSettings() }
        })
        tip.sizingOptions = []
        addSubview(tip)
        developerToolsTip = tip
        needsLayout = true
    }

    func dismissDeveloperToolsTip() {
        guard let developerToolsTip else { return }
        developerToolsTip.removeFromSuperview()
        self.developerToolsTip = nil
        needsLayout = true
    }

    func dock(_ tools: DeveloperTools) {
        developerTools?.close()
        developerTools = tools
        addSubview(tools, positioned: .below, relativeTo: findBar)
        tools.onClose = { [weak self] in
            guard let self else { return }
            developerTools?.removeFromSuperview()
            developerTools = nil
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        tools.attach()
    }

    private func dockHeight(_ height: CGFloat, available: CGFloat) -> CGFloat {
        // Keep the page reachable even at the window's minimum size.
        min(max(210, height.rounded()), max(0, available - Self.gutter - 110))
    }

    private func layoutTools(in area: NSRect) {
        let mode = developerTools?.mode
        toolsDivider.isHidden = mode != .docked
        canvas.isHidden = mode == .maximized
        guard let tools = developerTools else {
            canvas.frame = area
            return
        }
        if mode == .maximized {
            findBar.dismiss()
            tools.frame = area
            return
        }
        let height = mode == .minimized ? DeveloperTools.barHeight : dockHeight(toolsHeight, available: area.height)
        let (dock, rest) = area.divided(atDistance: height, from: .minYEdge)
        let (divider, page) = rest.divided(atDistance: Self.gutter, from: .minYEdge)
        tools.frame = dock
        toolsDivider.frame = divider
        toolsDivider.setAccessibilityValueDescription("\(Int(height)) points")
        canvas.frame = page
    }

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
        var area = NSRect(x: left, y: gutter, width: available, height: max(0, height - gutter * 1.5))
        if let developerToolsTip {
            let (banner, rest) = area.divided(atDistance: available < 540 ? 64 : 40, from: .maxYEdge)
            developerToolsTip.frame = banner
            area = rest
        }
        layoutTools(in: area)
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

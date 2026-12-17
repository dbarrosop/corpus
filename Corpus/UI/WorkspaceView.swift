import AppKit
import SwiftUI

final class WorkspaceView: NSView {
    let canvas = PaneCanvas()
    private let sidebar = NSVisualEffectView()
    private let divider = ResizeHandle(sideBySide: true)
    private let model: WorkspaceController

    init(model: WorkspaceController) {
        self.model = model
        super.init(frame: NSRect(x: 0, y: 0, width: 1200, height: 780))
        sidebar.material = .sidebar
        sidebar.blendingMode = .behindWindow
        let host = NSHostingView(rootView: Sidebar(model: model))
        host.sizingOptions = []
        host.frame = sidebar.bounds
        host.autoresizingMask = [.width, .height]
        sidebar.addSubview(host)
        addSubview(sidebar)
        addSubview(canvas)
        addSubview(divider)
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
        let hidden = model.session.sidebarHidden
        let width = hidden ? 0 : min(400, max(205, model.session.sidebarWidth), bounds.width * 0.5)
        sidebar.isHidden = hidden
        divider.isHidden = hidden
        sidebar.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        divider.frame = NSRect(x: width - 2, y: 0, width: 7, height: bounds.height)
        canvas.frame = NSRect(x: width + 5, y: 5, width: max(0, bounds.width - width - 10), height: max(0, bounds.height - 10))
    }
}

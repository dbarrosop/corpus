import AppKit

/// AppKit owns the divider and dock controls. The inspector, its target
/// connection and all recording state belong to Chromium.
final class DeveloperTools: NSView {
    enum Mode { case docked, minimized, maximized }
    static let barHeight: CGFloat = 28
    private(set) var mode: Mode = .docked
    var onClose: (() -> Void)?

    // This view provides the dock's geometry and a CDP connection to the
    // frontend, not to the inspected page. CEF renders in its own NSWindow.
    let contentView = BrowserView()
    private(set) var inspector: NSWindow?
    private weak var browser: BrowserSession?
    private let title = NSButton()
    private let minimizeButton = NSButton()
    private let maximizeButton = NSButton()
    private let closeButton = NSButton()
    private var networkRequested = false
    private var frontendLoaded = false

    init(browser: BrowserSession) {
        self.browser = browser
        super.init(frame: NSRect(x: 0, y: 0, width: 920, height: 370))
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Chromium DevTools")
        title.title = "Chromium DevTools"
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.isBordered = false
        title.alignment = .left
        title.target = self
        title.action = #selector(reveal)
        for control in [title, minimizeButton, maximizeButton, closeButton] { addSubview(control) }
        configure(closeButton, "xmark", "Close Developer Tools", #selector(dismiss))
        updateButtons()
        addSubview(contentView)
        // Let DevTools manage its own zoom and focus.
        contentView.ready = nil
        contentView.loaded = { [weak self] address, _ in
            guard let self, address.hasPrefix("devtools://devtools/bundled/") else { return }
            frontendLoaded = true
            if networkRequested { selectNetwork() }
        }
    }

    required init?(coder: NSCoder) { nil }

    func attach() {
        browser?.webView.whenInspectorAvailable { [weak self] page in
            guard let self, onClose != nil, let parent = window else { return }
            let child = page.attachInspector(contentView) { [weak self] in self?.finish(closeBrowser: false) }
            guard let child else {
                close()
                NSSound.beep()
                return
            }
            inspector = child
            // Chromium can open the inspector with .fullScreen already set.
            // Strip only the window controls: only AppKit may clear that bit.
            child.styleMask.subtract([.titled, .closable, .miniaturizable])
            child.isMovable = false
            child.hasShadow = false
            child.isExcludedFromWindowsMenu = true
            child.collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
            NotificationCenter.default.addObserver(self, selector: #selector(positionInspector),
                                                   name: NSWindow.didResizeNotification, object: parent)
            positionInspector()
        }
    }

    private func configure(_ button: NSButton, _ symbol: String, _ label: String, _ action: Selector) {
        button.isBordered = false
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.contentTintColor = .secondaryLabelColor
        button.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
    }

    private func updateButtons() {
        let minimized = mode == .minimized
        let maximized = mode == .maximized
        configure(minimizeButton, minimized ? "chevron.up" : "minus",
                  minimized ? "Restore Developer Tools" : "Minimize Developer Tools", #selector(minimize))
        configure(maximizeButton, maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                  maximized ? "Restore Developer Tools" : "Maximize Developer Tools", #selector(maximize))
    }

    override func layout() {
        super.layout()
        let top = bounds.height - Self.barHeight
        let controls = [minimizeButton, maximizeButton, closeButton]
        let right = bounds.width - 6 - CGFloat(controls.count * 26)
        for (index, button) in controls.enumerated() {
            button.frame = NSRect(x: right + CGFloat(index * 26), y: top + 1, width: 26, height: 26)
        }
        title.frame = NSRect(x: 10, y: top, width: max(0, right - 16), height: Self.barHeight)
        contentView.isHidden = mode == .minimized
        contentView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, top))
        positionInspector()
    }

    @objc private func positionInspector() {
        guard let inspector, let parent = window else { return }
        guard mode != .minimized, !contentView.bounds.isEmpty else {
            inspector.parent?.removeChildWindow(inspector)
            inspector.orderOut(nil)
            return
        }
        let target = parent.convertToScreen(contentView.convert(contentView.bounds, to: nil))
        if inspector.frame != target {
            // Keep the child aligned even when the sidebar or the divider
            // moves. Only the workspace should be independently resizable.
            inspector.minSize = .zero
            inspector.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            inspector.setFrame(target, display: true)
            inspector.minSize = target.size
            inspector.maxSize = target.size
        }
        if inspector.parent !== parent {
            parent.addChildWindow(inspector, ordered: .above)
            inspector.orderFront(nil)
        }
    }

    @objc func minimize() { setMode(mode == .minimized ? .docked : .minimized) }
    @objc func maximize() { setMode(mode == .maximized ? .docked : .maximized) }
    func restore() { setMode(.docked) }

    @objc func reveal() {
        if mode == .minimized { restore() }
        inspector?.makeKey()
    }

    private func setMode(_ next: Mode) {
        guard next != mode else { return }
        mode = next
        updateButtons()
        needsLayout = true
        superview?.needsLayout = true
        superview?.layoutSubtreeIfNeeded()
        if mode == .minimized {
            window?.makeKey()
            window?.makeFirstResponder(browser?.webView)
        } else {
            inspector?.makeKey()
        }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 0.5
    }

    func showNetwork() {
        reveal()
        guard frontendLoaded else { networkRequested = true; return }
        selectNetwork()
    }

    private func selectNetwork() {
        networkRequested = false
        // CEF has no panel argument. The bundled frontend installs its panel
        // handlers *after* load. Wait for its initial panel before asking
        // Chromium to switch, or startup will overwrite the selection.
        contentView.evaluateJavaScript("""
            (async () => {
                if (location.protocol !== 'devtools:' || location.host !== 'devtools') return false;
                for (let attempt = 0; attempt < 100; ++attempt) {
                    if (globalThis.DevToolsAPI?.showPanel && Object.keys(globalThis.UI?.panels ?? {}).length) {
                        DevToolsAPI.showPanel('network');
                        return true;
                    }
                    await new Promise(resolve => setTimeout(resolve, 50));
                }
                return false;
            })()
            """, in: .page) { [weak self] result in
            if self?.onClose != nil, (try? result.get()) as? Bool != true { NSSound.beep() }
        }
    }

    @objc func dismiss() {
        let parent = window
        close()
        parent?.makeKey()
        parent?.makeFirstResponder(browser?.webView)
    }

    func close() { finish(closeBrowser: true) }

    private func finish(closeBrowser: Bool) {
        guard let onClose else { return }
        self.onClose = nil
        NotificationCenter.default.removeObserver(self)
        if let inspector {
            inspector.parent?.removeChildWindow(inspector)
            inspector.orderOut(nil)
            self.inspector = nil
        }
        contentView.loaded = nil
        if closeBrowser, contentView.hasBrowser { browser?.webView.closeDevTools() }
        onClose()
    }
}

extension WorkspaceWindowController {
    @objc func showDeveloperTools() {
        guard let browser = model.browser else { return }
        if let developerPanel { developerPanel.reveal() }
        else { workspace.dock(DeveloperTools(browser: browser)) }
    }

    @objc func toggleInspection() {
        if let developerPanel, developerPanel.mode != .minimized { developerPanel.dismiss() }
        else { showDeveloperTools() }
    }

    @objc func showNetwork() {
        if developerPanel == nil { showDeveloperTools() }
        developerPanel?.showNetwork()
    }

    @objc func reloadOrigin() {
        guard let browser = model.browser, browser.currentURL != nil else { return }
        if browser.retryURL != nil { browser.reload() }
        else { browser.webView.reloadFromOrigin() }
    }
}

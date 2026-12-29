import AppKit

/// One transient child per active browser. The Chromium window owns the
/// extension's keyboard focus and content; AppKit owns placement and dismissal.
@MainActor
final class ExtensionPopup: NSObject {
    let action: ExtensionAction
    let window: NSWindow
    private let store: ChromiumProfile
    private weak var button: NSView?
    private var monitor: Any?
    private var onClose: (() -> Void)?

    init?(action: ExtensionAction, store: ChromiumProfile, parent: NSWindow, tabID: Int32? = nil, onClose: @escaping () -> Void) {
        let identifier = NSToolbarItem.Identifier("Extension.\(action.id)")
        let button = parent.toolbar?.visibleItems?.first { $0.itemIdentifier == identifier }?.view
        // Chrome limits action popups to 800 × 600. Use that as a ceiling,
        // not a preferred size: Blink measures the actual extension document.
        let bounds = Self.frame(in: parent, button: button, size: NSSize(width: 800, height: 600))
        guard let window = store.showExtension(action.url, in: parent, frame: bounds, tabID: tabID ?? -1,
                                               resize: Self.resizeHandler(for: button)) else { return nil }
        // A popup that fills the initial viewport may not trigger a resize.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak window] in
            guard let window, window.parent != nil, window.alphaValue == 0 else { return }
            window.alphaValue = 1
        }
        self.window = window
        self.store = store
        self.action = action
        self.button = button
        self.onClose = onClose
        super.init()
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            center.addObserver(self, selector: #selector(dismissOnChange(_:)), name: name, object: window)
        }
        for name in [NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification, NSWindow.didResizeNotification] {
            center.addObserver(self, selector: #selector(dismissOnChange(_:)), name: name, object: parent)
        }
        center.addObserver(self, selector: #selector(dismissOnChange(_:)),
                           name: NSApplication.didResignActiveNotification, object: NSApp)
        let events: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    private static func resizeHandler(for button: NSView?) -> (NSWindow, NSSize) -> Void {
        var pending: NSSize?
        return { [weak button] window, size in
            // Coalesce intermediate layouts without waiting indefinitely for
            // an animated document to settle. Don't resize inside a CEF callback.
            let scheduled = pending != nil
            pending = size
            guard !scheduled else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(40)) { [weak window, weak button] in
                guard let window, let parent = window.parent, let size = pending else { return }
                pending = nil
                let frame = Self.frame(in: parent, button: button, size: size)
                if window.frame != frame { window.setFrame(frame, display: true) }
                window.alphaValue = 1
            }
        }
    }

    private static func frame(in parent: NSWindow, button: NSView?, size: NSSize) -> NSRect {
        // Recompute the anchor on every layout, including toolbar overflow.
        let anchor = button.flatMap { view in
            view.window === parent ? view.convert(view.bounds, to: nil) : nil
        } ?? NSRect(x: parent.contentLayoutRect.maxX - 20, y: parent.contentLayoutRect.maxY, width: 0, height: 0)
        return frame(below: parent.convertToScreen(anchor), size: size, screen: parent.screen?.visibleFrame ?? parent.frame)
    }

    static func frame(below anchor: NSRect, size: NSSize, screen: NSRect) -> NSRect {
        let area = screen.insetBy(dx: 6, dy: 6)
        let width = min(area.width, size.width), height = min(area.height, size.height)
        let left = min(max(area.minX, anchor.midX - width / 2), area.maxX - width)
        let bottom = min(max(area.minY, anchor.minY - height - 6), area.maxY - height)
        return NSRect(x: left.rounded(), y: bottom.rounded(), width: width, height: height)
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        if event.type == .keyDown {
            if event.keyCode == 53 {
                let parent = window.parent
                dismiss()
                parent?.makeKey()
                return nil
            }
        } else if event.window !== window {
            // Swallow a second press on our own button so it doesn't reopen
            // the popup on mouse-up. Let all other clicks continue normally.
            let toggle = event.type == .leftMouseDown && button.map { view in
                view.window === event.window && view.bounds.contains(view.convert(event.locationInWindow, from: nil))
            } == true
            dismiss()
            if toggle {
                event.window?.makeKey()
                return nil
            }
        }
        return event
    }

    @objc private func dismissOnChange(_ notification: Notification) {
        let closing = notification.name == NSWindow.willCloseNotification
        dismiss(alreadyClosing: closing && notification.object as? NSWindow === window)
    }

    func dismiss(alreadyClosing: Bool = false) {
        guard let onClose else { return }
        self.onClose = nil
        NotificationCenter.default.removeObserver(self)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window.parent?.removeChildWindow(window)
        if !alreadyClosing {
            window.orderOut(nil)
            store.closeExtension(action.url)
        }
        onClose()
    }
}

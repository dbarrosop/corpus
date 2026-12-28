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

    init?(action: ExtensionAction, store: ChromiumProfile, parent: NSWindow, onClose: @escaping () -> Void) {
        let identifier = NSToolbarItem.Identifier("Extension.\(action.id)")
        let button = parent.toolbar?.visibleItems?.first { $0.itemIdentifier == identifier }?.view
        // Menu/keyboard actions still work when the item is in toolbar overflow.
        let anchor = button.flatMap { view in
            view.window === parent ? view.convert(view.bounds, to: nil) : nil
        } ?? NSRect(x: parent.contentLayoutRect.maxX - 20, y: parent.contentLayoutRect.maxY, width: 0, height: 0)
        let screen = parent.screen?.visibleFrame ?? parent.frame
        let target = parent.convertToScreen(anchor)
        // The bundled Proton popup declares 600 x 430 CSS pixels.
        let size = action.isProtonPass ? NSSize(width: 600, height: 430) : NSSize(width: 400, height: 540)
        let frame = Self.frame(below: target, size: size, screen: screen)
        guard let window = store.showExtension(action.url, in: parent, frame: frame) else { return nil }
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

    static func frame(below anchor: NSRect, size: NSSize, screen: NSRect) -> NSRect {
        let area = screen.insetBy(dx: 6, dy: 6)
        let width = min(area.width, size.width), height = min(area.height, size.height)
        let left = min(max(area.minX, anchor.midX - width / 2), area.maxX - width)
        let bottom = min(max(area.minY, anchor.minY - height - 6), area.maxY - height)
        return NSRect(x: left.rounded(), y: bottom.rounded(), width: width, height: height)
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        if event.type == .keyDown {
            let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
            let toggle = action.isProtonPass && flags == [.command, .shift] &&
                event.charactersIgnoringModifiers?.lowercased() == "x"
            if event.keyCode == 53 || toggle {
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

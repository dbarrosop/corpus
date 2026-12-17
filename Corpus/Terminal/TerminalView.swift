import AppKit
import GhosttyKit

@MainActor
final class TerminalView: NSView {
    private(set) var surface: ghostty_surface_t?
    var onTitle: ((String) -> Void)?
    var onDirectory: ((String) -> Void)?
    var onOpen: ((URL) -> Void)?
    var onClose: ((Bool) -> Void)?
    var onCommandFinished: ((Int16, UInt64) -> Void)?
    var onFocus: (() -> Void)?
    var marked = NSAttributedString()
    var markedSelection = NSRange(location: NSNotFound, length: 0)
    var committed: String?
    private var tracking: NSTrackingArea?
    private var displayID: UInt32?

    init(directory: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("Terminal")
        let runtime = GhosttyRuntime.shared
        if let app = runtime.app {
            // Ghostty installs and manages its own Metal layer on this view.
            var options = ghostty_surface_config_new()
            let pointer = Unmanaged.passUnretained(self).toOpaque()
            options.platform_tag = GHOSTTY_PLATFORM_MACOS
            options.platform.macos.nsview = pointer
            options.userdata = pointer
            options.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 1)
            let path = Self.validDirectory(directory) ?? NSHomeDirectory()
            surface = path.withCString {
                options.working_directory = $0
                return ghostty_surface_new(app, &options)
            }
        }
        if let surface {
            ghostty_surface_set_focus(surface, false)
            updateAppearance()
        } else {
            let error = NSTextField(labelWithString: "Could not start Ghostty. Check Console and your Ghostty configuration.")
            addSubview(error)
            error.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                error.centerXAnchor.constraint(equalTo: centerXAnchor),
                error.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }
    }

    required init?(coder: NSCoder) { nil }

    static func validDirectory(_ path: String) -> String? {
        var directory: ObjCBool = false
        guard path.hasPrefix("/"), !path.utf8.contains(0),
              FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue else { return nil }
        return path
    }

    var needsConfirmation: Bool {
        guard let surface else { return false }
        return ghostty_surface_needs_confirm_quit(surface)
    }

    func close() {
        onClose = nil
        onCommandFinished = nil
        onTitle = nil
        onDirectory = nil
        onOpen = nil
        onFocus = nil
        guard let surface else { return }
        self.surface = nil
        ghostty_surface_free(surface)
    }

    // Expose only the visible viewport on request, never background scrollback.
    override func accessibilityValue() -> Any? {
        guard window?.isVisible == true else { return nil }
        return text(selectionOnly: false)
    }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, true) }
        onFocus?()
        return true
    }

    override func resignFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, false) }
        return true
    }

    func setVisible(_ visible: Bool) {
        guard let surface else { return }
        ghostty_surface_set_occlusion(surface, visible)
        if visible {
            updateSize()
            ghostty_surface_refresh(surface)
        } else {
            ghostty_surface_set_focus(surface, false)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateSize()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSize()
    }

    func updateSize() {
        guard let window, let surface, bounds.width > 0, bounds.height > 0 else { return }
        let scale = window.backingScaleFactor
        let size = convertToBacking(bounds).size
        layer?.contentsScale = scale
        if let display = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
           displayID != display.uint32Value {
            displayID = display.uint32Value
            ghostty_surface_set_display_id(surface, display.uint32Value)
        }
        ghostty_surface_set_content_scale(surface, scale, scale)
        ghostty_surface_set_size(surface, UInt32(size.width), UInt32(size.height))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        guard let surface else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ghostty_surface_set_color_scheme(surface, dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
    }

    // Read only on a user gesture. Never sample or store terminal output in the workspace.
    func text(selectionOnly: Bool) -> String? {
        guard let surface else { return nil }
        var buffer = ghostty_text_s()
        if selectionOnly {
            guard ghostty_surface_read_selection(surface, &buffer) else { return nil }
        } else {
            var range = ghostty_selection_s()
            range.top_left.tag = GHOSTTY_POINT_VIEWPORT
            range.top_left.coord = GHOSTTY_POINT_COORD_TOP_LEFT
            range.bottom_right.tag = GHOSTTY_POINT_VIEWPORT
            range.bottom_right.coord = GHOSTTY_POINT_COORD_BOTTOM_RIGHT
            guard ghostty_surface_read_text(surface, range, &buffer) else { return nil }
        }
        defer { ghostty_surface_free_text(surface, &buffer) }
        guard let bytes = buffer.text else { return nil }
        return String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(buffer.text_len)), as: UTF8.self)
    }

    @objc func copy(_ sender: Any?) {
        guard let text = text(selectionOnly: true) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        if text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            let alert = NSAlert()
            alert.messageText = "Paste control characters or multiple lines?"
            alert.informativeText = "This may execute commands in the terminal."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Paste")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        // The text API treats this explicit user paste as confirmed and
        // applies bracketed paste when the running program has enabled it.
        guard let surface else { return }
        text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
    }

    override func selectAll(_ sender: Any?) {
        guard let surface else { return }
        let action = "select_all"
        _ = ghostty_surface_binding_action(surface, action, UInt(action.utf8.count))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }
    override func mouseMoved(with event: NSEvent) {
        guard let surface else { return }
        let point = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, point.x, bounds.height - point.y, event.modifierFlags.ghostty)
    }

    override func mouseExited(with event: NSEvent) {
        if let surface { ghostty_surface_mouse_pos(surface, -1, -1, event.modifierFlags.ghostty) }
    }

    override func mouseDown(with event: NSEvent) { mouse(event, GHOSTTY_MOUSE_LEFT, GHOSTTY_MOUSE_PRESS) }
    override func mouseUp(with event: NSEvent) { mouse(event, GHOSTTY_MOUSE_LEFT, GHOSTTY_MOUSE_RELEASE) }
    override func rightMouseDown(with event: NSEvent) { mouse(event, GHOSTTY_MOUSE_RIGHT, GHOSTTY_MOUSE_PRESS) }
    override func rightMouseUp(with event: NSEvent) { mouse(event, GHOSTTY_MOUSE_RIGHT, GHOSTTY_MOUSE_RELEASE) }
    override func otherMouseDown(with event: NSEvent) { mouse(event, GHOSTTY_MOUSE_MIDDLE, GHOSTTY_MOUSE_PRESS) }
    override func otherMouseUp(with event: NSEvent) { mouse(event, GHOSTTY_MOUSE_MIDDLE, GHOSTTY_MOUSE_RELEASE) }
    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func rightMouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func otherMouseDragged(with event: NSEvent) { mouseMoved(with: event) }

    private func mouse(_ event: NSEvent, _ button: ghostty_input_mouse_button_e, _ state: ghostty_input_mouse_state_e) {
        guard let surface else { return }
        if state == GHOSTTY_MOUSE_PRESS { window?.makeFirstResponder(self) }
        mouseMoved(with: event)
        _ = ghostty_surface_mouse_button(surface, state, button, event.modifierFlags.ghostty)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        let momentum: Int32 = switch event.momentumPhase {
        case .began: 1
        case .stationary: 2
        case .changed: 3
        case .ended: 4
        case .cancelled: 5
        case .mayBegin: 6
        default: 0
        }
        let precise = event.hasPreciseScrollingDeltas
        let speed = precise ? 2.0 : 1.0
        let mods = (momentum << 1) | (precise ? 1 : 0)
        ghostty_surface_mouse_scroll(surface, event.scrollingDeltaX * speed, event.scrollingDeltaY * speed, mods)
    }
}

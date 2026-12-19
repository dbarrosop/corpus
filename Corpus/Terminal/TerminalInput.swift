import AppKit
import GhosttyKit

extension NSEvent.ModifierFlags {
    var ghostty: ghostty_input_mods_e {
        var bits = GHOSTTY_MODS_NONE.rawValue
        if contains(.shift) { bits |= GHOSTTY_MODS_SHIFT.rawValue }
        if contains(.control) { bits |= GHOSTTY_MODS_CTRL.rawValue }
        if contains(.option) { bits |= GHOSTTY_MODS_ALT.rawValue }
        if contains(.command) { bits |= GHOSTTY_MODS_SUPER.rawValue }
        if contains(.capsLock) { bits |= GHOSTTY_MODS_CAPS.rawValue }
        if rawValue & UInt(NX_DEVICERALTKEYMASK) != 0 { bits |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
        return ghostty_input_mods_e(rawValue: bits)
    }
}

extension TerminalView: @MainActor NSTextInputClient {
    override func keyDown(with event: NSEvent) {
        guard let surface else { return }
        noteTerminalInput()
        let wasComposing = hasMarkedText()
        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        // Let AppKit compose text, but keep control sequences and command
        // bindings in Ghostty's physical-key encoder, not Cocoa text commands.
        if !wasComposing && !event.modifierFlags.isDisjoint(with: [.control, .command]) {
            send(event, action, text: event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control)))
            return
        }
        let translated = ghostty_surface_key_translation_mods(surface, event.modifierFlags.ghostty)
        var input = event
        if event.modifierFlags.contains(.option), translated.rawValue & GHOSTTY_MODS_ALT.rawValue == 0 {
            let mods = event.modifierFlags.subtracting(.option)
            input = NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: mods,
                                     timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                                     characters: event.characters(byApplyingModifiers: mods) ?? "",
                                     charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                                     isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event
        }
        committed = ""
        interpretKeyEvents([input])
        let text = committed ?? ""
        committed = nil
        if wasComposing {
            if !text.isEmpty { sendCommit(text) }
            return
        }
        send(event, action, text: text.isEmpty ? input.characters : text,
             consumed: input.modifierFlags, composing: hasMarkedText() && text.isEmpty)
    }

    override func keyUp(with event: NSEvent) { send(event, GHOSTTY_ACTION_RELEASE) }

    override func flagsChanged(with event: NSEvent) {
        guard !hasMarkedText() else { return }
        let flag: NSEvent.ModifierFlags
        switch event.keyCode {
        case 56, 60: flag = .shift
        case 59, 62: flag = .control
        case 58, 61: flag = .option
        case 54, 55: flag = .command
        case 57: flag = .capsLock
        default: return
        }
        send(event, event.modifierFlags.contains(flag) ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE)
    }

    private func send(_ event: NSEvent, _ action: ghostty_input_action_e, text: String? = nil,
                      consumed: NSEvent.ModifierFlags? = nil, composing: Bool = false) {
        guard let surface else { return }
        var key = ghostty_input_key_s()
        key.action = action
        key.keycode = UInt32(event.keyCode)
        key.mods = event.modifierFlags.ghostty
        key.consumed_mods = (consumed ?? event.modifierFlags).subtracting([.control, .command]).ghostty
        key.composing = composing
        if event.type != .flagsChanged {
            key.unshifted_codepoint = event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        }
        if let text, let first = text.unicodeScalars.first, first.value >= 32, first.value != 127,
           !(0xf700...0xf8ff).contains(first.value) {
            text.withCString {
                key.text = $0
                _ = ghostty_surface_key(surface, key)
            }
        } else {
            _ = ghostty_surface_key(surface, key)
        }
    }

    private func sendCommit(_ text: String) {
        guard let surface else { return }
        noteTerminalInput()
        var key = ghostty_input_key_s()
        key.action = GHOSTTY_ACTION_PRESS
        text.withCString {
            key.text = $0
            _ = ghostty_surface_key(surface, key)
        }
    }

    override func doCommand(by selector: Selector) {
        // keyDown sends non-text keys to the terminal after interpretation.
    }

    func insertText(_ value: Any, replacementRange: NSRange) {
        let text = (value as? NSAttributedString)?.string ?? value as? String ?? ""
        if hasMarkedText() { unmarkText() }
        if committed != nil { committed?.append(text) }
        else { sendCommit(text) }
    }

    func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = value as? NSAttributedString ?? NSAttributedString(string: value as? String ?? "")
        markedSelection = selectedRange
        if let surface {
            marked.string.withCString { ghostty_surface_preedit(surface, $0, UInt(marked.string.utf8.count)) }
        }
    }

    func unmarkText() {
        marked = NSAttributedString()
        markedSelection = NSRange(location: NSNotFound, length: 0)
        if let surface { ghostty_surface_preedit(surface, nil, 0) }
    }

    func hasMarkedText() -> Bool { marked.length > 0 }
    func markedRange() -> NSRange { NSRange(location: hasMarkedText() ? 0 : NSNotFound, length: marked.length) }
    func selectedRange() -> NSRange { markedSelection }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard hasMarkedText(), range.location != NSNotFound else { return nil }
        let available = NSIntersectionRange(range, markedRange())
        guard available.length > 0 else { return nil }
        actualRange?.pointee = available
        return marked.attributedSubstring(from: available)
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface, let window else { return .zero }
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        let rect = NSRect(x: x, y: bounds.height - y, width: width, height: height)
        return window.convertToScreen(convert(rect, to: nil))
    }
}

extension TerminalView {
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let surface, !ghostty_surface_process_exited(surface),
              sender.draggingSourceOperationMask.contains(.copy),
              sender.draggingPasteboard.types?.contains(.fileURL) == true else { return [] }
        return .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropFiles(from: sender.draggingPasteboard)
    }

    func dropFiles(from board: NSPasteboard) -> Bool {
        guard surface != nil, let text = Self.droppedPaths(from: board),
              let window, !isHiddenOrHasHiddenAncestor, window.attachedSheet == nil,
              window.makeFirstResponder(self), window.firstResponder === self,
              let surface, !ghostty_surface_process_exited(surface) else { return false }
        noteTerminalInput()
        text.withCString { ghostty_surface_paste_text(surface, $0, UInt(text.utf8.count)) }
        return true
    }

    static func droppedPaths(from board: NSPasteboard) -> String? {
        guard let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
                as? [URL], !urls.isEmpty else { return nil }

        // Escape each path separately, leaving only the separators unescaped.
        // Control bytes can act as keystrokes even inside a quoted argument.
        let special = CharacterSet(charactersIn: "\\ ()[]{}<>\"'`!#$&;|*?~^")
        var text = ""
        for url in urls {
            var path = url.path(percentEncoded: false)
            guard url.isFileURL, path.hasPrefix("/") else { return nil }
            if path != "/", path.hasSuffix("/") { path.removeLast() }
            if !text.isEmpty { text.append(" ") }
            for scalar in path.unicodeScalars {
                guard scalar.properties.generalCategory != .control, !CharacterSet.newlines.contains(scalar) else { return nil }
                if special.contains(scalar) { text.append("\\") }
                text.unicodeScalars.append(scalar)
            }
        }
        return text
    }
}

import AppKit
import GhosttyKit

/// One runtime for the process. The host closes every surface before stop().
@MainActor
final class GhosttyRuntime {
    static let shared = GhosttyRuntime()
    private(set) var app: ghostty_app_t?
    private var config: ghostty_config_t?

    private init() {
        guard GhosttyBootstrap.ready, let config = ghostty_config_new() else { return }
        self.config = config
        ghostty_config_load_default_files(config)
        ghostty_config_load_recursive_files(config)
        ghostty_config_finalize(config)
        var callbacks = Self.callbacks()
        app = ghostty_app_new(&callbacks, config)
        setActive(NSApp.isActive)
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardChanged),
            name: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil)
    }

    @objc private func keyboardChanged() {
        if let app { ghostty_app_keyboard_changed(app) }
    }

    func setActive(_ active: Bool) {
        if let app { ghostty_app_set_focus(app, active) }
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        if let app { ghostty_app_free(app) }
        app = nil
        if let config { ghostty_config_free(config) }
        config = nil
    }

    // Only the owning TerminalView frees its surface, while still alive.
    // Copy transient C payloads before dispatch; never free inside a callback.
    private nonisolated static func view(_ data: UnsafeMutableRawPointer?) -> TerminalView? {
        guard let data else { return nil }
        return Unmanaged<TerminalView>.fromOpaque(data).takeUnretainedValue()
    }

    // Ghostty already decoded OSC 52. The representations are borrowed,
    // binary-safe buffers: copy only plain UTF-8 before leaving the callback.
    nonisolated static func clipboardText(_ location: ghostty_clipboard_e,
                                          _ contents: UnsafePointer<ghostty_clipboard_content_s>?,
                                          _ count: Int) -> String? {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, let contents, count > 0 else { return nil }
        for item in UnsafeBufferPointer(start: contents, count: count) {
            guard let mime = item.mime, String(cString: mime) == "text/plain",
                  let data = item.data, item.len > 0 else { continue }
            let bytes = UnsafeRawBufferPointer(start: data, count: item.len)
            guard !bytes.contains(0) else { return nil }
            return String(bytes: bytes, encoding: .utf8)
        }
        return nil
    }

    private nonisolated static func callbacks() -> ghostty_runtime_config_s {
        var runtime = ghostty_runtime_config_s()
        runtime.wakeup_cb = { _ in
            DispatchQueue.main.async {
                if let app = GhosttyRuntime.shared.app { ghostty_app_tick(app) }
            }
        }
        runtime.close_surface_cb = { data, alive in
            guard let terminal = GhosttyRuntime.view(data) else { return }
            DispatchQueue.main.async { [weak terminal] in terminal?.onClose?(alive) }
        }
        runtime.action_cb = { _, target, action in
            guard target.tag == GHOSTTY_TARGET_SURFACE,
                  let surface = target.target.surface,
                  let terminal = GhosttyRuntime.view(ghostty_surface_userdata(surface)) else { return false }
            switch action.tag {
            case GHOSTTY_ACTION_SET_TITLE, GHOSTTY_ACTION_SET_TAB_TITLE:
                guard let raw = action.action.set_title.title else { return false }
                let title = String(cString: raw)
                DispatchQueue.main.async { [weak terminal] in terminal?.receiveTitle(title) }
            case GHOSTTY_ACTION_PWD:
                guard let raw = action.action.pwd.pwd else { return false }
                let path = String(cString: raw)
                DispatchQueue.main.async { [weak terminal] in terminal?.onDirectory?(path) }
            case GHOSTTY_ACTION_DESKTOP_NOTIFICATION, GHOSTTY_ACTION_RING_BELL:
                // Mark the originating pane without copying message text out of Ghostty.
                DispatchQueue.main.async { [weak terminal] in terminal?.onNotification?() }
            case GHOSTTY_ACTION_COMMAND_FINISHED:
                let status = action.action.command_finished.exit_code
                let duration = action.action.command_finished.duration
                DispatchQueue.main.async { [weak terminal] in terminal?.onCommandFinished?(status, duration) }
            case GHOSTTY_ACTION_OPEN_URL:
                // Return true even for blocked targets. Returning false tells
                // Ghostty to fall back to the platform's external URL opener.
                let link = action.action.open_url
                guard let bytes = link.url,
                      let text = String(bytes: UnsafeRawBufferPointer(start: bytes, count: Int(link.len)), encoding: .utf8),
                      let url = URL(string: text), url.isWebAddress else { return true }
                DispatchQueue.main.async { [weak terminal] in terminal?.onOpen?(url) }
            default:
                return false
            }
            return true
        }
        // Paste remains an explicit AppKit gesture. Programs (including
        // remote ones) can copy text out, but never read the pasteboard.
        runtime.read_clipboard_cb = { _, _, _, _, _, _ in GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        runtime.write_clipboard_cb = { data, location, contents, count, confirm in
            guard let terminal = GhosttyRuntime.view(data),
                  let text = GhosttyRuntime.clipboardText(location, contents, count) else { return }
            DispatchQueue.main.async { [weak terminal] in
                terminal?.writeClipboard(text, confirm: confirm)
            }
        }
        runtime.confirm_read_clipboard_cb = { data, _, state, _ in
            guard let terminal = GhosttyRuntime.view(data) else { return }
            let request = UInt(bitPattern: state)
            MainActor.assumeIsolated {
                if let handle = terminal.surface { ghostty_surface_deny_clipboard_request(handle, UnsafeMutableRawPointer(bitPattern: request)) }
            }
        }
        return runtime
    }
}

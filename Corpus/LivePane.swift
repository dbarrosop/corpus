import AppKit
import WebKit

/// Owned by pane ID, not by the transient split view hierarchy.
@MainActor
enum LivePane {
    case browser(BrowserSession)
    case terminal(TerminalView)

    var view: NSView {
        switch self {
        case .browser(let session): session.webView
        case .terminal(let terminal): terminal
        }
    }

    var needsConfirmation: Bool {
        if case let .terminal(terminal) = self { return terminal.needsConfirmation }
        return false
    }

    func setVisible(_ visible: Bool) {
        if case let .terminal(terminal) = self { terminal.setVisible(visible) }
    }

    func close() {
        view.removeFromSuperview()
        switch self {
        case .browser(let browser): browser.close()
        case .terminal(let terminal): terminal.close()
        }
    }
}

import AppKit
import GhosttyKit
import WebKit
import XCTest
@testable import Corpus

final class NativeTests: XCTestCase {
    @MainActor
    func testRealWebContent() async throws {
        let session = BrowserSession(url: nil)
        defer { session.close() }
        let view = session.webView
        view.loadHTMLString("<title>Corpus Test</title><p>Live document</p>", baseURL: nil)
        try await eventually { view.title == "Corpus Test" }
        view.isHidden = true
        view.isHidden = false
        let text = try await view.evaluateJavaScript("document.body.innerText")
        XCTAssertEqual(text as? String, "Live document")
    }

    @MainActor
    func testRealTerminal() async throws {
        let terminal = TerminalView(directory: NSHomeDirectory())
        let window = NSWindow(contentRect: terminal.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = terminal
        defer {
            window.contentView = nil
            terminal.close()
        }
        let surface = try XCTUnwrap(terminal.surface)
        try await eventually { ghostty_surface_foreground_pid(surface) != 0 }
        let pid = ghostty_surface_foreground_pid(surface)
        XCTAssertNotNil(terminal.layer)
        terminal.setVisible(false)
        terminal.setVisible(true)
        XCTAssertEqual(pid, ghostty_surface_foreground_pid(surface))
        let size = ghostty_surface_size(surface)
        XCTAssertGreaterThan(size.columns, 0)
        // Type, but never submit, input to the user's shell.
        terminal.insertText("corpus-inpu", replacementRange: NSRange(location: NSNotFound, length: 0))
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                  timestamp: 0, windowNumber: window.windowNumber,
                                                  context: nil, characters: "t", charactersIgnoringModifiers: "t",
                                                  isARepeat: false, keyCode: 17))
        terminal.keyDown(with: event)
        try await eventually {
            var text = ghostty_text_s()
            var selection = ghostty_selection_s()
            selection.top_left.tag = GHOSTTY_POINT_SCREEN
            selection.top_left.coord = GHOSTTY_POINT_COORD_TOP_LEFT
            selection.bottom_right.tag = GHOSTTY_POINT_SCREEN
            selection.bottom_right.coord = GHOSTTY_POINT_COORD_BOTTOM_RIGHT
            guard ghostty_surface_read_text(surface, selection, &text) else { return false }
            defer { ghostty_surface_free_text(surface, &text) }
            return String(cString: text.text).contains("corpus-input")
        }
        XCTAssertTrue(terminal.text(selectionOnly: false)?.contains("corpus-input") == true)
    }

    @MainActor
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Native session did not become ready")
    }
}

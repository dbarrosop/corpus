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

    func testTerminalClipboardRequiresLengthDelimitedPlainText() {
        func decode(_ bytes: [UInt8], length: Int, mime: String = "text/plain",
                    location: ghostty_clipboard_e = GHOSTTY_CLIPBOARD_STANDARD) -> String? {
            mime.withCString { type in
                bytes.withUnsafeBytes { buffer in
                    var item = ghostty_clipboard_content_s(mime: type,
                        data: buffer.baseAddress?.assumingMemoryBound(to: CChar.self), len: length)
                    return GhosttyRuntime.clipboardText(location, &item, 1)
                }
            }
        }

        // Ghostty's data is not a C string. Bytes past len are not part of the copy.
        XCTAssertEqual(decode(Array("é!extra".utf8), length: 3), "é!")
        XCTAssertNil(decode([0xff], length: 1))
        XCTAssertNil(decode([65, 0, 66], length: 3))
        XCTAssertNil(decode([65], length: 1, mime: "text/html"))
        XCTAssertNil(decode([65], length: 1, location: GHOSTTY_CLIPBOARD_SELECTION))
        XCTAssertNil(GhosttyRuntime.clipboardText(GHOSTTY_CLIPBOARD_STANDARD, nil, 0))
    }

    @MainActor
    func testDroppedPathsUseOnlyFileURLsAndEscapeEachArgument() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = NSPasteboardItem()
        let file = URL(fileURLWithPath: #"/tmp/it's $(a);[b]\c*.png"#, isDirectory: false)
        item.setString(file.absoluteString, forType: .fileURL)
        item.setString("not the path\n", forType: .string)
        let folder = URL(fileURLWithPath: "/tmp/🐈‍⬛ & 100%", isDirectory: true)
        XCTAssertTrue(board.writeObjects([item, folder as NSURL]))
        XCTAssertEqual(TerminalView.droppedPaths(from: board),
                       #"/tmp/it\'s\ \$\(a\)\;\[b\]\\c\*.png /tmp/🐈‍⬛\ \&\ 100%"#)

        board.clearContents()
        board.setString("file:///tmp/only-text", forType: .string)
        XCTAssertNil(TerminalView.droppedPaths(from: board))
        board.clearContents()
        XCTAssertTrue(board.writeObjects([try XCTUnwrap(NSURL(string: "https://example.com/image.png"))]))
        XCTAssertNil(TerminalView.droppedPaths(from: board))
        for code in ["%00", "%09", "%0A", "%0D", "%1B", "%7F"] {
            board.clearContents()
            let unsafe = try XCTUnwrap(NSURL(string: "file:///tmp/one\(code)two"))
            XCTAssertTrue(board.writeObjects([folder as NSURL, unsafe]))
            XCTAssertNil(TerminalView.droppedPaths(from: board), "Unsafe path with \(code)")
        }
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

        let drag = NSPasteboard.withUniqueName()
        let clipboard = NSPasteboard.withUniqueName()
        defer { drag.releaseGlobally(); clipboard.releaseGlobally() }
        terminal.pasteboard = clipboard
        clipboard.setString("unchanged", forType: .string)
        XCTAssertTrue(terminal.registeredDraggedTypes.contains(.fileURL))
        XCTAssertTrue(drag.writeObjects([NSURL(fileURLWithPath: "/tmp/My File.png")]))
        window.makeFirstResponder(nil)
        XCTAssertTrue(terminal.dropFiles(from: drag))
        XCTAssertTrue(window.firstResponder === terminal)
        XCTAssertEqual(clipboard.string(forType: .string), "unchanged")
        try await eventually {
            terminal.text(selectionOnly: false)?.contains(#"/tmp/My\ File.png"#) == true
        }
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

import SwiftUI
import WebKit
import XCTest
@testable import Corpus

final class DeveloperTests: XCTestCase {
    @MainActor
    func testNetworkLogBoundariesAndHAR() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/path?key=hidden#token"))
        let safe = try XCTUnwrap(NetworkEntry.sanitized(url))
        XCTAssertEqual(safe.absoluteString, "https://example.org/path")
        XCTAssertNil(NetworkEntry.sanitized(URL(string: "https://user:pass@example.org/")))
        XCTAssertNil(NetworkEntry.sanitized(URL(string: "data:text/plain,hidden")))
        let fields = NetworkEntry.headers(["Set-Cookie": "hidden", "Authorization": "hidden", "Cookie": "hidden",
                                           "X-API-Key": "hidden", "Content-Type": "application/json"])
        XCTAssertEqual(fields, ["content-type": "application/json"])
        let browser = BrowserSession(url: nil)
        let log = NetworkRecorder(browser: browser)
        defer { log.close(); browser.close() }
        let sample = try JSONDecoder().decode(ResourceSample.self, from: Data("""
            {"url":"\(url.absoluteString)","type":"fetch","start":1000,"duration":2,"status":401,"transfer":123}
            """.utf8))
        log.receive(Array(repeating: sample, count: NetworkRecorder.capacity + 4))
        XCTAssertEqual(log.entries.count, NetworkRecorder.capacity)
        XCTAssertEqual(Set(log.entries.map(\.id)).count, NetworkRecorder.capacity)
        var row = try XCTUnwrap(log.entries.last)
        row.payload = "hidden input"
        row.preview = "hidden response"
        row.requestHeaders = ["authorization": "hidden"]
        row.responseHeaders = fields
        XCTAssertTrue(row.matches("401 example", kind: "Fetch/XHR", errorsOnly: true))
        XCTAssertFalse(row.matches("hidden", kind: "All", errorsOnly: false))
        XCTAssertFalse(row.matches("", kind: "Doc", errorsOnly: false))
        let data = try NetworkArchive.data([row])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("hidden"))
        let archive = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        XCTAssertEqual(archive["log"]?["version"] as? String, "1.2")
        let entries = try XCTUnwrap(archive["log"]?["entries"] as? [[String: Any]])
        let request = try XCTUnwrap(entries.first?["request"] as? [String: Any])
        XCTAssertEqual(request["url"] as? String, safe.absoluteString)
        let response = try XCTUnwrap(entries.first?["response"] as? [String: Any])
        XCTAssertEqual(response["status"] as? Int, 401)
        XCTAssertEqual(response["_transferSize"] as? Int, 123)
        XCTAssertEqual(RequestDetails.format("plain text"), "plain text")
        XCTAssertTrue(RequestDetails.format(#"{"number":42}"#).contains("\n"))
    }

    @MainActor
    func testDoubleCommandKOverridesPageShortcut() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let previousMenu = NSApp.mainMenu
        NSApp.mainMenu = controller.makeMenu()
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer {
            controller.commandPalette?.orderOut(nil)
            window.orderOut(nil)
            NSApp.mainMenu = previousMenu
            model.shutdown()
        }
        let page = try XCTUnwrap(model.browser?.webView)
        page.loadHTMLString("""
            <title>Shortcut</title><input id="search" hidden>
            <script>
            const search = document.querySelector("input");
            window.presses = [];
            addEventListener("keydown", event => {
                if (event.metaKey && event.key === "k") {
                    event.preventDefault();
                    window.presses.push("⌘K");
                    search.hidden = false;
                    search.focus();
                } else if (event.key === "Escape" && !event.metaKey && !event.altKey && !event.ctrlKey && !event.shiftKey) {
                    window.presses.push("Escape");
                    search.hidden = true;
                }
            });
            addEventListener("keyup", event => {
                if (event.key === "Escape") window.presses.push("Escape up");
            });
            </script>
            """, baseURL: nil)
        for _ in 0..<100 where page.title != "Shortcut" { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(window.makeFirstResponder(page))
        func press(_ time: TimeInterval, repeatKey: Bool = false) throws {
            let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                     timestamp: time, windowNumber: window.windowNumber, context: nil,
                                                     characters: "k", charactersIgnoringModifiers: "k",
                                                     isARepeat: repeatKey, keyCode: 40))
            // The hosted app need not be frontmost, so target its window.
            XCTAssertTrue(window.performKeyEquivalent(with: key))
        }
        func expectPagePresses(_ expected: [String], line: UInt = #line) async throws {
            // WebKit queues keys until the previous one has been acknowledged.
            var presses: [String]?
            for _ in 0..<100 {
                presses = try await page.evaluateJavaScript("window.presses") as? [String]
                if presses == expected { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(presses, expected, line: line)
        }

        let start = ProcessInfo.processInfo.systemUptime
        try press(start)
        try await expectPagePresses(["⌘K"])
        XCTAssertNil(controller.commandPalette)
        try press(start + 0.3, repeatKey: true)
        try await expectPagePresses(["⌘K", "⌘K"])
        XCTAssertNil(controller.commandPalette)
        try press(start + 2.2)
        try await expectPagePresses(["⌘K", "⌘K", "⌘K"])
        XCTAssertNil(controller.commandPalette)
        try press(start + 3.8)
        try await expectPagePresses(["⌘K", "⌘K", "⌘K", "Escape", "Escape up"])
        let dismissed = try await page.evaluateJavaScript("document.querySelector('input').hidden") as? Bool
        XCTAssertEqual(dismissed, true)
        let palette = try XCTUnwrap(controller.commandPalette)
        XCTAssertTrue(palette.isVisible)

        // The user's own Escape still dismisses Corpus, even immediately afterwards.
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                    timestamp: start + 3.9, windowNumber: palette.windowNumber, context: nil,
                                                    characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                                                    isARepeat: false, keyCode: 53))
        palette.sendEvent(escape)
        XCTAssertFalse(palette.isVisible)
    }

    @MainActor
    func testPaletteSwitchAndDispatch() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let oldMenu = NSApp.mainMenu
        let menus = controller.makeMenu()
        NSApp.mainMenu = menus
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer {
            controller.commandPalette?.orderOut(nil)
            window.orderOut(nil)
            NSApp.mainMenu = oldMenu
            model.shutdown()
        }
        let first = try XCTUnwrap(model.session.tab)
        model.renameTab(first.id, name: "Example Docs")
        model.activateProfile(.ephemeral)
        model.renameTab(try XCTUnwrap(model.session.tab?.id), name: "Private Example")
        model.activateProfile(.standard)
        model.newTerminal()
        let terminal = try XCTUnwrap(model.terminal)
        let entries = controller.paletteItems(in: menus)
        XCTAssertEqual(PaletteItem.matches(entries, query: "DOCS personal").map(\.title), ["Example Docs"])
        XCTAssertTrue(PaletteItem.matches(entries, query: "private example").isEmpty)
        XCTAssertFalse(entries.contains { $0.title == "View Page DOM" })
        XCTAssertTrue(entries.contains { $0.title == "Open Selected URL Beside Terminal" })
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: "k", charactersIgnoringModifiers: "k",
                                                 isARepeat: false, keyCode: 40))
        XCTAssertTrue(menus.performKeyEquivalent(with: key))
        let panel = try XCTUnwrap(controller.commandPalette)
        panel.contentView?.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
        let table = try XCTUnwrap(scroll.documentView as? NSOutlineView)
        XCTAssertGreaterThan(table.bounds.width, 400)
        XCTAssertGreaterThan(table.tableColumns[0].width, 400)
        let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
        let workspace = try XCTUnwrap(table.item(atRow: 0) as? PaletteItem)
        XCTAssertTrue(table.isItemExpanded(workspace))
        XCTAssertEqual(table.level(forRow: 1), 1)
        XCTAssertEqual(table.level(forRow: 2), 1)
        XCTAssertEqual(table.level(forRow: 3), 0)
        XCTAssertTrue((table.item(atRow: 2) as? PaletteItem)?.current == true)
        editor.doCommand(by: #selector(NSResponder.moveRight(_:)))
        XCTAssertEqual(table.selectedRow, 1)
        editor.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        XCTAssertEqual(table.selectedRow, 0)
        editor.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        XCTAssertFalse(table.isItemExpanded(workspace))
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(table.level(forRow: table.selectedRow), 0)
        editor.doCommand(by: #selector(NSResponder.moveUp(_:)))
        editor.doCommand(by: #selector(NSResponder.moveRight(_:)))
        XCTAssertTrue(table.isItemExpanded(workspace))
        editor.doCommand(by: #selector(NSResponder.moveLeft(_:)))

        // Search expands even a collapsed parent, but Return targets the actual hit.
        editor.insertText("Example Docs", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(table.numberOfRows, 2)
        XCTAssertTrue(table.item(atRow: 0) as? PaletteItem === workspace)
        XCTAssertEqual(table.selectedRow, 1)
        editor.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        XCTAssertEqual(editor.selectedRange().location, "Example Docs".count - 1)
        XCTAssertEqual(table.selectedRow, 1)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(model.session.tab?.id, first.id)
        XCTAssertFalse(panel.isVisible)
        XCTAssertNotNil(terminal.surface)
        let pin = try XCTUnwrap(controller.paletteItems(in: menus).first { $0.title == "Pin Tab" })
        pin.run()
        XCTAssertTrue(model.session.tab?.isPinned == true)
        XCTAssertTrue(controller.paletteItems(in: menus).contains { $0.title == "Unpin Tab" })
    }

    @MainActor
    func testDeveloperToolsOnLivePage() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer {
            controller.developerPanel?.close()
            window.orderOut(nil)
            model.shutdown()
        }
        let view = try XCTUnwrap(model.browser?.webView)
        view.loadHTMLString("<title>Tools</title><script>window.example = 41;</script><p>Hi</p>", baseURL: nil)
        for _ in 0..<100 where view.isLoading || view.title != "Tools" {
            try await Task.sleep(for: .milliseconds(20))
        }
        controller.showDeveloperTools()
        let tools = try XCTUnwrap(controller.developerPanel)
        tools.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(tools.isVisible)
        for _ in 0..<100 where !tools.text.contains("Tools") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tools.text.contains("DOM elements"))
        controller.showNetwork()
        XCTAssertTrue(controller.developerPanel === tools)
        XCTAssertEqual(tools.section, .network)
        XCTAssertTrue(model.browser?.network === tools.network)
        tools.contentView?.layoutSubtreeIfNeeded()
        let network = try XCTUnwrap(tools.contentView?.subviews.first { $0 is NSHostingView<NetworkView> })
        XCTAssertGreaterThan(network.frame.height, 200)
        XCTAssertGreaterThan(network.frame.width, 600)
        tools.show(.elements)
        tools.elements.selector = "p"
        tools.elements.refresh()
        for _ in 0..<100 where tools.elements.markup.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(tools.elements.markup, "<p>Hi</p>")
        XCTAssertTrue(tools.elements.styles.contains("display: block"))
        tools.elements.selector = "["
        tools.elements.refresh()
        for _ in 0..<100 where !tools.elements.summary.contains("selector") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tools.elements.summary.contains("selector"))
        tools.show(.console)
        tools.contentView?.layoutSubtreeIfNeeded()
        let stack = try XCTUnwrap(tools.contentView as? NSStackView)
        let row = try XCTUnwrap(stack.arrangedSubviews.last as? NSStackView)
        let editor = try XCTUnwrap(row.arrangedSubviews.first as? NSTextField)
        let run = try XCTUnwrap(row.arrangedSubviews.last as? NSButton)
        XCTAssertGreaterThan(editor.frame.width, 260)
        let scroll = try XCTUnwrap(stack.arrangedSubviews.compactMap { $0 as? NSScrollView }.first)
        XCTAssertGreaterThan(scroll.contentSize.height, 120)
        XCTAssertGreaterThan(scroll.documentView?.frame.width ?? 0, 260)
        editor.stringValue = "window.example + 1"
        run.performClick(nil)
        for _ in 0..<100 where !tools.text.contains("42") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tools.text.contains("42"))
        tools.captureConsole(true)
        _ = try await view.evaluateJavaScript("console.warn('fixture log', 42); void 0")
        for _ in 0..<100 where !tools.text.contains("fixture log") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tools.text.contains("[warn] fixture log 42"))
        let field = try XCTUnwrap(editor.currentEditor() as? NSTextView)
        field.doCommand(by: #selector(NSResponder.moveUp(_:)))
        XCTAssertEqual(field.string, "window.example + 1")
        view.loadHTMLString("<title>Next</title>", baseURL: nil)
        for _ in 0..<100 where view.isLoading || view.title != "Next" { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tools.isVisible)
        XCTAssertTrue(tools.text.isEmpty)
        XCTAssertEqual(editor.stringValue, "")
        XCTAssertTrue(tools.elements.rows.isEmpty)
        let previous = try XCTUnwrap(model.browser)
        model.newBrowser()
        XCTAssertFalse(tools.isVisible)
        XCTAssertNil(previous.network)
        XCTAssertNil(controller.developerPanel)
    }
}

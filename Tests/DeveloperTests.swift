import WebKit
import XCTest
@testable import Corpus

final class DeveloperTests: XCTestCase {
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
        let table = try XCTUnwrap(panel.contentView?.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first)
        XCTAssertGreaterThan(table.bounds.width, 400)
        XCTAssertGreaterThan(table.tableColumns[0].width, 400)
        let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
        editor.insertText("Example Docs", replacementRange: NSRange(location: 0, length: 0))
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
        tools.show(.resources)
        for _ in 0..<100 where !tools.text.contains("Resource Timing") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tools.text.contains("Resource Timing"))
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
        view.loadHTMLString("<title>Next</title>", baseURL: nil)
        for _ in 0..<100 where tools.isVisible { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(tools.isVisible)
        XCTAssertTrue(tools.text.isEmpty)
        XCTAssertNil(controller.developerPanel)
    }
}

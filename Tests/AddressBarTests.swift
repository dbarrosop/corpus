import AppKit
import XCTest
@testable import Corpus

final class AddressBarTests: XCTestCase {
    @MainActor
    func testCompactLabelKeepsPortAndPathEnding() throws {
        let url = try XCTUnwrap(URL(string: "https://github.com/company/a-long-repository-name/pull/482?view=diff#L123"))
        let roomy = CompactAddress.label(for: url, width: 900)
        XCTAssertEqual(roomy.string, "github.com/company/a-long-repository-name/pull/482")
        let small = CompactAddress.label(for: url, width: 170)
        XCTAssertEqual(small.string, "github.com/…/pull/482")
        let local = try XCTUnwrap(URL(string: "http://localhost:3000/a/long/path"))
        XCTAssertEqual(CompactAddress.label(for: local, width: 100).string, "http://localhost:3000")
        XCTAssertEqual(CompactAddress.label(for: local, width: 900).string, "http://localhost:3000/a/long/path")
        XCTAssertEqual(url.query, "view=diff")
        XCTAssertEqual(url.fragment, "L123")
    }

    @MainActor
    func testProfileLocalResultsRankAndDeduplicateWithoutRestoringTabs() throws {
        var state = Session()
        let url = try XCTUnwrap(URL(string: "https://example.test/work"))
        var other = Workspace(name: "Work")
        var saved = Tab(.browser(url))
        saved.name = "Server status"
        other.insert(saved)
        state.workspaces.append(other)
        var hidden = Workspace(name: "Private", profileID: BrowserProfile.ephemeral.id)
        hidden.insert(Tab(.browser(URL(string: "https://example.private"))))
        state.workspaces.append(hidden)
        let model = WorkspaceController(session: state)
        defer { model.shutdown() }
        model.settings.searchEngine = .bing
        let docs = try XCTUnwrap(URL(string: "https://manual.test/docs"))
        let guide = try XCTUnwrap(URL(string: "https://example.test/guide"))
        model.library.add(url, kind: .history, in: model.profile)
        model.library.add(docs, kind: .bookmark, in: model.profile, label: "Example manual")
        model.library.add(guide, kind: .history, in: model.profile)
        let rows = model.addressResults(for: "example").rows
        XCTAssertEqual(rows.map(\.source), [.search(.bing), .tab(saved.focus, workspace: "Work"), .bookmark, .history])
        XCTAssertEqual(rows.map(\.url).dropFirst(), [url, docs, guide])
        XCTAssertEqual(model.addressResults(for: "status").rows.last?.url, url)
        XCTAssertTrue(model.live.isEmpty)
        model.settings.suggestHistory = false
        XCTAssertEqual(model.addressResults(for: "example").rows.map(\.source), [.search(.bing)])
        XCTAssertEqual(model.addressResults(for: "localhost:3000").rows.map(\.source), [.address])
        XCTAssertTrue(model.addressResults(for: "javascript:alert(1)").rows.isEmpty)
    }

    @MainActor
    func testVisitRankingPersistsAndIsClearedWithHistory() throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        // Opening an older library should retain existing records.
        let frequent = try XCTUnwrap(URL(string: "https://dev.example.org:9000/docs"))
        let recent = try XCTUnwrap(URL(string: "https://dev.example.net/"))
        do {
            let store = try SessionStore(file: file)
            let library = BrowserLibrary(store: store)
            library.add(frequent, kind: .history, in: .standard)
            try store.flush(Session())
            try store.database.write { db in try db.execute(sql: "ALTER TABLE browserLink DROP COLUMN visits") }
        }
        let store = try SessionStore(file: file)
        let library = BrowserLibrary(store: store)
        try library.load()
        XCTAssertEqual(library.links.first?.visits, 1)
        library.add(frequent, kind: .history, in: .standard)
        library.add(recent, kind: .history, in: .standard)
        try store.flush(Session())
        try library.load()
        let hits = library.suggestions(for: "dev", in: .standard)
        XCTAssertEqual(hits.map(\.url), [frequent, recent])
        XCTAssertEqual(hits.first?.visits, 2)
        XCTAssertEqual(AddressResults.suffix(for: "dev", history: hits), ".example.org:9000")
        library.clearHistory(in: .standard)
        try store.flush(Session())
        try library.load()
        XCTAssertTrue(library.links.isEmpty)
    }

    @MainActor
    func testInlineHintPreservesDraftAndEscapeCancelsInOneStep() throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        let url = try XCTUnwrap(URL(string: "https://example.test/docs"))
        for _ in 0..<2 { model.library.add(url, kind: .history, in: model.profile) }
        let text = try XCTUnwrap(window.firstResponder as? NSTextView)
        let field = try XCTUnwrap(text.delegate as? NSTextField)
        let editor = try XCTUnwrap(field.superview as? AddressEditor)
        text.insertText("exa", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(text.string, "exa")
        XCTAssertEqual(editor.completion, "mple.test")
        text.doCommand(by: #selector(NSResponder.moveRight(_:)))
        XCTAssertEqual(text.string, "example.test")
        XCTAssertNil(model.browser?.currentURL)
        text.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertTrue(editor.isHidden)
        XCTAssertEqual(field.stringValue, "")
        XCTAssertNotIdentical(window.firstResponder, text)
        XCTAssertFalse(window.childWindows?.contains { $0 is AddressSuggestions } == true)
    }

    @MainActor
    func testSwitchResultSelectsTheExactPaneWithoutLaunchingDormantTerminal() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/guide?q=test#title"))
        var state = Session()
        var other = Workspace(name: "Docs")
        var split = Tab(.browser(url))
        let page = split.focus
        split.split(.right, adding: .terminal(directory: "/tmp"))
        other.insert(split)
        state.workspaces.append(other)
        let model = WorkspaceController(session: state)
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        let text = try XCTUnwrap(window.firstResponder as? NSTextView)
        text.insertText("guide", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(model.live.count, 1)
        text.doCommand(by: #selector(NSResponder.moveDown(_:)))
        text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(model.session.selectedWorkspace, other.id)
        XCTAssertEqual(model.session.tab?.focus, page)
        XCTAssertEqual(model.browser?.currentURL, url)
        XCTAssertTrue(model.zoomed)
        XCTAssertNil(model.live[split.focus])
    }

    @MainActor
    func testModifiedReturnFromTerminalAndBrowser() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.newTerminal()
        defer { window.orderOut(nil); model.shutdown() }
        let shell = try XCTUnwrap(model.terminal)
        let count = model.session.workspace.tabs.count
        controller.focusAddress()
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertTrue(model.terminal === shell)
        XCTAssertEqual(model.session.workspace.tabs.count, count)
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/api?a=1#test"))
        func open(_ flags: NSEvent.ModifierFlags) throws {
            controller.focusAddress()
            let text = try XCTUnwrap(window.firstResponder as? NSTextView)
            text.insertText(url.absoluteString, replacementRange: text.selectedRange())
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            XCTAssertTrue(window.performKeyEquivalent(with: event))
        }
        try open(.option)
        XCTAssertEqual(model.session.tab?.root.panes.count, 2)
        XCTAssertEqual(model.session.workspace.tabs.count, count)
        XCTAssertEqual(model.browser?.currentURL, url)
        let browser = model.browser
        try open(.command)
        XCTAssertEqual(model.session.workspace.tabs.count, count + 1)
        XCTAssertEqual(model.browser?.currentURL, url)
        XCTAssertNotIdentical(model.browser, browser)
        let item = try XCTUnwrap(controller.makeMenu().item(withTitle: "Edit")?.submenu?.item(withTitle: "Copy Page URL"))
        XCTAssertTrue(controller.validateMenuItem(item))
        XCTAssertEqual(item.keyEquivalentModifierMask, [.command, .shift])
    }
}

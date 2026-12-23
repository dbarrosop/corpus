import XCTest
@testable import Corpus

final class SessionTests: XCTestCase {
    func testNestedSplitAndCollapse() throws {
        var tab = Tab(.browser(nil))
        let original = tab.current
        tab.split(.right, adding: .terminal(directory: "/tmp"))
        let middle = tab.current
        tab.split(.below, adding: .browser(nil))
        let last = tab.current
        XCTAssertEqual(tab.root.panes, [original, middle, last])
        guard case let .split(id, .right, _, _, .split(_, .below, _, _, _)) = tab.root else {
            return XCTFail("Expected nested right and bottom panes")
        }
        tab.root = tab.root.resizing(id, to: 0.4)
        XCTAssertTrue(tab.removePane(middle.id))
        XCTAssertEqual(tab.root, .split(id: id, direction: .right, fraction: 0.4, first: .leaf(original), second: .leaf(last)))
        XCTAssertTrue(tab.removePane(last.id))
        XCTAssertEqual(tab.current, original)
        XCTAssertFalse(tab.removePane(original.id))
    }

    func testWorkspaceSelectionAndOrdering() {
        var state = Session()
        let first = state.tab
        let second = Tab(.terminal(directory: "/tmp"))
        state.workspace.insert(second)
        XCTAssertEqual(state.tab, second)
        _ = state.workspace.remove(at: 1)
        XCTAssertEqual(state.tab, first)
        _ = state.workspace.remove(at: 0)
        XCTAssertNil(state.tab)
        XCTAssertTrue(state.isValid)
        state.workspace.insert(second)
        state.workspace.insert(second)
        XCTAssertFalse(state.isValid)
    }

    func testSQLiteRoundTripKeepsFullWebRoutes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sample.sqlite")
        let store = try SessionStore(file: file)
        var session = try store.load()
        store.schedule(session) { _ in XCTFail("Failed background save") }
        let pane = try XCTUnwrap(session.tab?.focus)
        let identifier = String(repeating: "a", count: 64) + "~" + String(repeating: "b", count: 32)
        let location = try XCTUnwrap(URL(string: "https://chatgpt.com/dots/\(identifier)?q=a%2Bb&x=1#item/2"))
        session.update(pane, content: .browser(location))
        session.editTab {
            $0.name = "Example"
            $0.split(.below, adding: .terminal(directory: "/tmp"))
        }
        session.workspaces.append(Workspace(name: "Other"))
        try store.flush(session)
        let restored = try SessionStore(file: file).load()
        XCTAssertEqual(restored, session)
        XCTAssertEqual(restored.pane(pane)?.content.pageURL?.absoluteString, location.absoluteString)
        XCTAssertNil(URL(string: "https://user:pass@example.com/")?.sanitizedAddress)
        XCTAssertEqual(URL(string: "https://example.com/reset/secret")?.sanitizedAddress?.path, "/")
    }

    @MainActor
    func testBrowserTitlesPersistOnlyForUnredactedAddresses() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("titles.sqlite")
        let store = try SessionStore(file: file)
        var session = try store.load()
        let docs = try XCTUnwrap(session.tab?.focus)
        session.update(docs, content: .browser(URL(string: "https://example.com/docs")))
        session.update(docs, title: "Example Docs")
        session.editTab {
            $0.split(.right, adding: .browser(URL(string: "https://duckduckgo.com/?q=private+search")))
            $0.split(.below, adding: .browser(URL(string: "https://example.com/reset/abc")))
            $0.split(.below, adding: .terminal(directory: "/tmp"))
        }
        let panes = try XCTUnwrap(session.tab?.root.panes)
        session.update(panes[1].id, title: "private search at DuckDuckGo")
        session.update(panes[2].id, title: "Reset your password")
        session.update(panes[3].id, title: "vim secrets.txt")
        try store.flush(session)

        let restored = try XCTUnwrap(try SessionStore(file: file).load().tab?.root.panes)
        XCTAssertEqual(restored.map(\.title), ["Example Docs", nil, nil, nil])

        // Sessions saved before titles existed still load.
        let model = WorkspaceController(session: try SessionStore(file: file).load())
        let pane = try XCTUnwrap(model.session.tab?.root.panes.first)
        XCTAssertEqual(model.paneTitle(pane), "Example Docs")
        model.shutdown()
        let legacy = try JSONEncoder().encode(Pane(.browser(nil)))
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        object["title"] = nil
        XCTAssertNil(try JSONDecoder().decode(Pane.self, from: JSONSerialization.data(withJSONObject: object)).title)
    }
}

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

    func testSQLiteRoundTripAndRedaction() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sample.sqlite")
        let store = try SessionStore(file: file)
        var session = try store.load()
        store.schedule(session) { _ in XCTFail("Failed background save") }
        let pane = try XCTUnwrap(session.tab?.focus)
        let location = URL(string: "https://example.com/docs?token=secret#access_token=secret")
        session.update(pane, content: .browser(location))
        session.editTab {
            $0.name = "Example"
            $0.split(.below, adding: .terminal(directory: "/tmp"))
        }
        session.workspaces.append(Workspace(name: "Other"))
        try store.flush(session)
        session.update(pane, content: .browser(URL(string: "https://example.com/docs")))
        XCTAssertEqual(try SessionStore(file: file).load(), session)
        XCTAssertNil(URL(string: "https://user:pass@example.com/")?.restorationAddress)
        XCTAssertEqual(URL(string: "https://example.com/reset/secret")?.restorationAddress?.path, "/")
    }
}

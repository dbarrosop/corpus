import WebKit
import XCTest
@testable import Corpus

final class LayoutEditingTests: XCTestCase {
    func testPinAndMoveAcrossWorkspaces() throws {
        var state = Session()
        let group = state.selectedWorkspace
        let a = try XCTUnwrap(state.tab?.id)
        state.workspace.insert(Tab(.browser(nil)))
        let b = try XCTUnwrap(state.tab?.id)
        state.workspace.insert(Tab(.browser(nil)))
        let c = try XCTUnwrap(state.tab?.id)
        state.togglePin(b)
        XCTAssertEqual(state.workspace.tabs.map(\.id), [b, a, c])
        XCTAssertTrue(state.moveTab(a, to: group, relativeTo: c, after: true))
        XCTAssertEqual(state.workspace.tabs.map(\.id), [b, c, a])
        XCTAssertTrue(state.moveTab(a, to: group, relativeTo: b))
        XCTAssertEqual(state.workspace.tabs.map(\.id), [b, a, c])
        XCTAssertEqual(state.tab?.id, c)
        let other = Workspace(name: "Other", profileID: BrowserProfile.standard.id)
        let hidden = Workspace(name: "Private", profileID: BrowserProfile.ephemeral.id)
        state.workspaces += [other, hidden]
        XCTAssertFalse(state.moveTab(c, to: hidden.id))
        XCTAssertFalse(state.moveTab(c, to: other.id, relativeTo: a))
        XCTAssertTrue(state.moveTab(c, to: other.id))
        XCTAssertEqual(state.selectedWorkspace, other.id)
        XCTAssertTrue(state.moveTab(b, to: other.id))
        XCTAssertEqual(state.tab?.id, c)
        XCTAssertTrue(state.isValid)
        let restored = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(state.snapshot))
        XCTAssertEqual(restored.workspace.tabs.first?.isPinned, true)
        XCTAssertEqual(restored.workspaces[0].selection, a)
        XCTAssertEqual(restored.workspaces.count, 2)
    }

    @MainActor
    func testSplitAlertsClearOnlyForTheAcknowledgedPane() throws {
        let model = WorkspaceController(session: Session())
        defer { model.shutdown() }
        model.newTerminal()
        let first = try XCTUnwrap(model.terminal)
        model.split(.right)
        let second = try XCTUnwrap(model.terminal)
        let tab = try XCTUnwrap(model.session.tab)
        let snapshot = model.session.snapshot
        first.onCommandFinished?(1, 11_000_000_000)
        second.onNotification?()
        XCTAssertEqual(model.alert(in: tab), .notification)
        XCTAssertEqual(model.session.snapshot, snapshot)
        model.focus(tab.focus)
        XCTAssertEqual(model.alert(in: tab), .command(1))
        model.cyclePane(1)
        XCTAssertNil(model.alert(in: tab))
        second.onNotification?()
        XCTAssertEqual(model.alert(in: tab), .notification)
        second.onClose?(false)
        XCTAssertNil(model.alert(in: tab))
        XCTAssertNil(second.onNotification)
    }

    @MainActor
    func testEditAndTransplantLiveTree() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        let original = try XCTUnwrap(model.session.tab)
        let browser = try XCTUnwrap(model.browser)
        model.togglePin(original.id)
        model.closeActive()
        XCTAssertTrue(model.browser === browser)
        model.newTerminal()
        let source = try XCTUnwrap(model.session.tab)
        guard case let .terminal(terminal) = model.active else { return XCTFail() }
        let surface = try XCTUnwrap(terminal.surface)
        model.split(.below, browser: true)
        let other = try XCTUnwrap(model.browser)
        model.selectIndex(0)
        terminal.onCommandFinished?(1, 200_000_000)
        XCTAssertNil(model.alert(in: source))
        terminal.onCommandFinished?(1, 11_000_000_000)
        XCTAssertEqual(model.alert(in: source), .command(1))
        model.joinTab(source.id, direction: .right)
        XCTAssertTrue(model.browser === other)
        XCTAssertTrue(model.session.tab?.isPinned == true)
        XCTAssertFalse(model.canReopen)
        guard case let .split(outer, _, _, _, .split(inner, _, _, _, _)) = model.session.tab?.root else { return XCTFail() }
        model.resize(outer, fraction: 0.6)
        model.resize(inner, fraction: 0.25)
        model.editLayout(.rotate)
        model.editLayout(.swap)
        guard case .split(_, .right, 0.6, _, .split(_, .right, 0.75, _, _)) = model.session.tab?.root else { return XCTFail() }
        model.editLayout(.balance)
        guard case .split(_, _, 0.5, _, .split(_, _, 0.5, _, _)) = model.session.tab?.root else { return XCTFail() }
        model.toggleZoom()
        XCTAssertNil(terminal.window)
        XCTAssertEqual(model.session.snapshot.tab?.root.panes.count, 3)
        model.cyclePane(1)
        XCTAssertTrue(terminal.window === window)
        XCTAssertNil(model.alert(in: source))
        XCTAssertNil(other.webView.window)
        model.toggleZoom()
        XCTAssertTrue(other.webView.window === window)
        model.detachPane()
        XCTAssertEqual(model.session.workspace.tabs.count, 2)
        XCTAssertEqual(model.session.tab?.focus, source.focus)
        XCTAssertEqual(terminal.surface, surface)
        XCTAssertTrue(model.session.isValid)
        model.selectIndex(0)
        XCTAssertTrue(browser.webView.window === window)
    }
}

import WebKit
import XCTest
@testable import Corpus

final class DuplicateTabTests: XCTestCase {
    @MainActor
    func testDuplicateUsesExactLiveURLInFreshWebView() async throws {
        let model = WorkspaceController(session: Session())
        defer { model.shutdown() }
        model.showSelection()
        let tab = try XCTUnwrap(model.session.tab)
        let original = try XCTUnwrap(model.browser)
        // Keep the session behind the live view, as during coalesced navigation.
        original.onChange = nil
        let url = try XCTUnwrap(URL(string: "https://example.test/a%2Fb?x=1&x=2&q=a+b%20c#L10-L14"))
        original.load(url)
        original.webView.stopLoading()
        model.newBrowser()
        let next = try XCTUnwrap(model.session.tab)
        await model.duplicateTabs([tab.id])
        let copy = try XCTUnwrap(model.browser)
        copy.webView.stopLoading()
        let copyID = try XCTUnwrap(model.session.tab?.id)
        XCTAssertEqual(model.session.workspace.tabs.map(\.id), [tab.id, copyID, next.id])
        XCTAssertEqual(model.session.workspace.tabs.first, tab)
        XCTAssertEqual(copy.requestedURL?.absoluteString, url.absoluteString)
        XCTAssertEqual(model.session.tab?.current.content, .browser(url))
        XCTAssertFalse(copy.webView === original.webView)
        XCTAssertTrue(copy.context === original.context)
        XCTAssertFalse(copy.webView.canGoBack)
        model.closeTab(copyID)
        XCTAssertTrue(model.live[tab.focus]?.view === original.webView)
        XCTAssertTrue(model.session.isValid)
    }

    @MainActor
    func testDuplicateSplitOrOneChildWithoutStartingDormantSource() async throws {
        var state = Session()
        var group = Workspace(name: "Other")
        var tab = Tab(.terminal(directory: "/tmp"))
        let sshID = tab.focus
        tab.split(.below, adding: .browser(nil))
        let pageID = tab.focus
        tab.split(.right, adding: .terminal(directory: "/"))
        tab.focus = pageID
        tab.panesCollapsed = true
        group.insert(tab)
        state.workspaces.append(group)
        let destination = SSHDestination(destination: "dev@sample.invalid", port: 2222, tmuxSession: "build")
        state.sshDestinations = [sshID.uuidString: destination]
        let model = WorkspaceController(session: state, tmux: nil)
        defer { model.shutdown() }
        model.settings.sshRestore = .ask
        await model.duplicateTabs([tab.id], only: pageID)
        XCTAssertEqual(model.session.selectedWorkspace, group.id)
        XCTAssertEqual(model.live.count, 1)
        XCTAssertNotNil(model.browser)
        XCTAssertFalse(model.hasSplit)

        await model.duplicateTabs([tab.id])
        let copy = try XCTUnwrap(model.session.tab)
        let panes = copy.root.panes
        XCTAssertEqual(panes.map(\.content), tab.root.panes.map(\.content))
        XCTAssertEqual(copy.focus, panes[1].id)
        XCTAssertEqual(copy.panesCollapsed, true)
        XCTAssertTrue(tab.root.panes.allSatisfy { model.live[$0.id] == nil })
        XCTAssertTrue(model.session.isValid, "Every divider and pane needs a fresh identity")
        guard case .terminal(let prompt) = model.live[panes[0].id] else { return XCTFail() }
        XCTAssertEqual(prompt.pendingSSH, destination)
        XCTAssertNil(prompt.surface)
        XCTAssertEqual(model.prepareCheckpoint()(model.session).sshDestinations?[panes[0].id.uuidString], destination)
        await model.duplicateTabs([copy.id], only: panes[0].id)
        XCTAssertEqual(model.terminal?.pendingSSH, destination)
        XCTAssertFalse(model.terminal === prompt)
        XCTAssertNil(model.terminal?.surface)
    }

    @MainActor
    func testDuplicateUsesReportedDirectoryNotAnOldSSHRecord() async throws {
        var state = Session()
        let tab = Tab(.terminal(directory: "/"))
        state.workspace.insert(tab)
        state.sshDestinations = [tab.focus.uuidString: SSHDestination(destination: "old.invalid", port: nil)]
        let model = WorkspaceController(session: state, tmux: nil)
        defer { model.shutdown() }
        model.showSelection()
        let shell = try XCTUnwrap(model.terminal)
        shell.onDirectory?("/tmp")
        model.settings.sshRestore = .ask
        await model.duplicateTabs([tab.id])
        let copy = try XCTUnwrap(model.terminal)
        XCTAssertEqual(model.session.tab?.current.content, .terminal(directory: "/tmp"))
        XCTAssertNotNil(copy.surface)
        XCTAssertFalse(copy === shell)
        XCTAssertNil(copy.pendingSSH)
        XCTAssertNil(copy.launchedSSH)
    }

    @MainActor
    func testBatchDuplicatesStayInProfileAndRespectPinBoundary() async throws {
        var state = Session()
        let active = try XCTUnwrap(state.tab)
        var first = Tab(.browser(nil))
        first.pinned = true
        first.name = "Pinned"
        var second = Tab(.terminal(directory: "/tmp"))
        second.pinned = true
        state.workspace.insert(first)
        state.workspace.insert(second)
        state.workspace.selection = active.id
        var other = Workspace(name: "Other")
        let background = Tab(.browser(nil))
        other.insert(background)
        state.workspaces.append(other)
        var hidden = Workspace(name: "Private", profileID: BrowserProfile.ephemeral.id)
        let secret = Tab(.browser(nil))
        hidden.insert(secret)
        state.workspaces.append(hidden)
        let model = WorkspaceController(session: state, tmux: nil)
        defer { model.shutdown() }
        await model.duplicateTabs([active.id, secret.id])
        await model.duplicateTabs([active.id, UUID()])
        XCTAssertEqual(model.session, state)
        await model.duplicateTabs([second.id, first.id, active.id, background.id])
        let tabs = model.session.workspace.tabs
        XCTAssertEqual(tabs.prefix(2).map(\.id), [first.id, second.id])
        guard tabs.count == 6 else { return XCTFail("Expected three originals and their copies") }
        XCTAssertEqual(tabs[2].current.content, first.current.content)
        XCTAssertNil(tabs[2].name)
        XCTAssertEqual(tabs[3].current.content, second.current.content)
        XCTAssertEqual(tabs[4], active)
        XCTAssertEqual(model.session.tab, tabs[5])
        XCTAssertEqual(model.session.workspaces[1].tabs.count, 2)
        XCTAssertEqual(model.session.workspaces[1].selection, background.id)
        XCTAssertEqual(model.session.workspaces[2], hidden)
        XCTAssertTrue(model.session.isValid)
    }

    @MainActor
    func testTabStripContextMenuDuplicatesClickedBackgroundTab() async throws {
        let model = WorkspaceController(session: Session())
        defer { model.shutdown() }
        let source = try XCTUnwrap(model.session.tab)
        model.newBrowser()
        let active = try XCTUnwrap(model.session.tab)
        let strip = CompactTabStrip(model: model, editor: NSView(), progress: NSProgressIndicator())
        strip.needsLayout = true
        strip.layoutSubtreeIfNeeded()
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
                                                     timestamp: 0, windowNumber: 0, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 0))
        let items = strip.subviews.compactMap { $0.menu(for: event)?.item(withTitle: "Duplicate Tab") }
        let item = try XCTUnwrap(items.first { $0.representedObject as? UUID == source.id })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        for _ in 0..<50 where model.session.workspace.tabs.count == 2 { await Task.yield() }
        XCTAssertEqual(model.session.workspace.tabs.count, 3)
        XCTAssertEqual(model.session.workspace.selectedIndex, 1)
        XCTAssertEqual(model.session.workspace.tabs.last, active)
        XCTAssertNil(model.live[source.focus])
    }

    @MainActor
    func testDuplicateIsAvailableThroughTabsMenuAndPalette() async throws {
        let model = WorkspaceController(session: Session())
        defer { model.shutdown() }
        let controller = WorkspaceWindowController(model: model)
        let menu = controller.makeMenu()
        let tabs = try XCTUnwrap(menu.item(withTitle: "Tabs")?.submenu)
        let item = try XCTUnwrap(tabs.item(withTitle: "Duplicate Tab"))
        XCTAssertTrue(controller.validateMenuItem(item))
        let command = try XCTUnwrap(controller.paletteItems(in: menu).first { $0.title == "Duplicate Tab" })
        command.run()
        for _ in 0..<50 where model.session.workspace.tabs.count == 1 { await Task.yield() }
        XCTAssertEqual(model.session.workspace.tabs.count, 2)
    }
}

import WebKit
import XCTest
@testable import Corpus

final class SidebarActionTests: XCTestCase {
    @MainActor
    func testCloseSelectionConfirmsOnceAndRestoresTabOrder() throws {
        var state = Session()
        let keep = try XCTUnwrap(state.tab)
        var pin = Tab(.browser(nil))
        pin.pinned = true
        state.workspace.insert(pin)
        var split = Tab(.browser(nil))
        split.split(.right, adding: .browser(nil))
        state.workspace.insert(split)
        var other = Workspace(name: "Other")
        let last = Tab(.browser(nil))
        other.insert(last)
        state.workspaces.append(other)
        let model = WorkspaceController(session: state)
        defer { model.shutdown() }
        model.showSelection()
        let selected: Set<UUID> = [pin.id, split.id, last.id]
        var prompts: [[UUID]] = []
        XCTAssertFalse(model.closeTabs(selected) { prompts.append($0); return false })
        XCTAssertEqual(prompts, [[pin.focus] + split.root.panes.map(\.id) + [last.focus]])
        XCTAssertEqual(model.session, state)
        XCTAssertEqual(model.live.count, 2)

        var layouts = 0
        model.onUpdate = { if $0 == .layout { layouts += 1 } }
        XCTAssertTrue(model.closeTabs(selected))
        XCTAssertEqual(layouts, 1)
        XCTAssertEqual(model.session.workspace.tabs, [keep])
        XCTAssertTrue(model.session.workspaces[1].tabs.isEmpty)
        XCTAssertEqual(Set(model.live.keys), [keep.focus])
        XCTAssertEqual(model.session.closedTabs?.map(\.tab), [last, split, pin])
        for _ in selected { model.reopen() }
        XCTAssertEqual(model.session.workspaces.map(\.tabs), state.workspaces.map(\.tabs))
        XCTAssertTrue(model.session.isValid)
    }

    @MainActor
    func testCloseRejectsChangedPanesAndForeignSelections() throws {
        var state = Session()
        let first = try XCTUnwrap(state.tab)
        let second = Tab(.browser(nil))
        state.workspace.insert(second)
        var other = Workspace(name: "Private", profileID: BrowserProfile.ephemeral.id)
        let hidden = Tab(.browser(nil))
        other.insert(hidden)
        state.workspaces.append(other)
        let model = WorkspaceController(session: state)
        defer { model.shutdown() }
        XCTAssertFalse(model.closeTabs([first.id, hidden.id]))
        XCTAssertFalse(model.closeTabs([first.id, UUID()]))
        XCTAssertEqual(model.session, state)
        XCTAssertFalse(model.closeTabs([first.id, second.id]) { _ in
            model.split(.below, browser: true)
            return true
        })
        XCTAssertEqual(model.session.workspace.tabs.map(\.id), [first.id, second.id])
        XCTAssertTrue(model.hasSplit)
        XCTAssertFalse(model.canReopen)
    }

    @MainActor
    func testClosingMultiplePrivateWorkspacesDropsHistoryAndStore() throws {
        let model = WorkspaceController(session: Session())
        defer { model.shutdown() }
        model.activateProfile(.ephemeral)
        let first = try XCTUnwrap(model.session.tab)
        let context = try XCTUnwrap(model.browser?.context)
        model.newBrowser()
        let second = try XCTUnwrap(model.session.tab)
        XCTAssertTrue(model.moveTabs([second.id], to: .newWorkspace("Temporary")))
        XCTAssertTrue(model.closeTabs([first.id, second.id]))
        XCTAssertFalse(model.canReopen)
        XCTAssertEqual(model.session.workspaces.count, 1)
        XCTAssertEqual(model.profile, .standard)
        model.activateProfile(.ephemeral)
        XCTAssertFalse(model.browser?.context === context)
    }

    @MainActor
    func testBatchPinAndUnpinRespectExistingPinsAndOrder() throws {
        var state = Session()
        let keep = try XCTUnwrap(state.tab)
        var pin = Tab(.browser(nil))
        pin.pinned = true
        state.workspace.insert(pin)
        let first = Tab(.browser(nil))
        let second = Tab(.browser(nil))
        state.workspace.insert(first)
        state.workspace.insert(second)
        let model = WorkspaceController(session: state)
        defer { model.shutdown() }
        model.setPinned(true, for: [first.id, pin.id, second.id])
        XCTAssertEqual(model.session.workspace.tabs.map(\.id), [pin.id, first.id, second.id, keep.id])
        XCTAssertEqual(model.session.workspace.tabs.filter(\.isPinned).count, 3)
        model.setPinned(false, for: [second.id, first.id, keep.id])
        XCTAssertEqual(model.session.workspace.tabs.map(\.id), [pin.id, first.id, second.id, keep.id])
        XCTAssertEqual(model.session.workspace.tabs.filter(\.isPinned), [pin])
        XCTAssertEqual(model.session.tab?.id, second.id)
        XCTAssertTrue(model.session.isValid)
    }

    @MainActor
    func testBatchExplainReviewsURLsTogetherAndOnlyOpensEligibleSplits() throws {
        let first = try XCTUnwrap(URL(string: "https://example.test/guide"))
        let second = try XCTUnwrap(URL(string: "https://example.test/search?q=c++#top"))
        var state = Session()
        let blank = try XCTUnwrap(state.tab)
        let active = Tab(.browser(first))
        state.workspace.insert(active)
        var group = Workspace(name: "Other")
        var background = Tab(.terminal(directory: "/tmp"))
        background.split(.below, adding: .browser(second))
        group.insert(background)
        let shell = Tab(.terminal(directory: "/tmp"))
        group.insert(shell)
        state.workspaces.append(group)
        let model = WorkspaceController(session: state)
        defer { model.shutdown() }
        let ids: Set<UUID> = [background.id, shell.id, active.id, blank.id]
        var prompts: [[URL]] = []
        XCTAssertFalse(model.explainTabsInChatGPT(ids) { prompts.append($0); return false })
        XCTAssertEqual(prompts, [[first, second]])
        XCTAssertEqual(model.session, state)
        XCTAssertTrue(model.live.isEmpty)

        XCTAssertTrue(model.explainTabsInChatGPT(ids) { $0 == [first, second] })
        for case let .browser(web) in model.live.values { web.webView.stopLoading() }
        XCTAssertEqual(model.session.tab?.id, active.id)
        XCTAssertEqual(model.session.workspace.tabs.first, blank)
        XCTAssertEqual(model.session.workspaces[1].tabs.last, shell)
        XCTAssertEqual(model.live.count, 3, "Do not start background shells or load the inactive source")
        for (index, source, url) in [(0, active, first), (1, background, second)] {
            let tab = try XCTUnwrap(model.session.workspaces[index].tabs.first { $0.id == source.id })
            XCTAssertEqual(tab.root.panes.dropLast().map(\.id), source.root.panes.map(\.id))
            guard case .browser(let browser) = model.live[tab.focus] else { return XCTFail("Missing split") }
            XCTAssertEqual(browser.requestedURL, Address.chatGPTExplanation(for: url))
        }
        XCTAssertTrue(model.session.isValid)
    }

    @MainActor
    func testBatchExplainCancelsIfPagesChangeDuringReview() throws {
        var state = Session()
        let page = try XCTUnwrap(URL(string: "https://example.test/private?key=example"))
        let first = Tab(.browser(page))
        let second = Tab(.browser(page))
        state.workspace.insert(first)
        state.workspace.insert(second)
        let model = WorkspaceController(session: state)
        defer { model.shutdown() }
        XCTAssertFalse(model.explainTabsInChatGPT([first.id, second.id]) { _ in
            model.closeTab(first.id)
            return true
        })
        XCTAssertEqual(model.session.tab, second)
        XCTAssertTrue(model.live.isEmpty)
    }
}

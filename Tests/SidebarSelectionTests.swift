import AppKit
import XCTest
@testable import Corpus

final class SidebarSelectionTests: XCTestCase {
    @MainActor
    func testShiftRangesFollowVisibleTabsNotPanesOrHiddenWorkspaces() throws {
        var state = Session()
        let first = try XCTUnwrap(state.tab)
        var split = Tab(.browser(nil))
        split.split(.right, adding: .terminal(directory: "/tmp"))
        state.workspace.insert(split)
        let third = Tab(.browser(nil))
        state.workspace.insert(third)
        state.workspace.selection = split.id
        var collapsed = Workspace(name: "Collapsed")
        collapsed.insert(Tab(.browser(nil)))
        collapsed.expanded = false
        var hidden = Workspace(name: "Private", profileID: BrowserProfile.ephemeral.id)
        hidden.insert(Tab(.browser(nil)))
        var other = Workspace(name: "Other")
        let fourth = Tab(.browser(nil))
        other.insert(fourth)
        state.workspaces += [collapsed, hidden, other]
        let model = WorkspaceController(session: state)
        defer { model.shutdown() }
        let selection = SidebarTabSelection()
        selection.click(fourth.id, in: other.id, modifiers: .shift, model: model)
        XCTAssertEqual(selection.ids, [split.id, third.id, fourth.id])
        selection.click(third.id, in: state.selectedWorkspace, modifiers: .shift, model: model)
        XCTAssertEqual(selection.ids, [split.id, third.id])
        selection.click(first.id, in: state.selectedWorkspace, modifiers: .shift, model: model)
        XCTAssertEqual(selection.ids, [first.id, split.id])
        XCTAssertEqual(model.session, state)
        XCTAssertTrue(model.live.isEmpty)
        model.toggleGroup(state.selectedWorkspace)
        selection.retainVisible(SidebarTabSelection.visibleIDs(in: model.session))
        XCTAssertFalse(selection.isEditing)
        selection.click(fourth.id, in: other.id, modifiers: .shift, model: model)
        XCTAssertEqual(selection.ids, [fourth.id])
    }

    @MainActor
    func testCommandTogglesContextSelectionWithoutActivatingTabs() throws {
        var state = Session()
        let first = try XCTUnwrap(state.tab)
        let middle = Tab(.browser(nil))
        let last = Tab(.browser(nil))
        state.workspace.insert(middle)
        state.workspace.insert(last)
        state.workspace.selection = first.id
        let model = WorkspaceController(session: state)
        defer { model.shutdown() }
        let selection = SidebarTabSelection()
        func click(_ tab: Tab, _ flags: NSEvent.ModifierFlags = .command) {
            selection.click(tab.id, in: state.selectedWorkspace, modifiers: flags, model: model)
        }

        click(last)
        XCTAssertEqual(selection.contextIDs(for: first.id), [first.id, last.id])
        XCTAssertEqual(selection.contextIDs(for: last.id), [first.id, last.id])
        XCTAssertEqual(selection.contextIDs(for: middle.id), [middle.id])
        click(first)
        XCTAssertEqual(selection.ids, [last.id])
        click(last)
        XCTAssertTrue(selection.ids.isEmpty)
        click(middle)
        XCTAssertEqual(selection.ids, [middle.id])
        click(last, [.command, .shift])
        XCTAssertEqual(selection.ids, [middle.id, last.id])
        XCTAssertEqual(model.session, state)
        click(last, [])
        XCTAssertFalse(selection.isEditing)
        XCTAssertEqual(model.session.tab, last)
        click(first, .shift)
        XCTAssertEqual(selection.ids, [first.id, middle.id, last.id])
    }

    func testMoveTabsToNewWorkspacePreservesSidebarOrderAndActiveSplit() throws {
        var state = Session()
        let first = try XCTUnwrap(state.tab)
        var split = Tab(.browser(nil))
        split.split(.right, adding: .terminal(directory: "/tmp"))
        let keep = Tab(.browser(nil))
        state.workspace.insert(keep)
        state.workspace.insert(split)
        var other = Workspace(name: "Other")
        let last = Tab(.browser(nil))
        var pin = Tab(.browser(nil))
        pin.pinned = true
        other.insert(last)
        other.insert(pin)
        state.workspaces.append(other)

        XCTAssertTrue(state.moveTabs([last.id, split.id, pin.id, first.id], to: .newWorkspace("  Research  ")))
        XCTAssertEqual(state.workspaces.count, 3)
        XCTAssertEqual(state.workspace.name, "Research")
        XCTAssertEqual(state.workspace.tabs, [pin, first, split, last])
        XCTAssertEqual(state.tab, split)
        XCTAssertEqual(state.workspaces[0].tabs, [keep])
        XCTAssertEqual(state.workspaces[0].selection, keep.id)
        XCTAssertTrue(state.workspaces[1].tabs.isEmpty)
        XCTAssertNil(state.workspaces[1].selection)
        XCTAssertNil(state.closedTabs)
        XCTAssertTrue(state.isValid)
    }

    func testMoveTabsRejectsStaleAndForeignSelectionsWithoutPartialEdits() throws {
        var state = Session()
        let tab = try XCTUnwrap(state.tab)
        var other = Workspace(name: "Other")
        let destination = Tab(.browser(nil))
        other.insert(destination)
        other.expanded = false
        var hidden = Workspace(name: "Private", profileID: BrowserProfile.ephemeral.id)
        let secret = Tab(.browser(nil))
        hidden.insert(secret)
        state.workspaces += [other, hidden]
        let before = state
        XCTAssertFalse(state.moveTabs([], to: .newWorkspace("Empty")))
        XCTAssertFalse(state.moveTabs([tab.id], to: .newWorkspace(" \n ")))
        XCTAssertFalse(state.moveTabs([tab.id, UUID()], to: .newWorkspace("Stale")))
        XCTAssertFalse(state.moveTabs([tab.id, secret.id], to: .workspace(other.id)))
        XCTAssertFalse(state.moveTabs([tab.id], to: .workspace(hidden.id)))
        XCTAssertFalse(state.moveTabs([tab.id], to: .workspace(UUID())))
        XCTAssertFalse(state.moveTabs([tab.id], to: .workspace(state.selectedWorkspace)))
        XCTAssertEqual(state, before)

        XCTAssertTrue(state.moveTabs([tab.id, destination.id], to: .workspace(other.id)))
        XCTAssertEqual(state.workspace.tabs, [destination, tab])
        XCTAssertTrue(state.workspace.expanded)
        XCTAssertEqual(state.tab, tab)
        state.selectedWorkspace = hidden.id
        XCTAssertTrue(state.moveTabs([secret.id], to: .newWorkspace("Private 2")))
        XCTAssertTrue(state.profile(for: state.workspace).isPrivate)
        XCTAssertEqual(state.workspace.tabs, [secret])
        XCTAssertNil(state.snapshot.tabLocation(secret.id))
        XCTAssertTrue(state.isValid)
    }

    @MainActor
    func testPrivateMovesKeepOriginalStoreOnlyUntilLastTabCloses() throws {
        let model = WorkspaceController(session: Session())
        defer { model.shutdown() }
        model.activateProfile(.ephemeral)
        let context = try XCTUnwrap(model.browser?.context)
        let first = try XCTUnwrap(model.session.tab)
        model.newBrowser()
        let second = try XCTUnwrap(model.session.tab)
        XCTAssertTrue(model.moveTabs([second.id], to: .newWorkspace("Private 2")))
        XCTAssertEqual(model.session.profileWorkspaces.count, 2)
        XCTAssertTrue(model.browser?.context === context)
        XCTAssertTrue(model.moveTabs([first.id], to: .workspace(model.session.selectedWorkspace)))
        XCTAssertEqual(model.session.profileWorkspaces.count, 1)
        XCTAssertTrue(model.browser?.context === context)
        XCTAssertTrue(model.session.isValid)
        model.closeActive()
        XCTAssertTrue(model.browser?.context === context)
        model.closeActive()
        XCTAssertEqual(model.profile, .standard)
        model.activateProfile(.ephemeral)
        XCTAssertFalse(model.browser?.context === context)
    }

    @MainActor
    func testBatchMoveKeepsLivePanesFocusAndWorkspacePicker() throws {
        let model = WorkspaceController(session: Session())
        let owner = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(owner.window)
        defer { window.orderOut(nil); model.shutdown() }
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        let browser = try XCTUnwrap(model.browser)
        let first = try XCTUnwrap(model.session.tab)
        model.newTerminal()
        let terminal = try XCTUnwrap(model.terminal)
        let surface = try XCTUnwrap(terminal.surface)
        let second = try XCTUnwrap(model.session.tab)
        let original = model.session.selectedWorkspace
        XCTAssertTrue(model.moveTabs([second.id, first.id], to: .newWorkspace("Live")))
        let picker = try XCTUnwrap(window.toolbar?.items.compactMap { $0.view as? NSPopUpButton }.first)
        XCTAssertEqual(picker.titleOfSelectedItem, "Live")
        XCTAssertTrue(window.firstResponder === terminal)
        XCTAssertEqual(model.session.workspace.tabs, [first, second])
        XCTAssertEqual(terminal.surface, surface)
        model.select(original)
        XCTAssertTrue(model.moveTabs([first.id, second.id], to: .workspace(original)))
        XCTAssertTrue(model.browser === browser)
        XCTAssertEqual(terminal.surface, surface)
        XCTAssertFalse(model.canReopen)
        XCTAssertTrue(model.session.isValid)
    }
}

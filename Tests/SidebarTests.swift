import AppKit
import CoreTransferable
import UniformTypeIdentifiers
import XCTest
@testable import Corpus

final class SidebarTests: XCTestCase {
    func testSidebarShowsOnlyActiveProfileIncludingLegacyDefault() {
        var state = Session()
        let legacy = state.workspace
        let work = BrowserProfile(id: UUID(), name: "Work")
        state.savedProfiles = [.standard, work]
        let other = Workspace(name: "Other", profileID: work.id)
        let personal = Workspace(name: "Personal", profileID: BrowserProfile.standard.id)
        let hidden = Workspace(name: "Private", profileID: BrowserProfile.ephemeral.id)
        state.workspaces += [other, personal, hidden]
        XCTAssertEqual(state.profileWorkspaces, [legacy, personal])
        state.selectedWorkspace = other.id
        XCTAssertEqual(state.profileWorkspaces, [other])
        state.selectedWorkspace = hidden.id
        XCTAssertEqual(state.profileWorkspaces, [hidden])
    }

    @MainActor
    func testWorkspaceMovesPreserveProfileSlotsSelectionAndLivePane() throws {
        var state = Session()
        let first = state.workspace
        let work = BrowserProfile(id: UUID(), name: "Work")
        state.savedProfiles = [.standard, work]
        let foreign = Workspace(name: "Other", profileID: work.id)
        let second = Workspace(name: "Second", profileID: BrowserProfile.standard.id, expanded: false)
        let hidden = Workspace(name: "Private", profileID: BrowserProfile.ephemeral.id)
        let last = Workspace(name: "Last")
        state.workspaces += [foreign, second, hidden, last]
        let model = WorkspaceController(session: state)
        let controller = WorkspaceWindowController(model: model)
        defer { controller.window?.orderOut(nil); model.shutdown() }
        let picker = try XCTUnwrap(controller.window?.toolbar?.items.compactMap { $0.view as? NSPopUpButton }.first)
        model.showSelection()
        let browser = try XCTUnwrap(model.browser)
        model.moveWorkspace(first.id, relativeTo: foreign.id, after: true)
        model.moveWorkspace(hidden.id, relativeTo: first.id, after: false)
        model.moveWorkspace(first.id, relativeTo: first.id, after: false)
        model.moveWorkspace(last.id, relativeTo: UUID(), after: true)
        XCTAssertEqual(model.session, state)
        model.moveWorkspace(first.id, relativeTo: last.id, after: true)
        XCTAssertEqual(model.session.workspaces, [second, foreign, last, hidden, first])
        XCTAssertEqual(picker.indexOfSelectedItem, 4)
        XCTAssertEqual(picker.titleOfSelectedItem, first.name)
        model.moveWorkspace(last.id, relativeTo: second.id, after: false)
        XCTAssertEqual(model.session.profileWorkspaces, [last, second, first])
        XCTAssertEqual(model.session.selectedWorkspace, first.id)
        XCTAssertTrue(model.browser === browser)
        XCTAssertTrue(model.session.isValid)
        let restored = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(model.session.snapshot))
        XCTAssertEqual(restored.workspaces, [last, foreign, second, first])
        XCTAssertEqual(restored.selectedWorkspace, first.id)
        model.deleteWorkspace(first.id) { _ in true }
        XCTAssertEqual(model.session.selectedWorkspace, second.id)
        XCTAssertTrue(model.session.workspace.expanded)
        XCTAssertEqual(picker.titleOfSelectedItem, second.name)
        XCTAssertEqual(picker.numberOfItems, 4)
    }

    func testDeleteWorkspacePicksVisibleNeighbourAndNeverExposesPrivateTabs() {
        var state = Session()
        let first = state.workspace
        let work = BrowserProfile(id: UUID(), name: "Work")
        state.savedProfiles = [.standard, work]
        let other = Workspace(name: "Work", profileID: work.id)
        let hidden = Workspace(name: "Private", profileID: BrowserProfile.ephemeral.id)
        let second = Workspace(name: "Second", profileID: BrowserProfile.standard.id, expanded: false)
        state.workspaces += [hidden, other, second, Workspace(name: "Third")]
        state.selectedWorkspace = second.id
        _ = state.removeWorkspace(at: state.workspaceIndex)
        XCTAssertEqual(state.workspace.name, "Third")
        _ = state.removeWorkspace(at: state.workspaceIndex)
        XCTAssertEqual(state.workspace, first)
        _ = state.removeWorkspace(at: state.workspaceIndex)
        XCTAssertEqual(state.workspace, other)
        _ = state.removeWorkspace(at: state.workspaceIndex)
        XCTAssertEqual(state.profile(for: state.workspace), .standard)
        XCTAssertNotEqual(state.selectedWorkspace, first.id)
        XCTAssertEqual(state.workspaces.first, hidden)
        XCTAssertEqual(state.profiles, [.standard, work])
        XCTAssertTrue(state.isValid)
        XCTAssertTrue(state.snapshot.isValid)
    }

    @MainActor
    func testDeleteWorkspaceReleasesOnlyItsPanesAndHistory() throws {
        var state = Session()
        let original = state.workspace
        let dormant = Tab(.terminal(directory: "/tmp"))
        let remote = Tab(.terminal(directory: "/tmp"))
        let binding = TmuxSession(id: 1, serverPID: 20, created: 3)
        var group = Workspace(name: "Remove")
        group.insert(dormant)
        group.insert(remote)
        group.insert(Tab(.browser(nil)))
        state.workspaces.append(group)
        state.tmuxSessions = [dormant.focus.uuidString: binding]
        state.sshDestinations = [remote.focus.uuidString: SSHDestination(destination: "work", port: nil)]
        let retained = ClosedTab(workspace: original.id, index: 0, tab: Tab(.browser(nil)))
        state.closedTabs = [retained, ClosedTab(workspace: group.id, index: 0, tab: Tab(.browser(nil)))]
        let model = WorkspaceController(session: state)
        defer { model.shutdown() }
        model.showSelection()
        let browser = try XCTUnwrap(model.browser)
        model.select(group.id)
        model.togglePin(try XCTUnwrap(group.selection))
        model.split(.below, browser: true)
        let before = model.session
        model.deleteWorkspace(group.id) { _ in false }
        XCTAssertEqual(model.session, before)
        model.deleteWorkspace(group.id) { _ in model.newBrowser(); return true }
        XCTAssertEqual(model.session.selectedWorkspace, group.id, "Don't close a pane created during confirmation")
        model.select(original.id)
        XCTAssertGreaterThan(model.live.count, 1)
        model.deleteWorkspace(group.id) { _ in true }
        XCTAssertEqual(model.session.workspaces, [original])
        XCTAssertEqual(model.session.closedTabs, [retained])
        XCTAssertNil(model.session.tmuxSessions?[dormant.focus.uuidString])
        XCTAssertNil(model.session.sshDestinations?[remote.focus.uuidString])
        XCTAssertTrue(model.browser === browser)
        XCTAssertEqual(model.live.count, 1)
        XCTAssertTrue(model.session.isValid)
        model.reopen()
        XCTAssertEqual(model.session.tab, retained.tab)
        model.activateProfile(.ephemeral)
        let temporary = try XCTUnwrap(model.browser?.context)
        model.deleteWorkspace(model.session.selectedWorkspace) { _ in true }
        XCTAssertEqual(model.session.selectedWorkspace, original.id)
        XCTAssertFalse(model.canReopen)
        model.activateProfile(.ephemeral)
        XCTAssertFalse(model.browser?.context === temporary)
        model.closeActive()
        XCTAssertEqual(model.session.selectedWorkspace, original.id)
        XCTAssertTrue(model.session.isValid)
    }

    @MainActor
    func testOnlyCurrentDropGuideSurvivesMissingOrDelayedExits() {
        let state = SidebarDropState()
        let row = UUID(), child = UUID()
        state.show(.inside, for: row)
        XCTAssertEqual(state.guide(for: row), .inside)

        // Cross a Split Right target and a child insertion point without
        // SwiftUI notifying the first row that the pointer left it.
        state.show(.above, for: child)
        XCTAssertNil(state.guide(for: row))
        XCTAssertEqual(state.guide(for: child), .above)
        state.leave(row)
        XCTAssertEqual(state.guide(for: child), .above)
        state.show(.below, for: child)
        XCTAssertEqual(state.guide(for: child), .below)

        // A drop, rejection, or cancellation clears the whole preview.
        state.end()
        XCTAssertNil(state.guide(for: child))
        XCTAssertNil(state.guide(for: row))
        state.show(.inside, for: row)
        state.leave(row)
        XCTAssertNil(state.guide(for: row))
    }

    @MainActor
    func testDropZonesAndLocalTransfer() async throws {
        let group = UUID(), tab = UUID(), pane = UUID()
        let row = SidebarTarget.tab(workspace: group, id: tab)
        XCTAssertEqual(row.destination(at: 4), .insert(workspace: group, anchor: tab))
        XCTAssertEqual(row.destination(at: 16), .join(tab: tab))
        XCTAssertEqual(row.destination(at: 29), .insert(workspace: group, anchor: tab, after: true))
        let child = SidebarTarget.pane(tab: tab, id: pane)
        XCTAssertEqual(child.destination(at: 6), .join(tab: tab, pane: pane, before: true))
        XCTAssertEqual(child.destination(at: 20), .join(tab: tab, pane: pane))
        XCTAssertEqual(SidebarTarget.workspace(group).destination(at: 2), .insert(workspace: group))

        let header = WorkspaceDropTarget.header(group)
        XCTAssertFalse(header.position(at: 18).after)
        XCTAssertEqual(header.position(at: 18).guide, .above)
        XCTAssertTrue(header.position(at: 28).after)
        XCTAssertEqual(header.position(at: 28).guide, .below)
        let end = WorkspaceDropTarget.end(group).position(at: 0)
        XCTAssertEqual(end.anchor, group)
        XCTAssertTrue(end.after)
        XCTAssertEqual(end.guide, .above)
        let workspace = NSItemProvider()
        workspace.register(WorkspaceDrag(id: group))
        XCTAssertTrue(workspace.hasItemConformingToTypeIdentifier(WorkspaceDrag.contentType.identifier))
        XCTAssertFalse(workspace.hasItemConformingToTypeIdentifier(LayoutItem.contentType.identifier))
        let drag: WorkspaceDrag = try await withCheckedThrowingContinuation { continuation in
            _ = workspace.loadTransferable(type: WorkspaceDrag.self) { continuation.resume(with: $0) }
        }
        XCTAssertEqual(drag.id, group)

        for item in [LayoutItem.tab(tab), .pane(tab: tab, id: pane)] {
            let provider = NSItemProvider()
            provider.register(item)
            XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(LayoutItem.contentType.identifier))
            let received: LayoutItem = try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadTransferable(type: LayoutItem.self) { continuation.resume(with: $0) }
            }
            XCTAssertEqual(received, item)
        }
    }

    func testJoinPrecedingTabAtSpecificLeafKeepsBothSubtrees() throws {
        var state = Session()
        state.editTab { $0.split(.below, adding: .terminal(directory: "/tmp")) }
        let source = try XCTUnwrap(state.tab)
        var target = Tab(.browser(nil))
        let first = target.current
        target.split(.right, adding: .browser(nil))
        target.panesCollapsed = true
        state.workspace.insert(target)
        XCTAssertTrue(state.move(.tab(source.id), to: .join(tab: target.id, pane: first.id, before: true)))
        XCTAssertEqual(state.workspace.tabs.count, 1)
        let joined = try XCTUnwrap(state.tab)
        XCTAssertEqual(joined.id, target.id)
        XCTAssertTrue(joined.showsPanes)
        XCTAssertEqual(joined.focus, source.focus)
        guard case let .split(_, .right, _, .split(_, .right, _, subtree, .leaf(neighbor)), .leaf(last)) = joined.root else {
            return XCTFail("Expected a split at the chosen pane, not the previously focused one")
        }
        XCTAssertEqual(subtree, source.root)
        XCTAssertEqual(neighbor, first)
        XCTAssertEqual(last, target.current)
        XCTAssertTrue(state.isValid)
    }

    func testReorderWithinNestedSplitPreservesGeometry() throws {
        var session = Session()
        session.editTab {
            $0.split(.right, adding: .browser(nil))
            $0.split(.below, adding: .terminal(directory: "/tmp"))
        }
        let tab = try XCTUnwrap(session.tab)
        guard case let .split(outer, _, _, _, .split(inner, _, _, _, _)) = tab.root else { return XCTFail() }
        session.editTab { $0.root = $0.root.resizing(outer, to: 0.6).resizing(inner, to: 0.3) }
        let panes = tab.root.panes
        let first = LayoutItem.pane(tab: tab.id, id: panes[0].id)
        XCTAssertTrue(session.move(first, to: .join(tab: tab.id, pane: panes[2].id)))
        guard case let .split(rootID, .right, 0.6, _, .split(nestedID, .below, 0.3, _, _)) = session.tab?.root else {
            return XCTFail()
        }
        XCTAssertEqual(rootID, outer)
        XCTAssertEqual(nestedID, inner)
        XCTAssertEqual(session.tab?.root.panes, [panes[1], panes[2], panes[0]])
        XCTAssertEqual(session.tab?.focus, panes[0].id)
        XCTAssertTrue(session.move(first, to: .join(tab: tab.id, pane: panes[1].id, before: true)))
        XCTAssertEqual(session.tab?.root.panes, panes)
        XCTAssertTrue(session.isValid)
    }

    func testDetachAndJoinAcrossWorkspacesRejectStaleAndForeignDrops() throws {
        var state = Session()
        let initial = try XCTUnwrap(state.tab)
        state.togglePin(initial.id)
        state.editTab { $0.split(.below, adding: .terminal(directory: "/tmp")) }
        let source = try XCTUnwrap(state.tab)
        let item = LayoutItem.pane(tab: source.id, id: source.focus)
        var other = Workspace(name: "Other")
        let destination = Tab(.browser(nil))
        other.insert(destination)
        other.expanded = false
        var hidden = Workspace(name: "Private", profileID: BrowserProfile.ephemeral.id)
        hidden.insert(Tab(.browser(nil)))
        let foreign = try XCTUnwrap(hidden.selection)
        state.workspaces += [other, hidden]
        let original = state
        XCTAssertFalse(state.move(.tab(source.id), to: .join(tab: destination.id)))
        XCTAssertFalse(state.move(item, to: .insert(workspace: hidden.id)))
        XCTAssertFalse(state.move(item, to: .join(tab: foreign)))
        XCTAssertFalse(state.move(item, to: .join(tab: destination.id, pane: UUID())))
        XCTAssertFalse(state.move(item, to: .insert(workspace: other.id, anchor: UUID())))
        XCTAssertFalse(state.move(item, to: .join(tab: source.id, pane: source.focus)))
        XCTAssertEqual(state, original)

        XCTAssertTrue(state.move(item, to: .join(tab: destination.id, pane: destination.focus, before: true)))
        XCTAssertEqual(state.selectedWorkspace, other.id)
        XCTAssertTrue(state.workspace.expanded)
        XCTAssertEqual(state.tab?.root.panes, [source.current, destination.current])
        XCTAssertEqual(state.workspaces[0].tabs.first?.focus, initial.focus)
        XCTAssertTrue(state.workspaces[0].tabs.first?.isPinned == true)
        XCTAssertFalse(state.move(item, to: .insert(workspace: other.id)))
        XCTAssertTrue(state.move(.pane(tab: destination.id, id: source.focus),
                                 to: .insert(workspace: original.selectedWorkspace, anchor: initial.id)))
        XCTAssertEqual(state.workspace.tabs.first?.id, initial.id)
        XCTAssertEqual(state.workspace.tabs.last?.focus, source.focus)
        XCTAssertEqual(state.tab?.current, source.current)
        XCTAssertNil(state.closedTabs)
        XCTAssertTrue(state.isValid)
        let restored = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(state.snapshot))
        XCTAssertEqual(restored, state.snapshot)
    }

    @MainActor
    func testSidebarSelectionAndMovingLivePanes() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        let web = try XCTUnwrap(model.browser)
        let first = try XCTUnwrap(model.session.tab)
        web.webView.loadHTMLString("<title>Documentation</title><textarea>content</textarea>", baseURL: nil)
        for _ in 0..<150 where model.paneTitle(first.current) != "Documentation" {
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await web.webView.evaluateJavaScript("document.querySelector('textarea').value = 'edited'")
        model.split(.below, browser: false)
        let terminal = try XCTUnwrap(model.terminal)
        let surface = try XCTUnwrap(terminal.surface)
        let split = try XCTUnwrap(model.session.tab)
        XCTAssertTrue(split.showsPanes)
        model.togglePanes(split.id)
        let restored = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(model.session.snapshot))
        XCTAssertFalse(try XCTUnwrap(restored.tab).showsPanes)
        model.togglePanes(split.id)
        model.newBrowser()
        let other = try XCTUnwrap(model.session.tab)
        model.selectPane(first.focus)
        XCTAssertTrue(model.browser === web)
        model.toggleZoom()
        model.selectPane(split.focus)
        XCTAssertFalse(model.zoomed)
        XCTAssertTrue(window.firstResponder === terminal)
        XCTAssertEqual(model.paneTitle(first.current), "Documentation")

        let leaf = LayoutItem.pane(tab: split.id, id: split.focus)
        XCTAssertTrue(model.move(leaf, to: .join(tab: other.id)))
        XCTAssertTrue(model.terminal === terminal)
        XCTAssertFalse(model.session.workspace.tabs[0].showsPanes)
        XCTAssertTrue(model.session.tab?.showsPanes == true)
        model.detachPane(split.focus)
        XCTAssertEqual(model.session.workspace.tabs.count, 3)
        let detached = try XCTUnwrap(model.session.tab)
        XCTAssertTrue(model.move(.tab(detached.id), to: .join(tab: first.id)))
        XCTAssertTrue(model.terminal === terminal)
        XCTAssertEqual(terminal.surface, surface)
        XCTAssertTrue(web.webView.window === window)
        let text = try await web.webView.evaluateJavaScript("document.querySelector('textarea').value")
        XCTAssertEqual(text as? String, "edited")
        XCTAssertFalse(model.canReopen)
        model.closeChildPane(first.focus)
        // The populated browser must complete Chromium's unload before
        // the adjacent terminal becomes the only remaining pane.
        for _ in 0..<100 where model.closing { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(model.live[first.focus])
        XCTAssertFalse(model.hasSplit)
        model.closeChildPane(split.focus)
        XCTAssertTrue(model.terminal === terminal)
        XCTAssertTrue(model.session.isValid)
    }
}

import Foundation

/// Drag payloads carry identities, never a copy of a live page, URL or process.
/// A pane must still belong to its original split when the drop arrives.
enum LayoutItem: Codable, Equatable, Sendable {
    case tab(UUID)
    case pane(tab: UUID, id: UUID)

    var tabID: UUID {
        switch self {
        case .tab(let id), .pane(let id, _): id
        }
    }
}

enum LayoutDestination: Equatable, Sendable {
    case insert(workspace: UUID, anchor: UUID? = nil, after: Bool = false)
    case join(tab: UUID, pane: UUID? = nil, before: Bool = false, direction: SplitDirection = .right)
}

enum TabMoveTarget {
    case workspace(UUID)
    case newWorkspace(String)
}

extension Session {
    /// Resolve IDs in sidebar order, not click order. Stage the whole edit so a
    /// stale menu action can't leave a partial move or an empty new workspace.
    mutating func moveTabs(_ ids: Set<UUID>, to destination: TabMoveTarget) -> Bool {
        guard !ids.isEmpty else { return false }
        let groups = profileWorkspaces
        var next = self
        let target: UUID
        switch destination {
        case .workspace(let id):
            guard groups.contains(where: { $0.id == id }) else { return false }
            target = id
        case .newWorkspace(let name):
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return false }
            let group = Workspace(name: name, profileID: workspace.effectiveProfileID)
            next.workspaces.append(group)
            target = group.id
        }

        // Reuse the single-tab rules for pins, source selection and following
        // the active tab. Tabs already at the destination stay in place.
        var remaining = ids
        var moved = false
        for group in groups {
            for tab in group.tabs where remaining.remove(tab.id) != nil {
                if group.id == target { continue }
                guard next.moveTab(tab.id, to: target) else { return false }
                moved = true
            }
        }
        guard moved, remaining.isEmpty else { return false }
        self = next
        return true
    }

    /// Validate the complete move before removing anything. No close history,
    /// teardown, or changes to the IDs of moved tabs, dividers or panes.
    mutating func move(_ item: LayoutItem, to destination: LayoutDestination) -> Bool {
        guard let (group, index) = tabLocation(item.tabID) else { return false }
        let source = workspaces[group].tabs[index]
        let subtree: LayoutNode
        let focus: UUID
        switch item {
        case .tab:
            subtree = source.root
            focus = source.focus
        case .pane(_, let id):
            guard source.isSplit, let pane = source.root.pane(id) else { return false }
            subtree = .leaf(pane)
            focus = id
        }

        let target: Int
        switch destination {
        case let .insert(workspace, anchor, after):
            if case .tab = item { return moveTab(source.id, to: workspace, relativeTo: anchor, after: after) }
            guard let slot = workspaces.firstIndex(where: { $0.id == workspace }),
                  profile(for: workspaces[group]).id == profile(for: workspaces[slot]).id else { return false }
            let position = workspaces[slot].tabs.firstIndex { $0.id == anchor }
            guard anchor == nil || position != nil else { return false }
            target = slot
            _ = workspaces[group].tabs[index].removePane(focus)
            workspaces[target].insert(Tab(root: subtree, focus: focus), at: position.map { $0 + (after ? 1 : 0) })

        case let .join(id, pane, before, direction):
            guard let (slot, tabIndex) = tabLocation(id),
                  profile(for: workspaces[group]).id == profile(for: workspaces[slot]).id else { return false }
            target = slot
            var tab = workspaces[target].tabs[tabIndex]
            if id == source.id {
                guard case .pane = item, let pane, pane != focus, tab.root.pane(pane) != nil else { return false }
                tab.reorderPane(focus, relativeTo: pane, before: before)
            } else {
                if let pane {
                    guard tab.root.pane(pane) != nil else { return false }
                    tab.focus = pane
                }
                if case .tab = item, source.isPinned { return false }
                tab.attach(subtree, direction: direction, selecting: focus, before: before)
            }
            workspaces[target].tabs[tabIndex] = tab
            workspaces[target].selection = id
            // Write the destination first: removing a preceding sibling
            // shifts its index, but Workspace.remove preserves the selection.
            if source.id != id {
                switch item {
                case .tab: _ = workspaces[group].remove(at: index)
                case .pane: _ = workspaces[group].tabs[index].removePane(focus)
                }
            }
        }
        selectedWorkspace = workspaces[target].id
        workspaces[target].expanded = true
        removeEmptyPrivateWorkspace(at: group)
        return true
    }
}

private extension Tab {
    /// Reorder the occupants, not the dividers. Nested split axes and sizes
    /// should not change when moving a row up or down in the same tab.
    mutating func reorderPane(_ id: UUID, relativeTo anchor: UUID, before: Bool) {
        var panes = root.panes
        guard let index = panes.firstIndex(where: { $0.id == id }) else { return }
        let pane = panes.remove(at: index)
        guard let target = panes.firstIndex(where: { $0.id == anchor }) else { return }
        panes.insert(pane, at: target + (before ? 0 : 1))
        var next = 0
        func fill(_ node: LayoutNode) -> LayoutNode {
            switch node {
            case .leaf:
                defer { next += 1 }
                return .leaf(panes[next])
            case let .split(id, direction, fraction, first, second):
                return .split(id: id, direction: direction, fraction: fraction, first: fill(first), second: fill(second))
            }
        }
        root = fill(root)
        focus = id
        panesCollapsed = nil
    }
}

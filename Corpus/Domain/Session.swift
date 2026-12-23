import Foundation

struct Workspace: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var directory: String?
    var profileID: UUID?
    var expanded = true
    var tabs: [Tab] = []
    var selection: UUID?

    var effectiveProfileID: UUID { profileID ?? BrowserProfile.standard.id }
    var selectedIndex: Int? { tabs.firstIndex { $0.id == selection } }
    var paneIDs: [UUID] { tabs.flatMap { $0.root.panes.map(\.id) } }

    mutating func insert(_ tab: Tab, at index: Int? = nil, select: Bool = true) {
        let boundary = tabs.prefix(while: \.isPinned).count
        let range = tab.isPinned ? 0...boundary : boundary...tabs.count
        tabs.insert(tab, at: min(range.upperBound, max(range.lowerBound, index ?? range.upperBound)))
        if select || selection == nil {
            selection = tab.id
            expanded = true
        }
    }

    mutating func insertAfterSelection(_ tab: Tab, select: Bool = true) {
        insert(tab, at: selectedIndex.map { $0 + 1 }, select: select)
    }

    mutating func remove(at index: Int) -> Tab {
        let removed = tabs.remove(at: index)
        if selection == removed.id {
            selection = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
        }
        return removed
    }
}

struct Session: Codable, Equatable, Sendable {
    var workspaces: [Workspace]
    var selectedWorkspace: UUID
    var sidebarHidden = false
    var sidebarWidth = 230.0
    // Optional so Phase 1 snapshots keep their default WebKit cookie jar.
    var savedProfiles: [BrowserProfile]?
    var closedTabs: [ClosedTab]?
    // Pane UUID strings keep the JSON object sortable for distinct checkpoints.
    var tmuxSessions: [String: TmuxSession]?
    var sshDestinations: [String: SSHDestination]?

    init() {
        var workspace = Workspace(name: "Personal")
        workspace.insert(Tab(.browser(nil)))
        workspaces = [workspace]
        selectedWorkspace = workspace.id
    }

    var workspaceIndex: Int { workspaces.firstIndex { $0.id == selectedWorkspace } ?? 0 }
    var workspace: Workspace {
        get { workspaces[workspaceIndex] }
        set { workspaces[workspaceIndex] = newValue }
    }
    var tab: Tab? { workspace.selectedIndex.map { workspace.tabs[$0] } }
    var panes: [Pane] { workspaces.flatMap { $0.tabs.flatMap { $0.root.panes } } }

    // Reorder only the visible profile's slots in the shared, persisted list.
    // Other profiles may be interleaved, including temporary private groups.
    mutating func moveWorkspace(_ id: UUID, relativeTo anchor: UUID, after: Bool) -> Bool {
        let active = workspace.effectiveProfileID
        let slots = workspaces.indices.filter { workspaces[$0].effectiveProfileID == active }
        var groups = slots.map { workspaces[$0] }
        guard let source = groups.firstIndex(where: { $0.id == id }) else { return false }
        let moved = groups.remove(at: source)
        guard let target = groups.firstIndex(where: { $0.id == anchor }) else { return false }
        let destination = target + (after ? 1 : 0)
        guard destination != source else { return false }
        groups.insert(moved, at: destination)
        for (index, group) in zip(slots, groups) { workspaces[index] = group }
        return true
    }

    mutating func removeWorkspace(at index: Int) -> Workspace {
        let removed = workspaces.remove(at: index)
        closedTabs?.removeAll { $0.workspace == removed.id }
        guard selectedWorkspace == removed.id else { return removed }

        // Prefer the next visible neighbour, then the previous one. Never
        // reveal private tabs as a side effect of deleting a regular workspace.
        let sameProfile = { (group: Workspace) in group.effectiveProfileID == removed.effectiveProfileID }
        let next = workspaces[index...].first(where: sameProfile)
            ?? workspaces[..<index].last(where: sameProfile)
            ?? workspaces.first { !profile(for: $0).isPrivate }
        if let next {
            selectedWorkspace = next.id
            workspace.expanded = true
        } else {
            let blank = Session().workspace
            workspaces.append(blank)
            selectedWorkspace = blank.id
        }
        return removed
    }

    mutating func startBlank() {
        workspace.expanded = true
        if let tab, !tab.isPinned, case .leaf(let pane) = tab.root, pane.content == .browser(nil) { return }
        workspace.insert(Tab(.browser(nil)))
    }

    mutating func editTab(_ edit: (inout Tab) -> Void) {
        guard let index = workspace.selectedIndex else { return }
        edit(&workspace.tabs[index])
    }

    func tabLocation(_ id: UUID) -> (group: Int, index: Int)? {
        for (index, group) in workspaces.enumerated() {
            if let tab = group.tabs.firstIndex(where: { $0.id == id }) { return (index, tab) }
        }
        return nil
    }

    /// Resolve a sidebar action in display order. A stale selection or a
    /// profile switch must not silently operate on a subset of the tabs.
    func tabs(matching ids: Set<UUID>) -> [Tab] {
        let tabs = profileWorkspaces.flatMap { $0.tabs.filter { ids.contains($0.id) } }
        return tabs.count == ids.count ? tabs : []
    }

    // Terminal discovery can yield to other actions. Validate the entire
    // selection again before inserting anything, ignoring URL/title updates.
    mutating func insertDuplicates(_ copies: [Tab], of sources: [Tab]) -> Bool {
        let ids = Set(sources.map(\.id))
        let current = tabs(matching: ids)
        guard let first = sources.first, copies.count == sources.count,
              current.count == sources.count, zip(current, sources).allSatisfy({
                  $0.id == $1.id && $0.root.panes.map(\.id) == $1.root.panes.map(\.id)
              }) else { return false }
        let target = sources.first { $0.id == tab?.id } ?? first
        // Reverse insertion preserves the order of copies at the pin boundary.
        for (source, copy) in zip(sources, copies).reversed() {
            guard let (group, index) = tabLocation(source.id) else { continue }
            let previous = workspaces[group].selection
            workspaces[group].insert(copy, at: index + 1)
            if source.id == target.id { selectedWorkspace = workspaces[group].id }
            else { workspaces[group].selection = previous }
        }
        return true
    }

    mutating func togglePin(_ id: UUID) {
        guard let (group, index) = tabLocation(id) else { return }
        var workspace = workspaces[group]
        var tab = workspace.tabs.remove(at: index)
        tab.pinned = !tab.isPinned
        workspace.tabs.insert(tab, at: workspace.tabs.prefix(while: \.isPinned).count)
        workspaces[group] = workspace
    }

    // Resolve the anchor after removing the source so downward moves have
    // the same semantics as upward moves. Never re-home a live cookie jar.
    mutating func moveTab(_ id: UUID, to target: UUID, relativeTo anchor: UUID? = nil, after: Bool = false) -> Bool {
        guard let (source, index) = tabLocation(id),
              let destination = workspaces.firstIndex(where: { $0.id == target }),
              profile(for: workspaces[source]).id == profile(for: workspaces[destination]).id,
              anchor != id, anchor == nil || workspaces[destination].tabs.contains(where: { $0.id == anchor })
        else { return false }
        let active = tab?.id == id
        let selection = workspaces[destination].selection
        let moved = workspaces[source].remove(at: index)
        let position = workspaces[destination].tabs.firstIndex { $0.id == anchor }.map { $0 + (after ? 1 : 0) }
        workspaces[destination].insert(moved, at: position)
        if active {
            selectedWorkspace = target
        } else if let selection {
            workspaces[destination].selection = selection
        }
        removeEmptyPrivateWorkspace(at: source)
        return true
    }

    // An empty private source would keep the temporary store alive after
    // the last private tab closes. Only prune after resolving target indices.
    mutating func removeEmptyPrivateWorkspace(at index: Int) {
        if workspaces[index].tabs.isEmpty, workspaces[index].profileID == BrowserProfile.ephemeral.id {
            _ = removeWorkspace(at: index)
        }
    }

    func location(of paneID: UUID) -> (workspace: Int, tab: Int)? {
        for (index, group) in workspaces.enumerated() {
            if let tab = group.tabs.firstIndex(where: { $0.root.pane(paneID) != nil }) {
                return (index, tab)
            }
        }
        return nil
    }

    func pane(_ id: UUID) -> Pane? {
        guard let (group, tab) = location(of: id) else { return nil }
        return workspaces[group].tabs[tab].root.pane(id)
    }

    mutating func update(_ id: UUID, title: String?) {
        guard let (group, tab) = location(of: id) else { return }
        let root = workspaces[group].tabs[tab].root
        workspaces[group].tabs[tab].root = root.replacing(id) { pane in
            var updated = pane
            updated.title = title
            return .leaf(updated)
        } ?? root
    }

    mutating func update(_ id: UUID, content: PaneContent) {
        guard let (group, tab) = location(of: id) else { return }
        let root = workspaces[group].tabs[tab].root
        workspaces[group].tabs[tab].root = root.replacing(id) { pane in
            var updated = pane
            updated.content = content
            return .leaf(updated)
        } ?? root
    }

    var isValid: Bool {
        var ids = Set<UUID>()
        let registered = Set(profiles.map(\.id))
        guard sidebarWidth.isFinite, (0...10_000).contains(sidebarWidth),
              registered.count == profiles.count, registered.contains(BrowserProfile.standard.id),
              !registered.contains(BrowserProfile.ephemeral.id),
              workspaces.contains(where: { $0.id == selectedWorkspace }) else { return false }
        for item in closedTabs ?? [] {
            guard item.index >= 0, workspaces.contains(where: { $0.id == item.workspace }),
                  ids.insert(item.tab.id).inserted, item.tab.root.pane(item.tab.focus) != nil,
                  item.tab.root.validate(ids: &ids) else { return false }
        }
        for group in workspaces {
            if let id = group.profileID, !registered.contains(id), id != BrowserProfile.ephemeral.id { return false }
            guard ids.insert(group.id).inserted,
                  group.tabs.isEmpty ? group.selection == nil : group.selectedIndex != nil,
                  !group.tabs.drop(while: \.isPinned).contains(where: \.isPinned) else { return false }
            for tab in group.tabs {
                guard ids.insert(tab.id).inserted, tab.root.pane(tab.focus) != nil,
                      tab.root.validate(ids: &ids) else { return false }
            }
        }
        return true
    }
}

private extension LayoutNode {
    func validate(ids: inout Set<UUID>) -> Bool {
        switch self {
        case .leaf(let pane):
            guard ids.insert(pane.id).inserted else { return false }
            switch pane.content {
            case .browser(let url): return url == nil || url?.isWebAddress == true
            case .terminal(let path): return path.hasPrefix("/") && !path.utf8.contains(0)
            }
        case .split(let id, _, let fraction, let a, let b):
            return ids.insert(id).inserted && (0.05...0.95).contains(fraction)
                && a.validate(ids: &ids) && b.validate(ids: &ids)
        }
    }
}

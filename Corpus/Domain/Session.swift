import Foundation

struct Workspace: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var directory: String?
    var profileID: UUID?
    var expanded = true
    var tabs: [Tab] = []
    var selection: UUID?

    var selectedIndex: Int? { tabs.firstIndex { $0.id == selection } }

    mutating func insert(_ tab: Tab, at index: Int? = nil) {
        tabs.insert(tab, at: min(index ?? tabs.count, tabs.count))
        selection = tab.id
        expanded = true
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

    mutating func editTab(_ edit: (inout Tab) -> Void) {
        guard let index = workspace.selectedIndex else { return }
        edit(&workspace.tabs[index])
    }

    func location(of paneID: UUID) -> (workspace: Int, tab: Int)? {
        for (index, group) in workspaces.enumerated() {
            if let tab = group.tabs.firstIndex(where: { $0.root.panes.contains { $0.id == paneID } }) {
                return (index, tab)
            }
        }
        return nil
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
        guard registered.count == profiles.count, registered.contains(BrowserProfile.standard.id),
              !registered.contains(BrowserProfile.ephemeral.id),
              workspaces.contains(where: { $0.id == selectedWorkspace }) else { return false }
        for item in closedTabs ?? [] {
            guard item.index >= 0, workspaces.contains(where: { $0.id == item.workspace }),
                  ids.insert(item.tab.id).inserted, item.tab.root.panes.contains(where: { $0.id == item.tab.focus }) else { return false }
            for pane in item.tab.root.panes where !ids.insert(pane.id).inserted { return false }
        }
        for group in workspaces {
            if let id = group.profileID, !registered.contains(id), id != BrowserProfile.ephemeral.id { return false }
            guard ids.insert(group.id).inserted,
                  group.tabs.isEmpty ? group.selection == nil : group.selectedIndex != nil else { return false }
            for tab in group.tabs {
                guard ids.insert(tab.id).inserted, tab.root.panes.contains(where: { $0.id == tab.focus }) else { return false }
                for pane in tab.root.panes where !ids.insert(pane.id).inserted { return false }
            }
        }
        return true
    }
}

import Foundation

struct BrowserProfile: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var askCamera = true
    var askMicrophone = true
    var askLocation = true
    var blocking = false
    var blockedDomains = ["doubleclick.net", "google-analytics.com", "googletagmanager.com", "connect.facebook.net"]

    static let standard = BrowserProfile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!, name: "Default")
    static let ephemeral = BrowserProfile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "Private")
    var isPrivate: Bool { id == Self.ephemeral.id }
}

struct ClosedTab: Codable, Equatable, Sendable {
    let workspace: UUID
    let index: Int
    var tab: Tab
}

extension Session {
    var profiles: [BrowserProfile] { savedProfiles ?? [.standard] }

    func profile(for group: Workspace) -> BrowserProfile {
        let id = group.effectiveProfileID
        if id == BrowserProfile.ephemeral.id { return .ephemeral }
        return profiles.first { $0.id == id } ?? .standard
    }

    var profileWorkspaces: [Workspace] {
        let active = workspace.effectiveProfileID
        return workspaces.filter { $0.effectiveProfileID == active }
    }

    var snapshot: Session {
        var copy = self
        copy.workspaces.removeAll { $0.profileID == BrowserProfile.ephemeral.id }
        if copy.workspaces.isEmpty { copy.workspaces = Session().workspaces }
        let retained = Set(copy.workspaces.map(\.id))
        if !retained.contains(selectedWorkspace) { copy.selectedWorkspace = copy.workspaces[0].id }
        for index in copy.workspaces.indices {
            for tab in copy.workspaces[index].tabs.indices {
                copy.workspaces[index].tabs[tab].root = copy.workspaces[index].tabs[tab].root.sanitized
            }
        }
        if tmuxSessions != nil || sshDestinations != nil {
            let terminals = Set(copy.panes.filter { !$0.content.isBrowser }.map { $0.id.uuidString })
            let bindings = (tmuxSessions ?? [:]).filter { terminals.contains($0.key) }
            let destinations = (sshDestinations ?? [:]).filter {
                terminals.contains($0.key) && bindings[$0.key] == nil && $0.value.isValid
            }
            copy.tmuxSessions = bindings.isEmpty ? nil : bindings
            copy.sshDestinations = destinations.isEmpty ? nil : destinations
        }
        copy.closedTabs = closedTabs?.filter { retained.contains($0.workspace) }.map { item in
            var item = item
            item.tab.root = item.tab.root.sanitized
            return item
        }
        return copy
    }
}

private extension LayoutNode {
    var sanitized: LayoutNode {
        switch self {
        case .leaf(var pane):
            if case let .browser(url) = pane.content {
                let address = url?.restorationAddress
                // Titles of searches, one-time links and app states (query,
                // fragment or sensitive path) can carry private text. Keep a
                // title only when its address survives sanitizing unchanged.
                if address != url { pane.title = nil }
                pane.content = .browser(address)
            } else {
                pane.title = nil
            }
            return .leaf(pane)
        case let .split(id, direction, fraction, first, second):
            return .split(id: id, direction: direction, fraction: fraction, first: first.sanitized, second: second.sanitized)
        }
    }
}

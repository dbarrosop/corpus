import AppKit
import Observation

/// An editing selection, independent of the live tab and never persisted.
@MainActor @Observable
final class SidebarTabSelection {
    private(set) var ids: Set<UUID> = []
    private var anchor: UUID?

    // Command-clicking the active tab can explicitly deselect it. Don't
    // seed it again on the next click just because the set is empty.
    var isEditing: Bool { anchor != nil || !ids.isEmpty }

    func clear() {
        ids.removeAll()
        anchor = nil
    }

    static func visibleIDs(in session: Session) -> [UUID] {
        session.profileWorkspaces.filter(\.expanded).flatMap { $0.tabs.map(\.id) }
    }

    func retainVisible(_ visible: [UUID]) {
        ids.formIntersection(visible)
        if let anchor, !visible.contains(anchor) { self.anchor = nil }
    }

    func click(_ id: UUID, in group: UUID, modifiers: NSEvent.ModifierFlags, model: WorkspaceController) {
        let command = modifiers.contains(.command)
        guard command || modifiers.contains(.shift) else {
            clear()
            model.select(group, tab: id)
            return
        }

        let order = Self.visibleIDs(in: model.session)
        guard let end = order.firstIndex(of: id) else { return }
        let active = model.session.tab?.id
        if modifiers.contains(.shift) {
            // Keep the pivot when reversing or shortening a Shift range.
            let start = order.firstIndex { $0 == (anchor ?? active) } ?? end
            anchor = order[start]
            let range = order[min(start, end)...max(start, end)]
            if command { ids.formUnion(range) }
            else { ids = Set(range) }
        } else {
            if !isEditing, let active, order.contains(active) { ids.insert(active) }
            if !ids.insert(id).inserted { ids.remove(id) }
            anchor = id
        }
    }

    func contextIDs(for id: UUID) -> Set<UUID> {
        ids.contains(id) ? ids : [id]
    }
}

import Foundation

enum PaneContent: Codable, Equatable, Sendable {
    case browser(URL?)
    case terminal(directory: String)

    var isBrowser: Bool {
        if case .browser = self { return true }
        return false
    }
}

struct Pane: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var content: PaneContent
    /// The last page title, so restored and hibernated browser tabs show a
    /// meaningful name before (or without) loading. Absent in older sessions.
    var title: String?

    init(_ content: PaneContent) {
        id = UUID()
        self.content = content
    }
}

enum SplitDirection: String, Codable, Sendable {
    case right, below
}

indirect enum LayoutNode: Codable, Equatable, Sendable {
    case leaf(Pane)
    case split(id: UUID, direction: SplitDirection, fraction: Double, first: LayoutNode, second: LayoutNode)

    var panes: [Pane] {
        var result: [Pane] = []
        appendPanes(to: &result)
        return result
    }

    private func appendPanes(to result: inout [Pane]) {
        switch self {
        case .leaf(let pane): result.append(pane)
        case let .split(_, _, _, a, b):
            a.appendPanes(to: &result)
            b.appendPanes(to: &result)
        }
    }

    func pane(_ id: UUID) -> Pane? {
        switch self {
        case .leaf(let pane): pane.id == id ? pane : nil
        case let .split(_, _, _, a, b): a.pane(id) ?? b.pane(id)
        }
    }

    func replacing(_ id: UUID, with transform: (Pane) -> LayoutNode?) -> LayoutNode? {
        switch self {
        case .leaf(let pane):
            return pane.id == id ? transform(pane) : self
        case let .split(splitID, direction, fraction, first, second):
            guard let left = first.replacing(id, with: transform) else { return second }
            guard let right = second.replacing(id, with: transform) else { return first }
            return .split(id: splitID, direction: direction, fraction: fraction, first: left, second: right)
        }
    }

    enum Edit { case rotate, swap, balance }

    // Rotate/swap only the immediate parent of the focused leaf. Balance
    // recursively resets every divider without changing any leaf identity.
    func editing(_ edit: Edit, around focus: UUID) -> LayoutNode {
        guard case let .split(id, axis, ratio, a, b) = self else { return self }
        if edit != .balance, a.leafID == focus || b.leafID == focus {
            if edit == .swap {
                return .split(id: id, direction: axis, fraction: 1 - ratio, first: b, second: a)
            }
            return .split(id: id, direction: axis == .right ? .below : .right, fraction: ratio, first: a, second: b)
        }
        return .split(id: id, direction: axis, fraction: edit == .balance ? 0.5 : ratio,
                      first: a.editing(edit, around: focus), second: b.editing(edit, around: focus))
    }

    private var leafID: UUID? {
        if case .leaf(let pane) = self { return pane.id }
        return nil
    }

    func resizing(_ id: UUID, to value: Double) -> LayoutNode {
        guard case let .split(splitID, direction, fraction, first, second) = self else { return self }
        return .split(id: splitID, direction: direction,
                      fraction: id == splitID ? min(0.95, max(0.05, value)) : fraction,
                      first: first.resizing(id, to: value), second: second.resizing(id, to: value))
    }
}

struct Tab: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String?
    // Absent in older snapshots.
    var pinned: Bool?
    var panesCollapsed: Bool?
    var isPinned: Bool { pinned == true }
    var isSplit: Bool {
        if case .split = root { return true }
        return false
    }
    var showsPanes: Bool { isSplit && panesCollapsed != true }
    var root: LayoutNode
    var focus: UUID

    init(_ content: PaneContent) {
        let pane = Pane(content)
        id = UUID()
        root = .leaf(pane)
        focus = pane.id
    }

    init(root: LayoutNode, focus: UUID) {
        id = UUID()
        self.root = root
        self.focus = focus
    }

    var current: Pane { root.pane(focus) ?? root.panes[0] }

    /// A copy owns every divider and pane. Preserve the layout, not the
    /// original's pin, manual name, page titles or runtime identities.
    func duplicate(makePane: (Pane) -> Pane) -> Tab {
        var newFocus: UUID?
        func copy(_ node: LayoutNode) -> LayoutNode {
            switch node {
            case .leaf(let pane):
                let fresh = makePane(pane)
                if pane.id == focus { newFocus = fresh.id }
                return .leaf(fresh)
            case let .split(_, direction, fraction, first, second):
                return .split(id: UUID(), direction: direction, fraction: fraction,
                              first: copy(first), second: copy(second))
            }
        }
        let layout = copy(root)
        var tab = Tab(root: layout, focus: newFocus ?? layout.panes[0].id)
        tab.panesCollapsed = panesCollapsed
        return tab
    }

    mutating func split(_ direction: SplitDirection, adding content: PaneContent) {
        let newPane = Pane(content)
        attach(.leaf(newPane), direction: direction, selecting: newPane.id)
    }

    mutating func attach(_ subtree: LayoutNode, direction: SplitDirection, selecting id: UUID, before: Bool = false) {
        root = root.replacing(focus) { pane in
            .split(id: UUID(), direction: direction, fraction: 0.5,
                   first: before ? subtree : .leaf(pane), second: before ? .leaf(pane) : subtree)
        } ?? root
        panesCollapsed = nil
        focus = id
    }

    /// False means the caller must remove the entire tab.
    mutating func removePane(_ id: UUID) -> Bool {
        guard let remaining = root.replacing(id, with: { _ in nil }) else { return false }
        if focus == id {
            let index = root.panes.firstIndex { $0.id == id } ?? 0
            focus = remaining.panes[min(index, remaining.panes.count - 1)].id
        }
        root = remaining
        if !isSplit { panesCollapsed = nil }
        return true
    }
}

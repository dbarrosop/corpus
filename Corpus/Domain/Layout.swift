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
        switch self {
        case .leaf(let pane): [pane]
        case let .split(_, _, _, first, second): first.panes + second.panes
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
    var root: LayoutNode
    var focus: UUID

    init(_ content: PaneContent) {
        let pane = Pane(content)
        id = UUID()
        root = .leaf(pane)
        focus = pane.id
    }

    var current: Pane { root.panes.first { $0.id == focus } ?? root.panes[0] }

    mutating func split(_ direction: SplitDirection, adding content: PaneContent) {
        let newPane = Pane(content)
        root = root.replacing(focus) { pane in
            .split(id: UUID(), direction: direction, fraction: 0.5, first: .leaf(pane), second: .leaf(newPane))
        } ?? root
        focus = newPane.id
    }

    /// False means the caller must remove the entire tab.
    mutating func removePane(_ id: UUID) -> Bool {
        guard let remaining = root.replacing(id, with: { _ in nil }) else { return false }
        if focus == id {
            let index = root.panes.firstIndex { $0.id == id } ?? 0
            focus = remaining.panes[min(index, remaining.panes.count - 1)].id
        }
        root = remaining
        return true
    }
}

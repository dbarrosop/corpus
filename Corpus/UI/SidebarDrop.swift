import SwiftUI
import UniformTypeIdentifiers

extension LayoutItem: Transferable {
    static let contentType = UTType(exportedAs: "dev.corpus.browser.tab")

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: contentType).visibility(.ownProcess)
    }
}

// A separate type lets headers distinguish reordering from appending a
// tab or pane before SwiftUI makes the payload available on drop.
struct WorkspaceDrag: Codable, Transferable, Sendable {
    let id: UUID
    static let contentType = UTType(exportedAs: "dev.corpus.browser.workspace")

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: contentType).visibility(.ownProcess)
    }
}

enum WorkspaceDropTarget {
    case header(UUID)
    case end(UUID)

    func position(at y: CGFloat) -> (anchor: UUID, after: Bool, guide: SidebarTarget.Guide) {
        switch self {
        case .header(let id):
            // The 24pt disclosure button has 12pt of padding above it.
            return y < 24 ? (id, false, .above) : (id, true, .below)
        case .end(let id):
            return (id, true, .above)
        }
    }
}

/// Keep hit testing and the preview in sync. The centre of a tab joins a
/// split; its edges insert standalone tabs. Child rows are insertion points.
enum SidebarTarget {
    case workspace(UUID)
    case tab(workspace: UUID, id: UUID)
    case pane(tab: UUID, id: UUID)

    enum Guide { case above, inside, below }

    func guide(at y: CGFloat) -> Guide {
        switch self {
        case .workspace: return .inside
        case .tab: return y < 8 ? .above : y >= 24 ? .below : .inside
        case .pane: return y < 14 ? .above : .below
        }
    }

    func destination(at y: CGFloat) -> LayoutDestination {
        let guide = guide(at: y)
        switch self {
        case .workspace(let id):
            return .insert(workspace: id)
        case let .tab(workspace, id):
            if guide == .inside { return .join(tab: id) }
            return .insert(workspace: workspace, anchor: id, after: guide == .below)
        case let .pane(tab, id):
            return .join(tab: tab, pane: id, before: guide == .above)
        }
    }
}

/// SwiftUI can skip a destination's exit when rows move under the pointer.
/// Own one guide per sidebar, keyed by the view, not the destination: the
/// workspace header, New Tab button and empty space can all target the same ID.
@MainActor @Observable
final class SidebarDropState {
    private var active: (owner: UUID, guide: SidebarTarget.Guide)?

    func guide(for owner: UUID) -> SidebarTarget.Guide? {
        active?.owner == owner ? active?.guide : nil
    }

    func show(_ guide: SidebarTarget.Guide, for owner: UUID) {
        guard self.guide(for: owner) != guide else { return }
        active = (owner, guide)
    }

    func leave(_ owner: UUID) {
        // A delayed exit from the previous row must not erase the next guide.
        if active?.owner == owner { end() }
    }

    func end() { active = nil }
}

struct SidebarDrop: ViewModifier {
    let model: WorkspaceController
    let target: SidebarTarget
    var workspaceTarget: WorkspaceDropTarget?
    @Environment(SidebarDropState.self) private var state
    @State private var owner = UUID()

    @ViewBuilder
    private func trackingDrag(_ content: Content) -> some View {
        if #available(macOS 26, *) {
            content.onDragSessionUpdated { session in
                // The source also sees cancellation and drops outside the list.
                if case .ended = session.phase { state.end() }
            }
        } else {
            // macOS 15 has no SwiftUI drag-end callback. Only watch while
            // this row owns a guide, and stop as soon as the owner changes.
            let showing = state.guide(for: owner) != nil
            content.task(id: showing) {
                guard showing else { return }
                while NSEvent.pressedMouseButtons & 1 != 0 {
                    do { try await Task.sleep(for: .milliseconds(80)) }
                    catch { return }
                }
                if !Task.isCancelled { state.leave(owner) }
            }
        }
    }

    func body(content: Content) -> some View {
        trackingDrag(content)
            .contentShape(Rectangle())
            .overlay {
                if let guide = state.guide(for: owner) {
                    if guide == .inside {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.accentColor.opacity(0.10))
                            .strokeBorder(Color.accentColor, lineWidth: 1.5)
                            .overlay(alignment: .trailing) {
                                if case .tab = target {
                                    Text("Split Right").font(.caption.weight(.medium))
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .background(.regularMaterial, in: Capsule())
                                        .padding(.trailing, 5)
                                }
                            }
                            .allowsHitTesting(false)
                    } else {
                        Capsule().fill(Color.accentColor).frame(height: 2)
                            .frame(maxHeight: .infinity, alignment: guide == .above ? .top : .bottom)
                            .allowsHitTesting(false)
                    }
                }
            }
            .onDrop(of: workspaceTarget == nil ? [LayoutItem.contentType] : [LayoutItem.contentType, WorkspaceDrag.contentType],
                    delegate: Receiver(model: model, target: target, workspaceTarget: workspaceTarget, state: state, owner: owner))
            .onDisappear { state.leave(owner) }
    }

    private struct Receiver: DropDelegate {
        let model: WorkspaceController
        let target: SidebarTarget
        let workspaceTarget: WorkspaceDropTarget?
        let state: SidebarDropState
        let owner: UUID

        private func preview(_ info: DropInfo) {
            let y = info.location.y
            if let workspaceTarget, info.hasItemsConforming(to: [WorkspaceDrag.contentType]) {
                state.show(workspaceTarget.position(at: y).guide, for: owner)
            } else {
                state.show(target.guide(at: y), for: owner)
            }
        }

        func dropEntered(info: DropInfo) { preview(info) }
        func dropExited(info: DropInfo) { state.leave(owner) }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            preview(info)
            return DropProposal(operation: .move)
        }

        func performDrop(info: DropInfo) -> Bool {
            // Clear before validation, asynchronous transfer or tree changes,
            // including rejected or no-op moves.
            state.end()
            if let workspaceTarget, info.hasItemsConforming(to: [WorkspaceDrag.contentType]) {
                let providers = info.itemProviders(for: [WorkspaceDrag.contentType])
                guard providers.count == 1, let provider = providers.first else { return false }
                let position = workspaceTarget.position(at: info.location.y)
                _ = provider.loadTransferable(type: WorkspaceDrag.self) { [weak model] result in
                    guard case .success(let item) = result else { return }
                    Task { @MainActor in
                        model?.moveWorkspace(item.id, relativeTo: position.anchor, after: position.after)
                    }
                }
                return true
            }
            let providers = info.itemProviders(for: [LayoutItem.contentType])
            guard providers.count == 1, let provider = providers.first else { return false }
            let destination = target.destination(at: info.location.y)
            _ = provider.loadTransferable(type: LayoutItem.self) { [weak model] result in
                guard case .success(let item) = result else { return }
                Task { @MainActor in
                    guard let model else { return }
                    if !model.move(item, to: destination) {
                        // Returning a row to its own position is a cancelled drag.
                        switch destination {
                        case .insert(_, let anchor, _) where anchor == item.tabID: return
                        case .join(let tab, _, _, _) where tab == item.tabID: return
                        default: NSSound.beep()
                        }
                    }
                }
            }
            return true
        }
    }
}

import SwiftUI
import UniformTypeIdentifiers

extension LayoutItem: Transferable {
    static let contentType = UTType(exportedAs: "dev.corpus.browser.tab")

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: contentType).visibility(.ownProcess)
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

struct SidebarDrop: ViewModifier {
    let model: WorkspaceController
    let target: SidebarTarget
    @State private var guide: SidebarTarget.Guide?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .overlay {
                if let guide {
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
            .onDrop(of: [LayoutItem.contentType], delegate: Receiver(model: model, target: target, guide: $guide))
    }

    private struct Receiver: DropDelegate {
        let model: WorkspaceController
        let target: SidebarTarget
        @Binding var guide: SidebarTarget.Guide?

        func dropEntered(info: DropInfo) { guide = target.guide(at: info.location.y) }
        func dropExited(info: DropInfo) { guide = nil }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            guide = target.guide(at: info.location.y)
            return DropProposal(operation: .move)
        }

        func performDrop(info: DropInfo) -> Bool {
            guide = nil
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

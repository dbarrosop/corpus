import SwiftUI
import UniformTypeIdentifiers

private struct TabTransfer: Codable, Transferable {
    let id: UUID
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "dev.corpus.browser.tab"))
            .visibility(.ownProcess)
    }
}

private struct TabDestination: ViewModifier {
    let model: WorkspaceController
    let workspace: UUID
    var anchor: UUID?
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: TabTransfer.self) { items, point in
                guard items.count == 1, let tab = items.first else { return false }
                let moved = model.moveTab(tab.id, to: workspace, relativeTo: anchor, after: point.y >= 16)
                if !moved && tab.id != anchor { NSSound.beep() }
                return moved
            } isTargeted: { targeted = $0 }
    }
}

struct Sidebar: View {
    let model: WorkspaceController

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                createButton("New Tab", symbol: "plus", shortcut: "⌘T") { model.newBrowser() }
                createButton("Terminal", symbol: "terminal", shortcut: "⌥⌘T") { model.newTerminal() }
            }
            .padding(10)

            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(model.session.workspaces) { group in
                            groupHeader(group)
                            if group.expanded {
                                ForEach(group.tabs) { tab in
                                    TabRow(tab: tab, group: group, model: model).id(tab.id)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .onChange(of: model.session.tab?.id) { _, id in
                    if let id { reader.scrollTo(id) }
                }
            }

            Divider()
            Menu {
                ForEach(model.session.profiles) { profile in
                    Button(profile.name) { model.activateProfile(profile) }
                }
                Divider()
                Button("Private Browsing") { model.activateProfile(.ephemeral) }
                Button("New Profile…") {
                    if let name = NamePrompt.ask("New Browser Profile", value: "", accept: "Create"), !name.isEmpty {
                        model.createProfile(name)
                    }
                }
            } label: {
                Label(model.profile.name, systemImage: model.profile.isPrivate ? "eye.slash" : "person.crop.circle")
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            .menuStyle(.borderlessButton)
            .padding(.horizontal, 12).padding(.top, 12)
            .help("Switch Browser Profile")
            Button {
                if let name = NamePrompt.ask("New Workspace", value: "", accept: "Create"), !name.isEmpty {
                    model.addWorkspace(name)
                }
            } label: {
                Label("New Workspace", systemImage: "plus.rectangle.on.folder")
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(13)
        }
        .font(.system(size: 13))
    }

    private func createButton(_ label: String, symbol: String, shortcut: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .help("\(label) (\(shortcut))")
    }

    private func groupHeader(_ group: Workspace) -> some View {
        HStack(spacing: 5) {
            Button { model.toggleGroup(group.id) } label: {
                Image(systemName: group.expanded ? "chevron.down" : "chevron.right")
                    .frame(width: 14, height: 22).contentShape(Rectangle())
            }
            .accessibilityLabel((group.expanded ? "Collapse " : "Expand ") + group.name)
            Button { model.select(group.id) } label: {
                HStack {
                    Text(group.name).fontWeight(.semibold).lineLimit(1)
                    Spacer()
                    Text("\(group.tabs.count)").foregroundStyle(.tertiary).monospacedDigit()
                }
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .foregroundStyle(model.session.selectedWorkspace == group.id ? Color.primary : .secondary)
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .modifier(TabDestination(model: model, workspace: group.id))
        .contextMenu {
            Text("Profile: " + model.session.profile(for: group).name)
            Button("Rename Workspace…") {
                if let name = NamePrompt.ask("Rename Workspace", value: group.name), !name.isEmpty {
                    model.renameWorkspace(group.id, name: name)
                }
            }
            Button("New Browser Tab") { model.select(group.id); model.newBrowser() }
            Button("New Terminal") { model.select(group.id); model.newTerminal() }
        }
    }
}

private extension Tab {
    var accessibilitySummary: String {
        let type = current.content.isBrowser ? "Browser" : "Terminal"
        let count = root.panes.count
        return (isPinned ? "Pinned " : "") + type + (count > 1 ? ", \(count) panes" : "")
    }
}

private struct TabRow: View {
    let tab: Tab
    let group: Workspace
    let model: WorkspaceController
    @State private var hovering = false

    var body: some View {
        let active = model.session.selectedWorkspace == group.id && group.selection == tab.id
        HStack(spacing: 5) {
            Button { model.select(group.id, tab: tab.id) } label: {
                HStack(spacing: 8) {
                    Image(systemName: tab.current.content.isBrowser ? "globe" : "terminal")
                        .foregroundStyle(active ? Color.accentColor : .secondary).frame(width: 16)
                    Text(model.title(for: tab)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    if let exit = model.completion(in: tab) {
                        Image(systemName: exit > 0 ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(exit > 0 ? Color.orange : .green)
                            .help(exit < 0 ? "Command finished" : "Command finished with status \(exit)")
                    }
                    if model.isSleeping(tab) {
                        Image(systemName: "moon.zzz").foregroundStyle(.secondary).help("Hibernating")
                    }
                    if tab.isPinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary) }
                    if tab.root.panes.count > 1 {
                        Image(systemName: "rectangle.split.2x1").foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .accessibilityLabel(model.title(for: tab))
            .accessibilityValue(tab.accessibilitySummary + (model.isSleeping(tab) ? ", hibernating" : ""))
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityAction(named: tab.isPinned ? "Unpin Tab" : "Pin Tab") { model.togglePin(tab.id) }
            if !tab.isPinned && (hovering || active) {
                Button { model.closeTab(tab.id) } label: {
                    Image(systemName: "xmark").font(.caption).frame(width: 18, height: 22)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.secondary)
                .help("Close Tab")
                .accessibilityLabel("Close " + model.title(for: tab))
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .frame(height: 32)
        .background(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(hovering ? 0.06 : 0),
                    in: RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
        .help(model.title(for: tab))
        .draggable(TabTransfer(id: tab.id))
        .modifier(TabDestination(model: model, workspace: group.id, anchor: tab.id))
        .contextMenu {
            Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { model.togglePin(tab.id) }
            if group.id == model.session.selectedWorkspace && group.selection != tab.id && !tab.isPinned {
                Button("Join to Right of Active Pane") { model.joinTab(tab.id, direction: .right) }
                Button("Join Below Active Pane") { model.joinTab(tab.id, direction: .below) }
            }
            Menu("Move to Workspace") {
                ForEach(model.session.workspaces.filter { $0.id != group.id }) { target in
                    Button(target.name) { model.moveTab(tab.id, to: target.id) }
                        .disabled(model.session.profile(for: target).id != model.session.profile(for: group).id)
                }
            }
            Divider()
            Button("Rename Tab…") {
                if let name = NamePrompt.ask("Rename Tab", value: tab.name ?? model.title(for: tab)) {
                    model.renameTab(tab.id, name: name)
                }
            }
            Button("Split Right") { model.select(group.id, tab: tab.id); model.split(.right) }
            Button("Split Below") { model.select(group.id, tab: tab.id); model.split(.below) }
            Divider()
            Button("Close Tab") { model.closeTab(tab.id) }
        }
    }
}

@MainActor
enum NamePrompt {
    static func ask(_ title: String, value: String, accept: String = "Rename") -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = value
        alert.accessoryView = field
        alert.addButton(withTitle: accept)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

import SwiftUI

struct Sidebar: View {
    let model: WorkspaceController
    @State private var dropState = SidebarDropState()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                createButton("New Tab", symbol: "plus", shortcut: "⌘T") { model.newBrowser() }
                    .modifier(SidebarDrop(model: model, target: .workspace(model.session.selectedWorkspace)))
                createButton("Terminal", symbol: "terminal", shortcut: "⌥⌘T") { model.newTerminal() }
            }
            .padding(10)

            GeometryReader { area in
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: 0) {
                            rows
                            Color.clear.frame(minHeight: 36, maxHeight: .infinity)
                                .modifier(SidebarDrop(model: model, target: .workspace(model.session.selectedWorkspace)))
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: area.size.height, alignment: .top)
                        .padding(.horizontal, 8)
                    }
                    .onChange(of: scrollTarget) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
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
        .environment(dropState)
    }

    private var rows: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(model.session.workspaces) { group in
                groupHeader(group)
                if group.expanded {
                    ForEach(group.tabs) { tab in
                        TabRow(tab: tab, group: group, model: model).id(tab.id)
                        if tab.showsPanes {
                            let panes = tab.root.panes
                            ForEach(panes) { pane in
                                SidebarPaneRow(pane: pane, tab: tab, group: group,
                                               last: pane.id == panes.last?.id, model: model)
                                    .id(pane.id)
                            }
                        }
                    }
                }
            }
        }
    }

    private var scrollTarget: UUID? {
        guard let tab = model.session.tab else { return nil }
        return tab.showsPanes ? tab.focus : tab.id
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
        .modifier(SidebarDrop(model: model, target: .workspace(group.id)))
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

    private var title: String {
        if let name = tab.name { return name }
        guard tab.isSplit else { return model.title(for: tab) }
        return tab.root.panes.prefix(2).map(model.paneTitle).joined(separator: " + ")
    }

    var body: some View {
        let active = model.session.selectedWorkspace == group.id && group.selection == tab.id
        HStack(spacing: 5) {
            if tab.isSplit {
                Button { model.togglePanes(tab.id) } label: {
                    Image(systemName: tab.showsPanes ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 16, height: 26).contentShape(Rectangle())
                }
                .accessibilityLabel((tab.showsPanes ? "Collapse " : "Expand ") + title)
                .help(tab.showsPanes ? "Hide Panes" : "Show Panes")
            }
            Button { model.select(group.id, tab: tab.id) } label: {
                HStack(spacing: 7) {
                    Image(systemName: tab.isSplit ? "rectangle.split.2x1" : tab.current.content.isBrowser ? "globe" : "terminal")
                        .foregroundStyle(active ? Color.accentColor : .secondary).frame(width: 16)
                    Text(title).fontWeight(tab.isSplit ? .medium : .regular).lineLimit(1)
                    Spacer(minLength: 0)
                    if !tab.showsPanes, let exit = model.completion(in: tab) {
                        CompletionMark(exit: exit)
                    }
                    if model.isSleeping(tab) {
                        Image(systemName: "moon.zzz").foregroundStyle(.secondary).help("Hibernating")
                    }
                    if tab.isPinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary) }
                    if tab.isSplit {
                        Text("\(tab.root.panes.count)").font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.primary.opacity(0.06), in: Capsule())
                    }
                }
                .contentShape(Rectangle())
            }
            .accessibilityLabel(title)
            .accessibilityValue(tab.accessibilitySummary + (model.isSleeping(tab) ? ", hibernating" : ""))
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityAction(named: tab.isPinned ? "Unpin Tab" : "Pin Tab") { model.togglePin(tab.id) }
            if !tab.isPinned && (hovering || (active && !tab.showsPanes)) {
                Button { model.closeTab(tab.id) } label: {
                    Image(systemName: "xmark").font(.caption).frame(width: 18, height: 22)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.secondary)
                .help("Close Tab")
                .accessibilityLabel("Close " + title)
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .frame(height: 32)
        .background(active && !tab.showsPanes ? Color.accentColor.opacity(0.16) : Color.primary.opacity(hovering ? 0.06 : 0),
                    in: RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
        .help(title)
        .draggable(LayoutItem.tab(tab.id))
        .modifier(SidebarDrop(model: model, target: .tab(workspace: group.id, id: tab.id)))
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

private struct CompletionMark: View {
    let exit: Int16

    var body: some View {
        Image(systemName: exit > 0 ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
            .foregroundStyle(exit > 0 ? Color.orange : .green)
            .help(exit < 0 ? "Command finished" : "Command finished with status \(exit)")
    }
}

private struct SidebarPaneRow: View {
    let pane: Pane
    let tab: Tab
    let group: Workspace
    let last: Bool
    let model: WorkspaceController
    @State private var hovering = false

    var body: some View {
        let active = model.session.tab?.focus == pane.id
        let title = model.paneTitle(pane)
        let item = LayoutItem.pane(tab: tab.id, id: pane.id)
        HStack(spacing: 4) {
            Button { model.selectPane(pane.id) } label: {
                HStack(spacing: 7) {
                    Image(systemName: pane.content.isBrowser ? "globe" : "terminal")
                        .frame(width: 15).foregroundStyle(active ? Color.accentColor : .secondary)
                    Text(title).lineLimit(1)
                    Spacer(minLength: 0)
                    if let exit = model.completion(for: pane) { CompletionMark(exit: exit) }
                }
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .accessibilityLabel((pane.content.isBrowser ? "Browser pane: " : "Terminal pane: ") + title)
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityAction(named: "Move Pane to New Tab") { model.detachPane(pane.id) }
            if hovering {
                Button { model.closeChildPane(pane.id) } label: {
                    Image(systemName: "xmark").font(.caption).frame(width: 18, height: 22).contentShape(Rectangle())
                }
                .foregroundStyle(.secondary)
                .help("Close Pane")
                .accessibilityLabel("Close pane " + title)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .padding(.leading, 8).padding(.trailing, 5)
        .frame(height: 28)
        .background(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(hovering ? 0.06 : 0),
                    in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
        .help(title)
        .draggable(item)
        .modifier(SidebarDrop(model: model, target: .pane(tab: tab.id, id: pane.id)))
        .contextMenu {
            Button("Move Pane to New Tab") { model.detachPane(pane.id) }
            if group.tabs.count > 1 {
                Menu("Move Pane to Tab") {
                    ForEach(group.tabs.filter { $0.id != tab.id }) { target in
                        Button(model.title(for: target)) { model.move(item, to: .join(tab: target.id)) }
                    }
                }
            }
            Divider()
            Button("Close Pane") { model.closeChildPane(pane.id) }
        }
        .padding(.leading, 30)
        .overlay(alignment: .leading) {
            Path { path in
                path.move(to: CGPoint(x: 17, y: 0))
                path.addLine(to: CGPoint(x: 17, y: last ? 9 : 28))
                path.move(to: CGPoint(x: 17, y: 9))
                path.addQuadCurve(to: CGPoint(x: 22, y: 14), control: CGPoint(x: 17, y: 14))
                path.addLine(to: CGPoint(x: 27, y: 14))
            }
            .stroke(.secondary.opacity(0.36), lineWidth: 1)
            .allowsHitTesting(false)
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

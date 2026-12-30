import SwiftUI

struct Sidebar: View {
    let model: WorkspaceController
    @State private var dropState = SidebarDropState()
    @State private var tabSelection = SidebarTabSelection()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                createButton("New Tab", symbol: "plus", shortcut: "⌘T") { model.newBrowser() }
                    .modifier(SidebarDrop(model: model, target: .workspace(model.session.selectedWorkspace)))
                createButton("Terminal", symbol: "apple.terminal", shortcut: "⌥⌘T") { model.newTerminal() }
            }
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 8)

            GeometryReader { area in
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: 0) {
                            rows
                            Color.clear.frame(minHeight: 36, maxHeight: .infinity)
                                .modifier(SidebarDrop(model: model, target: .workspace(model.session.selectedWorkspace),
                                                      workspaceTarget: model.session.profileWorkspaces.last.map { .end($0.id) }))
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

            HStack(spacing: 4) {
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
                .menuIndicator(.hidden)
                .padding(.horizontal, 8).frame(height: 28)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .help("Switch Browser Profile")
                Button {
                    if let name = NamePrompt.ask("New Workspace", value: "", accept: "Create"), !name.isEmpty {
                        model.addWorkspace(name)
                    }
                } label: {
                    Image(systemName: "plus.rectangle.on.folder")
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(SidebarIconButtonStyle())
                .help("New Workspace")
                .accessibilityLabel("New Workspace")
            }
            .padding(.horizontal, 10).padding(.vertical, 10)
        }
        .font(.system(size: 13))
        .environment(dropState)
        .environment(tabSelection)
        .onChange(of: model.session.tab?.id) { tabSelection.clear() }
        .onChange(of: tabSelection.isEditing ? SidebarTabSelection.visibleIDs(in: model.session) : []) { _, visible in
            tabSelection.retainVisible(visible)
        }
    }

    private var rows: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(model.session.profileWorkspaces) { group in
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
        .buttonStyle(SidebarCreateButtonStyle())
        .help("\(label) (\(shortcut))")
    }

    private func groupHeader(_ group: Workspace) -> some View {
        let active = model.session.selectedWorkspace == group.id
        return HStack(spacing: 5) {
            Button { model.toggleGroup(group.id) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(group.expanded ? 90 : 0))
                    .animation(.snappy(duration: 0.18), value: group.expanded)
                    .frame(width: 14, height: 24).contentShape(Rectangle())
            }
            .accessibilityLabel((group.expanded ? "Collapse " : "Expand ") + group.name)
            Button { tabSelection.clear(); model.select(group.id) } label: {
                HStack {
                    Text(group.name).fontWeight(active ? .bold : .semibold).lineLimit(1)
                    Spacer()
                    if !group.expanded {
                        if let alert = model.alert(in: group) { AlertMark(alert: alert) }
                        let sleeping = group.tabs.count(where: { model.isSleeping($0) })
                        if sleeping > 0 {
                            Label("\(sleeping)", systemImage: "moon.zzz")
                                .font(.caption).foregroundStyle(.secondary)
                                .help("Hibernating tabs: \(sleeping)")
                                .accessibilityLabel("Hibernating tabs: \(sleeping)")
                        }
                    }
                    Text("\(group.tabs.count)").foregroundStyle(Color.secondary).monospacedDigit()
                }
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .foregroundStyle(Color.blue.mix(with: .primary, by: active ? 0.7 : 0.4))
        .padding(.horizontal, 6)
        .padding(.top, 12).padding(.bottom, 2)
        .contentShape(Rectangle())
        .draggable(WorkspaceDrag(id: group.id))
        .modifier(SidebarDrop(model: model, target: .workspace(group.id), workspaceTarget: .header(group.id)))
        .contextMenu {
            Text("Profile: " + model.session.profile(for: group).name)
            Button("Rename Workspace…") {
                if let name = NamePrompt.ask("Rename Workspace", value: group.name), !name.isEmpty {
                    model.renameWorkspace(group.id, name: name)
                }
            }
            let groups = model.session.profileWorkspaces
            if let index = groups.firstIndex(where: { $0.id == group.id }) {
                if index > 0 {
                    Button("Move Workspace Up") {
                        model.moveWorkspace(group.id, relativeTo: groups[index - 1].id, after: false)
                    }
                }
                if index + 1 < groups.count {
                    Button("Move Workspace Down") {
                        model.moveWorkspace(group.id, relativeTo: groups[index + 1].id, after: true)
                    }
                }
            }
            Button("New Browser Tab") { model.select(group.id); model.newBrowser() }
            Button("New Terminal") { model.select(group.id); model.newTerminal() }
            Divider()
            Button("Delete Workspace…", role: .destructive) { model.deleteWorkspace(group.id) }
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
    @Environment(SidebarTabSelection.self) private var selection

    private var title: String {
        if let name = tab.name { return name }
        guard tab.isSplit else { return model.title(for: tab) }
        return tab.root.panes.prefix(2).map(model.paneTitle).joined(separator: " + ")
    }

    var body: some View {
        let active = model.session.selectedWorkspace == group.id && group.selection == tab.id
        let marked = selection.ids.contains(tab.id)
        let contextIDs = selection.contextIDs(for: tab.id)
        let alert = tab.showsPanes ? nil : model.alert(in: tab)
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
            Button {
                selection.click(tab.id, in: group.id, modifiers: NSApp.currentEvent?.modifierFlags ?? [], model: model)
            } label: {
                HStack(spacing: 7) {
                    if let shortcut = model.tabShortcutSymbol(for: tab) {
                        Image(systemName: shortcut)
                            .font(.system(size: 14))
                            .foregroundStyle(active ? Color.accentColor : .primary)
                            .frame(width: 16, height: 16)
                    } else {
                        PaneIcon(content: tab.current.content, split: tab.isSplit, active: active)
                    }
                    Text(title).fontWeight(tab.isSplit ? .medium : .regular).lineLimit(1)
                    Spacer(minLength: 0)
                    if let alert { AlertMark(alert: alert) }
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
            .accessibilityValue(tab.accessibilitySummary + (model.isSleeping(tab) ? ", hibernating" : "")
                                + (alert.map { ", " + $0.label } ?? ""))
            .accessibilityAddTraits((selection.isEditing ? marked : active) ? .isSelected : [])
            .accessibilityAction(named: tab.isPinned ? "Unpin Tab" : "Pin Tab") { model.togglePin(tab.id) }
            .accessibilityAction(named: "Duplicate Tab") { duplicate([tab.id]) }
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
        .background { SidebarRowBackground(active: active && !tab.showsPanes, hovering: hovering, marked: marked) }
        .padding(.vertical, 1)
        .onHover { hovering = $0 }
        .help(title)
        .draggable(LayoutItem.tab(tab.id))
        .modifier(SidebarDrop(model: model, target: .tab(workspace: group.id, id: tab.id)))
        .contextMenu {
            if contextIDs.count > 1 {
                multiTabMenu(contextIDs)
            } else {
                Button("Duplicate Tab") { duplicate([tab.id]) }
                Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { model.togglePin(tab.id) }
                if group.id == model.session.selectedWorkspace && group.selection != tab.id && !tab.isPinned {
                    Button("Join to Right of Active Pane") { model.joinTab(tab.id, direction: .right) }
                    Button("Join Below Active Pane") { model.joinTab(tab.id, direction: .below) }
                }
                moveMenu(contextIDs)
                Divider()
                Button("Rename Tab…") {
                    if let name = NamePrompt.ask("Rename Tab", value: tab.name ?? model.title(for: tab)) {
                        model.renameTab(tab.id, name: name)
                    }
                }
                Button("Split Right") { model.select(group.id, tab: tab.id); model.split(.right) }
                Button("Split Below") { model.select(group.id, tab: tab.id); model.split(.below) }
                ExplainInChatGPTButton(pane: tab.current, model: model)
                Divider()
                Button("Close Tab") { model.closeTab(tab.id) }
            }
        }
    }

    private func duplicate(_ ids: Set<UUID>) {
        Task { await model.duplicateTabs(ids) }
    }

    @ViewBuilder
    private func multiTabMenu(_ ids: Set<UUID>) -> some View {
        let tabs = model.session.tabs(matching: ids)
        let pages = model.chatGPTPages(in: tabs).count
        Text("\(ids.count) Tabs Selected")
        Button("Duplicate \(ids.count) Tabs") { duplicate(ids) }
        if tabs.contains(where: { !$0.isPinned }) {
            Button("Pin Selected Tabs") { model.setPinned(true, for: ids); selection.clear() }
        }
        if tabs.contains(where: \.isPinned) {
            Button("Unpin Selected Tabs") { model.setPinned(false, for: ids); selection.clear() }
        }
        moveMenu(ids)
        if pages > 0 {
            Divider()
            Button(pages == 1 ? "Explain in ChatGPT (1 Page)" : "Explain in ChatGPT (\(pages) Pages)") {
                if model.explainTabsInChatGPT(ids) { selection.clear() }
            }
        }
        Divider()
        Button("Close \(ids.count) Tabs", role: .destructive) {
            // retainVisible clears removed rows once Chromium approves. A
            // cancelled unload should leave the selection intact.
            model.closeTabs(ids)
        }
    }

    private func moveMenu(_ ids: Set<UUID>) -> some View {
        let spansGroups = ids.count > 1 && !ids.isSubset(of: group.tabs.lazy.map(\.id))
        let targets = model.session.profileWorkspaces.filter { spansGroups || $0.id != group.id }
        return Menu("Move to Workspace") {
            Button("New Workspace…") {
                guard let name = NamePrompt.ask("New Workspace", value: "", accept: "Create and Move") else { return }
                if model.moveTabs(ids, to: .newWorkspace(name)) { selection.clear() }
            }
            if !targets.isEmpty {
                Divider()
                ForEach(targets) { target in
                    Button(target.name) {
                        if model.moveTabs(ids, to: .workspace(target.id)) { selection.clear() }
                    }
                }
            }
        }
    }
}

extension TerminalAlert {
    var symbol: String {
        switch self {
        case .notification: "bell.fill"
        case .command(let exit): exit > 0 ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
        }
    }

    var color: NSColor {
        switch self {
        case .notification: .systemOrange
        case .command(let exit): exit > 0 ? .systemOrange : .systemGreen
        }
    }

    var label: String {
        switch self {
        case .notification: "Terminal notification"
        case .command(let exit): exit < 0 ? "Command finished" : "Command finished with status \(exit)"
        }
    }
}

private struct AlertMark: View {
    let alert: TerminalAlert

    var body: some View {
        Image(systemName: alert.symbol)
            .foregroundStyle(Color(nsColor: alert.color))
            .accessibilityLabel(alert.label)
            .help(alert.label)
    }
}

private struct ExplainInChatGPTButton: View {
    let pane: Pane
    let model: WorkspaceController

    var body: some View {
        if model.browserAddress(for: pane)?.isWebAddress == true {
            Button("Explain in ChatGPT") { model.explainInChatGPT(pane.id) }
        }
    }
}

private struct SidebarPaneRow: View {
    let pane: Pane
    let tab: Tab
    let group: Workspace
    let last: Bool
    let model: WorkspaceController
    @Environment(SidebarTabSelection.self) private var selection
    @State private var hovering = false

    var body: some View {
        let active = model.session.tab?.focus == pane.id
        let title = model.paneTitle(pane)
        let alert = model.alert(for: pane)
        let item = LayoutItem.pane(tab: tab.id, id: pane.id)
        HStack(spacing: 4) {
            Button { selection.clear(); model.selectPane(pane.id) } label: {
                HStack(spacing: 7) {
                    PaneIcon(content: pane.content, split: false, active: active)
                    Text(title).lineLimit(1)
                    Spacer(minLength: 0)
                    if let alert { AlertMark(alert: alert) }
                }
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .accessibilityLabel((pane.content.isBrowser ? "Browser pane: " : "Terminal pane: ") + title)
            .accessibilityValue(alert?.label ?? "")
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
        .background { SidebarRowBackground(active: active, hovering: hovering) }
        .onHover { hovering = $0 }
        .help(title)
        .draggable(item)
        .modifier(SidebarDrop(model: model, target: .pane(tab: tab.id, id: pane.id)))
        .contextMenu {
            ExplainInChatGPTButton(pane: pane, model: model)
            Button("Duplicate Pane to New Tab") {
                Task { await model.duplicateTabs([tab.id], only: pane.id) }
            }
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

/// The selected row is a raised card on the sidebar material.
private struct SidebarRowBackground: View {
    let active: Bool
    let hovering: Bool
    var marked = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        if marked {
            shape.fill(Color.accentColor.opacity(hovering ? 0.30 : 0.22))
                .overlay(shape.strokeBorder(Color.accentColor.opacity(active ? 0.85 : 0.4)))
        } else if active {
            // White card in light mode; a clearly lifted tone in dark mode.
            shape.fill(scheme == .dark ? Color.white.opacity(0.14) : Color.white)
                .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.1 : 0.06)))
                .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.1), radius: 1.5, y: 1)
        } else {
            shape.fill(Color.primary.opacity(hovering ? 0.07 : 0))
        }
    }
}

private struct SidebarCreateButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary.opacity(0.85))
            .frame(height: 30)
            .background(Color.primary.opacity(configuration.isPressed ? 0.14 : hovering ? 0.1 : 0.07),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

private struct SidebarIconButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.secondary)
            .background(Color.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.06 : 0),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .onHover { hovering = $0 }
    }
}

/// The site's favicon when known, otherwise a symbol for the pane type.
private struct PaneIcon: View {
    let content: PaneContent
    let split: Bool
    let active: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if !split, let image = Favicons.shared.image(for: content.pageURL) {
                let plated = scheme == .dark && Favicons.shared.isDark(image)
                Image(nsImage: image).resizable().interpolation(.high)
                    .frame(width: plated ? 11 : 14, height: plated ? 11 : 14)
                    .frame(width: 15, height: 15)
                    .background(plated ? Color(white: 0.92) : .clear,
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                Image(systemName: split ? "rectangle.split.2x1" : content.isBrowser ? "globe" : "terminal")
                    .font(.system(size: 12))
                    .foregroundStyle(active ? Color.accentColor : .secondary)
            }
        }
        .frame(width: 16, height: 16)
    }
}

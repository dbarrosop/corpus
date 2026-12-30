import AppKit
import SwiftUI

@MainActor @Observable
final class SettingsNavigation {
    enum Page { case general, performance, profiles, permissions, extensions }
    var page: Page = .general
    var storeRequest: String?
}

struct SettingsView: View {
    let model: WorkspaceController
    @Bindable var navigation: SettingsNavigation

    var body: some View {
        @Bindable var settings = model.settings
        TabView(selection: $navigation.page) {
            SwiftUI.Tab("General", systemImage: "gearshape", value: .general) {
                Form {
                    Section("Workspace") {
                        Picker("Appearance", selection: $settings.appearance) {
                            ForEach(AppSettings.Appearance.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        Toggle("Start on a blank tab", isOn: $settings.blankOnLaunch)
                        Text("Keeps your previous tabs without loading them at startup.")
                            .font(.caption).foregroundStyle(.secondary)
                        Toggle("Notify when long terminal commands finish", isOn: $settings.notifyCompletion)
                        Toggle("Reattach to tmux sessions on restart", isOn: $settings.restoreTmux)
                        Text("Restores running sessions on the local default tmux server.")
                            .font(.caption).foregroundStyle(.secondary)
                        Picker("SSH on restart or disconnect", selection: $settings.sshRestore) {
                            Text("Off").tag(SSHRestoreMode.off)
                            Text("Ask before connecting").tag(SSHRestoreMode.ask)
                            Text("Reconnect automatically").tag(SSHRestoreMode.automatic)
                            Text("Reconnect and attach to tmux").tag(SSHRestoreMode.tmux)
                        }
                        Text(settings.sshRestore.description)
                            .font(.caption).foregroundStyle(.secondary)
                        if settings.sshRestore != .off {
                            Text("After an SSH error, retry when you return to the pane. Normal logouts and private workspaces are excluded.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Section("Browsing") {
                        DefaultBrowserSetting()
                        Picker("Search engine", selection: $settings.searchEngine) {
                            ForEach(SearchEngine.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        Toggle("Suggest open tabs, bookmarks and history", isOn: $settings.suggestHistory)
                        Toggle("Adaptive Dark Mode", isOn: $settings.adaptiveDarkMode)
                        Text("Darken light websites when CorpusLab is dark. Use the moon button or ⇧⌘L to toggle it for the current site.")
                            .font(.caption).foregroundStyle(.secondary)
                        Picker("Page zoom", selection: $settings.pageZoom) {
                            ForEach(AppSettings.zoomValues, id: \.self) { Text("\($0)%") }
                        }
                    }
                }
                .formStyle(.grouped)
            }
            SwiftUI.Tab("Performance", systemImage: "gauge.with.dots.needle.67percent", value: .performance) {
                Form {
                    Section("Inactive browser tabs") {
                        Picker("Keep live in background", selection: $settings.backgroundLimit) {
                            ForEach(AppSettings.limits, id: \.self) { limit in
                                Text(limit == 0 ? "All tabs" : "\(limit) tabs").tag(limit)
                            }
                        }
                        Text("With a limit, older eligible pages can hibernate. Under memory pressure more may sleep.")
                        Toggle("Hibernate tabs in collapsed workspaces", isOn: $settings.hibernateCollapsedWorkspaces)
                        Text("With “All tabs”, only eligible pages in collapsed workspaces sleep. The active tab, pinned tabs, splits, terminals and private tabs stay live.")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Sleeping pages reload on selection. Pin important pages to avoid losing unsaved site state.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Hibernate Eligible Tabs Now") { model.scheduleHibernation(immediately: true) }
                            .disabled(!settings.hibernationEnabled)
                    }
                    Section("Browser memory") {
                        LabeledContent("Hibernating tabs", value: "\(model.sleepingCount)")
                        if let kept = model.lastHibernationSkips {
                            LabeledContent("Panes kept live at last check", value: "\(kept.values.reduce(0, +))")
                        } else if !settings.hibernationEnabled {
                            Text("Hibernation is off. All loaded pages stay live.")
                        } else {
                            Text("Choose Hibernate Eligible Tabs Now to see why pages stay live.")
                        }
                        Text("Counts cover all non-private profiles. Hibernation releases the web view, but Chromium may keep processes around for reuse.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let kept = model.lastHibernationSkips, !kept.isEmpty {
                        Section("Why browser panes stayed live") {
                            let reasons = HibernationBlock.allCases.filter { kept[$0] != nil }
                                .sorted { kept[$0, default: 0] > kept[$1, default: 0] }
                            ForEach(reasons, id: \.self) { reason in
                                LabeledContent(reason.rawValue, value: "\(kept[reason, default: 0])")
                                    .monospacedDigit()
                            }
                            Text("One reason per pane at the last check. Choose Hibernate Eligible Tabs Now to refresh the counts.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .formStyle(.grouped)
            }
            SwiftUI.Tab("Profiles", systemImage: "person.crop.circle", value: .profiles) {
                ProfileSettings(model: model, profile: model.profile).id(model.profile.id)
            }
            SwiftUI.Tab("Permissions", systemImage: "hand.raised", value: .permissions) {
                PermissionSettings()
            }
            SwiftUI.Tab("Extensions", systemImage: "puzzlepiece.extension", value: .extensions) {
                if model.profile.isPrivate {
                    Text("Extensions are off in private browsing. Switch to a regular profile to manage them.")
                } else if let host = model.context(for: model.profile).extensions {
                    ExtensionSettings(host: host, profile: model.profile, page: model.browser?.currentURL, navigation: navigation)
                        .id(model.profile.id)
                } else {
                    Text("Extensions are unavailable in this session.")
                }
            }
        }
        .padding(12)
        // macOS moves the entire tab group into the overflow menu if it can't fit.
        .frame(minWidth: 680, minHeight: 450)
    }
}

private struct DefaultBrowserSetting: View {
    @State private var isDefault = false
    @State private var requesting = false
    @State private var error: String?

    var body: some View {
        LabeledContent("Default web browser") {
            if isDefault {
                Text("CorpusLab")
            } else {
                Button("Make Default…") {
                    Task { await requestDefault() }
                }
                .disabled(requesting)
            }
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        if let error, !isDefault {
            Text(error).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func handles(_ scheme: String) -> Bool {
        guard let url = URL(string: "\(scheme)://example.com"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return false }
        return Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    private func refresh() {
        isDefault = handles("http") && handles("https")
    }

    private func requestDefault() async {
        requesting = true
        error = nil
        defer { requesting = false; refresh() }
        do {
            // macOS normally changes both schemes with one confirmation.
            // Never prompt for the second scheme if the first was declined.
            for scheme in ["http", "https"] where !handles(scheme) {
                try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme)
                guard handles(scheme) else { return }
            }
        } catch {
            self.error = "Default browser not changed. \(error.localizedDescription)"
        }
    }
}

extension WorkspaceWindowController {
    @objc func showSettings() {
        if let settingsPanel, settingsPanel.isVisible {
            settingsPanel.makeKeyAndOrderFront(nil)
            return
        }
        let panel = makePanel(title: "Settings", size: NSSize(width: 740, height: 600))
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        let host = NSHostingView(rootView: SettingsView(model: model, navigation: settingsNavigation))
        host.sizingOptions = [.minSize]
        panel.contentView = host
        settingsPanel = panel
        panel.makeKeyAndOrderFront(nil)
    }
}

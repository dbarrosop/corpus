import AppKit
import SwiftUI

struct SettingsView: View {
    let model: WorkspaceController

    var body: some View {
        @Bindable var settings = model.settings
        TabView {
            SwiftUI.Tab("General", systemImage: "gearshape") {
                Form {
                    Section("Workspace") {
                        Picker("Appearance", selection: $settings.appearance) {
                            ForEach(AppSettings.Appearance.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        Toggle("Start on a blank tab", isOn: $settings.blankOnLaunch)
                        Text("Keeps your previous tabs without loading them at startup.")
                            .font(.caption).foregroundStyle(.secondary)
                        Toggle("Notify when long terminal commands finish", isOn: $settings.notifyCompletion)
                    }
                    Section("Browsing") {
                        Picker("Search engine", selection: $settings.searchEngine) {
                            ForEach(SearchEngine.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        Toggle("Suggest addresses from history", isOn: $settings.suggestHistory)
                        Picker("Page zoom", selection: $settings.pageZoom) {
                            ForEach(AppSettings.zoomValues, id: \.self) { Text("\($0)%") }
                        }
                    }
                }
                .formStyle(.grouped)
            }
            SwiftUI.Tab("Performance", systemImage: "gauge.with.dots.needle.67percent") {
                Form {
                    Section("Inactive browser tabs") {
                        Picker("Keep live in background", selection: $settings.backgroundLimit) {
                            ForEach(AppSettings.limits, id: \.self) { limit in
                                Text(limit == 0 ? "All tabs" : "\(limit) tabs").tag(limit)
                            }
                        }
                        Text("With a limit, older eligible pages can hibernate. Under memory pressure more may sleep. Tabs reload on selection; unsaved site state can be lost.")
                        Text("Pin important pages to keep them live. Terminals, splits, private tabs and detected edits are always excluded.")
                            .foregroundStyle(.secondary)
                        LabeledContent("Hibernating tabs", value: "\(model.sleepingCount)")
                        Button("Hibernate Eligible Tabs Now") { model.scheduleHibernation(immediately: true) }
                            .disabled(settings.backgroundLimit == 0)
                    }
                }
                .formStyle(.grouped)
            }
            SwiftUI.Tab("Profiles", systemImage: "person.crop.circle") {
                ProfileSettings(model: model, profile: model.profile).id(model.profile.id)
            }
        }
        .padding(12)
        .frame(minWidth: 520, minHeight: 450)
    }
}

extension WorkspaceWindowController {
    @objc func showSettings() {
        if let settingsPanel, settingsPanel.isVisible {
            settingsPanel.makeKeyAndOrderFront(nil)
            return
        }
        let panel = makePanel(title: "Settings", size: NSSize(width: 580, height: 535))
        let host = NSHostingView(rootView: SettingsView(model: model))
        host.sizingOptions = [.minSize]
        panel.contentView = host
        settingsPanel = panel
        panel.makeKeyAndOrderFront(nil)
    }
}

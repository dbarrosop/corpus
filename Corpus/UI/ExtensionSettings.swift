import SwiftUI
import WebKit

@available(macOS 15.4, *)
struct ExtensionSettings: View {
    let host: ExtensionHost
    let profile: BrowserProfile
    @State private var review: ExtensionPackage?
    @State private var enabling = false
    @State private var failure: String?

    var body: some View {
        Form {
            Section {
                HStack {
                    Label(profile.name, systemImage: "person.crop.circle").font(.headline)
                    Spacer()
                    if host.scanning || enabling { ProgressView().controlSize(.small) }
                    Button("Scan Again") { Task { await host.refresh() } }
                        .disabled(host.scanning || enabling)
                }
                Text("Use Safari Web Extensions installed in Applications. Corpus keeps its own settings and permissions for each profile. Private browsing stays extension-free.")
                    .foregroundStyle(.secondary)
                Text("Reload open pages after enabling or disabling. Changes already made to a page may remain until you reload it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Installed extensions") {
                if host.packages.isEmpty {
                    Text(host.scanning ? "Looking for extensions…" : "No compatible Safari Web Extensions found.")
                        .foregroundStyle(.secondary)
                }
                ForEach(host.packages) { package in row(package) }
            }
            if !host.issues.isEmpty {
                Section("Unavailable") {
                    ForEach(Set(host.issues).sorted(), id: \.self) { Text($0).textSelection(.enabled) }
                }
            }
        }
        .formStyle(.grouped)
        .task { await host.refresh() }
        .sheet(item: $review) { package in
            ExtensionReview(package: package, profile: profile, changed: host.reviewNeeded.contains(package.id)) {
                review = nil
                enabling = true
                Task {
                    defer { enabling = false }
                    do { try await host.enable(package) }
                    catch { failure = error.localizedDescription }
                }
            }
        }
        .alert("Extension unavailable", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func row(_ package: ExtensionPackage) -> some View {
        let context = host.loaded[package.id]
        return HStack {
            if let icon = package.extensionBundle.icon(for: .init(width: 32, height: 32)) {
                Image(nsImage: icon).resizable().frame(width: 32, height: 32).accessibilityHidden(true)
            } else {
                Image(systemName: "puzzlepiece.extension").frame(width: 32).accessibilityHidden(true)
            }
            VStack(alignment: .leading) {
                Text(package.name).fontWeight(.medium)
                Text("\(package.version) · \(package.id)").font(.caption).foregroundStyle(.secondary)
                if host.reviewNeeded.contains(package.id) {
                    Text("Update paused. Review the new version before enabling.").foregroundStyle(.orange)
                    Button("Forget Approval") { disable(package) }.buttonStyle(.link)
                }
                if package.installation.isProtonPass, context != nil {
                    Text("Web-only mode. Sign in through Extensions → Proton Pass, then reload the site where you want to use a passkey.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = context?.errors.first { Text(error.localizedDescription).font(.caption) }
            }
            Spacer()
            if context?.optionsPageURL != nil {
                Button("Options…") { host.showOptions(package.id) }
            }
            Toggle("Enable \(package.name)", isOn: Binding(get: { context != nil }, set: { value in
                if value { review = package } else { disable(package) }
            }))
            .labelsHidden()
            .toggleStyle(.switch)
            .disabled(enabling || host.scanning)
        }
    }

    private func disable(_ package: ExtensionPackage) {
        do { try host.disable(package.id) }
        catch { failure = error.localizedDescription }
    }
}

@available(macOS 15.4, *)
private struct ExtensionReview: View {
    let package: ExtensionPackage
    let profile: BrowserProfile
    let changed: Bool
    let approve: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Enable \(package.name) in \(profile.name)?").font(.title2.bold())
            if changed {
                Text("The signing team, build or requested access changed. Check the details before approving.")
                    .foregroundStyle(.orange)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Version \(package.version) (build \(package.installation.build))")
                    Text("Signing team: \(package.installation.team)")
                    Text(package.id)
                    Text(package.installation.url.path).font(.caption).foregroundStyle(.secondary)
                    if !package.access.features.isEmpty {
                        Text(package.access.features.sorted().joined(separator: "\n")).fontWeight(.medium)
                    }
                    if package.installation.isProtonPass {
                        Text("Web-only mode: nativeMessaging is not granted. Sign in to Proton Pass separately in this profile. Safari’s native helper and desktop unlock are unavailable.")
                            .foregroundStyle(.secondary)
                    }
                    permissions("Permissions to grant", package.access.permissions)
                    permissions("Website access", package.access.sites)
                    if !package.access.sites.isEmpty {
                        Text("The extension can read or change data on matching sites, including sensitive information.")
                    }
                    let bundle = package.extensionBundle
                    let optional = Set(bundle.optionalPermissions.map(\.rawValue))
                        .union(bundle.optionalPermissionMatchPatterns.map(\.string))
                    if !optional.isEmpty { permissions("Optional access (not granted)", optional) }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            Text("Only enable extensions you trust. Updates from this signing team with the same or less access load automatically.")
                .font(.callout)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Enable", action: approve).buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 480, height: 465)
    }

    private func permissions(_ title: String, _ values: Set<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(values.isEmpty ? "None" : values.sorted().joined(separator: "\n")).font(.body.monospaced())
        }
    }
}

extension WorkspaceWindowController: NSMenuDelegate {
    /// Resolve actions at menu-open time so that badges, the active tab and
    /// profile cannot be stale after switching workspaces.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        if #available(macOS 15.4, *), let host = model.browser?.context.extensions as? ExtensionHost,
           let tab = host.window.active {
            for package in host.packages {
                if host.reviewNeeded.contains(package.id) {
                    let review = menu.addItem(withTitle: "Review Update for \(package.name)…",
                                              action: #selector(manageExtensions), keyEquivalent: "")
                    review.target = self
                    continue
                }
                guard let action = host.loaded[package.id]?.action(for: tab) else { continue }
                let badge = action.badgeText.isEmpty ? "" : " (\(action.badgeText))"
                let item = menu.addItem(withTitle: package.name + badge, action: #selector(invokeExtension(_:)), keyEquivalent: "")
                item.target = self
                item.toolTip = action.label
                item.image = action.icon(for: .init(width: 16, height: 16))
                item.isEnabled = action.isEnabled
                item.representedObject = package.id
            }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let manage = menu.addItem(withTitle: "Manage Extensions…", action: #selector(manageExtensions), keyEquivalent: "")
        manage.target = self
    }

    @objc private func invokeExtension(_ item: NSMenuItem) {
        guard #available(macOS 15.4, *), let id = item.representedObject as? String,
              let host = model.browser?.context.extensions as? ExtensionHost else { return }
        Task {
            do { try await host.performAction(id) }
            catch { NSApp.presentError(error) }
        }
    }

    @objc private func manageExtensions() {
        settingsNavigation.page = .extensions
        showSettings()
    }
}

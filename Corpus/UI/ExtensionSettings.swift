import SwiftUI

struct ExtensionSettings: View {
    let host: ExtensionHost
    let profile: BrowserProfile
    @State private var review: ExtensionPackage?
    @State private var reading = false
    @State private var failure: String?

    var body: some View {
        Form {
            Section {
                Label(profile.name, systemImage: "person.crop.circle").font(.headline)
                Text("Extensions run in all regular profiles, each with separate data. Private browsing is excluded. Quit and reopen the app to apply changes, including disabling an extension.")
                if host.needsRestart {
                    Label("Restart required", systemImage: "arrow.clockwise").foregroundStyle(.orange)
                }
                Text("Only extensions with a static popup page get a toolbar button. The popup may not see the selected tab. Chromium may reject incompatible extensions.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Bundled extension") {
                if let record = host.approvals.first(where: { $0.source == .protonPass }) {
                    row(record)
                } else if let url = ExtensionSource.protonPass.url, FileManager.default.fileExists(atPath: url.path) {
                    HStack {
                        Label("Proton Pass", systemImage: "key")
                        Spacer()
                        Button("Review and Enable…") { inspect(.protonPass) }
                    }
                } else {
                    Text("Proton Pass is not bundled with this build.").foregroundStyle(.secondary)
                }
            }
            Section("Trusted folders") {
                ForEach(host.approvals.filter { $0.source != .protonPass }) { row($0) }
                HStack {
                    Button("Add Unpacked Extension…", action: chooseFolder)
                    if reading { ProgressView().controlSize(.small) }
                }
                Text("Choose a Manifest V3 folder without a manifest key. Keep it in place. Changed files require a new review and get a new extension ID and storage. Disabling does not erase stored data.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(reading)
        .formStyle(.grouped)
        .sheet(item: $review) { package in
            ExtensionReview(package: package) {
                review = nil
                do { try host.approve(package) }
                catch { failure = error.localizedDescription }
            }
        }
        .alert("Extension unavailable", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func row(_ record: ExtensionApproval) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(record.name).fontWeight(.medium)
                if case .folder(let url) = record.source {
                    Text(url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let issue = host.issue(for: record) {
                    Text("Skipped at startup: \(issue)").foregroundStyle(.orange)
                } else {
                    Text("Approved for startup").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Review…") { inspect(record.source) }
            Button("Disable") {
                do { try host.disable(record.source) }
                catch { failure = error.localizedDescription }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Review"
        if panel.runModal() == .OK, let url = panel.url { inspect(.folder(url)) }
    }

    private func inspect(_ source: ExtensionSource) {
        reading = true
        Task {
            defer { reading = false }
            do { review = try await Task.detached(priority: .userInitiated) { try ExtensionDiscovery.read(source) }.value }
            catch { failure = error.localizedDescription }
        }
    }
}

private struct ExtensionReview: View {
    let package: ExtensionPackage
    let approve: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let manifest = package.manifest
        VStack(alignment: .leading, spacing: 12) {
            Text("Enable \(package.approval.name) on restart?").font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Version \(manifest.version) · \(package.id == .protonPass ? "Pinned bundle" : "Unverified local files")")
                    Text(package.id.url?.path ?? "").font(.caption).foregroundStyle(.secondary)
                    Text("SHA-256: \(package.approval.digest)").font(.caption.monospaced())
                    if manifest.background?.serviceWorker != nil { Text("Runs in the background") }
                    permissions("Required permissions", manifest.permissions)
                    permissions("Website access", manifest.hostPermissions)
                    permissions("Runs scripts or styles on", manifest.contentScripts?.flatMap(\.matches))
                    permissions("Website messaging", manifest.externallyConnectable?.matches)
                    permissions("Optional requests", (manifest.optionalPermissions ?? []) + (manifest.optionalHostPermissions ?? []))
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            Text("This approval applies to all current and future regular profiles. Extensions can read or change data on matching sites, including sign-in forms. Only enable files you trust.")
                .font(.callout)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Enable on Restart", action: approve).buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 500, height: 500)
    }

    private func permissions(_ title: String, _ values: [String]?) -> some View {
        let unique = Set(values ?? [])
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(unique.isEmpty ? "None" : unique.sorted().joined(separator: "\n")).font(.body.monospaced())
        }
    }
}

extension WorkspaceWindowController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        for action in model.browser?.context.extensions?.actions ?? [] {
            let item = menu.addItem(withTitle: action.name, action: #selector(invokeExtension(_:)),
                                    keyEquivalent: action.isProtonPass ? "x" : "")
            if action.isProtonPass { item.keyEquivalentModifierMask = [.command, .shift] }
            item.target = self
            item.image = action.image(size: 16)
            item.representedObject = action.id
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let manage = menu.addItem(withTitle: "Manage Extensions…", action: #selector(manageExtensions), keyEquivalent: "")
        manage.target = self
    }

    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool {
        guard event.modifierFlags.intersection([.command, .shift, .control, .option]) == [.command, .shift],
              event.charactersIgnoringModifiers?.lowercased() == "x",
              model.browser?.context.extensions?.actions.contains(where: \.isProtonPass) == true else { return false }
        target.pointee = self
        action.pointee = #selector(openProtonPass)
        return true
    }

    @objc private func openProtonPass() {
        model.browser?.context.extensions?.performAction(ExtensionDiscovery.protonID)
    }

    @objc private func invokeExtension(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        model.browser?.context.extensions?.performAction(id)
    }

    @objc private func manageExtensions() {
        settingsNavigation.page = .extensions
        showSettings()
    }
}

import SwiftUI

struct ExtensionSettings: View {
    let host: ExtensionHost
    let profile: BrowserProfile
    let page: URL?
    let navigation: SettingsNavigation
    @State private var input = ""
    @State private var review: Review?
    @State private var pending: Task<Void, Never>?
    @State private var message: String?
    @State private var failure: String?
    @State private var removing: ExtensionApproval?
    @State private var confirmingDeveloperMode = false

    var body: some View {
        Form {
            Section {
                Label("All regular profiles", systemImage: "person.2").font(.headline)
                Text("Installations apply to all current and future regular profiles. Each has separate data. Private browsing is excluded.")
                Text("Options open in a Chromium window for \(profile.name).")
                    .font(.caption).foregroundStyle(.secondary)
                if host.needsRestart {
                    Label("Quit and reopen CorpusLab to apply changes. Disabled or removed extensions may still be running.",
                          systemImage: "arrow.clockwise").foregroundStyle(.orange)
                }
            }
            if host.developerMode || !host.blockedByDeveloperMode.isEmpty {
                Section("Chromium · \(profile.name)") {
                    Toggle("Extension Developer mode", isOn: Binding(get: { host.developerMode }, set: { enabled in
                        if enabled { confirmingDeveloperMode = true }
                        else { changeDeveloperMode(false) }
                    }))
                    if !host.blockedByDeveloperMode.isEmpty {
                        let names = host.blockedByDeveloperMode.map(\.name).formatted()
                        Text("Chromium requires Developer mode for these unpacked extensions: \(names). This can happen when an extension reloads itself.")
                            .foregroundStyle(.orange)
                    }
                    Text("Applies to all unpacked extensions in this profile. If you turn it off, Chromium may block them the next time they reload.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Add an extension") {
                HStack {
                    TextField("Chrome Web Store link or ID", text: $input)
                        .textFieldStyle(.roundedBorder).onSubmit(installFromStore)
                    Button("Review…", action: installFromStore).disabled(input.isEmpty)
                    Button("Add Folder…", action: chooseFolder)
                }.disabled(pending != nil)
                Text("Use a public store listing or a trusted Manifest V3 folder without a manifest key. Updates are checked only on request.")
                    .font(.caption).foregroundStyle(.secondary)
                if pending != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Checking package…")
                        Spacer()
                        Button("Cancel") { pending?.cancel() }
                    }
                } else if let message {
                    Label(message, systemImage: "checkmark.circle").foregroundStyle(.secondary)
                }
            }
            Section("Installed") {
                if host.approvals.isEmpty {
                    Text("No extensions installed.").foregroundStyle(.secondary)
                }
                ForEach(host.approvals) { row($0) }
                Text("Changes take effect on restart. Only static popups get toolbar buttons. Chromium may reject incompatible extensions.")
                    .font(.caption).foregroundStyle(.secondary)
            }.disabled(pending != nil)
        }
        .formStyle(.grouped)
        .onAppear {
            host.refreshIfEnabled()
            host.refreshDeveloperMode()
            if input.isEmpty, let page, let id = try? ChromeWebStore.identifier(page.absoluteString) { input = id }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            // An extension can reload while its separate Options window is open.
            if navigation.page == .extensions { host.refreshDeveloperMode() }
        }
        .onChange(of: navigation.storeRequest, initial: true) { _, request in
            guard let request else { return }
            navigation.storeRequest = nil
            guard review == nil, pending == nil else { return }
            input = request
            inspect(.webStore(request))
        }
        .onDisappear { pending?.cancel() }
        .sheet(item: $review) { item in
            ExtensionReview(candidate: item.candidate, previous: item.previous) {
                review = nil
                do {
                    try host.approve(item.candidate, replacing: item.previous)
                    input = ""
                } catch { failure = error.localizedDescription }
            }
        }
        .alert("Remove \(removing?.name ?? "extension")?", isPresented: presented($removing), presenting: removing) { record in
            Button("Remove", role: .destructive) {
                do { try host.remove(record); message = nil }
                catch { failure = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Remove the installation from all regular profiles. This keeps Chromium’s extension data and your original files. Quit and reopen CorpusLab to stop the extension.")
        }
        .alert("Turn on extension Developer mode for \(profile.name)?", isPresented: $confirmingDeveloperMode) {
            Button("Turn On") { changeDeveloperMode(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Chromium will allow unpacked extensions in this profile, not just the blocked extension. Other unpacked extensions may start running too. Only turn this on if you trust them.")
        }
        .alert("Extension unavailable", isPresented: presented($failure)) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
    }

    private func changeDeveloperMode(_ enabled: Bool) {
        do { try host.changeDeveloperMode(enabled) }
        catch { failure = error.localizedDescription }
    }

    private func presented<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func row(_ record: ExtensionApproval) -> some View {
        let blocked = host.blockedByDeveloperMode.contains(record)
        let status = host.pendingChange(for: record) ?? (blocked ? "Blocked in \(profile.name)" : record.enabled ? "Enabled" : "Disabled")
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading) {
                    Text(record.name).fontWeight(.medium).lineLimit(2)
                    Text("\(record.source.label) · \(record.version ?? "Unknown version") · \(status)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if host.optionsURL(for: record) != nil {
                    Button("Options…") {
                        do { try host.showOptions(for: record) }
                        catch { failure = error.localizedDescription }
                    }.disabled(blocked)
                }
                Button("Check for Update…") { inspect(record.source) }
                    .help(record.source.storeID == nil ? "Review the original folder again" : "Check the Chrome Web Store")
                Toggle("Enabled", isOn: Binding(get: { record.enabled }, set: { enabled in
                    do { try host.setEnabled(enabled, for: record) }
                    catch { failure = error.localizedDescription }
                })).toggleStyle(.switch).labelsHidden().accessibilityLabel("Enable \(record.name)")
                Button(role: .destructive) { removing = record } label: {
                    Label("Remove \(record.name)", systemImage: "trash").labelStyle(.iconOnly)
                }.help("Remove extension")
            }
            if let issue = host.issue(for: record) {
                Text("Skipped at startup: \(issue)").foregroundStyle(.orange)
            }
            DisclosureGroup("Details and permissions") {
                ExtensionDetails(record: record)
            }
        }
    }

    private func installFromStore() {
        do { inspect(.webStore(try ChromeWebStore.identifier(input))) }
        catch { failure = error.localizedDescription }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Review"
        if panel.runModal() == .OK, let url = panel.url { inspect(.folder(url)) }
    }

    private struct Review: Identifiable {
        let candidate: ExtensionCandidate
        let previous: ExtensionApproval?
        var id: ExtensionSource { candidate.id }
    }

    private func inspect(_ source: ExtensionSource) {
        guard pending == nil else { return }
        let previous = host.approvals.first { $0.id == source }
        message = nil
        pending = Task {
            defer { pending = nil }
            do {
                let candidate = try await host.library.review(source)
                try Task.checkCancellation()
                if let previous, try !host.shouldReview(candidate, replacing: previous) {
                    message = "\(previous.name) is up to date."
                } else {
                    review = Review(candidate: candidate, previous: previous)
                }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

private extension ExtensionSource {
    var label: String {
        switch self {
        case .webStore: "Chrome Web Store"
        case .folder: "Unverified local folder"
        }
    }
}

private struct ExtensionDetails: View {
    let record: ExtensionApproval

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let id = record.source.storeID { Text("Extension ID: \(id)") }
            if case .folder(let url) = record.source { Text("Update folder: \(url.path)") }
            Text("SHA-256: \(record.digest)").foregroundStyle(.secondary)
            Text("Requested access").font(.headline)
            if let access = record.access {
                Text(access.isEmpty ? "None" : access.joined(separator: "\n"))
            } else {
                Text("Unavailable until the package can be verified.")
            }
        }
        .font(.callout.monospaced())
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ExtensionReview: View {
    let candidate: ExtensionCandidate
    let previous: ExtensionApproval?
    let approve: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let record = candidate.package.approval
        let version = candidate.package.manifest.version
        VStack(alignment: .leading, spacing: 12) {
            Text(previous == nil ? "Install \(record.name)?" : "Update \(previous?.name ?? record.name)?")
                .font(.title2.bold()).lineLimit(2)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let previous {
                        Text("\(record.name) · \(previous.version ?? "Unknown") → \(version) · \(record.source.label)")
                        if let old = previous.access {
                            let added = Set(record.access ?? []).subtracting(old)
                            let removed = Set(old).subtracting(record.access ?? [])
                            if added.isEmpty && removed.isEmpty { Text("No changes to listed permissions.") }
                            if !added.isEmpty {
                                Text("New access\n" + added.sorted().joined(separator: "\n")).foregroundStyle(.orange)
                            }
                            if !removed.isEmpty { Text("Removed access\n" + removed.sorted().joined(separator: "\n")) }
                        } else { Text("Previous permissions unavailable. Review all requested access.").foregroundStyle(.orange) }
                        if !previous.enabled { Text("This extension will remain disabled.") }
                    } else { Text("Version \(version) · \(record.source.label)") }
                    ExtensionDetails(record: record)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            Text("Applies to all current and future regular profiles. Extensions can read or change data on matching sites, including sign-in forms. Only install extensions you trust.")
                .font(.callout)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(previous == nil ? "Install on Restart" : "Approve Update", action: approve)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 520, height: 500)
    }
}

extension WorkspaceWindowController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        for action in model.browser?.context.extensions?.actions ?? [] {
            let item = menu.addItem(withTitle: action.name, action: #selector(invokeExtension(_:)), keyEquivalent: "")
            item.target = self
            item.image = action.image(size: 16)
            item.representedObject = action.id
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        if !model.profile.isPrivate {
            let browse = menu.addItem(withTitle: "Browse Chrome Web Store", action: #selector(browseExtensions), keyEquivalent: "")
            browse.target = self
        }
        let manage = menu.addItem(withTitle: "Manage Extensions…", action: #selector(manageExtensions), keyEquivalent: "")
        manage.target = self
    }

    @objc private func invokeExtension(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        openExtension(id)
    }

    func openExtension(_ id: String) {
        model.browser?.context.extensions?.performAction(id, onBlocked: manageExtensions)
    }

    @objc private func browseExtensions() {
        guard !model.profile.isPrivate, let url = URL(string: "https://chromewebstore.google.com/") else { return }
        model.newBrowser(url)
    }

    @objc private func manageExtensions() {
        settingsNavigation.page = .extensions
        showSettings()
    }
}

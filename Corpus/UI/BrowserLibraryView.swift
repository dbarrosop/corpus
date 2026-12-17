import SwiftUI
import WebKit

enum LibrarySection: String, CaseIterable {
    case bookmarks = "Bookmarks", history = "History", downloads = "Downloads", profiles = "Profiles"
}

struct BrowserLibraryView: View {
    let model: WorkspaceController
    let close: () -> Void
    @State var section: LibrarySection
    @State private var search = ""
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("Library", selection: $section) {
                ForEach(LibrarySection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(12)
            Divider()
            HStack {
                Label(model.profile.name, systemImage: model.profile.isPrivate ? "eye.slash" : "person.crop.circle")
                    .fontWeight(.medium)
                Spacer()
                if section == .history && !model.profile.isPrivate {
                    Button("Clear History…") { confirmClear = true }
                        .confirmationDialog("Clear this profile’s history?", isPresented: $confirmClear) {
                            Button("Clear History", role: .destructive) { model.library.clearHistory(in: model.profile) }
                        }
                }
                if section == .downloads {
                    Button("Clear Finished") { model.context(for: model.profile).downloads.clearFinished() }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            switch section {
            case .bookmarks, .history:
                if model.profile.isPrivate {
                    ContentUnavailableView("Private Browsing", systemImage: "eye.slash",
                                           description: Text("History and bookmarks are disabled for this workspace."))
                } else {
                    links(section == .history ? .history : .bookmark)
                }
            case .downloads:
                downloadList(model.context(for: model.profile).downloads)
            case .profiles:
                ProfileSettings(model: model, profile: model.profile).id(model.profile.id)
            }
        }
        .onChange(of: section) { search = "" }
        .onChange(of: model.profile.id) { search = "" }
        .frame(minWidth: 450, minHeight: 360)
    }

    private func links(_ kind: BrowserLink.Kind) -> some View {
        let entries = model.library.entries(kind, in: model.profile).filter {
            search.isEmpty || $0.url.absoluteString.localizedCaseInsensitiveContains(search)
                || ($0.label ?? "").localizedCaseInsensitiveContains(search)
        }
        return VStack(spacing: 8) {
            TextField("Filter \(section.rawValue.lowercased())", text: $search)
                .textFieldStyle(.roundedBorder).padding(.horizontal, 12)
            List(entries) { entry in
                HStack {
                    Button {
                        guard entry.profile == model.profile.id else { return }
                        close()
                        model.newBrowser(entry.url)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.label ?? entry.url.host ?? "Website").lineLimit(1)
                            Text(entry.url.absoluteString).foregroundStyle(.secondary).font(.caption).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if kind == .history {
                        Text(entry.date, style: .relative).font(.caption).foregroundStyle(.secondary)
                    }
                    Button { model.library.remove(entry) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help("Remove")
                        .accessibilityLabel("Remove " + (entry.label ?? entry.url.absoluteString))
                }
                .padding(.vertical, 4)
            }
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView("No \(section.rawValue)", systemImage: kind == .history ? "clock" : "bookmark")
                }
            }
        }
    }

    private func downloadList(_ downloads: Downloads) -> some View {
        List(downloads.items) { item in
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).lineLimit(1)
                    switch item.status {
                    case .choosing: Text("Choosing destination…").foregroundStyle(.secondary)
                    case .running:
                        if let transfer = item.transfer { ProgressView(transfer.progress) }
                    case .complete: Text("Downloaded").foregroundStyle(.secondary)
                    case .failed(let reason): Text(reason).foregroundStyle(.red)
                    case .cancelled: Text("Cancelled").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if item.status == .running { Button("Cancel") { item.cancel() } }
                if let file = item.file, item.status == .complete {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
            }
            .padding(.vertical, 5)
        }
        .overlay {
            if downloads.items.isEmpty { ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle") }
        }
    }
}

struct ProfileSettings: View {
    let model: WorkspaceController
    @State private var draft: BrowserProfile
    @State private var domains: String
    @State private var saving = false
    @State private var status = ""
    @State private var clearData = false

    init(model: WorkspaceController, profile: BrowserProfile) {
        self.model = model
        _draft = State(initialValue: profile)
        _domains = State(initialValue: profile.blockedDomains.joined(separator: "\n"))
    }

    var body: some View {
        Form {
            Section("Workspaces and profiles · " + model.profile.name) {
                HStack {
                    Menu("Switch Profile") {
                        ForEach(model.session.profiles) { profile in
                            Button(profile.name) { model.activateProfile(profile) }
                        }
                        Divider()
                        Button("Private") { model.activateProfile(.ephemeral) }
                    }
                    Button("New Profile…") {
                        if let name = NamePrompt.ask("New Browser Profile", value: "", accept: "Create"), !name.isEmpty {
                            model.createProfile(name)
                        }
                    }
                }
                Text("Each profile has separate site data. New workspaces share the current profile unless you choose another.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if draft.isPrivate {
                Text("Close every tab in Private to discard this temporary WebKit store. Downloads saved to disk remain.")
            } else {
                Section("Website permissions") {
                    Toggle("Ask for camera access", isOn: $draft.askCamera)
                    Toggle("Ask for microphone access", isOn: $draft.askMicrophone)
                    #if compiler(>=6.4)
                    if #available(macOS 27, *) {
                        Toggle("Ask for location access", isOn: $draft.askLocation)
                    }
                    #endif
                    Text("Off blocks requests. When enabled, WebKit and macOS handle consent.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Clear Website Data…") { clearData = true }
                        .confirmationDialog("Remove this profile’s cookies and website data? You may be signed out.",
                                            isPresented: $clearData) {
                            Button("Clear Website Data", role: .destructive) {
                                let data = model.context(for: model.profile).store
                                Task {
                                    await data.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
                                    status = "Website data removed."
                                }
                            }
                        }
                }
                Section("Content blocking") {
                    Toggle("Block listed domains and their subdomains", isOn: $draft.blocking)
                    TextEditor(text: $domains)
                        .accessibilityLabel("Blocked domains, one per line")
                        .font(.system(.body, design: .monospaced)).frame(height: 84)
                    Text("One domain per line. Changes affect future loads in this profile.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text(status).font(.caption)
                    Spacer()
                    Button("Apply") {
                        saving = true
                        Task {
                            defer { saving = false }
                            do {
                                draft.blockedDomains = try ContentBlocking.domains(domains)
                                try await model.updateProfile(draft)
                                status = "Saved. Reload open pages to apply filters."
                            } catch { status = error.localizedDescription }
                        }
                    }
                    .disabled(saving)
                }
            }
        }
        .formStyle(.grouped)
    }
}

import AppKit

extension WorkspaceWindowController {
    @objc func openProjectFolder() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.prompt = "Open Project"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do { try openProject(url) }
        catch is CancellationError { return }
        catch { NSAlert(error: error).runModal() }
    }

    @objc func revealWorkspace() {
        if let directory = model.session.workspace.directory {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory)
        }
    }

    func openProject(_ url: URL) throws {
        let folder = try Project.folder(url)
        let profile = model.profile
        if let existing = model.session.workspaces.first(where: {
            $0.directory == folder.path && model.session.profile(for: $0).id == profile.id
        }) {
            model.select(existing.id)
            return
        }
        let project = try Project(folder: folder, profile: profile)
        if project.hasConfiguration {
            let alert = NSAlert()
            alert.messageText = "Open this project in \(profile.name)?"
            alert.informativeText = """
            \(folder.path)/.corpus.json defines \(project.workspace.tabs.count) tabs. Only open projects you trust. Sites use this profile's cookies and terminals run your normal shell startup files.
            """
            let contents = project.workspace.tabs.flatMap { $0.root.panes }.map { pane in
                switch pane.content {
                case .browser(let url): return "Website: \(url?.absoluteString ?? "")"
                case .terminal(let path): return "Terminal: \(path)"
                }
            }
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(x: 0, y: 0, width: 440, height: 150)
            if let text = scroll.documentView as? NSTextView {
                text.isEditable = false
                text.isRichText = false
                text.string = contents.joined(separator: "\n")
            }
            alert.accessoryView = scroll
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Open Project")
            guard alert.runModal() == .alertSecondButtonReturn else { throw CancellationError() }
        }
        model.addProject(project)
    }

    func handle(_ request: CLIRequest) throws -> String {
        var args = request.arguments
        let usage = WorkspaceError("Invalid arguments. See corpus --help.")
        guard !args.isEmpty, request.directory.hasPrefix("/"), !request.directory.utf8.contains(0) else { throw usage }
        let verb = args.removeFirst()
        if verb == "list", args.isEmpty {
            return model.session.workspaces.filter { !model.session.profile(for: $0).isPrivate }.map {
                let name = $0.name.components(separatedBy: .controlCharacters).joined(separator: " ")
                return ($0.id == model.session.selectedWorkspace ? "* " : "  ") + name
            }.joined(separator: "\n")
        }
        guard NSApp.modalWindow == nil, window?.attachedSheet == nil else {
            throw WorkspaceError("Dismiss the active dialog in Corpus first.")
        }
        var split: SplitDirection?
        if verb == "open" || verb == "terminal" {
            if args.last == "--right" { split = .right; args.removeLast() }
            else if args.last == "--below" { split = .below; args.removeLast() }
        }
        switch verb {
        case "workspace" where args.count == 1:
            let name = args[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 100, name.rangeOfCharacter(from: .controlCharacters) == nil else { throw usage }
            let matches = model.session.workspaces.filter { $0.name == name && !model.session.profile(for: $0).isPrivate }
            guard matches.count <= 1 else { throw WorkspaceError("Multiple workspaces have this name. Rename one first.") }
            if let group = matches.first { model.select(group.id) }
            else { model.addWorkspace(name) }
        case "open" where args.count == 1:
            guard let url = Address.webURL(args[0]) else { throw WorkspaceError("Expected an HTTP(S) address.") }
            model.openPane(.browser(url), beside: split)
        case "project", "terminal":
            let path = args.first ?? "."
            guard args.count <= 1, !path.isEmpty, !path.hasPrefix("--"), !path.utf8.contains(0) else { throw usage }
            let base = URL(fileURLWithPath: request.directory, isDirectory: true)
            let folder = try Project.folder(URL(fileURLWithPath: path, isDirectory: true, relativeTo: base).absoluteURL)
            if verb == "project" { try openProject(folder) }
            else { model.openPane(.terminal(directory: folder.path), beside: split) }
        default: throw usage
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return ""
    }
}

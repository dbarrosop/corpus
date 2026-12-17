import Foundation

struct WorkspaceError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Only a declarative tree, never a command, shell environment or script.
struct Project {
    let workspace: Workspace
    let hasConfiguration: Bool

    private struct Configuration: Decodable {
        let name: String?
        let tabs: [Entry]
        struct Entry: Decodable {
            let name: String?
            let pinned: Bool?
            let layout: Node
        }
        struct Node: Decodable {
            let url: URL?
            let terminal: String?
            let split: SplitDirection?
            let fraction: Double?
            let children: [Node]?
        }
    }

    static func folder(_ url: URL) throws -> URL {
        let path = url.standardizedFileURL.resolvingSymlinksInPath()
        guard path.isFileURL, try path.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        else { throw WorkspaceError("Choose an existing project folder.") }
        return path
    }

    init(folder: URL, profile: BrowserProfile) throws {
        guard !profile.isPrivate else { throw WorkspaceError("Switch to a persistent profile before opening a project.") }
        let root = try Self.folder(folder)
        var group = Workspace(name: root.lastPathComponent, directory: root.path, profileID: profile.id)
        let file = root.appendingPathComponent(".corpus.json")
        hasConfiguration = FileManager.default.fileExists(atPath: file.path)
        if hasConfiguration {
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 65_536
            else { throw WorkspaceError(".corpus.json must be a regular file of at most 64 KiB.") }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 65_537) ?? Data()
            guard data.count <= 65_536 else { throw WorkspaceError("Project configuration is too large.") }
            let config = try JSONDecoder().decode(Configuration.self, from: data)
            guard (1...32).contains(config.tabs.count) else { throw WorkspaceError("Expected 1–32 project tabs.") }
            if let name = config.name { group.name = try Self.label(name) }
            for entry in config.tabs {
                let tree = try Self.layout(entry.layout, root: root, depth: 0)
                guard tree.panes.count <= 16 else { throw WorkspaceError("At most 16 panes per project tab.") }
                var tab = Tab(root: tree, focus: tree.panes[0].id)
                tab.name = try entry.name.map(Self.label)
                tab.pinned = entry.pinned
                group.insert(tab)
            }
        } else {
            group.insert(Tab(.terminal(directory: root.path)))
        }
        group.selection = group.tabs.first?.id
        workspace = group
    }

    private static func label(_ name: String) throws -> String {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(text.count), !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw WorkspaceError("Use a single-line project or tab name of 1–100 characters.") }
        return text
    }

    private static func layout(_ node: Configuration.Node, root: URL, depth: Int) throws -> LayoutNode {
        guard depth <= 8 else { throw WorkspaceError("Project splits are too deeply nested.") }
        switch (node.url, node.terminal, node.split, node.children, node.fraction) {
        case (let url?, nil, nil, nil, nil) where url.isWebAddress:
            return .leaf(Pane(.browser(url)))
        case (nil, let path?, nil, nil, nil):
            guard !path.hasPrefix("/"), !path.utf8.contains(0) else { throw WorkspaceError("Use relative terminal folders.") }
            let folder = try Self.folder(root.appendingPathComponent(path, isDirectory: true))
            guard folder.pathComponents.starts(with: root.pathComponents) else {
                throw WorkspaceError("Terminal folders must stay inside the project.")
            }
            return .leaf(Pane(.terminal(directory: folder.path)))
        case (nil, nil, let axis?, let children?, let fraction) where children.count == 2:
            let ratio = fraction ?? 0.5
            guard (0.05...0.95).contains(ratio) else { throw WorkspaceError("Split fractions must be 0.05–0.95.") }
            return try .split(id: UUID(), direction: axis, fraction: ratio,
                              first: layout(children[0], root: root, depth: depth + 1),
                              second: layout(children[1], root: root, depth: depth + 1))
        default:
            throw WorkspaceError("Each layout must specify one HTTP(S) URL, terminal folder, or split with two children.")
        }
    }
}

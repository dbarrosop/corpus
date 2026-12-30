import CryptoKit
import Foundation

struct ExtensionManifest: Decodable, Sendable {
    struct ContentScript: Decodable { let matches: [String] }
    struct Connections: Decodable { let matches: [String]? }
    struct OptionsUI: Decodable { let page: String? }
    struct Action: Decodable {
        let defaultPopup: String?
        let defaultIcon: Icons?
        enum CodingKeys: String, CodingKey {
            case defaultPopup = "default_popup"
            case defaultIcon = "default_icon"
        }
    }

    struct Icons: Decodable {
        let paths: [String]

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            // action.default_icon can be one path or a map of pixel sizes.
            if let path = try? value.decode(String.self) {
                paths = [path]
                return
            }
            let icons = (try? value.decode([String: String].self)) ?? [:]
            // Prefer a Retina menu icon or the next larger asset, then smaller ones.
            let sizes = icons.keys.compactMap(Int.init).filter { $0 > 0 }.sorted()
            let order = sizes.filter { $0 >= 32 } + sizes.reversed().filter { $0 < 32 }
            paths = order.compactMap { icons[String($0)] }
        }
    }
    struct Background: Decodable {
        let serviceWorker: String?
        enum CodingKeys: String, CodingKey { case serviceWorker = "service_worker" }
    }

    enum CodingKeys: String, CodingKey {
        case name, version, key, permissions, background, action, icons
        case defaultLocale = "default_locale"
        case manifestVersion = "manifest_version"
        case optionsUI = "options_ui"
        case optionsPage = "options_page"
        case hostPermissions = "host_permissions"
        case optionalPermissions = "optional_permissions"
        case optionalHostPermissions = "optional_host_permissions"
        case contentScripts = "content_scripts"
        case externallyConnectable = "externally_connectable"
    }

    let manifestVersion: Int
    let name: String
    let version: String
    let key: String?
    let permissions: [String]?
    let hostPermissions: [String]?
    let optionalPermissions: [String]?
    let optionalHostPermissions: [String]?
    let contentScripts: [ContentScript]?
    let externallyConnectable: Connections?
    let background: Background?
    let action: Action?
    let optionsUI: OptionsUI?
    let optionsPage: String?
    let icons: Icons?
    let defaultLocale: String?

    var access: [String] {
        var items = (permissions ?? []).map { "Permission: \($0)" }
        items += (hostPermissions ?? []).map { "Website: \($0)" }
        items += (contentScripts ?? []).flatMap(\.matches).map { "Scripts or styles: \($0)" }
        items += (externallyConnectable?.matches ?? []).map { "Website messaging: \($0)" }
        items += (optionalPermissions ?? []).map { "Optional permission: \($0)" }
        items += (optionalHostPermissions ?? []).map { "Optional website: \($0)" }
        if background?.serviceWorker != nil { items.append("Background service worker") }
        return Set(items).sorted()
    }

    func displayName(in folder: URL, paths: [String]) -> String {
        guard name.hasPrefix("__MSG_"), name.hasSuffix("__") else { return name }
        let key = String(name.dropFirst(6).dropLast(2))
        for locale in ["en", "en_US", defaultLocale ?? ""] {
            let path = "_locales/\(locale)/messages.json"
            guard paths.contains(path), let data = try? Data(contentsOf: folder.appendingPathComponent(path)),
                  let messages = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]],
                  let text = messages.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value["message"] as? String,
                  !text.isEmpty else { continue }
            return text
        }
        return name
    }
}

struct ExtensionPackage: Identifiable, Sendable {
    let approval: ExtensionApproval
    let manifest: ExtensionManifest
    let popup: String?
    let options: String?
    let iconPaths: [String]
    var id: ExtensionSource { approval.source }

    func identifier(in directory: URL) -> String {
        id.storeID ?? ExtensionDiscovery.identifier(for: Data(directory.path.utf8))
    }
}

enum ExtensionDiscovery {
    static let byteLimit = 128 * 1024 * 1024
    static let fileLimit = 10_000

    // Manifest versions use up to four unsigned 16-bit components.
    static func version(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var values = [0, 0, 0, 0]
        for (index, part) in parts.enumerated() {
            guard let value = UInt16(part), String(value) == part else { return nil }
            values[index] = Int(value)
        }
        return values.contains(where: { $0 > 0 }) ? values : nil
    }

    // Chromium maps the first 128 SHA-256 bits to the letters a…p.
    static func identifier(for bytes: Data) -> String {
        let letters = SHA256.hash(data: bytes).prefix(16).flatMap { [97 + ($0 >> 4), 97 + ($0 & 15)] }
        return String(decoding: letters, as: UTF8.self)
    }

    static func read(_ source: ExtensionSource, from location: URL? = nil, copyingTo destination: URL? = nil) throws -> ExtensionPackage {
        guard let folder = location ?? source.url, folder.isFileURL, try directory(folder) else {
            throw WorkspaceError("The extension folder is unavailable.")
        }
        let files = FileManager.default
        var paths: [String] = []
        var failure: Error?
        guard let entries = files.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                                            errorHandler: { _, error in failure = error; return false }) else {
            throw WorkspaceError("Cannot read the extension folder.")
        }
        var remaining = byteLimit
        for case let file as URL in entries {
            if try directory(file) { continue }
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard info.isRegularFile == true, let size = info.fileSize, size <= remaining, paths.count < fileLimit else {
                throw WorkspaceError("Choose a folder with only regular files (up to 128 MB and 10,000 files).")
            }
            remaining -= size
            paths.append(file.pathComponents.suffix(entries.level).joined(separator: "/"))
        }
        if let failure { throw failure }
        guard paths.contains("manifest.json") else { throw WorkspaceError("Choose a folder containing manifest.json.") }

        // Hash exactly the bytes reviewed and copied, including hidden files. Each
        // record is a NUL-terminated relative path followed by a fixed-size digest.
        var hash = SHA256()
        var manifestData = Data()
        remaining = byteLimit
        for path in paths.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            try Task.checkCancellation()
            let data = try Data(contentsOf: folder.appendingPathComponent(path))
            guard data.count <= remaining else { throw WorkspaceError("Extension exceeds 128 MiB.") }
            remaining -= data.count
            hash.update(data: Data((path + "\0").utf8))
            hash.update(data: Data(SHA256.hash(data: data)))
            if path == "manifest.json" { manifestData = data }
            if let destination {
                let output = destination.appendingPathComponent(path)
                try files.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: output, options: .withoutOverwriting)
            }
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let manifest = try JSONDecoder().decode(ExtensionManifest.self, from: manifestData)
        guard manifest.manifestVersion == 3, !manifest.name.isEmpty, version(manifest.version) != nil else {
            throw WorkspaceError("Choose a Chromium Manifest V3 extension with a valid name and version.")
        }
        switch source {
        case .webStore(let id):
            guard let key = manifest.key.flatMap({ Data(base64Encoded: $0) }), identifier(for: key) == id else {
                throw WorkspaceError("This package does not match the reviewed Web Store ID.")
            }
        case .folder:
            // A copied public key could claim another extension’s origin and storage.
            guard manifest.key == nil,
                  let fields = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any], fields["key"] == nil else {
                throw WorkspaceError("Only unpacked extensions without a manifest key can be added from a folder.")
            }
        }
        // A leading slash is relative to the extension root, not the filesystem.
        // Only resolve resources that were included in the reviewed package.
        let reviewed = Set(paths)
        func resource(_ path: String) -> String? {
            var relative = path
            if relative.hasPrefix("/") { relative.removeFirst() }
            else if relative.hasPrefix("./") { relative.removeFirst(2) }
            guard !relative.contains("\\"), reviewed.contains(relative) else { return nil }
            return relative
        }
        // Pages are URL references, not filenames. Check the decoded path against
        // the reviewed files, keeping query and fragment out of the file lookup.
        func page(_ reference: String) -> String? {
            guard !reference.hasPrefix("//"), !reference.contains("\\"),
                  reference.rangeOfCharacter(from: .controlCharacters) == nil,
                  var parts = URLComponents(string: reference), parts.scheme == nil, parts.host == nil,
                  !parts.percentEncodedPath.lowercased().contains("%2f"),
                  let path = resource(parts.path) else { return nil }
            parts.path = path
            return parts.string
        }
        let popup = manifest.action?.defaultPopup.flatMap(page)
        let options = (manifest.optionsUI?.page ?? manifest.optionsPage).flatMap(page)
        let icons = (manifest.action?.defaultIcon?.paths ?? []) + (manifest.icons?.paths ?? [])
        let name = manifest.displayName(in: destination ?? folder, paths: paths)
        let approval = ExtensionApproval(source: source, name: name, digest: digest, version: manifest.version, access: manifest.access)
        return ExtensionPackage(approval: approval, manifest: manifest, popup: popup, options: options,
                                iconPaths: icons.compactMap(resource))
    }

    private static func directory(_ url: URL) throws -> Bool {
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isSymbolicLink == false else { throw WorkspaceError("Extension folders cannot contain symbolic links.") }
        return info.isDirectory == true
    }
}

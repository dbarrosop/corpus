import CryptoKit
import Foundation

struct ExtensionManifest: Decodable, Sendable {
    struct ContentScript: Decodable { let matches: [String] }
    struct Connections: Decodable { let matches: [String]? }
    struct Action: Decodable {
        let defaultPopup: String?
        enum CodingKeys: String, CodingKey { case defaultPopup = "default_popup" }
    }
    struct Background: Decodable {
        let serviceWorker: String?
        enum CodingKeys: String, CodingKey { case serviceWorker = "service_worker" }
    }

    enum CodingKeys: String, CodingKey {
        case name, version, key, permissions, background, action
        case manifestVersion = "manifest_version"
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
}

struct ExtensionPackage: Identifiable, Sendable {
    let approval: ExtensionApproval
    let manifest: ExtensionManifest
    let popup: String?
    var id: ExtensionSource { approval.source }
}

enum ExtensionDiscovery {
    // Unpacked tree from the SHA-256-pinned 1.46.0 CRX in prepare_pass.py.
    static let protonDigest = "6fb27a830a681b1304d9f63642444af1cd9056771edfe80c8aafc6fe83625967"
    static let protonID = "ghmbeldphafepmbegfdlkpapadhbakde"

    // Chromium maps the first 128 SHA-256 bits to the letters a…p.
    static func identifier(for bytes: Data) -> String {
        let letters = SHA256.hash(data: bytes).prefix(16).flatMap { [97 + ($0 >> 4), 97 + ($0 & 15)] }
        return String(decoding: letters, as: UTF8.self)
    }

    static func read(_ source: ExtensionSource, copyingTo destination: URL? = nil) throws -> ExtensionPackage {
        guard let folder = source.url, folder.isFileURL, try directory(folder) else {
            throw WorkspaceError("The extension folder is unavailable.")
        }
        let files = FileManager.default
        var paths: [String] = []
        var failure: Error?
        guard let entries = files.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                                            errorHandler: { _, error in failure = error; return false }) else {
            throw WorkspaceError("Cannot read the extension folder.")
        }
        var remaining = 128 * 1024 * 1024
        for case let file as URL in entries {
            if try directory(file) { continue }
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard info.isRegularFile == true, let size = info.fileSize, size <= remaining, paths.count < 10_000 else {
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
        for path in paths.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            let data = try Data(contentsOf: folder.appendingPathComponent(path))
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
        guard manifest.manifestVersion == 3, !manifest.name.isEmpty, !manifest.version.isEmpty else {
            throw WorkspaceError("Only Chromium Manifest V3 extensions are supported.")
        }
        switch source {
        case .protonPass:
            guard digest == protonDigest, let key = manifest.key.flatMap({ Data(base64Encoded: $0) }),
                  identifier(for: key) == protonID else {
                throw WorkspaceError("The bundled Proton Pass files do not match the pinned release.")
            }
        case .folder:
            // A copied public key could claim another extension’s origin and storage.
            guard manifest.key == nil,
                  let fields = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any], fields["key"] == nil else {
                throw WorkspaceError("Only unpacked extensions without a manifest key can be added from a folder.")
            }
        }
        var popup = manifest.action?.defaultPopup ?? ""
        if popup.hasPrefix("/") { popup.removeFirst() }
        let validPopup = paths.contains(popup) && !popup.contains("\\") && !popup.hasPrefix("/")
        let approval = ExtensionApproval(source: source, name: source == .protonPass ? "Proton Pass" : manifest.name, digest: digest)
        return ExtensionPackage(approval: approval, manifest: manifest, popup: validPopup ? popup : nil)
    }

    private static func directory(_ url: URL) throws -> Bool {
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isSymbolicLink == false else { throw WorkspaceError("Extension folders cannot contain symbolic links.") }
        return info.isDirectory == true
    }
}

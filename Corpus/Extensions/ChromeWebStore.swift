import Foundation
import ZIPFoundation

enum ChromeWebStore {
    static func validID(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { (97...112).contains($0) }
    }

    /// Never fetch a pasted URL. Only use its public item ID with the store's
    /// HTTPS update service and this build's embedded Chromium version.
    static func identifier(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if validID(value) { return value }
        if let url = URLComponents(string: value), url.scheme == "https",
           let host = url.host, url.user == nil, url.password == nil, url.port == nil {
            let path = url.path.split(separator: "/")
            let prefix = host == "chrome.google.com" ? ["webstore", "detail"] : ["detail"]
            if ["chrome.google.com", "chromewebstore.google.com"].contains(host),
               path.map(String.init).starts(with: prefix), (1...2).contains(path.count - prefix.count),
               let id = path.last.map(String.init), validID(id) { return id }
        }
        throw WorkspaceError("Paste a Chrome Web Store listing URL or its 32-letter extension ID.")
    }

    static func packageURL(_ id: String) throws -> URL {
        guard validID(id), let url = URL(string: "https://clients2.google.com/service/update2/crx?response=redirect"
            + "&prodversion=\(ChromiumVersion())&acceptformat=crx3&x=id%3D\(id)%26uc") else {
            throw WorkspaceError("Invalid extension ID.")
        }
        return url
    }

    static func download(_ id: String) async throws -> Data {
        let url = try packageURL(id)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForResource = 90
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (file, response) = try await session.download(from: url, delegate: StoreRedirects())
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw WorkspaceError("No compatible public package was returned by the Chrome Web Store. Check the listing ID.")
        }
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= ExtensionDiscovery.byteLimit else { throw WorkspaceError("Extension download exceeds 128 MiB.") }
        return try Data(contentsOf: file)
    }

    private final class StoreRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, url.scheme == "https", let host = url.host,
                  host == "clients2.google.com" || host.hasSuffix(".googleusercontent.com") || host.hasSuffix(".gvt1.com")
            else { return nil }
            return request
        }
    }

    /// Unpack only signed files into a fresh private directory. Don't transfer
    /// permissions, links, or archive paths outside the package to the filesystem.
    static func unpack(_ data: Data, id: String, to directory: URL) throws {
        let crx = try CRX3(data, expectedID: id)
        let archive = try Archive(data: crx.zip, accessMode: .read)
        var remaining = ExtensionDiscovery.byteLimit
        var count = 0
        for entry in archive {
            try Task.checkCancellation()
            count += 1
            guard count <= ExtensionDiscovery.fileLimit, entry.type != .symlink,
                  entry.uncompressedSize <= remaining else { throw WorkspaceError("Unsupported or oversized extension archive.") }
            if entry.type == .directory { continue }
            let path = entry.path
            guard !path.contains("\\"), !path.contains("\0"),
                  path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." })
            else { throw WorkspaceError("Invalid filename in extension archive.") }
            let url = directory.appendingPathComponent(path)
            var contents = Data()
            let sum = try archive.extract(entry) { bytes in
                guard bytes.count <= remaining else { throw WorkspaceError("Extension exceeds 128 MiB.") }
                remaining -= bytes.count
                contents.append(bytes)
            }
            guard sum == entry.checksum, entry.uncompressedSize == contents.count else {
                throw WorkspaceError("Damaged extension archive.")
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, options: .withoutOverwriting)
        }
        // Unpacked Chromium derives its ID from the directory unless the manifest
        // contains the signed developer's public key. Preserve the store origin.
        let manifest = directory.appendingPathComponent("manifest.json")
        guard var fields = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any] else {
            throw WorkspaceError("Missing or invalid extension manifest.")
        }
        if let key = fields["key"] {
            guard let encoded = key as? String, Data(base64Encoded: encoded) == crx.key else {
                throw WorkspaceError("The manifest key does not match the Web Store signature.")
            }
        } else {
            fields["key"] = crx.key.base64EncodedString()
            try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys).write(to: manifest, options: .atomic)
        }
    }
}

import Foundation

enum ExtensionSource: Codable, Hashable, Sendable {
    case folder(URL)
    case webStore(String)

    var url: URL? {
        if case .folder(let url) = self { return url }
        return nil
    }

    var storeID: String? {
        if case .webStore(let id) = self { return id }
        return nil
    }
}

/// The installed inventory is distinct from this process's Chromium startup snapshot.
/// Optional fields allow existing v1 approvals to keep their identity and storage.
struct ExtensionApproval: Codable, Equatable, Identifiable, Sendable {
    let source: ExtensionSource
    let name: String
    let digest: String
    var version: String?
    var access: [String]?
    var disabled: Bool?
    var snapshot: UUID?
    var folderOrigin: String?
    var id: ExtensionSource { source }
    var enabled: Bool { disabled != true }

    private static let key = "ChromiumExtensions.approvals.v1"

    // Reject obsolete sources individually rather than losing all other
    // installations when the set of supported sources changes.
    private struct Entry: Decodable {
        let record: ExtensionApproval?
        init(from decoder: Decoder) { record = try? ExtensionApproval(from: decoder) }
    }

    static func read(from defaults: UserDefaults) -> [Self] {
        guard let data = defaults.data(forKey: key),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        let records = entries.compactMap(\.record)
        guard Set(records.map(\.id)).count == records.count else { return [] }
        return records
    }

    static func save(_ records: [Self], to defaults: UserDefaults) throws {
        defaults.set(try JSONEncoder().encode(records), forKey: key)
    }
}

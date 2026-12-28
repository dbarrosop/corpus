import Foundation

enum ExtensionSource: Codable, Hashable, Sendable {
    case protonPass
    case folder(URL)

    var url: URL? {
        switch self {
        case .protonPass: Bundle.main.resourceURL?.appendingPathComponent("ProtonPass", isDirectory: true)
        case .folder(let url): url
        }
    }
}

/// These are next-launch requests, not a record of what Chromium actually loaded.
struct ExtensionApproval: Codable, Equatable, Identifiable, Sendable {
    let source: ExtensionSource
    let name: String
    let digest: String
    var id: ExtensionSource { source }

    private static let key = "ChromiumExtensions.approvals.v1"

    static func read(from defaults: UserDefaults) -> [Self] {
        guard let data = defaults.data(forKey: key),
              let records = try? JSONDecoder().decode([Self].self, from: data),
              Set(records.map(\.source)).count == records.count else { return [] }
        return records
    }

    static func save(_ records: [Self], to defaults: UserDefaults) throws {
        defaults.set(try JSONEncoder().encode(records), forKey: key)
    }
}

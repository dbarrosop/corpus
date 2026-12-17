import WebKit

enum ContentBlocking {
    enum InvalidList: LocalizedError {
        case empty, tooMany, invalid(String)
        var errorDescription: String? {
            switch self {
            case .empty: "Enter at least one domain to enable blocking."
            case .tooMany: "Use up to 500 domains."
            case .invalid(let domain): "Invalid domain: \(domain). Enter one host per line, without a scheme, wildcard or path."
            }
        }
    }

    static func domains(_ input: String) throws -> [String] {
        var unique = Set<String>()
        for line in input.split(whereSeparator: \.isNewline) {
            let host = line.trimmingCharacters(in: .whitespaces).lowercased()
            if host.isEmpty { continue }
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            guard host.utf8.count <= 253, labels.allSatisfy({ label in
                !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-" &&
                    label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            }) else { throw InvalidList.invalid(String(host.prefix(100))) }
            unique.insert(host)
            guard unique.count <= 500 else { throw InvalidList.tooMany }
        }
        return unique.sorted()
    }

    @MainActor
    static func compile(_ profile: BrowserProfile) async throws -> WKContentRuleList {
        let hosts = try domains(profile.blockedDomains.joined(separator: "\n"))
        guard !hosts.isEmpty else { throw InvalidList.empty }
        let rules = hosts.map { host in
            let escaped = host.replacingOccurrences(of: ".", with: "\\.")
            return ["trigger": ["url-filter": "^https?://([a-z0-9-]+\\.)*\(escaped)[:/]"],
                    "action": ["type": "block"]]
        }
        let source = String(decoding: try JSONSerialization.data(withJSONObject: rules), as: UTF8.self)
        guard let list = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "Corpus-\(profile.id)", encodedContentRuleList: source) else {
            throw CocoaError(.coderInvalidValue)
        }
        return list
    }
}

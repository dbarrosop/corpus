import Foundation
import WebKit

struct ExtensionAccess: Equatable, Codable, Sendable {
    let permissions: Set<String>
    let sites: Set<String>
    let features: Set<String>

    func covers(_ other: ExtensionAccess) -> Bool {
        permissions.isSuperset(of: other.permissions) && sites.isSuperset(of: other.sites)
            && features.isSuperset(of: other.features)
    }
}

/// Profile-local approval; the random origin is retained across updates and
/// disable/enable cycles, but never carried over to a different signing team.
struct ExtensionApproval: Codable, Equatable, Sendable {
    var enabled = true
    let identifier: String
    let team: String
    let build: String
    let access: ExtensionAccess
    let origin: UUID
    // Older profiles keyed WebKit storage by origin. Keep that key until
    // a website needs to address the extension by its Safari identifier.
    var usesSafariIdentifier: Bool?

    func permits(_ installation: ExtensionInstallation, access next: ExtensionAccess) -> Bool {
        enabled && identifier == installation.identifier && team == installation.team
            && installation.build.compare(build, options: .numeric) != .orderedAscending
            && access.covers(next)
    }
}

@MainActor
final class ExtensionApprovals {
    private let defaults: UserDefaults
    private let key: String
    private(set) var records: [String: ExtensionApproval]

    init(profile: UUID, defaults: UserDefaults) {
        self.defaults = defaults
        key = "WebExtensions.approvals.v1.\(profile.uuidString)"
        records = defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode([String: ExtensionApproval].self, from: $0)
        } ?? [:]
    }

    var hasEnabled: Bool { records.values.contains(where: \.enabled) }

    func save(_ approval: ExtensionApproval) {
        guard records[approval.identifier] != approval else { return }
        records[approval.identifier] = approval
        defaults.set(try? JSONEncoder().encode(records), forKey: key)
    }

    func disable(_ id: String) {
        guard var record = records[id] else { return }
        record.enabled = false
        save(record)
    }
}

@available(macOS 15.4, *)
@MainActor
struct ExtensionPackage: Identifiable {
    let installation: ExtensionInstallation
    let extensionBundle: WKWebExtension
    let access: ExtensionAccess
    let permissions: Set<WKWebExtension.Permission>
    let sites: Set<WKWebExtension.MatchPattern>
    let messagingSites: Set<WKWebExtension.MatchPattern>
    let safariIdentifier: String
    let requestsNativeMessaging: Bool
    let name: String
    let version: String

    nonisolated var id: String { installation.identifier }

    init(installation: ExtensionInstallation, bundle: WKWebExtension) throws {
        self.installation = installation
        extensionBundle = bundle
        name = bundle.displayName ?? installation.identifier
        version = bundle.displayVersion ?? installation.build
        guard let identifier = installation.safariIdentifier else {
            throw WorkspaceError("Invalid extension signing identifier.")
        }
        safariIdentifier = identifier
        // Some extensions have a usable web implementation even when their
        // manifest lists nativeMessaging as required. Never grant that API.
        requestsNativeMessaging = bundle.requestedPermissions.contains(.nativeMessaging)
        permissions = bundle.requestedPermissions.subtracting([.nativeMessaging])
        sites = bundle.allRequestedMatchPatterns.union(bundle.requestedPermissionMatchPatterns)

        // allRequestedMatchPatterns also includes content scripts. Neither
        // those nor broad host permissions opt a site into external messaging.
        let external = bundle.manifest["externally_connectable"] as? [String: Any]
        let matches = external?["matches"] as? [String] ?? []
        let declared = Set(try matches.map { try WKWebExtension.MatchPattern(string: $0) })
        messagingSites = declared.intersection(bundle.allRequestedMatchPatterns).filter {
            !$0.matchesAllHosts && ($0.scheme == "https" || $0.scheme == "*")
        }
        var features = Set<String>()
        for site in messagingSites {
            // Track this separately from website access so that adding a
            // messaging site to an existing all-sites grant requires review.
            features.insert("Website messaging and HTTPS tabs: \(site.string)")
        }
        if bundle.hasInjectedContent { features.insert("Runs scripts or styles on matching sites") }
        if bundle.hasBackgroundContent { features.insert("Runs in the background") }
        if bundle.hasContentModificationRules { features.insert("Can modify network requests") }
        if let error = bundle.errors.first { throw error }
        access = ExtensionAccess(permissions: Set(permissions.map(\.rawValue)), sites: Set(sites.map(\.string)), features: features)
    }

    func allowsMessaging(at url: URL) -> Bool {
        url.isWebAddress && url.scheme?.lowercased() == "https" && (url.port == nil || url.port == 443)
            && messagingSites.contains { $0.matches(url) }
    }

    func approval(previous: ExtensionApproval?) -> ExtensionApproval {
        let prior = previous.flatMap { $0.identifier == id && $0.team == installation.team ? $0 : nil }
        return ExtensionApproval(identifier: id, team: installation.team, build: installation.build,
                                 access: access, origin: prior?.origin ?? UUID(),
                                 usesSafariIdentifier: prior == nil || prior?.usesSafariIdentifier == true || !messagingSites.isEmpty)
    }

    static func read(_ installation: ExtensionInstallation) async throws -> ExtensionPackage {
        guard let appExtension = Bundle(url: installation.url), appExtension.bundleIdentifier == installation.identifier else {
            throw WorkspaceError("The installed extension bundle is not readable.")
        }
        let bundle = try await WKWebExtension(appExtensionBundle: appExtension)
        let package = try ExtensionPackage(installation: installation, bundle: bundle)
        try await package.revalidate()
        return package
    }

    func revalidate() async throws {
        let installation = installation
        let verified = await Task.detached(priority: .utility) { ExtensionDiscovery.verify(installation.url) }.value
        guard verified == installation else { throw WorkspaceError("Extension changed during review. Scan again.") }
    }
}

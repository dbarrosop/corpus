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
    let name: String
    let version: String

    nonisolated var id: String { installation.identifier }

    init(installation: ExtensionInstallation, bundle: WKWebExtension) throws {
        self.installation = installation
        extensionBundle = bundle
        name = bundle.displayName ?? installation.identifier
        version = bundle.displayVersion ?? installation.build
        // Proton Pass also implements WebAuthn in its web extension. Its
        // Safari companion is not necessary to start the worker or sign-in UI.
        // Never grant or persist nativeMessaging, even for this exception.
        if bundle.requestedPermissions.contains(.nativeMessaging), !installation.isProtonPass {
            throw WorkspaceError("Requires native messaging, which Corpus does not allow.")
        }
        permissions = bundle.requestedPermissions.subtracting([.nativeMessaging])
        sites = bundle.allRequestedMatchPatterns.union(bundle.requestedPermissionMatchPatterns)
        var features = Set<String>()
        if installation.isProtonPass {
            features.insert("Opens Proton account pages for sign-in")
            features.insert("Can offer to save and use passkeys on matching sites")
        }
        if bundle.hasInjectedContent { features.insert("Runs scripts or styles on matching sites") }
        if bundle.hasBackgroundContent { features.insert("Runs in the background") }
        if bundle.hasContentModificationRules { features.insert("Can modify network requests") }
        if let error = bundle.errors.first { throw error }
        access = ExtensionAccess(permissions: Set(permissions.map(\.rawValue)), sites: Set(sites.map(\.string)), features: features)
    }

    func approval(previous: ExtensionApproval?) -> ExtensionApproval {
        let origin = previous.flatMap { $0.identifier == id && $0.team == installation.team ? $0.origin : nil } ?? UUID()
        return ExtensionApproval(identifier: id, team: installation.team, build: installation.build, access: access, origin: origin)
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

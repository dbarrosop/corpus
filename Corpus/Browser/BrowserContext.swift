import Foundation

/// A profile owns one storage partition for its entire lifetime. In particular
/// all tabs of a private workspace share one in-memory context, never Default.
@MainActor
final class BrowserContext {
    let store: ChromiumProfile
    let downloads = Downloads()
    let extensions: ExtensionHost?
    private(set) var profile: BrowserProfile
    private(set) var rulesValid = true

    init(_ profile: BrowserProfile, extensionDefaults: UserDefaults? = nil) {
        self.profile = profile
        let standard = profile.id == BrowserProfile.standard.id
        store = ChromiumProfile(identifier: profile.isPrivate ? nil : (standard ? "" : profile.id.uuidString))
        if !profile.isPrivate, let extensionDefaults {
            extensions = ExtensionHost(store: store, defaults: extensionDefaults)
        } else { extensions = nil }
        do { try install(profile) } catch { rulesValid = false }
    }

    private func install(_ value: BrowserProfile) throws {
        var hosts: [String] = []
        if value.blocking {
            hosts = try ContentBlocking.domains(value.blockedDomains.joined(separator: "\n"))
            if hosts.isEmpty { throw ContentBlocking.InvalidList.empty }
        }
        store.setBlockedHosts(hosts)
        rulesValid = true
        profile = value
    }

    func apply(_ value: BrowserProfile) async throws {
        guard value.id == profile.id else { return }
        try install(value)
    }
}

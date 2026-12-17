import WebKit

/// One shared store per profile, independent of the number of open panes.
/// The original default store must survive migration from Phase 1.
@MainActor
final class BrowserContext {
    let store: WKWebsiteDataStore
    let downloads = Downloads()
    private(set) var profile: BrowserProfile
    private let content = WKUserContentController()
    private var installed: WKContentRuleList?
    private var initialRules: Task<WKContentRuleList, Error>?

    init(_ profile: BrowserProfile) {
        self.profile = profile
        if profile.isPrivate {
            store = .nonPersistent()
        } else if profile.id == BrowserProfile.standard.id {
            store = .default()
        } else {
            store = WKWebsiteDataStore(forIdentifier: profile.id)
        }
    }

    // Gate the first navigation, including restored tabs, on rule installation.
    func prepare() async throws {
        guard profile.blocking, installed == nil else { return }
        let requested = profile
        let request = initialRules ?? Task { try await ContentBlocking.compile(requested) }
        initialRules = request
        defer { initialRules = nil }
        let rules = try await request.value
        if profile == requested, installed == nil {
            content.add(rules)
            installed = rules
        }
    }

    func apply(_ value: BrowserProfile) async throws {
        guard value.id == profile.id else { return }
        let rules = value.blocking ? try await ContentBlocking.compile(value) : nil
        if let installed { content.remove(installed) }
        if let rules { content.add(rules) }
        installed = rules
        profile = value
    }

    func configuration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.userContentController = content
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.inactiveSchedulingPolicy = .throttle
        return config
    }
}

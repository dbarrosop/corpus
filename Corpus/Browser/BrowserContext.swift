import WebKit

extension WKUserContentController {
    // WebKit exposes only removeAllUserScripts. Keep independent per-view
    // scripts (e.g. Network capture and account compatibility) intact.
    func removeScript(_ script: WKUserScript) {
        let others = userScripts.filter { $0.source != script.source }
        removeAllUserScripts()
        for other in others { addUserScript(other) }
    }
}

/// One shared store per profile, independent of the number of open panes.
/// The original default store must survive migration from Phase 1.
@MainActor
final class BrowserContext {
    let store: WKWebsiteDataStore
    let downloads = Downloads()
    let extensions: (any BrowserExtensions)?
    private(set) var profile: BrowserProfile
    // Per-view scripts (e.g. Network capture) must not affect other
    // tabs or popups. Only content blocking rules are shared by the profile.
    private let controllers = NSHashTable<WKUserContentController>.weakObjects()
    private var installed: WKContentRuleList?
    private var initialRules: Task<WKContentRuleList, Error>?

    init(_ profile: BrowserProfile, extensionDefaults: UserDefaults? = nil) {
        self.profile = profile
        if profile.isPrivate {
            store = .nonPersistent()
        } else if profile.id == BrowserProfile.standard.id {
            store = .default()
        } else {
            store = WKWebsiteDataStore(forIdentifier: profile.id)
        }
        if #available(macOS 15.4, *), !profile.isPrivate, let extensionDefaults {
            extensions = ExtensionHost(profile: profile.id, store: store, defaults: extensionDefaults)
        } else {
            extensions = nil
        }
    }

    // Gate the first navigation, including restored tabs, on rule installation.
    func prepare() async throws {
        await extensions?.prepare()
        guard profile.blocking, installed == nil else { return }
        let requested = profile
        let request = initialRules ?? Task { try await ContentBlocking.compile(requested) }
        initialRules = request
        defer { initialRules = nil }
        let rules = try await request.value
        if profile == requested, installed == nil {
            for content in controllers.allObjects { content.add(rules) }
            installed = rules
        }
    }

    func apply(_ value: BrowserProfile) async throws {
        guard value.id == profile.id else { return }
        let rules = value.blocking ? try await ContentBlocking.compile(value) : nil
        for content in controllers.allObjects {
            if let installed { content.remove(installed) }
            if let rules { content.add(rules) }
        }
        installed = rules
        profile = value
    }

    func configuration(popup: WKWebViewConfiguration? = nil) -> WKWebViewConfiguration {
        let config = popup ?? WKWebViewConfiguration()
        let content = WKUserContentController()
        controllers.add(content)
        if let installed { content.add(installed) }
        config.userContentController = content
        // Preserve WebKit's related view, data store and opener for a popup.
        if popup != nil {
            // The supplied configuration can share preferences with its opener.
            // Isolate live appearance changes without replacing the related view.
            if AdaptiveDarkMode.isSupported, let source = config.preferences as? NSCopying,
               let copy = source.copy(with: nil) as? WKPreferences {
                config.preferences = copy
            }
            return config
        }
        config.websiteDataStore = store
        extensions?.configure(config)
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.inactiveSchedulingPolicy = .throttle
        return config
    }
}

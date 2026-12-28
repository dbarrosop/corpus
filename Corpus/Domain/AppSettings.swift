import Foundation
import Observation

enum SearchEngine: String, CaseIterable {
    case duckDuckGo = "DuckDuckGo"
    case google = "Google"
    case bing = "Bing"

    var endpoint: (host: String, path: String) {
        switch self {
        case .duckDuckGo: ("duckduckgo.com", "")
        case .google: ("www.google.com", "/search")
        case .bing: ("www.bing.com", "/search")
        }
    }
}

@MainActor @Observable
final class AppSettings {
    enum Appearance: String, CaseIterable { case system = "System", light = "Light", dark = "Dark" }
    static let zoomValues = [75, 90, 100, 110, 125, 150, 175, 200]
    static let limits = [0, 3, 8, 16, 32]
    private let defaults: UserDefaults?
    private let developerToolsDefaults: UserDefaults?
    @ObservationIgnored var onMemoryPolicyChange: (() -> Void)?
    var backgroundLimit: Int {
        didSet { defaults?.set(backgroundLimit, forKey: "backgroundLimit"); onMemoryPolicyChange?() }
    }
    var hibernateCollapsedWorkspaces: Bool {
        didSet {
            defaults?.set(hibernateCollapsedWorkspaces, forKey: "hibernateCollapsedWorkspaces")
            onMemoryPolicyChange?()
        }
    }
    var hibernationEnabled: Bool { backgroundLimit > 0 || hibernateCollapsedWorkspaces }
    @ObservationIgnored var onAppearanceChange: (() -> Void)?
    @ObservationIgnored var onZoomChange: (() -> Void)?
    @ObservationIgnored var onAdaptiveDarkModeChange: (() -> Void)?

    var appearance: Appearance {
        didSet { defaults?.set(appearance.rawValue, forKey: "appearance"); onAppearanceChange?() }
    }
    var adaptiveDarkMode: Bool {
        didSet {
            defaults?.set(adaptiveDarkMode, forKey: "adaptiveDarkMode")
            onAdaptiveDarkModeChange?()
        }
    }
    var searchEngine: SearchEngine {
        didSet { defaults?.set(searchEngine.rawValue, forKey: "searchEngine") }
    }
    var suggestHistory: Bool {
        didSet { defaults?.set(suggestHistory, forKey: "suggestHistory") }
    }
    var blankOnLaunch: Bool {
        didSet { defaults?.set(blankOnLaunch, forKey: "blankOnLaunch") }
    }
    var restoreTmux: Bool {
        didSet { defaults?.set(restoreTmux, forKey: "restoreTmux") }
    }
    @ObservationIgnored var onSSHRestoreChange: (() -> Void)?
    var sshRestore: SSHRestoreMode {
        didSet {
            defaults?.set(sshRestore.rawValue, forKey: "sshRestore")
            if oldValue != sshRestore { onSSHRestoreChange?() }
        }
    }
    var notifyCompletion: Bool {
        didSet { defaults?.set(notifyCompletion, forKey: "notifyCompletion") }
    }
    var pageZoom: Int {
        didSet { defaults?.set(pageZoom, forKey: "pageZoom"); onZoomChange?() }
    }

    // Remember the first opportunity, never the system's authorization decision.
    func beginDeveloperToolsSetup() -> Bool {
        guard let developerToolsDefaults, !developerToolsDefaults.bool(forKey: "developerToolsSetupStarted") else { return false }
        developerToolsDefaults.set(true, forKey: "developerToolsSetupStarted")
        return true
    }

    // Developer Tools permission belongs to this app, not the shared session.
    init(defaults: UserDefaults? = nil, developerToolsDefaults: UserDefaults? = nil) {
        self.defaults = defaults
        self.developerToolsDefaults = developerToolsDefaults ?? defaults
        let limit = defaults?.integer(forKey: "backgroundLimit") ?? 0
        backgroundLimit = Self.limits.contains(limit) ? limit : 0
        hibernateCollapsedWorkspaces = defaults?.bool(forKey: "hibernateCollapsedWorkspaces") ?? false
        appearance = Appearance(rawValue: defaults?.string(forKey: "appearance") ?? "") ?? .system
        adaptiveDarkMode = defaults?.bool(forKey: "adaptiveDarkMode") ?? false
        searchEngine = SearchEngine(rawValue: defaults?.string(forKey: "searchEngine") ?? "") ?? .duckDuckGo
        suggestHistory = defaults?.object(forKey: "suggestHistory") as? Bool ?? true
        blankOnLaunch = defaults?.bool(forKey: "blankOnLaunch") ?? false
        restoreTmux = defaults?.bool(forKey: "restoreTmux") ?? false
        // The former toggle only authorized prompting, not opening a connection.
        sshRestore = SSHRestoreMode(rawValue: defaults?.string(forKey: "sshRestore") ?? "")
            ?? (defaults?.bool(forKey: "restoreSSH") == true ? .ask : .off)
        notifyCompletion = defaults?.object(forKey: "notifyCompletion") as? Bool ?? true
        let zoom = defaults?.integer(forKey: "pageZoom") ?? 100
        pageZoom = Self.zoomValues.contains(zoom) ? zoom : 100
    }
}

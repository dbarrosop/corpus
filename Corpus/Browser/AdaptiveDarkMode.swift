import WebKit

// Keep the private WebKit preferences here and use optional Objective-C
// dispatch, without linking private symbols.
@objc private protocol AdaptiveDarkModePreferences {
    @objc(_setAXCustomColorModeEnabled:) func setAdaptiveDarkMode(_ enabled: Bool)
    @objc(_axCustomColorModeEnabled) func adaptiveDarkModeEnabled() -> Bool
    @objc(_setDetectsPredominantPageAppearance:) func setPageAppearanceDetection(_ enabled: Bool)
    @objc(_detectsPredominantPageAppearance) func pageAppearanceDetectionEnabled() -> Bool
}

@MainActor
final class AdaptiveDarkMode {
    static let isSupported: Bool = {
        guard #available(macOS 27.3, *) else { return false }
        // Some WebKit builds have the selectors but stub out the feature.
        let probe = WKPreferences() as AnyObject
        probe.setPageAppearanceDetection?(true)
        probe.setAdaptiveDarkMode?(true)
        return probe.pageAppearanceDetectionEnabled?() == true && probe.adaptiveDarkModeEnabled?() == true
    }()

    private let preferences: WKPreferences
    var defaultEnabled: Bool {
        didSet { apply() }
    }

    init(configuration: WKWebViewConfiguration, defaultEnabled: Bool) {
        preferences = configuration.preferences
        self.defaultEnabled = defaultEnabled
        apply()
    }

    private(set) var host: String?
    private var siteOverride: Bool?
    var canToggle: Bool { Self.isSupported && host != nil }
    var isEnabled: Bool { siteOverride ?? defaultEnabled }

    // Only committed top-level navigations count. A failed link, download
    // or subframe should not discard a choice for the page still on screen.
    func didCommit(_ url: URL?) {
        let next = url?.isWebAddress == true ? url?.host?.lowercased() : nil
        guard next != host else { return }
        host = next
        siteOverride = nil
        apply()
    }

    func toggle() {
        guard canToggle else { return }
        siteOverride = isEnabled == defaultEnabled ? !defaultEnabled : nil
        apply()
    }

    private func apply() {
        guard Self.isSupported else { return }
        let target = preferences as AnyObject
        // Without detection WebKit can recolor individual elements even on
        // already-dark pages that don't explicitly declare a color scheme.
        // Toggling both also makes WebKit reassess the page on re-enable.
        if target.pageAppearanceDetectionEnabled?() != isEnabled {
            target.setPageAppearanceDetection?(isEnabled)
        }
        if target.adaptiveDarkModeEnabled?() != isEnabled {
            target.setAdaptiveDarkMode?(isEnabled)
        }
    }
}

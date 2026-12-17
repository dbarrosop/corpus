import AppKit
import Observation
import WebKit

/// BrowserContext has no extension host on 15.0–15.3 or for private profiles.
@MainActor
protocol BrowserExtensions: AnyObject {
    func configure(_ configuration: WKWebViewConfiguration)
    func prepare() async
    func prepareNavigation(to url: URL, in view: WKWebView)
    func refreshIfEnabled()
    func opened(_ view: WKWebView)
    func changed(_ view: WKWebView)
    func closed(_ view: WKWebView)
    func focus(_ view: WKWebView?)
    func shutdown()
}

@available(macOS 15.4, *)
@MainActor @Observable
final class ExtensionHost: NSObject, BrowserExtensions {
    let controller: WKWebExtensionController
    let window = ExtensionWindow()
    private let approvals: ExtensionApprovals
    private(set) var packages: [ExtensionPackage] = []
    private(set) var loaded: [String: WKWebExtensionContext] = [:]
    private(set) var issues: [String] = []
    private(set) var reviewNeeded = Set<String>()
    private(set) var scanning = false
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var startups: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var didScan = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored var openWebTab: ((URL) -> WKWebView?)?
    @ObservationIgnored var optionsPanel: NSPanel?
    @ObservationIgnored var popup: NSPopover?
    @ObservationIgnored var pendingAction: WKWebExtensionContext?
    @ObservationIgnored weak var pendingToolbarItem: NSToolbarItem?
    @ObservationIgnored var onActionsChanged: (() -> Void)?

    init(profile: UUID, store: WKWebsiteDataStore, defaults: UserDefaults) {
        precondition(profile != BrowserProfile.ephemeral.id)
        approvals = ExtensionApprovals(profile: profile, defaults: defaults)
        // WebKit traps on the all-zero UUID Corpus uses for the default
        // profile. Mirror BrowserContext's choice of persistent website store.
        let configuration: WKWebExtensionController.Configuration = profile == BrowserProfile.standard.id
            ? .default()
            : .init(identifier: profile)
        configuration.defaultWebsiteDataStore = store
        controller = WKWebExtensionController(configuration: configuration)
        super.init()
        controller.delegate = self
    }

    func configure(_ configuration: WKWebViewConfiguration) {
        configuration.webExtensionController = controller
    }

    // Only users who enabled extensions pay discovery cost at first load.
    // Concurrent first navigations in a split share a single verification.
    func prepare() async {
        if !didScan, approvals.hasEnabled { await refresh() }
        for task in startups.values { await task.value }
    }

    func prepareActionsIfNeeded() {
        // A newly focused profile may only have a blank tab. Don't wait for
        // its first navigation to make previously approved actions available.
        guard !didScan, approvals.hasEnabled else { return }
        Task { [weak self] in await self?.prepare() }
    }

    func refreshIfEnabled() {
        guard approvals.hasEnabled, !scanning, !stopped else { return }
        Task { [weak self] in await self?.refresh() }
    }

    func refresh() async {
        guard !stopped else { return }
        if let scan { await scan.value; return }
        scanning = true
        let task = Task { [weak self] in
            let result = await ExtensionDiscovery.scan()
            var issues = result.issues
            var verified: [ExtensionPackage] = []
            let grouped = Dictionary(grouping: result.installations, by: \.identifier)
            let current = self?.packages ?? []
            for (id, items) in grouped {
                guard !Task.isCancelled else { return }
                guard items.count == 1, let installation = items.first else {
                    issues.append("\(id): multiple installed copies. Remove duplicates and scan again.")
                    continue
                }
                // The scan has already rechecked the full signature. Reuse
                // WebKit metadata only for identical, unchanged code.
                if let existing = current.first(where: { $0.installation == installation }) {
                    verified.append(existing)
                    continue
                }
                do { verified.append(try await ExtensionPackage.read(installation)) }
                catch { issues.append("\(id): \(error.localizedDescription)") }
            }
            guard !Task.isCancelled, let self, !self.stopped else { return }
            self.reconcile(verified, issues: issues)
        }
        scan = task
        await task.value
        scanning = false
        scan = nil
    }

    /// The scanner only supplies verified bundles. An update never inherits
    /// another team's grants, and a narrower update ratchets access down.
    func reconcile(_ verified: [ExtensionPackage], issues: [String]) {
        guard !stopped else { return }
        didScan = true
        self.issues = issues
        reviewNeeded.removeAll()
        let previous = Dictionary(uniqueKeysWithValues: packages.map { ($0.id, $0.installation) })
        packages = verified.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        for (id, approval) in approvals.records where approval.enabled {
            do {
                guard let package = verified.first(where: { $0.id == id }) else {
                    try disable(id)
                    self.issues.append("\(id): disabled because its installation could not be verified.")
                    continue
                }
                guard approval.permits(package.installation, access: package.access) else {
                    try unload(id)
                    reviewNeeded.insert(id)
                    continue
                }
                if previous[id] == package.installation, loaded[id] != nil { continue }
                try unload(id)
                try load(package, approval: package.approval(previous: approval))
            } catch {
                approvals.disable(id)
                self.issues.append("\(id): \(error.localizedDescription)")
            }
        }
    }

    func enable(_ package: ExtensionPackage) async throws {
        try await package.revalidate()
        guard !stopped, !scanning, loaded[package.id] == nil,
              packages.contains(where: { $0.installation == package.installation && $0.access == package.access })
        else { throw WorkspaceError("The installed extensions changed. Review the current list and try again.") }
        try load(package, approval: package.approval(previous: approvals.records[package.id]))
        reviewNeeded.remove(package.id)
        await startups[package.id]?.value
    }

    private func load(_ package: ExtensionPackage, approval: ExtensionApproval) throws {
        guard approval.permits(package.installation, access: package.access) else {
            throw WorkspaceError("The extension needs permission review.")
        }
        let bundle = package.extensionBundle
        let context = WKWebExtensionContext(for: bundle)
        // Keep the extension's page origin random per profile, independently
        // of the public, signed identity used for runtime.sendMessage.
        context.uniqueIdentifier = approval.usesSafariIdentifier == true ? package.safariIdentifier : approval.origin.uuidString
        context.baseURL = URL(string: "webkit-extension://\(approval.origin.uuidString.lowercased())/")!
        context.hasAccessToPrivateData = false
        context.unsupportedAPIs = ["browser.runtime.sendNativeMessage", "browser.runtime.connectNative"]
        context.deniedPermissions = [.nativeMessaging: .distantFuture]
        context.grantedPermissions = Dictionary(uniqueKeysWithValues: package.permissions.map { ($0, .distantFuture) })
        context.grantedPermissionMatchPatterns = Dictionary(uniqueKeysWithValues: package.sites.map { ($0, .distantFuture) })
        try controller.load(context)
        loaded[package.id] = context
        approvals.save(approval)
        onActionsChanged?()

        // Register external listeners before the first page sends a message.
        // Each extension has its own startup; unrelated workers stay lazy.
        if !package.messagingSites.isEmpty, bundle.hasBackgroundContent {
            let id = package.id
            startups[id] = Task { [weak self] in
                guard !Task.isCancelled else { return }
                do { try await context.loadBackgroundContent() }
                catch {
                    guard let self, self.loaded[id] === context else { return }
                    self.issues.append("\(id) could not start: \(error.localizedDescription)")
                    try? self.disable(id)
                }
                if self?.loaded[id] === context { self?.startups[id] = nil }
            }
        }
    }

    func disable(_ id: String) throws {
        approvals.disable(id)
        try unload(id)
        reviewNeeded.remove(id)
    }

    private func unload(_ id: String) throws {
        guard let context = loaded[id] else { return }
        startups.removeValue(forKey: id)?.cancel()
        dismissExtensionUI()
        context.grantedPermissions = [:]
        context.grantedPermissionMatchPatterns = [:]
        defer { refreshMessagingScripts() }
        try controller.unload(context)
        loaded[id] = nil
        onActionsChanged?()
    }

    func shutdown() {
        stopped = true
        openWebTab = nil
        scan?.cancel()
        dismissExtensionUI()
        for id in Array(loaded.keys) { try? unload(id) }
        controller.delegate = nil
        onActionsChanged = nil
    }
}

import AppKit
import Observation

/// CEF reads --load-extension once, before the first profile or pane exists.
/// Keep that snapshot separate from edits to the next launch’s approvals.
struct ExtensionStartup {
    let library: ExtensionLibrary
    private(set) var paths: [String] = []
    private(set) var requested: [ExtensionApproval] = []
    private(set) var actions: [ExtensionAction] = []
    private(set) var identifiers: [ExtensionSource: String] = [:]
    private(set) var options: [ExtensionSource: String] = [:]
    private(set) var tabBridge: URL?
    private(set) var issues: [ExtensionSource: String] = [:]

    static func prepare(root: URL, approvals: [ExtensionApproval]) throws -> Self {
        let files = FileManager.default
        let copies = root.appendingPathComponent("CorpusExtensions", isDirectory: true)
        // Chromium writes unpacked metadata. Never let it touch the bundle or
        // user-selected originals, or trust a copy left by a previous launch.
        if files.fileExists(atPath: copies.path) { try files.removeItem(at: copies) }
        let enabled = approvals.filter(\.enabled)
        var startup = Self(library: ExtensionLibrary(root: root), requested: enabled)
        guard !enabled.isEmpty else { return startup }
        try files.createDirectory(at: copies, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let directory = copies.resolvingSymlinksInPath()
        guard !directory.path.contains(",") else {
            for record in enabled {
                startup.issues[record.source] = "The Chromium data path contains a comma and cannot be used for extensions."
            }
            return startup
        }
        for (index, approval) in enabled.enumerated() {
            let staging = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                let installed = approval.snapshot.map(startup.library.location)
                let package = try ExtensionDiscovery.read(approval.source, from: installed, copyingTo: staging)
                guard package.approval.digest == approval.digest else {
                    throw WorkspaceError("Files changed. Review this extension again before it can load.")
                }
                let origin = approval.folderOrigin ?? package.approval.digest
                guard UUID(uuidString: origin) != nil || (origin.count == 64 && origin.allSatisfy(\.isHexDigit)) else {
                    throw WorkspaceError("Invalid extension directory identifier.")
                }
                let destination = directory.appendingPathComponent(origin, isDirectory: true)
                startup.requested[index].version = package.manifest.version
                startup.requested[index].access = package.approval.access
                try files.moveItem(at: staging, to: destination)
                startup.paths.append(destination.path)
                let id = package.identifier(in: destination)
                startup.identifiers[approval.source] = id
                if let action = ExtensionAction(package, directory: destination) { startup.actions.append(action) }
                if let page = package.options {
                    startup.options[approval.source] = "chrome-extension://\(id)/\(page)"
                }
            } catch {
                try? files.removeItem(at: staging)
                startup.issues[approval.source] = error.localizedDescription
            }
        }
        if !startup.actions.isEmpty {
            startup.tabBridge = try ExtensionTabBridge.prepare(root: root)
        }
        return startup
    }
}

@MainActor @Observable
final class ExtensionHost {
    private static var startup: ExtensionStartup?

    static func startupPaths(root: URL, defaults: UserDefaults, testing: Bool) throws -> [String] {
        var records = testing ? [] : ExtensionApproval.read(from: defaults)
        #if EXTENSION_SMOKE
        if testing { records = [try testExtension(in: root)] }
        #endif
        let startup = try ExtensionStartup.prepare(root: root, approvals: records)
        startup.library.clearAbandonedReviews()
        Self.startup = startup
        guard let bridge = startup.tabBridge else { return startup.paths }
        return startup.paths + [bridge.path]
    }

    #if EXTENSION_SMOKE
    // Exercise the same approval, staging and popup paths as any local folder.
    private static func testExtension(in root: URL) throws -> ExtensionApproval {
        let marker = root.appendingPathComponent("Marker")
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        let manifest = """
        {"manifest_version":3,"name":"CorpusLab test","version":"1",
         "action":{"default_popup":"popup.html?source=toolbar#home"},"options_ui":{"page":"options.html?source=settings#general"},
         "permissions":["storage","declarativeNetRequestWithHostAccess"],"host_permissions":["http://127.0.0.1/*"],
         "declarative_net_request":{"rule_resources":[{"id":"local","enabled":true,"path":"rules.json"}]},
         "content_scripts":[{"matches":["http://127.0.0.1/*"],"js":["marker.js"],"run_at":"document_end"}]}
        """
        try Data(manifest.utf8).write(to: marker.appendingPathComponent("manifest.json"))
        let rules = """
        [{"id":1,"action":{"type":"block"},"condition":{"requestDomains":["127.0.0.1"],
          "urlFilter":"/blocked-probe|","resourceTypes":["xmlhttprequest"]}}]
        """
        try Data(rules.utf8).write(to: marker.appendingPathComponent("rules.json"))
        let content = """
        document.documentElement.dataset.labMarker = 'present';
        document.addEventListener('labSize', event => chrome.runtime.sendMessage({size: event.detail}));
        chrome.storage.onChanged.addListener(changes => {
            if (changes.redacted) document.documentElement.dataset.redacted = 'yes';
            if (changes.options) document.documentElement.dataset.options = changes.options.newValue;
            if (changes.viewport) document.documentElement.dataset.viewport = changes.viewport.newValue;
        });
        chrome.runtime.onMessage.addListener((message, sender, reply) => {
            if (message.url === location.href) document.documentElement.dataset.popupTarget = 'yes';
            reply();
        });
        """
        try Data(content.utf8).write(to: marker.appendingPathComponent("marker.js"))
        let script = """
        // A popup is not itself a tab. Extensions can use getCurrent to
        // choose between a sized toolbar layout and a full-tab interface.
        chrome.tabs.getCurrent(async tab => {
            if (tab === undefined && await chrome.tabs.getCurrent() === undefined)
                document.body.classList.add('popup');
        });
        window.addEventListener('resize', () => chrome.storage.local.set({viewport: innerWidth + 'x' + innerHeight}));
        chrome.runtime.onMessage.addListener(({size}, sender, reply) => {
            if (size) {
                document.body.style.width = size[0] + 'px';
                document.body.style.height = size[1] + 'px';
            }
            reply();
        });
        const port = Number(new URLSearchParams(location.search).get('port'));
        if (port > 0) {
            chrome.tabs.create({url: 'http://127.0.0.1:' + port + '/test-page'});
        } else if (location.search === '?source=toolbar' && location.hash === '#home') {
            // Exercise both callback and promise forms without the tabs permission.
            chrome.tabs.query({active: true, lastFocusedWindow: true, windowType: 'normal'}, async ([focused]) => {
                const [current] = await chrome.tabs.query({active: true, currentWindow: true, highlighted: true});
                if (!current?.active || !focused?.active || focused.id !== current.id || current.url !== focused.url) return;
                const [byID] = await chrome.tabs.query({active: true, windowId: chrome.windows.WINDOW_ID_CURRENT});
                if (byID?.id !== current.id || byID.url !== current.url) return;
                const excluded = await chrome.tabs.query({active: true, currentWindow: true, highlighted: false});
                if (excluded.length) return;
                if (current.url === undefined && current.title === undefined) {
                    await chrome.storage.local.set({redacted: current.id});
                    return;
                }
                if (!current.url?.startsWith('http://127.0.0.1:')) return;
                const actual = await chrome.tabs.get(current.id);
                await chrome.tabs.sendMessage(current.id, {url: actual.url});
            });
        }
        """
        try Data(script.utf8).write(to: marker.appendingPathComponent("popup.js"))
        let html = """
        <!doctype html><style>body { margin: 0; } .popup { width: 288px; height: 176px; }</style>
        <body>Test extension<script src=popup.js></script></body>
        """
        try Data(html.utf8).write(to: marker.appendingPathComponent("popup.html"))
        let options = "<!doctype html><title>Test options</title><script src=options.js></script>"
        let notify = """
        if (location.search === '?reload') chrome.runtime.reload();
        else chrome.storage.local.set({options: location.search + location.hash});
        """
        try Data(options.utf8).write(to: marker.appendingPathComponent("options.html"))
        try Data(notify.utf8).write(to: marker.appendingPathComponent("options.js"))
        return try ExtensionDiscovery.read(.folder(marker)).approval
    }
    #endif

    private let store: ChromiumProfile
    private let defaults: UserDefaults
    private let session: ExtensionStartup
    private(set) var approvals: [ExtensionApproval]
    private weak var active: BrowserView?
    private(set) var popup: ExtensionPopup?
    private(set) var developerMode = false
    private(set) var blockedByDeveloperMode: [ExtensionApproval] = []
    private var opening: (id: String, request: UUID)?
    private var stopped = false

    init(store: ChromiumProfile, defaults: UserDefaults, session: ExtensionStartup? = nil) {
        guard let session = session ?? Self.startup else { preconditionFailure("Chromium has not started") }
        self.store = store
        self.defaults = defaults
        self.session = session
        approvals = []
        refreshIfEnabled()
    }

    var actions: [ExtensionAction] { active == nil ? [] : session.actions }
    var library: ExtensionLibrary { session.library }
    var needsRestart: Bool { approvals.filter(\.enabled) != session.requested }

    func pendingChange(for record: ExtensionApproval) -> String? {
        let original = session.requested.first { $0.id == record.id }
        if !record.enabled { return original == nil ? nil : "Disables on restart" }
        guard let original else { return "Enables on restart" }
        return original == record ? nil : "Updates on restart"
    }

    // Activation is Chromium's per-profile decision, separate from the shared
    // installation switch. A running extension may reload itself at any time.
    func refreshDeveloperMode() {
        guard !stopped else { return }
        developerMode = store.extensionDeveloperMode
        let blocked = store.extensionsRequiringDeveloperMode(Array(session.identifiers.values))
        blockedByDeveloperMode = session.requested.filter { record in
            guard let id = session.identifiers[record.source] else { return false }
            return blocked.contains(id)
        }
    }

    func changeDeveloperMode(_ enabled: Bool) throws {
        guard !stopped else { throw WorkspaceError("The profile is closed.") }
        refreshDeveloperMode()
        guard enabled != developerMode else { return }
        guard !enabled || !blockedByDeveloperMode.isEmpty else {
            throw WorkspaceError("No installed extension requires Developer mode.")
        }
        guard store.changeExtensionDeveloperMode(enabled) else {
            throw WorkspaceError("Chromium could not change extension Developer mode for this profile.")
        }
        refreshDeveloperMode()
    }

    func optionsURL(for record: ExtensionApproval) -> String? {
        guard !stopped, store.isPersistent, approvals.contains(record), session.requested.contains(record) else { return nil }
        return session.options[record.source]
    }

    func showOptions(for record: ExtensionApproval) throws {
        refreshIfEnabled()
        refreshDeveloperMode()
        guard !blockedByDeveloperMode.contains(record) else {
            throw WorkspaceError("Chromium requires extension Developer mode for \"\(record.name)\" in this profile.")
        }
        guard let url = optionsURL(for: record), store.showOptions(url) else {
            throw WorkspaceError("Could not open options for \(record.name) in Chromium.")
        }
    }

    func issue(for record: ExtensionApproval) -> String? {
        session.requested.contains(record) ? session.issues[record.source] : nil
    }

    func shouldReview(_ candidate: ExtensionCandidate, replacing previous: ExtensionApproval) throws -> Bool {
        if try candidate.isUpdate(to: previous) { return true }
        // Disabled installations don't get a startup integrity check. Let the
        // same reviewed version restore a missing copy without enabling it.
        guard let snapshot = previous.snapshot, previous.digest == candidate.package.approval.digest else { return false }
        let manifest = library.location(snapshot).appendingPathComponent("manifest.json")
        return issue(for: previous) != nil || !FileManager.default.fileExists(atPath: manifest.path)
    }

    func approve(_ candidate: ExtensionCandidate, replacing previous: ExtensionApproval? = nil) throws {
        refreshIfEnabled()
        guard !stopped, approvals.first(where: { $0.id == candidate.id }) == previous else {
            throw WorkspaceError("The installed extension changed. Check for an update again.")
        }
        guard !approvals.contains(where: { $0.id != candidate.id && $0.digest == candidate.package.approval.digest }) else {
            throw WorkspaceError("This extension is already installed from another folder.")
        }
        if let previous, try !shouldReview(candidate, replacing: previous) {
            throw WorkspaceError("This version is already installed.")
        }
        let record = try library.install(candidate, replacing: previous)
        var next = approvals
        if let index = next.firstIndex(where: { $0.id == record.id }) { next[index] = record }
        else { next.append(record) }
        do { try save(next) }
        catch { library.discard(record.snapshot); throw error }
        library.discard(previous?.snapshot)
    }

    func setEnabled(_ enabled: Bool, for record: ExtensionApproval) throws {
        refreshIfEnabled()
        guard let index = approvals.firstIndex(of: record) else { throw WorkspaceError("Extension changed. Please try again.") }
        var next = approvals
        next[index].disabled = enabled ? nil : true
        try save(next)
    }

    func remove(_ record: ExtensionApproval) throws {
        refreshIfEnabled()
        guard approvals.contains(record) else { throw WorkspaceError("Extension changed. Please try again.") }
        try save(approvals.filter { $0.id != record.id })
        library.discard(record.snapshot)
    }

    private func save(_ next: [ExtensionApproval]) throws {
        guard !stopped else { throw WorkspaceError("The profile is closed.") }
        try ExtensionApproval.save(next, to: defaults)
        approvals = next
    }

    func focus(_ view: BrowserView?) {
        guard !stopped else { return }
        if view == nil || view !== active {
            opening = nil
            popup?.dismiss()
        }
        if view !== active { refreshIfEnabled() }
        active = view
    }

    func refreshIfEnabled() {
        guard !stopped else { return }
        approvals = ExtensionApproval.read(from: defaults).map { record in
            // Pre-manager approvals had no permission summary or version.
            guard record.version == nil, let original = session.requested.first(where: {
                $0.source == record.source && $0.digest == record.digest
            }) else { return record }
            var enriched = record
            enriched.version = original.version
            enriched.access = original.access
            return enriched
        }
    }

    func shutdown() {
        opening = nil
        popup?.dismiss()
        stopped = true
        active = nil
    }

    func performAction(_ id: String, onBlocked: () -> Void = {}) {
        guard let view = active, let parent = view.window, let action = actions.first(where: { $0.id == id }) else { return }
        if opening?.id == id {
            opening = nil
            return
        }
        if let popup {
            popup.dismiss()
            if popup.action.id == id { return }
        }
        refreshDeveloperMode()
        if blockedByDeveloperMode.contains(where: { session.identifiers[$0.source] == id }) {
            opening = nil
            return onBlocked()
        }
        let request = UUID()
        opening = (id, request)
        let show: (Int32?) -> Void = { [weak self, weak view, weak parent] tabID in
            guard let self, opening?.request == request else { return }
            opening = nil
            guard let view, view === active, let parent, view.window === parent, parent.isVisible else { return }
            popup = ExtensionPopup(action: action, store: store, parent: parent, tabID: tabID) { [weak self] in
                self?.popup = nil
            }
            if popup == nil {
                NSApp.presentError(WorkspaceError("Could not open \(action.name) in Chromium."))
            }
        }
        guard let bridge = session.tabBridge, view.url?.isWebAddress == true else { return show(nil) }
        let bridgeID = ExtensionDiscovery.identifier(for: Data(bridge.path.utf8))
        view.resolveExtensionTab(bridge: bridgeID, completion: show)
        // Restricted pages and unresponsive renderers must not strand the toolbar.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { show(nil) }
    }
}

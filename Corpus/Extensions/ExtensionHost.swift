import AppKit
import Observation

/// CEF reads --load-extension once, before the first profile or pane exists.
/// Keep that snapshot separate from edits to the next launch’s approvals.
struct ExtensionStartup {
    private(set) var paths: [String] = []
    private(set) var requested: [ExtensionApproval] = []
    private(set) var actions: [ExtensionAction] = []
    private(set) var issues: [ExtensionSource: String] = [:]

    static func prepare(root: URL, approvals: [ExtensionApproval]) throws -> Self {
        let files = FileManager.default
        let copies = root.appendingPathComponent("CorpusExtensions", isDirectory: true)
        // Chromium writes unpacked metadata. Never let it touch the bundle or
        // user-selected originals, or trust a copy left by a previous launch.
        if files.fileExists(atPath: copies.path) { try files.removeItem(at: copies) }
        var startup = Self(requested: approvals)
        guard !approvals.isEmpty else { return startup }
        try files.createDirectory(at: copies, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let directory = copies.resolvingSymlinksInPath()
        guard !directory.path.contains(",") else {
            for record in approvals {
                startup.issues[record.source] = "The Chromium data path contains a comma and cannot be used for extensions."
            }
            return startup
        }
        for approval in approvals {
            let staging = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                let package = try ExtensionDiscovery.read(approval.source, copyingTo: staging)
                guard package.approval == approval else {
                    throw WorkspaceError("Files changed. Review this extension again before it can load.")
                }
                // Only use our own computed digest as a path component. A new
                // keyless package gets a new Chromium origin and separate data.
                let destination = directory.appendingPathComponent(package.approval.digest, isDirectory: true)
                try files.moveItem(at: staging, to: destination)
                startup.paths.append(destination.path)
                if let action = ExtensionAction(package, directory: destination) { startup.actions.append(action) }
            } catch {
                try? files.removeItem(at: staging)
                startup.issues[approval.source] = error.localizedDescription
            }
        }
        return startup
    }
}

@MainActor @Observable
final class ExtensionHost {
    private static var startup = ExtensionStartup()
    #if PROTON_PASS_SMOKE
    static private(set) var markerPopup = ""
    #endif

    static func startupPaths(root: URL, defaults: UserDefaults, testing: Bool) throws -> [String] {
        startup = ExtensionStartup()
        let records: [ExtensionApproval]
        if testing {
            #if PROTON_PASS_SMOKE
            records = [.init(source: .protonPass, name: "Proton Pass", digest: ExtensionDiscovery.protonDigest)]
            #else
            records = []
            #endif
        } else {
            records = ExtensionApproval.read(from: defaults)
        }
        startup = try ExtensionStartup.prepare(root: root, approvals: records)
        #if PROTON_PASS_SMOKE
        if testing {
            // A harmless localhost-only marker checks *actual* renderer
            // injection and profile isolation, not just toolbar visibility.
            let marker = root.appendingPathComponent("Marker")
            try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
            let manifest = """
            {"manifest_version":3,"name":"CorpusLab test","version":"1",
             "content_scripts":[{"matches":["http://127.0.0.1/*"],"js":["marker.js"],"run_at":"document_end"}]}
            """
            try Data(manifest.utf8).write(to: marker.appendingPathComponent("manifest.json"))
            try Data("document.documentElement.dataset.labMarker = 'present'".utf8)
                .write(to: marker.appendingPathComponent("marker.js"))
            // Exercise the same Chrome API used by Proton to open its account
            // page, without accessing a real account or contacting Proton.
            let script = """
            const port = Number(location.search.slice(1));
            if (port > 0) chrome.tabs.create({url: 'http://127.0.0.1:' + port + '/test-account'});
            """
            try Data(script.utf8).write(to: marker.appendingPathComponent("popup.js"))
            try Data("<script src=popup.js></script>".utf8).write(to: marker.appendingPathComponent("popup.html"))
            let path = marker.resolvingSymlinksInPath().path
            let id = ExtensionDiscovery.identifier(for: Data(path.utf8))
            markerPopup = "chrome-extension://\(id)/popup.html"
            return startup.paths + [path]
        }
        #endif
        return startup.paths
    }

    private let store: ChromiumProfile
    private let defaults: UserDefaults
    private let session: ExtensionStartup
    private(set) var approvals: [ExtensionApproval]
    private weak var active: BrowserView?
    private(set) var popup: ExtensionPopup?
    private var stopped = false

    init(store: ChromiumProfile, defaults: UserDefaults) {
        self.store = store
        self.defaults = defaults
        session = Self.startup
        approvals = ExtensionApproval.read(from: defaults)
    }

    var actions: [ExtensionAction] { active == nil ? [] : session.actions }
    var needsRestart: Bool { approvals != session.requested }

    func issue(for record: ExtensionApproval) -> String? {
        session.requested.contains(record) ? session.issues[record.source] : nil
    }

    func approve(_ package: ExtensionPackage) throws {
        var next = approvals.filter { $0.source != package.id }
        guard !next.contains(where: { $0.digest == package.approval.digest }) else {
            throw WorkspaceError("This extension is already approved from another folder.")
        }
        next.append(package.approval)
        try ExtensionApproval.save(next, to: defaults)
        approvals = next
    }

    func disable(_ source: ExtensionSource) throws {
        let next = approvals.filter { $0.source != source }
        try ExtensionApproval.save(next, to: defaults)
        approvals = next
    }

    func focus(_ view: BrowserView?) {
        guard !stopped else { return }
        if view == nil || view !== active { popup?.dismiss() }
        if view !== active { refreshIfEnabled() }
        active = view
    }

    func refreshIfEnabled() {
        if !stopped { approvals = ExtensionApproval.read(from: defaults) }
    }

    func shutdown() {
        popup?.dismiss()
        stopped = true
        active = nil
    }

    func performAction(_ id: String) {
        guard let parent = active?.window, let action = actions.first(where: { $0.id == id }) else { return }
        if let popup {
            popup.dismiss()
            if popup.action.id == id { return }
        }
        popup = ExtensionPopup(action: action, store: store, parent: parent) { [weak self] in self?.popup = nil }
        if popup == nil {
            NSApp.presentError(WorkspaceError("Could not open \(action.name) in Chromium."))
        }
    }
}

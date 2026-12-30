import XCTest
@testable import Corpus

/// Fixtures exercise the startup boundary without running an extension or
/// changing the Chromium process already hosting these tests.
final class WebExtensionProbeTests: XCTestCase {
    private let files = FileManager.default
    private let suite = UUID().uuidString
    private var root: URL { URL.temporaryDirectory.appendingPathComponent(suite, isDirectory: true) }
    private var source: URL { root.appendingPathComponent("Source, with comma", isDirectory: true) }
    private var cef: URL { root.appendingPathComponent("CEF", isDirectory: true) }

    override func setUpWithError() throws {
        try files.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = #"{"manifest_version":3,"name":"Example","version":"1","action":{"default_popup":"popup.html"}}"#
        try Data(manifest.utf8).write(to: source.appendingPathComponent("manifest.json"))
        try Data("<title>Example</title>".utf8).write(to: source.appendingPathComponent("popup.html"))
    }

    override func tearDownWithError() throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try files.removeItem(at: root)
    }

    @MainActor
    func testToolbarPopupFitsTheToolbarDisplay() {
        let screen = CGRect(x: -1280, y: 120, width: 1280, height: 900)
        let size = CGSize(width: 800, height: 600)
        let anchor = CGRect(x: -720, y: 950, width: 28, height: 24)
        let centered = ExtensionPopup.frame(below: anchor, size: size, screen: screen)
        XCTAssertEqual(centered.midX, anchor.midX)
        XCTAssertEqual(centered.maxY, anchor.minY - 6)
        for corner in [CGPoint(x: -1280, y: 120), CGPoint(x: -28, y: 996)] {
            let item = CGRect(origin: corner, size: anchor.size)
            let frame = ExtensionPopup.frame(below: item, size: size, screen: screen)
            XCTAssertTrue(screen.insetBy(dx: 6, dy: 6).contains(frame))
            XCTAssertEqual(frame.size, size)
        }
        let compact = CGRect(x: 0, y: 0, width: 440, height: 600)
        XCTAssertEqual(ExtensionPopup.frame(below: anchor, size: size, screen: compact), compact.insetBy(dx: 6, dy: 6))
    }

    func testObsoleteSourcesDoNotHideOtherInstallations() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = try ExtensionDiscovery.read(.folder(source)).approval
        let store = ExtensionApproval(source: .webStore(String(repeating: "b", count: 32)),
                                      name: "Test", digest: "digest", disabled: true)
        let encoded = try JSONEncoder().encode([folder, store])
        var entries = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        entries.insert(["source": ["retired": [:]], "name": "Old", "digest": "old"], at: 1)
        defaults.set(try JSONSerialization.data(withJSONObject: entries), forKey: "ChromiumExtensions.approvals.v1")
        let records = ExtensionApproval.read(from: defaults)
        XCTAssertEqual(records, [folder, store])
        let startup = try ExtensionStartup.prepare(root: cef, approvals: records)
        XCTAssertEqual(startup.requested, [folder])
        XCTAssertEqual(startup.actions.map(\.name), ["Example"])
    }

    @MainActor
    func testApprovalIsExplicitForRegularProfilesAndDeferredUntilRestart() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let package = try ExtensionDiscovery.read(.folder(source))
        let id = BrowserProfile.standard.id
        defaults.set(try JSONEncoder().encode([package.approval]), forKey: "WebExtensions.approvals.v1.\(id.uuidString)")
        let context = BrowserContext(.standard, extensionDefaults: defaults)
        XCTAssertNotNil(context.extensions)
        let host = ExtensionHost(store: context.store, defaults: defaults, session: try ExtensionStartup.prepare(root: cef, approvals: []))
        defer { host.shutdown() }
        XCTAssertTrue(host.approvals.isEmpty)
        XCTAssertTrue(try ExtensionStartup.prepare(root: cef, approvals: host.approvals).paths.isEmpty)
        XCTAssertNil(BrowserContext(.ephemeral, extensionDefaults: defaults).extensions)
        let other = BrowserProfile(id: UUID(), name: "Other")
        XCTAssertNotNil(BrowserContext(other, extensionDefaults: defaults).extensions)
        let candidate = try await host.library.review(.folder(source))
        try host.approve(candidate)
        XCTAssertTrue(host.needsRestart)
        XCTAssertEqual(host.pendingChange(for: try XCTUnwrap(host.approvals.first)), "Enables on restart")
        XCTAssertTrue(host.actions.isEmpty)
        let startup = try ExtensionStartup.prepare(root: cef, approvals: ExtensionApproval.read(from: defaults))
        XCTAssertEqual(startup.paths.count, 1)
        XCTAssertTrue(startup.issues.isEmpty)
        let path = try XCTUnwrap(startup.paths.first)
        XCTAssertTrue(path.hasPrefix(cef.resolvingSymlinksInPath().path + "/"))
        XCTAssertFalse(path.contains(","))
        let action = try XCTUnwrap(startup.actions.first)
        XCTAssertEqual(action.name, "Example")
        XCTAssertEqual(action.id.count, 32)
        XCTAssertEqual(action.url, "chrome-extension://\(action.id)/popup.html")
        let installed = try XCTUnwrap(host.approvals.first)
        try host.setEnabled(false, for: installed)
        XCTAssertFalse(try XCTUnwrap(host.approvals.first).enabled)
        XCTAssertFalse(host.needsRestart, "Canceling a pending activation should not require restart")
        XCTAssertTrue(files.fileExists(atPath: path), "Disabling must leave this process’s copy intact")
        let next = try ExtensionStartup.prepare(root: cef, approvals: ExtensionApproval.read(from: defaults))
        XCTAssertTrue(next.paths.isEmpty)
        XCTAssertFalse(files.fileExists(atPath: path))
        try host.remove(try XCTUnwrap(host.approvals.first))
    }

    @MainActor
    func testOptionsWithoutPopupAreScopedToTheApprovedStartupVersion() throws {
        let manifest = """
        {"manifest_version":3,"name":"Example","version":"1","options_ui":{"page":"/popup.html?from=manager#view"}}
        """
        try Data(manifest.utf8).write(to: source.appendingPathComponent("manifest.json"))
        let record = try ExtensionDiscovery.read(.folder(source)).approval
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try ExtensionApproval.save([record], to: defaults)
        let startup = try ExtensionStartup.prepare(root: cef, approvals: [record])
        XCTAssertTrue(startup.actions.isEmpty)
        XCTAssertNil(startup.tabBridge)
        let path = try XCTUnwrap(startup.paths.first)
        let id = ExtensionDiscovery.identifier(for: Data(path.utf8))
        let url = "chrome-extension://\(id)/popup.html?from=manager#view"
        let standard = ExtensionHost(store: BrowserContext(.standard).store, defaults: defaults, session: startup)
        let work = ExtensionHost(store: BrowserContext(BrowserProfile(id: UUID(), name: "Work")).store,
                                 defaults: defaults, session: startup)
        defer { standard.shutdown(); work.shutdown() }
        XCTAssertEqual(standard.optionsURL(for: record), url)
        XCTAssertEqual(work.optionsURL(for: record), url)
        try standard.setEnabled(false, for: record)
        let disabled = try XCTUnwrap(standard.approvals.first)
        XCTAssertEqual(standard.pendingChange(for: disabled), "Disables on restart")
        XCTAssertNil(standard.optionsURL(for: disabled))
        XCTAssertThrowsError(try work.showOptions(for: record), "A stale profile cannot launch a disabled installation")
        XCTAssertEqual(work.approvals, [disabled])
        try work.setEnabled(true, for: disabled)
        XCTAssertFalse(work.needsRestart)
        XCTAssertEqual(work.optionsURL(for: record), url)
        try work.remove(record)
        XCTAssertTrue(work.needsRestart)
        XCTAssertNil(work.optionsURL(for: record))
        XCTAssertTrue(files.fileExists(atPath: path))
    }

    @MainActor
    func testMissingDisabledSnapshotCanBeRepairedWithoutEnablingIt() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let library = ExtensionLibrary(root: cef)
        let candidate = try await library.review(.folder(source))
        var record = try library.install(candidate, replacing: nil)
        record.disabled = true
        try ExtensionApproval.save([record], to: defaults)
        let startup = try ExtensionStartup.prepare(root: cef, approvals: [record])
        let host = ExtensionHost(store: BrowserContext(.standard).store, defaults: defaults, session: startup)
        defer { host.shutdown() }
        let repair = try await library.review(record.source)
        XCTAssertFalse(try host.shouldReview(repair, replacing: record))
        library.discard(record.snapshot)
        XCTAssertTrue(try host.shouldReview(repair, replacing: record))
        try host.approve(repair, replacing: record)
        let restored = try XCTUnwrap(host.approvals.first)
        XCTAssertNotEqual(restored.snapshot, record.snapshot)
        XCTAssertEqual(restored.folderOrigin, record.folderOrigin)
        XCTAssertFalse(restored.enabled)
        XCTAssertFalse(host.needsRestart)
        try host.setEnabled(true, for: restored)
        XCTAssertEqual(try ExtensionStartup.prepare(root: cef, approvals: host.approvals).paths.count, 1)
    }

    @MainActor
    func testUpdateKeepsIdentityAndOnlyChangesTheNextLaunch() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let session = try ExtensionStartup.prepare(root: cef, approvals: [])
        let host = ExtensionHost(store: BrowserContext(.standard).store, defaults: defaults, session: session)
        defer { host.shutdown() }
        let folder = ExtensionSource.folder(source)
        let first = try await host.library.review(folder)
        try host.approve(first)
        let old = try XCTUnwrap(host.approvals.first)
        let stored = host.library.location(try XCTUnwrap(old.snapshot))
        let v1 = try ExtensionStartup.prepare(root: cef, approvals: [old])
        let runtime = URL(fileURLWithPath: try XCTUnwrap(v1.paths.first))
        let popup = source.appendingPathComponent("popup.html")
        try Data("changed".utf8).write(to: popup)
        let manifest = #"{"manifest_version":3,"name":"Example","version":"2","permissions":["history"],"action":{"default_popup":"popup.html"}}"#
        try Data(manifest.utf8).write(to: source.appendingPathComponent("manifest.json"))

        // Cancel a review. Neither the saved package nor the startup copy changes.
        var canceled: ExtensionCandidate? = try await host.library.review(folder)
        let scratch = try XCTUnwrap(canceled?.draft.directory)
        canceled = nil
        XCTAssertFalse(files.fileExists(atPath: scratch.path))
        XCTAssertEqual(ExtensionApproval.read(from: defaults), [old])
        XCTAssertEqual(try ExtensionStartup.prepare(root: cef, approvals: [old]).paths, v1.paths)
        let update = try await host.library.review(folder)
        XCTAssertTrue(try update.isUpdate(to: old))
        XCTAssertEqual(update.package.approval.access, ["Permission: history"])
        try Data("unreviewed".utf8).write(to: popup)
        try host.approve(update, replacing: old)
        let installed = try XCTUnwrap(host.approvals.first)
        XCTAssertEqual(installed.version, "2")
        XCTAssertFalse(files.fileExists(atPath: stored.path))
        XCTAssertEqual(try String(contentsOf: runtime.appendingPathComponent("popup.html"), encoding: .utf8), "<title>Example</title>")
        let v2 = try ExtensionStartup.prepare(root: cef, approvals: ExtensionApproval.read(from: defaults))
        XCTAssertEqual(v2.paths, v1.paths)
        XCTAssertEqual(v2.actions.first?.id, v1.actions.first?.id)
        XCTAssertEqual(try String(contentsOf: runtime.appendingPathComponent("popup.html"), encoding: .utf8), "changed")

        let updated = host.library.location(try XCTUnwrap(installed.snapshot))
        try Data().write(to: updated.appendingPathComponent("extra"))
        let invalid = try ExtensionStartup.prepare(root: cef, approvals: host.approvals)
        XCTAssertTrue(invalid.paths.isEmpty)
        XCTAssertNotNil(invalid.issues[folder])
        let repairHost = ExtensionHost(store: BrowserContext(.standard).store, defaults: defaults, session: invalid)
        defer { repairHost.shutdown() }
        try Data("changed".utf8).write(to: popup)
        let repair = try await repairHost.library.review(folder)
        XCTAssertTrue(try repairHost.shouldReview(repair, replacing: installed))
        try repairHost.approve(repair, replacing: installed)
        XCTAssertFalse(files.fileExists(atPath: updated.path))
        let replacement = try XCTUnwrap(repairHost.approvals.first)
        let repaired = try ExtensionStartup.prepare(root: cef, approvals: [replacement])
        XCTAssertEqual(repaired.paths, v1.paths)
        try repairHost.remove(replacement)
        XCTAssertTrue(ExtensionApproval.read(from: defaults).isEmpty)
        let removed = host.library.location(try XCTUnwrap(replacement.snapshot))
        XCTAssertFalse(files.fileExists(atPath: removed.path))
        XCTAssertTrue(files.fileExists(atPath: popup.path))
    }

    @MainActor
    func testPreManagerApprovalsKeepTheirOriginalPathOnUpdate() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let sourceID = ExtensionSource.folder(source)
        let original = try ExtensionDiscovery.read(sourceID)
        let legacy = ExtensionApproval(source: sourceID, name: original.approval.name, digest: original.approval.digest)
        try ExtensionApproval.save([legacy], to: defaults)
        let startup = try ExtensionStartup.prepare(root: cef, approvals: [legacy])
        let host = ExtensionHost(store: BrowserContext(.standard).store, defaults: defaults, session: startup)
        defer { host.shutdown() }
        XCTAssertFalse(host.needsRestart)
        let current = try XCTUnwrap(host.approvals.first)
        XCTAssertEqual(current.version, "1")
        XCTAssertNil(host.pendingChange(for: current))
        try Data("New contents".utf8).write(to: source.appendingPathComponent("popup.html"))
        let candidate = try await host.library.review(sourceID)
        try host.approve(candidate, replacing: current)
        XCTAssertTrue(host.needsRestart)
        XCTAssertEqual(host.pendingChange(for: try XCTUnwrap(host.approvals.first)), "Updates on restart")
        let next = try ExtensionStartup.prepare(root: cef, approvals: host.approvals)
        XCTAssertEqual(next.paths, startup.paths)
        XCTAssertEqual(next.actions.first?.id, startup.actions.first?.id)
    }

    func testTabAdapterIsStagedOnlyForApprovedPopups() throws {
        let popup = try ExtensionDiscovery.read(.folder(source)).approval
        let enabled = try ExtensionStartup.prepare(root: cef, approvals: [popup])
        let bridge = try XCTUnwrap(enabled.tabBridge)
        XCTAssertFalse(enabled.paths.contains(bridge.path))
        XCTAssertEqual(enabled.requested, [popup])
        let manifest = try Data(contentsOf: bridge.appendingPathComponent("manifest.json"))
        let adapter = try JSONDecoder().decode(ExtensionManifest.self, from: manifest)
        XCTAssertNil(adapter.permissions)
        XCTAssertNil(adapter.hostPermissions)
        XCTAssertNil(adapter.externallyConnectable)
        XCTAssertEqual(adapter.contentScripts?.first?.matches, ["http://*/*", "https://*/*"])

        var disabled = popup
        disabled.disabled = true
        XCTAssertNil(try ExtensionStartup.prepare(root: cef, approvals: [disabled]).tabBridge)
        XCTAssertFalse(files.fileExists(atPath: bridge.path))

        try Data(#"{"manifest_version":3,"name":"No popup","version":"1"}"#.utf8)
            .write(to: source.appendingPathComponent("manifest.json"))
        let background = try ExtensionDiscovery.read(.folder(source)).approval
        let withoutPopup = try ExtensionStartup.prepare(root: cef, approvals: [background])
        XCTAssertEqual(withoutPopup.paths.count, 1)
        XCTAssertNil(withoutPopup.tabBridge)
    }

    func testCopiesAreRebuiltAndChangesFailClosedWithoutMutatingSource() throws {
        let approval = try ExtensionDiscovery.read(.folder(source)).approval
        let first = try ExtensionStartup.prepare(root: cef, approvals: [approval])
        let copy = URL(fileURLWithPath: try XCTUnwrap(first.paths.first))
        let extra = copy.appendingPathComponent(".extra")
        try Data().write(to: extra)
        XCTAssertFalse(files.fileExists(atPath: source.appendingPathComponent(".extra").path))
        let second = try ExtensionStartup.prepare(root: cef, approvals: [approval])
        XCTAssertEqual(first.paths, second.paths)
        XCTAssertFalse(files.fileExists(atPath: extra.path))
        try Data().write(to: source.appendingPathComponent(".extra"))
        let changed = try ExtensionStartup.prepare(root: cef, approvals: [approval])
        XCTAssertTrue(changed.paths.isEmpty)
        XCTAssertTrue(changed.actions.isEmpty)
        XCTAssertNotNil(changed.issues[approval.source])
        XCTAssertFalse(files.fileExists(atPath: copy.path))
        let rejected = try ExtensionStartup.prepare(root: root.appendingPathComponent("bad,path"), approvals: [approval])
        XCTAssertTrue(rejected.paths.isEmpty)
        XCTAssertTrue(rejected.issues[approval.source]?.contains("comma") == true)
    }

    #if !EXTENSION_SMOKE
    @MainActor
    func testOrdinaryHostedTestsIgnorePersistedGrants() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try ExtensionApproval.save([ExtensionDiscovery.read(.folder(source)).approval], to: defaults)
        XCTAssertTrue(try ExtensionHost.startupPaths(root: cef, defaults: defaults, testing: true).isEmpty)
    }
    #endif
}

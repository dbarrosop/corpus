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
        let size = CGSize(width: 600, height: 430)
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
    }

    @MainActor
    func testApprovalIsExplicitForRegularProfilesAndDeferredUntilRestart() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let package = try ExtensionDiscovery.read(.folder(source))
        let id = BrowserProfile.standard.id
        defaults.set(try JSONEncoder().encode([package.approval]), forKey: "WebExtensions.approvals.v1.\(id.uuidString)")
        let host = try XCTUnwrap(BrowserContext(.standard, extensionDefaults: defaults).extensions)
        defer { host.shutdown() }
        XCTAssertTrue(host.approvals.isEmpty)
        XCTAssertTrue(try ExtensionStartup.prepare(root: cef, approvals: host.approvals).paths.isEmpty)
        XCTAssertNil(BrowserContext(.ephemeral, extensionDefaults: defaults).extensions)
        let other = BrowserProfile(id: UUID(), name: "Other")
        XCTAssertNotNil(BrowserContext(other, extensionDefaults: defaults).extensions)
        try host.approve(package)
        XCTAssertTrue(host.needsRestart)
        XCTAssertTrue(host.actions.isEmpty)
        let startup = try ExtensionStartup.prepare(root: cef, approvals: ExtensionApproval.read(from: defaults))
        XCTAssertEqual(startup.paths.count, 1)
        XCTAssertTrue(startup.issues.isEmpty)
        let path = try XCTUnwrap(startup.paths.first)
        XCTAssertTrue(path.hasPrefix(cef.resolvingSymlinksInPath().path + "/"))
        XCTAssertFalse(path.contains(","))
        let action = try XCTUnwrap(startup.actions.first)
        XCTAssertFalse(action.isProtonPass)
        XCTAssertEqual(action.id.count, 32)
        XCTAssertEqual(action.url, "chrome-extension://\(action.id)/popup.html")
        try host.disable(package.id)
        XCTAssertTrue(files.fileExists(atPath: path), "Disabling must leave this process’s copy intact")
        let next = try ExtensionStartup.prepare(root: cef, approvals: ExtensionApproval.read(from: defaults))
        XCTAssertTrue(next.paths.isEmpty)
        XCTAssertFalse(files.fileExists(atPath: path))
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

    #if !PROTON_PASS_SMOKE
    @MainActor
    func testOrdinaryHostedTestsIgnorePersistedGrants() throws {
        guard ProcessInfo.processInfo.environment["CORPUS_TEST_PASS"] != "1" else { throw XCTSkip() }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try ExtensionApproval.save([ExtensionDiscovery.read(.folder(source)).approval], to: defaults)
        XCTAssertTrue(try ExtensionHost.startupPaths(root: cef, defaults: defaults, testing: true).isEmpty)
    }
    #endif
}

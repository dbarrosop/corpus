import XCTest
@testable import Corpus

final class ExtensionDiscoveryTests: XCTestCase {
    func testScanOnlySafariWebExtensionsAndRejectUnsignedCode() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        let plugins = root.appendingPathComponent("Utilities/Example.app/Contents/PlugIns", isDirectory: true)
        func add(_ name: String, _ point: String) throws -> URL {
            let bundle = plugins.appendingPathComponent(name + ".appex", isDirectory: true)
            let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
            try files.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist: [String: Any] = ["NSExtension": ["NSExtensionPointIdentifier": point],
                                       "CFBundleIdentifier": "example." + name, "CFBundleVersion": "1"]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            return bundle
        }
        let web = try add("Web", "com.apple.Safari.web-extension")
        _ = try add("Legacy", "com.apple.Safari.extension")
        _ = try add("Blocker", "com.apple.Safari.content-blocker")
        try files.createSymbolicLink(at: plugins.appendingPathComponent("Link.appex"), withDestinationURL: web)
        let matches = ExtensionDiscovery.candidates(in: [root, root])
        XCTAssertEqual(matches.map(\.path), [web.resolvingSymlinksInPath().path])
        XCTAssertNil(ExtensionDiscovery.verify(try XCTUnwrap(matches.first)))
    }

    @MainActor
    func testProfileApprovalAndUpgradeRules() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = UUID()
        let access = ExtensionAccess(permissions: ["storage"], sites: ["https://example.org/*"], features: [])
        let approval = ExtensionApproval(identifier: "org.example.addon", team: "A", build: "9", access: access, origin: UUID())
        let approvals = ExtensionApprovals(profile: profile, defaults: defaults)
        approvals.save(approval)
        XCTAssertFalse(ExtensionApprovals(profile: UUID(), defaults: defaults).hasEnabled)
        let restored = ExtensionApprovals(profile: profile, defaults: defaults)
        XCTAssertEqual(restored.records[approval.identifier], approval)
        func update(team: String = "A", build: String = "10") -> ExtensionInstallation {
            ExtensionInstallation(url: .temporaryDirectory, identifier: approval.identifier, team: team, codeHash: Data(), build: build)
        }
        XCTAssertTrue(approval.permits(update(), access: access))
        XCTAssertFalse(approval.permits(update(team: "B"), access: access))
        XCTAssertFalse(approval.permits(update(build: "8"), access: access))
        XCTAssertFalse(approval.permits(update(), access: .init(permissions: ["cookies"], sites: [], features: [])))
        XCTAssertFalse(approval.permits(update(), access: .init(permissions: [], sites: ["<all_urls>"], features: [])))
        XCTAssertFalse(approval.permits(update(), access: .init(permissions: [], sites: [], features: ["Background"])))
        restored.disable(approval.identifier)
        XCTAssertFalse(ExtensionApprovals(profile: profile, defaults: defaults).hasEnabled)
    }
}

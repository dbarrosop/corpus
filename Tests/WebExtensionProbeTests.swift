import WebKit
import XCTest
@testable import Corpus

/// Feasibility probe only. No extension loader ships in the application.
final class WebExtensionProbeTests: XCTestCase {
    @MainActor
    func testIsolatedManifestAndContextLifecycle() async throws {
        guard #available(macOS 15.4, *) else { throw XCTSkip("WKWebExtension needs macOS 15.4") }
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = """
        {"manifest_version":3,"name":"Corpus API probe","version":"1.0",
         "description":"Local hosted test","permissions":["storage"],
         "optional_host_permissions":["https://example.invalid/*"]}
        """
        try Data(manifest.utf8).write(to: root.appendingPathComponent("manifest.json"))
        let bundle = try await WKWebExtension(resourceBaseURL: root)
        XCTAssertEqual(bundle.manifestVersion, 3)
        XCTAssertEqual(bundle.displayName, "Corpus API probe")
        XCTAssertTrue(bundle.requestedPermissions.contains(.storage))
        XCTAssertEqual(bundle.optionalPermissionMatchPatterns.count, 1)
        XCTAssertFalse(bundle.hasBackgroundContent)
        XCTAssertFalse(bundle.hasInjectedContent)

        let config = WKWebExtensionController.Configuration.nonPersistent()
        config.defaultWebsiteDataStore = .nonPersistent()
        XCTAssertFalse(config.isPersistent)
        let controller = WKWebExtensionController(configuration: config)
        let context = WKWebExtensionContext(for: bundle)
        context.hasAccessToPrivateData = false
        try controller.load(context)
        XCTAssertTrue(context.isLoaded)
        XCTAssertTrue(controller.extensionContext(for: context.baseURL) === context)
        XCTAssertFalse(context.hasAccessToPrivateData)
        XCTAssertTrue(context.currentPermissionMatchPatterns.isEmpty)
        let other = WKWebExtensionController(configuration: .nonPersistent())
        XCTAssertNil(other.extensionContext(for: context.baseURL))
        XCTAssertNil(BrowserContext(.ephemeral).configuration().webExtensionController)
        try controller.unload(context)
        XCTAssertFalse(context.isLoaded)
        XCTAssertTrue(controller.extensionContexts.isEmpty)
    }
}

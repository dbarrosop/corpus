import WebKit
import XCTest
@testable import Corpus

/// Local fixtures only; hosted tests do not inspect or run the user's installed extensions.
final class WebExtensionProbeTests: XCTestCase {
    @MainActor
    func testDefaultSessionStartupWithExtensionHost() throws {
        guard #available(macOS 15.4, *) else { throw XCTSkip("WKWebExtension needs macOS 15.4") }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Hosted tests skip AppDelegate. Exercise the first pane with the
        // real default profile and extension hosting on, even with no grants.
        let model = WorkspaceController(session: Session(), extensionDefaults: defaults)
        defer { model.shutdown() }
        model.showSelection()
        XCTAssertEqual(model.profile.id, BrowserProfile.standard.id)
        let view = try XCTUnwrap(model.browser?.webView)
        let controller = try XCTUnwrap(view.configuration.webExtensionController)
        XCTAssertTrue(controller.configuration.isPersistent)
        XCTAssertNil(controller.configuration.identifier)
        XCTAssertTrue(controller.configuration.defaultWebsiteDataStore === view.configuration.websiteDataStore)
        XCTAssertTrue(controller.extensionContexts.isEmpty)

        model.createProfile("Separate")
        let other = try XCTUnwrap(model.browser?.webView.configuration.webExtensionController)
        XCTAssertTrue(other !== controller)
        XCTAssertEqual(other.configuration.identifier, model.profile.id)
        model.activateProfile(.ephemeral)
        let privateView = try XCTUnwrap(model.browser?.webView)
        XCTAssertNil(privateView.configuration.webExtensionController)
    }

    @MainActor
    func testOptionsStorageAndActionsFollowProfile() async throws {
        guard #available(macOS 15.4, *) else { throw XCTSkip("WKWebExtension needs macOS 15.4") }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = URL.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let manifest = """
        {"manifest_version":3,"name":"Fixture","version":"1.0","description":"Profile test",
         "permissions":["storage"], "optional_permissions":["nativeMessaging"], "action":{"default_title":"Fixture action"},
         "options_ui":{"page":"options.html","open_in_tab":true}}
        """
        try Data(manifest.utf8).write(to: root.appendingPathComponent("manifest.json"))
        try Data("<title>Fixture Options</title>".utf8).write(to: root.appendingPathComponent("options.html"))
        let bundle = try await WKWebExtension(resourceBaseURL: root)
        let install = ExtensionInstallation(url: root, identifier: "local.options", team: "A", codeHash: Data([1]), build: "1")
        let fixture = try ExtensionPackage(installation: install, bundle: bundle)
        var session = Session()
        let profile = BrowserProfile(id: UUID(), name: "Fixture profile")
        session.savedProfiles = session.profiles + [profile]
        session.workspace.profileID = profile.id
        ExtensionApprovals(profile: profile.id, defaults: defaults).save(fixture.approval(previous: nil))
        let model = WorkspaceController(session: session, extensionDefaults: defaults)
        let controller = WorkspaceWindowController(model: model)
        model.showSelection()
        let host = try XCTUnwrap(model.browser?.context.extensions as? ExtensionHost)
        host.reconcile([fixture], issues: [])
        let menu = try XCTUnwrap(controller.makeMenu().item(withTitle: "Extensions")?.submenu)
        controller.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items.first?.representedObject as? String, fixture.id)
        XCTAssertTrue(host.controller.configuration.isPersistent)

        func options(_ host: ExtensionHost) async throws -> WKWebView {
            host.showOptions(fixture.id)
            let view = try XCTUnwrap(host.optionsPanel?.contentView as? WKWebView)
            for _ in 0..<150 where view.title != "Fixture Options" {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(view.title, "Fixture Options")
            return view
        }
        let view = try await options(host)
        let denied = try await view.evaluateJavaScript("""
            typeof browser.runtime.sendNativeMessage === 'undefined' && typeof browser.runtime.connectNative === 'undefined'
            """)
        XCTAssertEqual(denied as? Bool, true)
        _ = try await view.callAsyncJavaScript("await browser.storage.local.set({color:'blue'}); return true",
                                               arguments: [:], in: nil, contentWorld: .page)
        let oldOrigin = host.loaded[fixture.id]?.baseURL
        model.createProfile("Isolated")
        let other = try XCTUnwrap(model.browser?.context.extensions as? ExtensionHost)
        XCTAssertTrue(other !== host)
        XCTAssertNil(host.window.active)
        XCTAssertNil(host.optionsPanel)
        other.reconcile([fixture], issues: [])
        XCTAssertTrue(other.loaded.isEmpty)
        controller.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items.map(\.title), ["Manage Extensions…"])
        XCTAssertNil(other.controller.extensionContext(for: try XCTUnwrap(oldOrigin)))
        model.activateProfile(profile)
        XCTAssertTrue(host.window.active?.view === model.browser?.webView)
        model.shutdown()

        let restored = BrowserContext(profile, extensionDefaults: defaults)
        let next = try XCTUnwrap(restored.extensions as? ExtensionHost)
        defer { next.shutdown() }
        next.reconcile([fixture], issues: [])
        XCTAssertEqual(next.loaded[fixture.id]?.baseURL, oldOrigin)
        let reopened = try await options(next)
        let color = try await reopened.callAsyncJavaScript("return (await browser.storage.local.get('color')).color",
                                                          arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(color as? String, "blue")
        let types = WKWebExtensionController.allExtensionDataTypes
        let context = try XCTUnwrap(next.loaded[fixture.id])
        if let record = await next.controller.dataRecord(ofTypes: types, for: context) {
            await next.controller.removeData(ofTypes: types, from: [record])
        }
    }

    @MainActor
    func testProtonPassRequiresBothSigningIdentifiersAndProfileApproval() async throws {
        guard #available(macOS 15.4, *) else { throw XCTSkip("WKWebExtension needs macOS 15.4") }
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = """
        {"manifest_version":3,"name":"Companion","description":"Native test","version":"1.0","permissions":["nativeMessaging"]}
        """
        try Data(manifest.utf8).write(to: root.appendingPathComponent("manifest.json"))
        let bundle = try await WKWebExtension(resourceBaseURL: root)
        let proton = "me.proton.pass.catalyst.safari-extension"
        func fixture(_ id: String, _ team: String) throws -> ExtensionPackage {
            let installation = ExtensionInstallation(url: root, identifier: id, team: team, codeHash: Data([1]), build: "1")
            return try ExtensionPackage(installation: installation, bundle: bundle)
        }
        XCTAssertThrowsError(try fixture("local.native", "A"))
        XCTAssertThrowsError(try fixture("local.native", "2SB5Z68H26"))
        XCTAssertThrowsError(try fixture(proton, "A"))
        let package = try fixture(proton, "2SB5Z68H26")
        XCTAssertTrue(package.installation.isProtonPass)
        XCTAssertFalse(package.access.permissions.contains("nativeMessaging"))
        XCTAssertFalse(package.permissions.contains(.nativeMessaging))
        XCTAssertTrue(package.access.features.contains { $0.contains("passkeys") })
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = BrowserProfile(id: UUID(), name: "Fixture")
        let unapproved = try XCTUnwrap(BrowserContext(profile, extensionDefaults: defaults).extensions as? ExtensionHost)
        unapproved.reconcile([package], issues: [])
        XCTAssertTrue(unapproved.loaded.isEmpty)
        do {
            try await unapproved.enable(package)
            XCTFail("The synthetic package must not pass signature revalidation.")
        } catch { XCTAssertTrue(unapproved.loaded.isEmpty) }
        unapproved.shutdown()

        // Exercise the trusted side of the discovery boundary with a local
        // manifest. This has no native handler and sends no native messages.
        ExtensionApprovals(profile: profile.id, defaults: defaults).save(package.approval(previous: nil))
        let host = try XCTUnwrap(BrowserContext(profile, extensionDefaults: defaults).extensions as? ExtensionHost)
        defer { host.shutdown() }
        host.reconcile([package], issues: [])
        let loaded = try XCTUnwrap(host.loaded[proton])
        XCTAssertFalse(loaded.hasPermission(.nativeMessaging))
        XCTAssertFalse(loaded.hasAccessToPrivateData)
        XCTAssertTrue(loaded.unsupportedAPIs.contains("browser.runtime.sendNativeMessage"))
        let delegate: any WKWebExtensionControllerDelegate = host
        XCTAssertTrue(delegate.responds(to: #selector(WKWebExtensionControllerDelegate.webExtensionController(_:sendMessage:toApplicationWithIdentifier:for:replyHandler:))))
        XCTAssertTrue(delegate.responds(to: #selector(WKWebExtensionControllerDelegate.webExtensionController(_:connectUsing:for:completionHandler:))))
        try host.disable(proton)
        XCTAssertFalse(loaded.hasPermission(.nativeMessaging))
        XCTAssertFalse(loaded.isLoaded)
    }

    @MainActor
    func testProtonAccountTabDestinations() throws {
        guard #available(macOS 15.4, *) else { throw XCTSkip("WKWebExtension needs macOS 15.4") }
        XCTAssertTrue(ExtensionHost.isProtonAccountURL(try XCTUnwrap(URL(string: "https://account.proton.me/authorize?x=1"))))
        for value in ["https://account.proton.me.evil.test/", "http://account.proton.me/",
                      "https://user@account.proton.me/", "https://account.proton.me:123/", "file:///tmp/login"] {
            XCTAssertFalse(ExtensionHost.isProtonAccountURL(try XCTUnwrap(URL(string: value))), value)
        }
    }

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

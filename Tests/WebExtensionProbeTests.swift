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
        XCTAssertTrue(fixture.messagingSites.isEmpty)
        // Simulate a pre-messaging approval and its existing storage key.
        let legacy = ExtensionApproval(identifier: fixture.id, team: install.team, build: install.build,
                                       access: fixture.access, origin: UUID())
        var session = Session()
        let profile = BrowserProfile(id: UUID(), name: "Fixture profile")
        session.savedProfiles = session.profiles + [profile]
        session.workspace.profileID = profile.id
        ExtensionApprovals(profile: profile.id, defaults: defaults).save(legacy)
        let model = WorkspaceController(session: session, extensionDefaults: defaults)
        let controller = WorkspaceWindowController(model: model)
        model.showSelection()
        let host = try XCTUnwrap(model.browser?.context.extensions as? ExtensionHost)
        let toolbar = try XCTUnwrap(controller.window?.toolbar)
        func button() -> NSToolbarItem? {
            toolbar.items.first { $0.itemIdentifier.rawValue == "Extension.\(fixture.id)" }
        }
        XCTAssertNil(button())
        host.reconcile([fixture], issues: [])
        let item = try XCTUnwrap(button())
        XCTAssertNotNil(item.image, "Actions with no custom image need a fallback")
        XCTAssertEqual(item.toolTip, "Fixture action")
        XCTAssertTrue(item.isEnabled)
        XCTAssertNotNil(item.action)
        XCTAssertEqual(host.loaded[fixture.id]?.uniqueIdentifier, legacy.origin.uuidString)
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
        _ = try await view.callAsyncJavaScript("""
            const [tab] = await browser.tabs.query({active:true});
            await browser.action.setTitle({tabId:tab.id, title:'Items available'});
            await browser.action.setBadgeText({tabId:tab.id, text:'3'});
            await browser.action.disable(tab.id);
            return true;
            """, arguments: [:], in: nil, contentWorld: .page)
        for _ in 0..<100 where item.isEnabled || item.toolTip != "Items available (3)" {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(button() === item)
        XCTAssertFalse(item.isEnabled)
        XCTAssertEqual(item.toolTip, "Items available (3)")
        if #available(macOS 26, *) { XCTAssertNotNil(item.badge) }
        let first = try XCTUnwrap(model.session.tab?.focus)
        model.split(.right, browser: true)
        XCTAssertTrue(button() === item)
        XCTAssertTrue(item.isEnabled)
        XCTAssertEqual(item.toolTip, "Fixture action")
        if #available(macOS 26, *) { XCTAssertNil(item.badge) }
        model.focus(first)
        XCTAssertEqual(item.toolTip, "Items available (3)")
        XCTAssertFalse(item.isEnabled)
        let oldOrigin = host.loaded[fixture.id]?.baseURL
        model.createProfile("Isolated")
        let other = try XCTUnwrap(model.browser?.context.extensions as? ExtensionHost)
        XCTAssertTrue(other !== host)
        XCTAssertNil(host.window.active)
        XCTAssertNil(host.optionsPanel)
        XCTAssertNil(button())
        other.reconcile([fixture], issues: [])
        XCTAssertTrue(other.loaded.isEmpty)
        controller.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items.map(\.title), ["Manage Extensions…"])
        XCTAssertNil(other.controller.extensionContext(for: try XCTUnwrap(oldOrigin)))
        model.activateProfile(profile)
        XCTAssertTrue(host.window.active?.view === model.browser?.webView)
        XCTAssertNotNil(button())
        model.activateProfile(.ephemeral)
        XCTAssertNil(button())
        model.activateProfile(profile)
        XCTAssertNotNil(button())
        model.shutdown()
        XCTAssertNil(button())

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
    func testWebOnlyModeRequiresVerifiedIdentityAndProfileApproval() async throws {
        guard #available(macOS 15.4, *) else { throw XCTSkip("WKWebExtension needs macOS 15.4") }
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = """
        {"manifest_version":3,"name":"Companion","description":"Native test","version":"1.0",
         "permissions":["nativeMessaging"],"host_permissions":["<all_urls>"],
         "externally_connectable":{"matches":["https://*.example.org/login/*"]}}
        """
        try Data(manifest.utf8).write(to: root.appendingPathComponent("manifest.json"))
        let bundle = try await WKWebExtension(resourceBaseURL: root)
        func fixture(_ id: String, _ team: String) throws -> ExtensionPackage {
            let installation = ExtensionInstallation(url: root, identifier: id, team: team, codeHash: Data([1]), build: "1")
            return try ExtensionPackage(installation: installation, bundle: bundle)
        }
        XCTAssertThrowsError(try fixture("../other", "A"))
        XCTAssertThrowsError(try fixture("local.native", "A/B"))
        let package = try fixture("org.example.companion", "TEAM1")
        XCTAssertTrue(package.requestsNativeMessaging)
        XCTAssertFalse(package.access.permissions.contains("nativeMessaging"))
        XCTAssertFalse(package.permissions.contains(.nativeMessaging))
        XCTAssertEqual(package.messagingSites.map(\.string), ["https://*.example.org/login/*"])
        XCTAssertTrue(package.allowsMessaging(at: try XCTUnwrap(URL(string: "https://id.example.org/login/sso"))))
        for value in ["https://example.org.evil.test/login/", "http://example.org/login/",
                      "https://user@example.org/login/", "https://example.org:123/login/", "file:///tmp/login",
                      "https://example.org/no/", "https://unrelated.example.com/login/"] {
            XCTAssertFalse(package.allowsMessaging(at: try XCTUnwrap(URL(string: value))), value)
        }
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
        let approval = package.approval(previous: nil)
        ExtensionApprovals(profile: profile.id, defaults: defaults).save(approval)
        let context = BrowserContext(profile, extensionDefaults: defaults)
        let host = try XCTUnwrap(context.extensions as? ExtensionHost)
        let browser = BrowserSession(url: nil, context: context)
        defer { browser.close(); host.shutdown() }
        host.reconcile([package], issues: [])
        let loaded = try XCTUnwrap(host.loaded[package.id])
        XCTAssertEqual(loaded.uniqueIdentifier, "org.example.companion (TEAM1)")
        XCTAssertNotEqual(loaded.uniqueIdentifier, try fixture(package.id, "TEAM2").safariIdentifier)
        XCTAssertEqual(loaded.baseURL.host, approval.origin.uuidString.lowercased())
        XCTAssertFalse(loaded.hasPermission(.nativeMessaging))
        XCTAssertFalse(loaded.hasAccessToPrivateData)
        XCTAssertTrue(loaded.unsupportedAPIs.contains("browser.runtime.sendNativeMessage"))
        let delegate: any WKWebExtensionControllerDelegate = host
        XCTAssertTrue(delegate.responds(to: #selector(WKWebExtensionControllerDelegate.webExtensionController(_:sendMessage:toApplicationWithIdentifier:for:replyHandler:))))
        XCTAssertTrue(delegate.responds(to: #selector(WKWebExtensionControllerDelegate.webExtensionController(_:connectUsing:for:completionHandler:))))
        let account = try XCTUnwrap(URL(string: "https://id.example.org/login/sso?secret=test#sensitive"))
        let other = try XCTUnwrap(URL(string: "https://id.example.org/settings"))
        let content = browser.webView.configuration.userContentController
        let unrelated = WKUserScript(source: "void 0", injectionTime: .atDocumentStart, forMainFrameOnly: true)
        content.addUserScript(unrelated)
        host.prepareNavigation(to: account, in: browser.webView)
        host.prepareNavigation(to: account, in: browser.webView)
        XCTAssertEqual(content.userScripts.count, 2)
        let script = try XCTUnwrap(content.userScripts.last)
        XCTAssertTrue(script.isForMainFrameOnly)
        XCTAssertFalse(script.source.contains("secret"))
        XCTAssertFalse(script.source.contains("sensitive"))
        host.prepareNavigation(to: other, in: browser.webView)
        XCTAssertEqual(content.userScripts.map(\.source), [unrelated.source])
        host.prepareNavigation(to: account, in: browser.webView)
        XCTAssertEqual(content.userScripts.count, 2)
        try host.disable(package.id)
        XCTAssertEqual(content.userScripts.map(\.source), [unrelated.source])
        host.prepareNavigation(to: account, in: browser.webView)
        XCTAssertEqual(content.userScripts.map(\.source), [unrelated.source])
        XCTAssertFalse(loaded.hasPermission(.nativeMessaging))
        XCTAssertFalse(loaded.isLoaded)
    }

    @MainActor
    func testWebsiteMessagingAndTabRequestsUseTheRequestingExtension() async throws {
        guard #available(macOS 15.4, *) else { throw XCTSkip("WKWebExtension needs macOS 15.4") }
        let profile = BrowserProfile(id: UUID(), name: "Messaging")
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = URL.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let approvals = ExtensionApprovals(profile: profile.id, defaults: defaults)
        func fixture(_ name: String, site: String) async throws -> ExtensionPackage {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let manifest = """
            {"manifest_version":3,"name":"\(name)","version":"1.0","description":"Message test",
             "permissions":["nativeMessaging","tabs"],"host_permissions":["<all_urls>"],
             "externally_connectable":{"matches":["https://\(site)/*"]},
             "background":{"service_worker":"worker.js"},"options_ui":{"page":"options.html"}}
            """
            let worker = """
            browser.runtime.onMessageExternal.addListener((message, sender, reply) => {
                if (message === 'ping') reply(browser.runtime.id);
            });
            """
            try Data(worker.utf8).write(to: folder.appendingPathComponent("worker.js"))
            try Data(manifest.utf8).write(to: folder.appendingPathComponent("manifest.json"))
            try Data("<title>Options</title>".utf8).write(to: folder.appendingPathComponent("options.html"))
            let bundle = try await WKWebExtension(resourceBaseURL: folder)
            let install = ExtensionInstallation(url: folder, identifier: "local.\(name)", team: "TEST", codeHash: Data([1]), build: "1")
            return try ExtensionPackage(installation: install, bundle: bundle)
        }
        let alpha = try await fixture("alpha", site: "alpha.example.org")
        let beta = try await fixture("beta", site: "beta.example.org")
        let previous = alpha.approval(previous: nil)
        approvals.save(previous)
        approvals.save(beta.approval(previous: nil))
        let context = BrowserContext(profile, extensionDefaults: defaults)
        let host = try XCTUnwrap(context.extensions as? ExtensionHost)
        let browser = BrowserSession(url: nil, context: context)
        var opened: BrowserSession?
        defer { opened?.close(); browser.close(); host.shutdown() }
        let view = browser.webView
        host.focus(view)
        host.reconcile([alpha, beta], issues: [])
        await host.prepare()
        XCTAssertEqual(host.loaded.count, 2, host.issues.joined())
        let site = try XCTUnwrap(URL(string: "https://alpha.example.org/sign-in"))
        view.loadHTMLString("<title>Website</title>", baseURL: site)
        for _ in 0..<150 where view.title != "Website" || view.isLoading {
            try await Task.sleep(for: .milliseconds(20))
        }
        let reply = try await view.callAsyncJavaScript("""
            if (!window.chrome || window.chrome !== window.browser) return 'missing alias';
            return Promise.race([
                new Promise(resolve => chrome.runtime.sendMessage('local.alpha (TEST)', 'ping', resolve)),
                new Promise(resolve => setTimeout(() => resolve('timed out'), 3000))
            ]);
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(reply as? String, "local.alpha (TEST)")
        var requests: [URL] = []
        host.openWebTab = { url in
            requests.append(url)
            opened = BrowserSession(url: nil, context: context)
            return opened?.webView
        }
        host.showOptions(alpha.id)
        let options = try XCTUnwrap(host.optionsPanel?.contentView as? WKWebView)
        for _ in 0..<150 where options.title != "Options" {
            try await Task.sleep(for: .milliseconds(20))
        }
        let result = try await options.callAsyncJavaScript("""
            if (browser.runtime.connectNative || browser.runtime.sendNativeMessage) return 'native API enabled';
            try {
                await browser.tabs.create({url: 'https://beta.example.org/sign-in'});
                return 'borrowed site grant';
            } catch {}
            const tab = await browser.tabs.create({url: 'https://alpha.example.org/sign-in'});
            return tab?.id ? 'ok' : 'missing tab';
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(result as? String, "ok")
        XCTAssertEqual(requests, [site])
        try host.disable(beta.id)
        let scripts = view.configuration.userContentController
        XCTAssertEqual(scripts.userScripts.count, 1)
        let loaded = try XCTUnwrap(host.loaded[alpha.id])
        let grants = loaded.grantedPermissionMatchPatterns
        loaded.grantedPermissionMatchPatterns = [:]
        host.prepareNavigation(to: site, in: view)
        XCTAssertTrue(scripts.userScripts.isEmpty)
        loaded.grantedPermissionMatchPatterns = grants
        host.prepareNavigation(to: site, in: view)
        XCTAssertEqual(scripts.userScripts.count, 1)
        let changed = try await fixture("alpha", site: "different.example.org")
        XCTAssertFalse(previous.permits(changed.installation, access: changed.access))
        host.reconcile([changed], issues: [])
        XCTAssertTrue(host.reviewNeeded.contains(alpha.id))
        XCTAssertTrue(scripts.userScripts.isEmpty)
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

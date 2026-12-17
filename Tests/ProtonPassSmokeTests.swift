#if PROTON_PASS_SMOKE
import WebKit
import XCTest
@testable import Corpus

/// Opt-in only: actually runs the installed, signed Proton Pass extension.
/// Visits the public login page without a user profile, authorization URL or vault data.
final class ProtonPassSmokeTests: XCTestCase {
    @MainActor
    func testInstalledProtonPass() async throws {
        guard #available(macOS 15.4, *) else { throw XCTSkip() }
        let profile = BrowserProfile(id: UUID(), name: "Disposable")
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var session = Session()
        session.savedProfiles = session.profiles + [profile]
        session.workspace.profileID = profile.id
        let model = WorkspaceController(session: session, extensionDefaults: defaults)
        model.showSelection()
        let browser = try XCTUnwrap(model.browser)
        // Hosted XCTest normally runs in the background. A nonactivating
        // panel can become key without activating the app being tested.
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 600),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = browser.webView
        let navigation = NavigationToolbar(model: model)
        navigation.attach(to: window)
        navigation.update(forceAddress: true)
        window.makeKeyAndOrderFront(nil)
        var account: BrowserSession?
        defer {
            withExtendedLifetime(navigation) { window.orderOut(nil) }
            account?.close()
            model.shutdown()
        }
        let context = browser.context
        let host = try XCTUnwrap(context.extensions as? ExtensionHost)
        host.openWebTab = { url in
            guard url.host == "account.proton.me", url.path == "/authorize" else { return nil }
            // Return a real tab to the extension, but do not load or log the URL.
            account = BrowserSession(url: nil, context: context)
            return account?.webView
        }
        await host.refresh()
        let package = try XCTUnwrap(host.packages.first {
            $0.safariIdentifier == "me.proton.pass.catalyst.safari-extension (2SB5Z68H26)"
        })
        XCTAssertTrue(package.requestsNativeMessaging)
        XCTAssertTrue(package.allowsMessaging(at: try XCTUnwrap(URL(string: "https://account.proton.me/authorize"))))
        try await host.enable(package)
        let ext = try XCTUnwrap(host.loaded[package.id])
        XCTAssertFalse(ext.hasPermission(.nativeMessaging))
        let view = browser.webView
        view.loadHTMLString("<title>Passkey fixture</title>", baseURL: URL(string: "https://example.org/"))
        for _ in 0..<150 where view.title != "Passkey fixture" || view.isLoading {
            try await Task.sleep(for: .milliseconds(20))
        }
        // Both Proton WebAuthn entry points should handle an already aborted
        // signal without starting a credential operation or opening a prompt.
        let handled = try await view.callAsyncJavaScript("""
            if (!window.isSecureContext || !window.PublicKeyCredential) return false;
            for (const method of ['get', 'create']) {
                if (!Object.hasOwn(navigator.credentials, method)) return false;
                const controller = new AbortController();
                controller.abort('fixture');
                try {
                    await navigator.credentials[method]({publicKey: {}, signal: controller.signal});
                    return false;
                } catch (e) { if (e.name !== 'AbortError') return false; }
            }
            return true;
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(handled as? Bool, true)

        let tab = try XCTUnwrap(host.window.active)
        let item = try XCTUnwrap(window.toolbar?.items.first { $0.itemIdentifier.rawValue == "Extension.\(package.id)" })
        let action = try XCTUnwrap(ext.action(for: tab))
        XCTAssertNotNil(action.icon(for: .init(width: 18, height: 18)))
        XCTAssertNotNil(item.image)
        XCTAssertTrue(action.presentsPopup)
        XCTAssertTrue(view.window === window)
        XCTAssertTrue(window.isKeyWindow)
        XCTAssertTrue(item.isVisible)
        XCTAssertTrue(item.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        for _ in 0..<150 where host.popup?.isShown != true {
            try await Task.sleep(for: .milliseconds(20))
        }
        let popover = try XCTUnwrap(host.popup, "Expected the toolbar action to open its popup")
        XCTAssertTrue(popover.isShown)
        let popup = try XCTUnwrap(action.popupWebView)
        // Clicking sign-in can immediately close a real popup. Verify the
        // permissions before clicking and don't access its DOM afterwards.
        let ready = try await popup.callAsyncJavaScript("""
            if (!await browser.permissions.contains({origins:['*://*/*']}) ||
                browser.runtime.sendNativeMessage || browser.runtime.connectNative) return false;
            for (let i = 0; i < 150; i++) {
                const login = [...document.querySelectorAll('button,a')].find(e => /^sign in with proton/i.test(e.innerText.trim()));
                if (login) { setTimeout(() => login.click(), 0); return true; }
                await new Promise(resolve => setTimeout(resolve, 40));
            }
            return false;
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(ready as? Bool, true)
        for _ in 0..<150 where account == nil {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertNotNil(account, "Expected the English sign-in action to request a Proton Account tab")
        if popover.isShown { popover.close() }
        try await checkAccountHandoff(try XCTUnwrap(account), host: host)
        XCTAssertTrue(ext.errors.isEmpty)
        await context.store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        let types = WKWebExtensionController.allExtensionDataTypes
        if let record = await host.controller.dataRecord(ofTypes: types, for: ext) {
            await host.controller.removeData(ofTypes: types, from: [record])
        }
    }

    @MainActor
    @available(macOS 15.4, *)
    private func checkAccountHandoff(_ account: BrowserSession, host: ExtensionHost) async throws {
        // Use the ordinary public login page in the disposable profile. Never
        // load the generated authorization URL or send any session material.
        host.focus(account.webView)
        account.load(try XCTUnwrap(URL(string: "https://account.proton.me/login")))
        let page = account.webView
        for _ in 0..<400 where page.url?.host != "account.proton.me" || page.isLoading {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard page.url?.host == "account.proton.me", !page.isLoading else {
            return XCTFail("Could not load Proton Account in the disposable profile")
        }
        // Mirror Proton Account's feature detection and callback-style
        // broadcast. It waits for *all* stores, even when one has replied.
        let result = try await page.callAsyncJavaScript("""
            if (location.origin !== "https://account.proton.me") return "unexpected origin";
            const api = globalThis.browser ?? globalThis.chrome;
            if (!("chrome" in window) || typeof api?.runtime?.sendMessage !== "function")
                return "account page would skip runtime messaging";
            const stores = [
                "ghmbeldphafepmbegfdlkpapadhbakde",
                "hlaiofkbmjenhgeinjlmkafaipackfjh",
                "gcllgfdnfnllodcaambdaknbipemelie",
                "me.proton.pass.catalyst.safari-extension (2SB5Z68H26)"
            ];
            const checks = stores.map(id => new Promise(resolve => {
                api.runtime.sendMessage(id, {type: "pass-installed"}, reply => {
                    resolve(!api.runtime.lastError && reply?.type === "success");
                });
            }));
            return Promise.race([
                Promise.all(checks).then(results => results[3] ? "success" : "missing Safari response"),
                new Promise(resolve => setTimeout(() => resolve("extension timed out"), 5000))
            ]);
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(result as? String, "success")
    }
}
#endif

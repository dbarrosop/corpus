#if PROTON_PASS_SMOKE
import WebKit
import XCTest
@testable import Corpus

/// Opt-in only: actually runs the installed, signed Proton Pass extension.
/// No user profile, real authentication request or vault data is needed.
final class ProtonPassSmokeTests: XCTestCase {
    @MainActor
    func testInstalledProtonPass() async throws {
        guard #available(macOS 15.4, *) else { throw XCTSkip() }
        let profile = BrowserProfile(id: UUID(), name: "Disposable")
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let context = BrowserContext(profile, extensionDefaults: defaults)
        let host = try XCTUnwrap(context.extensions as? ExtensionHost)
        let browser = BrowserSession(url: nil, context: context)
        host.focus(browser.webView)
        var account: BrowserSession?
        defer { account?.close(); browser.close(); host.shutdown() }
        host.openAccountTab = { url in
            guard url.host == "account.proton.me", url.path == "/authorize" else { return nil }
            // Return a real tab to the extension, but do not load or log the URL.
            account = BrowserSession(url: nil, context: context)
            return account?.webView
        }
        await host.refresh()
        let package = try XCTUnwrap(host.packages.first { $0.installation.isProtonPass })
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
        let prepared = try await host.prepareAction(package.id, for: tab)
        XCTAssertTrue(prepared === ext)
        let action = try XCTUnwrap(prepared?.action(for: tab))
        let popup = try XCTUnwrap(action.popupWebView)
        defer { action.closePopup() }
        for _ in 0..<150 where account == nil {
            try await Task.sleep(for: .milliseconds(40))
            guard !popup.isLoading, popup.url != nil else { continue }
            _ = try await popup.evaluateJavaScript("""
                (() => {
                    const login = [...document.querySelectorAll('button,a')].find(e => /^sign in with proton/i.test(e.innerText.trim()));
                    if (login && !window.clicked) { window.clicked = true; login.click(); }
                })()
                """)
        }
        XCTAssertNotNil(account, "Expected the English sign-in action to request a Proton Account tab")
        let ready = try await popup.callAsyncJavaScript("""
            return typeof browser.runtime.sendNativeMessage === 'undefined'
                && typeof browser.runtime.connectNative === 'undefined'
                && await browser.permissions.contains({origins:['*://*/*']});
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(ready as? Bool, true)
        XCTAssertTrue(ext.errors.isEmpty)
        let types = WKWebExtensionController.allExtensionDataTypes
        if let record = await host.controller.dataRecord(ofTypes: types, for: ext) {
            await host.controller.removeData(ofTypes: types, from: [record])
        }
    }
}
#endif

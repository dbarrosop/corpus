import AppKit
import XCTest
@testable import Corpus

final class ChromeWebStoreTests: XCTestCase {
    func testStoreInputUsesOnlyAnItemID() throws {
        let id = String(repeating: "abcdefghijklmnop", count: 2)
        for input in [id, " https://chromewebstore.google.com/detail/example/\(id)?hl=en\n",
                      "https://chromewebstore.google.com/detail/\(id)", "https://chrome.google.com/webstore/detail/example/\(id)"] {
            XCTAssertEqual(try ChromeWebStore.identifier(input), id)
        }
        for input in ["", String(id.dropLast()), id + "a", "https://elsewhere.test/detail/\(id)",
                      "https://chromewebstore.google.com/search/\(id)", "https://chromewebstore.google.com@elsewhere.test/detail/\(id)"] {
            XCTAssertThrowsError(try ChromeWebStore.identifier(input))
        }
    }

    func testStoreRequestMustMatchTheActiveListing() throws {
        let id = String(repeating: "a", count: 32)
        let page = try XCTUnwrap(URL(string: "https://chromewebstore.google.com/detail/example/\(id)"))
        let download = try ChromeWebStore.packageURL(id)
        XCTAssertEqual(ChromeWebStore.reviewID(page: page, request: download), id)
        XCTAssertNil(ChromeWebStore.reviewID(page: page, request: try ChromeWebStore.packageURL(String(repeating: "b", count: 32))))
        let other = try XCTUnwrap(URL(string: "https://example.test/detail/example/\(id)"))
        let cdn = try XCTUnwrap(URL(string: "https://clients2.googleusercontent.com/crx/blobs/opaque"))
        let blob = try XCTUnwrap(URL(string: "blob:https://chromewebstore.google.com/opaque"))
        XCTAssertNil(ChromeWebStore.reviewID(page: other, request: download, filename: "example.crx"))
        XCTAssertNil(ChromeWebStore.reviewID(page: page, request: other, filename: "example.crx"))
        XCTAssertNil(ChromeWebStore.reviewID(page: page, request: cdn, filename: "file.pdf"))
        XCTAssertEqual(ChromeWebStore.reviewID(page: page, request: cdn, filename: "example.crx"), id)
        XCTAssertEqual(ChromeWebStore.reviewID(page: page, request: blob, filename: "item", mimeType: "application/x-chrome-extension"), id)
        XCTAssertNil(ChromeWebStore.reviewID(page: page, request: try XCTUnwrap(URL(string: "https://dl.google.com/chrome.dmg")),
                                             filename: "chrome.dmg"))
    }

    @MainActor
    func testStoreDownloadUsesReviewOnlyWithInputInTheCurrentRegularProfile() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceController(session: Session(), settings: AppSettings(defaults: defaults), extensionDefaults: defaults)
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        defer { window.orderOut(nil); model.shutdown() }
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        let id = String(repeating: "a", count: 32)
        let page = try XCTUnwrap(URL(string: "https://chromewebstore.google.com/detail/example/\(id)"))
        let request = try ChromeWebStore.packageURL(id)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        var reviews: [String] = []
        model.onExtensionReview = { reviews.append($0) }
        let browser = try XCTUnwrap(model.browser)
        // Finish the initial navigation before simulating the address callback.
        // Otherwise about:blank can replace the listing before the review runs.
        let view = browser.webView
        view.loadHTMLString("<title>Ready</title>", baseURL: nil)
        for _ in 0..<150 where view.title != "Ready" { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(view.title, "Ready")
        view.url = page
        XCTAssertFalse(browser.reviewStoreRequest(request))
        browser.recordInput(click)
        let begin = try XCTUnwrap(browser.webView.beginDownload)
        browser.context.downloads.chooseDestination = { _ in nil }
        begin(ChromiumDownload(), "example.crx", request.absoluteString, "application/x-chrome-extension")
        XCTAssertTrue(browser.context.downloads.items.isEmpty)
        XCTAssertFalse(browser.reviewStoreRequest(request), "One native click cannot trigger two reviews")
        for _ in 0..<50 where reviews.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(reviews, [id])
        XCTAssertTrue(ExtensionApproval.read(from: defaults).isEmpty)

        // Ordinary files on a store page still use the download manager.
        model.onDownload = nil
        browser.recordInput(click)
        begin(ChromiumDownload(), "chrome.dmg", "https://dl.google.com/chrome.dmg", "application/octet-stream")
        XCTAssertEqual(browser.context.downloads.items.count, 1)
        XCTAssertEqual(reviews, [id])

        model.activateProfile(.ephemeral)
        let privatePage = try XCTUnwrap(model.browser)
        privatePage.webView.url = page
        privatePage.recordInput(click)
        XCTAssertFalse(privatePage.reviewStoreRequest(request))
    }

    @MainActor
    func testListingButtonRequestsReviewWithoutNavigatingOrDownloading() async throws {
        // Use an ordinary test origin for the HTML. Never serve a fake document
        // under Chromium's privileged Web Store origin.
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        defer { window.orderOut(nil); model.shutdown() }
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        let browser = try XCTUnwrap(model.browser)
        let view = browser.webView
        let page = try XCTUnwrap(URL(string: "https://fixture.invalid/listing"))
        view.loadHTMLString("<title>Listing</title><main><button>Install Chrome</button></main>", baseURL: page)
        for _ in 0..<150 where view.title != "Listing" { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(view.title, "Listing")
        let request = try ChromeWebStore.packageURL(String(repeating: "b", count: 32))
        var clicks: [String] = []
        view.beforeNavigation = { url, _, gesture, _ in
            if gesture { clicks.append(url) }
            return false
        }
        view.offerStoreReview(on: page, request: request)
        // The store renders its install control after document load.
        _ = try await view.evaluateJavaScript("""
            const button = document.createElement('button');
            button.disabled = true;
            button.textContent = 'Add to Chrome';
            document.querySelector('main').appendChild(button);
            void 0
            """)
        // The isolated script world may still be starting when page JS runs.
        var labels: [String]?
        for _ in 0..<100 {
            labels = try await view.evaluateJavaScript("[...document.querySelectorAll('button')].map(b => b.textContent)") as? [String]
            if labels?.last == "Add to CorpusLab" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(labels, ["Install Chrome", "Add to CorpusLab"])
        func activate() async throws {
            let count = clicks.count
            XCTAssertTrue(window.makeFirstResponder(view))
            _ = try await view.evaluateJavaScript("""
                document.querySelector('main button:last-child').click();
                document.querySelector('main button:last-child').focus()
                """)
            XCTAssertEqual(clicks.count, count, "Scripted clicks must not request a review")
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let key = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
                window.sendEvent(key)
            }
            for _ in 0..<100 where clicks.count == count { try await Task.sleep(for: .milliseconds(20)) }
        }
        try await activate()
        XCTAssertEqual(clicks, [request.absoluteString])
        XCTAssertEqual(view.url, page)

        // Same-document navigation may reuse the old listing's controls.
        let next = try XCTUnwrap(URL(string: "https://fixture.invalid/another"))
        let second = try ChromeWebStore.packageURL(String(repeating: "c", count: 32))
        _ = try await view.evaluateJavaScript("history.pushState(null, '', '/another')")
        view.offerStoreReview(on: next, request: second)
        try await activate()
        XCTAssertEqual(clicks, [request.absoluteString, second.absoluteString])
        XCTAssertEqual(view.url, next)
        XCTAssertTrue(browser.context.downloads.items.isEmpty)
    }

    func testInvalidDownloadLeavesNoPackage() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ExtensionLibrary(root: root)
        let id = String(repeating: "a", count: 32)
        do {
            _ = try await library.review(.webStore(id)) { _ in
                // CRX3 magic, version and a truncated header, not a signed package.
                Data([67, 114, 50, 52, 3, 0, 0, 0, 32, 0, 0, 0])
            }
            XCTFail("Unverified downloads cannot be reviewed or installed")
        } catch is WorkspaceError {}
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: library.directory.path).isEmpty)
    }

    @MainActor
    func testStoreUpdatePreservesIdentityAndDisabledState() throws {
        let key = Data("test extension public key".utf8)
        let id = ExtensionDiscovery.identifier(for: key)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = URL.temporaryDirectory.appendingPathComponent(suite)
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let prior = ExtensionApproval(source: .webStore(id), name: "Example", digest: "old", version: "1.9", disabled: true)
        try ExtensionApproval.save([prior], to: defaults)
        let session = try ExtensionStartup.prepare(root: root, approvals: [prior])
        let host = ExtensionHost(store: BrowserContext(.standard).store, defaults: defaults, session: session)
        defer { host.shutdown() }
        // Exercise post-verification storage with a synthetic manifest, not a
        // third-party package or a network request during the test build.
        let draft = try ExtensionDraft(in: host.library.directory)
        let manifest = """
        {"manifest_version":3,"name":"Example","version":"1.10","key":"\(key.base64EncodedString())",
         "action":{"default_popup":"popup.html"}}
        """
        try Data(manifest.utf8).write(to: draft.directory.appendingPathComponent("manifest.json"))
        try Data().write(to: draft.directory.appendingPathComponent("popup.html"))
        let other = String(repeating: "c", count: 32)
        XCTAssertThrowsError(try ExtensionDiscovery.read(.webStore(other), from: draft.directory))
        XCTAssertThrowsError(try ExtensionDiscovery.read(.folder(draft.directory)))
        let package = try ExtensionDiscovery.read(.webStore(id), from: draft.directory)
        let update = ExtensionCandidate(package: package, draft: draft)
        XCTAssertEqual(host.approvals, [prior], "No install before review")
        XCTAssertTrue(try update.isUpdate(to: prior))
        var newer = prior
        newer.version = "1.100"
        XCTAssertThrowsError(try update.isUpdate(to: newer))
        XCTAssertThrowsError(try host.approve(update), "Avoid duplicate installations under the same Web Store ID")
        try host.approve(update, replacing: prior)
        let installed = try XCTUnwrap(host.approvals.first)
        XCTAssertFalse(installed.enabled)
        XCTAssertFalse(try update.isUpdate(to: installed))
        XCTAssertFalse(host.needsRestart)
        XCTAssertEqual(installed.source, .webStore(id))
        try host.setEnabled(true, for: installed)
        XCTAssertTrue(host.needsRestart)
        let startup = try ExtensionStartup.prepare(root: root, approvals: ExtensionApproval.read(from: defaults))
        XCTAssertTrue(startup.issues.isEmpty)
        XCTAssertEqual(startup.actions.map(\.id), [id])
        XCTAssertEqual(startup.actions.first?.url, "chrome-extension://\(id)/popup.html")
    }
}

import AppKit
import XCTest
@testable import Corpus

#if EXTENSION_SMOKE
/// Only a temporary localhost fixture is enabled in the disposable test host.
final class ExtensionSmokeTests: XCTestCase {
    @MainActor
    private func checkPopup(_ window: NSWindow, button: NSView, size: NSSize, line: UInt = #line) async throws {
        let parent = try XCTUnwrap(window.parent, line: line)
        let area = try XCTUnwrap(parent.screen?.visibleFrame, line: line).insetBy(dx: 6, dy: 6)
        let expected = NSSize(width: min(size.width, area.width), height: min(size.height, area.height))
        for _ in 0..<120 where window.frame.size != expected || window.alphaValue != 1 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let anchor = parent.convertToScreen(button.convert(button.bounds, to: nil))
        let frame = window.frame
        XCTAssertTrue(window.isVisible && window.alphaValue == 1, line: line)
        XCTAssertTrue(area.contains(frame), line: line)
        XCTAssertEqual(frame.size, expected, line: line)
        XCTAssertEqual(window.contentView?.bounds.size, frame.size, line: line)
        let expectedTop = min(max(anchor.minY - 6, area.minY + frame.height), area.maxY)
        XCTAssertEqual(frame.maxY, expectedTop, accuracy: 1, line: line)
        let centers = area.insetBy(dx: frame.width / 2, dy: 0)
        let expectedX = min(max(anchor.midX, centers.minX), centers.maxX)
        XCTAssertEqual(frame.midX, expectedX, accuracy: 1, line: line)
    }

    @MainActor
    func testPopupResizesWithItsDocument() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceController(session: Session(), extensionDefaults: defaults)
        let controller = WorkspaceWindowController(model: model)
        let parent = try XCTUnwrap(controller.window)
        parent.contentMinSize = controller.workspace.frame.size
        parent.contentMaxSize = parent.contentMinSize
        parent.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { parent.orderOut(nil); model.shutdown() }
        let browser = try XCTUnwrap(model.browser)
        browser.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/sizes")))
        for _ in 0..<150 where !browser.finishedGET { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(browser.finishedGET)
        let host = try XCTUnwrap(browser.context.extensions)
        let action = try XCTUnwrap(host.actions.first)
        let item = try XCTUnwrap(parent.toolbar?.items.first { $0.itemIdentifier.rawValue == "Extension.\(action.id)" })
        let button = try XCTUnwrap(item.view)
        host.performAction(action.id)
        for _ in 0..<100 where host.popup == nil { try await Task.sleep(for: .milliseconds(20)) }
        let popup = try XCTUnwrap(host.popup)
        try await checkPopup(popup.window, button: button, size: NSSize(width: 288, height: 176))
        // Change just the extension CSS, never the native window.
        for (width, height) in [(553, 350), (1024, 750), (185, 160)] {
            _ = try await browser.webView.evaluateJavaScript("""
                document.dispatchEvent(new CustomEvent('labSize', {detail: [\(width), \(height)]}))
                """)
            let expected = NSSize(width: min(800, width), height: min(600, height))
            try await checkPopup(popup.window, button: button, size: expected)
            // Confirm the renderer and AppKit agree, including on Retina displays.
            let frame = popup.window.frame
            let dimensions = "\(Int(frame.width))x\(Int(frame.height))"
            var viewport: String?
            for _ in 0..<50 where viewport != dimensions {
                viewport = try await browser.webView.evaluateJavaScript("document.documentElement.dataset.viewport") as? String
                if viewport != dimensions { try await Task.sleep(for: .milliseconds(20)) }
            }
            XCTAssertEqual(viewport, dimensions)
        }
        XCTAssertTrue(host.popup === popup)
    }

    @MainActor
    func testPopupTargetsTheFocusedPaneEvenWithIdenticalURLs() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/active"))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceController(session: Session(), extensionDefaults: defaults)
        let controller = WorkspaceWindowController(model: model)
        let parent = try XCTUnwrap(controller.window)
        parent.contentMinSize = controller.workspace.frame.size
        parent.contentMaxSize = parent.contentMinSize
        parent.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { parent.orderOut(nil); model.shutdown() }

        let left = try XCTUnwrap(model.browser)
        let leftID = try XCTUnwrap(model.session.tab?.focus)
        model.split(.right, browser: true)
        let right = try XCTUnwrap(model.browser)
        let rightID = try XCTUnwrap(model.session.tab?.focus)
        for browser in [left, right] {
            browser.load(url)
            for _ in 0..<150 where !browser.finishedGET { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(browser.finishedGET)
            // A page cannot supply its own tab ID.
            _ = try await browser.webView.evaluateJavaScript("globalThis.corpusTabID = () => -1; void 0")
        }

        let host = try XCTUnwrap(right.context.extensions)
        let action = try XCTUnwrap(host.actions.first)
        func open(on page: BrowserSession) async throws {
            host.performAction(action.id)
            for _ in 0..<100 {
                let marked = try await page.webView.evaluateJavaScript("document.documentElement.dataset.popupTarget")
                if marked as? String == "yes" { return }
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTFail("The popup did not reach the focused tab's content script")
        }
        try await open(on: right)
        let other = try await left.webView.evaluateJavaScript("document.documentElement.dataset.popupTarget")
        XCTAssertNil(other)
        model.focus(leftID)
        XCTAssertNil(host.popup)
        try await open(on: left)

        // The popup has host access to loopback, not this second origin.
        // Its own tabs.get must still redact the page's URL and title.
        model.focus(rightID)
        let otherSite = try XCTUnwrap(URL(string: "https://fixture.invalid/ungranted"))
        right.webView.loadHTMLString("<title>Restricted</title>", baseURL: otherSite)
        for _ in 0..<150 where right.title != "Restricted" { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(right.webView.url, otherSite)
        host.performAction(action.id)
        var redacted = false
        for _ in 0..<100 where !redacted {
            try await Task.sleep(for: .milliseconds(30))
            redacted = try await left.webView.evaluateJavaScript("document.documentElement.dataset.redacted") as? String == "yes"
        }
        XCTAssertTrue(redacted, "Opening a popup must not grant access to another site")
        model.activateProfile(.ephemeral)
        XCTAssertNil(host.popup)
        XCTAssertNil(model.browser?.context.extensions)
    }

    @MainActor
    func testPopupCanCreateTab() async throws {
        let requested = expectation(description: "chrome.tabs.create reached the local test page")
        let (server, port) = try await startServer { request in
            if request.hasPrefix("GET /test-page ") { requested.fulfill() }
        }
        defer { server.cancel() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = WorkspaceWindowController(model: WorkspaceController(session: Session(), extensionDefaults: defaults))
        let parent = try XCTUnwrap(controller.window)
        parent.makeKeyAndOrderFront(nil)
        controller.model.showSelection()
        defer { parent.orderOut(nil); controller.model.shutdown() }
        let context = try XCTUnwrap(controller.model.browser?.context)
        let store = context.store
        let action = try XCTUnwrap(context.extensions?.actions.first)
        var parts = try XCTUnwrap(URLComponents(string: action.url))
        parts.query = "port=\(port)"
        let url = try XCTUnwrap(parts.string)
        let existing = NSApp.windows
        let frame = NSRect(x: 200, y: 200, width: 400, height: 400)
        let window = try XCTUnwrap(store.showExtension(url, in: parent, frame: frame, tabID: -1, resize: nil))
        defer { store.closeExtension(url) }
        let result = await XCTWaiter.fulfillment(of: [requested], timeout: 5)
        XCTAssertEqual(result, .completed)
        XCTAssertTrue(window.parent === parent)
        let created = try XCTUnwrap(NSApp.windows.first { candidate in
            candidate !== window && !existing.contains(candidate) && candidate.isVisible && candidate.canBecomeKey
        })
        defer { created.performClose(nil) }
        XCTAssertFalse(created.parent === window)
    }

    @MainActor
    func testExtensionReloadRequiresExplicitProfileOptIn() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceController(session: Session(), extensionDefaults: defaults)
        let controller = WorkspaceWindowController(model: model)
        let parent = try XCTUnwrap(controller.window)
        // As in the other toolbar tests, keep AppKit from resizing the parent
        // while a transient popup is visible. A parent resize dismisses it.
        parent.contentMinSize = controller.workspace.frame.size
        parent.contentMaxSize = parent.contentMinSize
        parent.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { controller.settingsPanel?.close(); parent.orderOut(nil); model.shutdown() }
        let standard = try XCTUnwrap(model.browser?.context.store)
        model.createProfile("Reload")
        let page = try XCTUnwrap(model.browser)
        for _ in 0..<150 where !page.webView.hasBrowser { try await Task.sleep(for: .milliseconds(20)) }
        let store = page.context.store
        let host = try XCTUnwrap(page.context.extensions)
        let action = try XCTUnwrap(host.actions.first)
        XCTAssertThrowsError(try host.changeDeveloperMode(true), "No extension needs it yet")
        let existing = NSApp.windows
        defer {
            for window in NSApp.windows where !existing.contains(window) && window.isVisible {
                window.performClose(nil)
            }
        }

        // Real chrome.runtime.reload(), not a synthetic preference or a mocked error.
        func reload() async throws {
            XCTAssertTrue(store.showOptions("chrome-extension://\(action.id)/options.html?reload"))
            for _ in 0..<150 where host.blockedByDeveloperMode.isEmpty {
                try await Task.sleep(for: .milliseconds(20))
                host.refreshDeveloperMode()
            }
        }
        try await reload()
        let record = try XCTUnwrap(host.blockedByDeveloperMode.first)
        try ExtensionApproval.save([record], to: defaults)
        XCTAssertThrowsError(try host.showOptions(for: record)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Developer mode"))
        }
        controller.openExtension(action.id)
        XCTAssertNil(host.popup)
        XCTAssertEqual(controller.settingsNavigation.page, .extensions)
        XCTAssertFalse(store.extensionDeveloperMode, "Opening settings must not opt in")
        controller.settingsPanel?.close()

        try host.changeDeveloperMode(true)
        XCTAssertTrue(store.extensionDeveloperMode)
        XCTAssertTrue(host.blockedByDeveloperMode.isEmpty)
        XCTAssertFalse(standard.extensionDeveloperMode)
        XCTAssertFalse(BrowserContext(.ephemeral).store.changeExtensionDeveloperMode(true))
        XCTAssertEqual(ExtensionApproval.read(from: defaults), [record])

        // Verify extension code actually runs after recovery. Placement is
        // covered separately and can change when returning from another window.
        let (server, port) = try await startServer()
        defer { server.cancel() }
        page.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/recovery")))
        for _ in 0..<150 where !page.finishedGET { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(page.finishedGET)
        func marker(_ key: String) async throws -> String? {
            for _ in 0..<150 {
                let value = try await page.webView.evaluateJavaScript("document.documentElement.dataset.\(key)")
                if let value = value as? String { return value }
                try await Task.sleep(for: .milliseconds(20))
            }
            return nil
        }
        parent.makeKeyAndOrderFront(nil)
        controller.openExtension(action.id)
        let popupTarget = try await marker("popupTarget")
        XCTAssertEqual(popupTarget, "yes")
        try XCTUnwrap(host.popup).dismiss()
        try host.showOptions(for: record)
        let options = try await marker("options")
        XCTAssertEqual(options, "?source=settings#general")
        try host.changeDeveloperMode(false)
        XCTAssertFalse(store.extensionDeveloperMode)
        // Chromium can keep the current instance running until the next reload.
        if host.blockedByDeveloperMode.isEmpty { try await reload() }
        XCTAssertEqual(host.blockedByDeveloperMode, [record])
    }

    @MainActor
    func testOptionsOpenInASeparateWindowWithTheSelectedProfilesStorage() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/options"))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = BrowserProfile(id: UUID(), name: "Work")
        let work = BrowserContext(profile, extensionDefaults: defaults)
        let selected = BrowserSession(url: url, context: work)
        let other = BrowserSession(url: url, context: BrowserContext(.standard))
        defer { selected.close(); other.close() }
        for page in [selected, other] {
            for _ in 0..<200 where !page.finishedGET { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(page.finishedGET)
        }
        let host = try XCTUnwrap(work.extensions)
        host.focus(selected.webView)
        let action = try XCTUnwrap(host.actions.first)
        let options = "chrome-extension://\(action.id)/options.html?source=settings#general"
        XCTAssertFalse(BrowserContext(.ephemeral).store.showOptions(options))
        XCTAssertFalse(work.store.showOptions(url.absoluteString))
        let existing = NSApp.windows
        XCTAssertTrue(work.store.showOptions(options))
        let marker = "document.documentElement.dataset.options"
        var value: String?
        for _ in 0..<150 where value == nil {
            try await Task.sleep(for: .milliseconds(20))
            value = try await selected.webView.evaluateJavaScript(marker) as? String
        }
        let created = try XCTUnwrap(NSApp.windows.first { !existing.contains($0) && $0.isVisible && $0.canBecomeKey })
        defer { created.performClose(nil) }
        XCTAssertNil(created.parent)
        XCTAssertNil(host.popup)
        XCTAssertEqual(value, "?source=settings#general")
        let untouched = try await other.webView.evaluateJavaScript(marker)
        XCTAssertNil(untouched)
    }

    @MainActor
    func testContentScriptsAndBlockingRulesApplyOnlyToRegularProfiles() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/marker"))
        for profile in [BrowserProfile.standard, .ephemeral, BrowserProfile(id: UUID(), name: "Other")] {
            let session = BrowserSession(url: url, context: BrowserContext(profile))
            defer { session.close() }
            for _ in 0..<200 where !session.finishedGET { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(session.finishedGET)
            let marker = try await session.webView.evaluateJavaScript("document.documentElement.dataset.labMarker === 'present'")
            XCTAssertEqual(marker as? Bool, !profile.isPrivate, profile.name)
            let requests = try await session.webView.evaluateJavaScript("""
                Promise.all(['/control', '/blocked-probe'].map(path => fetch(path).then(r => r.ok, () => false)))
                """)
            XCTAssertEqual(requests as? [Bool], [true, profile.isPrivate], profile.name)
        }
    }

    @MainActor
    func testPopupFromToolbarAndMenu() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceController(session: Session(), settings: AppSettings(defaults: defaults), extensionDefaults: defaults)
        defer { model.shutdown() }
        let controller = WorkspaceWindowController(model: model)
        let parent = try XCTUnwrap(controller.window)
        // Parent resizes intentionally dismiss a popup; don't let window tiling
        // close it while we're checking that the new profile's document loaded.
        parent.contentMinSize = controller.workspace.frame.size
        parent.contentMaxSize = parent.contentMinSize
        parent.makeKeyAndOrderFront(nil)
        defer { parent.orderOut(nil) }
        model.showSelection()
        parent.layoutIfNeeded()
        let context = try XCTUnwrap(model.browser?.context)
        let host = try XCTUnwrap(context.extensions)
        let action = try XCTUnwrap(host.actions.first)
        XCTAssertEqual(host.actions.count, 1)
        XCTAssertEqual(action.name, "CorpusLab test")
        XCTAssertEqual(action.url, "chrome-extension://\(action.id)/popup.html?source=toolbar#home")
        let toolbar = try XCTUnwrap(controller.window?.toolbar)
        let item = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "Extension.\(action.id)" })
        let button = try XCTUnwrap(item.view as? NSButton)
        XCTAssertNotNil(button.image)
        let menu = try XCTUnwrap(controller.makeMenu().item(withTitle: "Extensions")?.submenu)
        controller.menuNeedsUpdate(menu)
        let command = try XCTUnwrap(menu.item(withTitle: action.name))
        XCTAssertTrue(command.keyEquivalent.isEmpty)
        XCTAssertEqual(item.toolTip, action.name)
        XCTAssertNotNil(menu.item(withTitle: "Browse Chrome Web Store"))
        button.performClick(nil)
        let popup = try XCTUnwrap(host.popup)
        XCTAssertTrue(popup.window.parent === parent)
        XCTAssertTrue(popup.window.isVisible)
        let initialSize = NSSize(width: 288, height: 176)
        try await checkPopup(popup.window, button: button, size: initialSize)
        XCTAssertEqual(popup.window.titleVisibility, .hidden)
        XCTAssertNotEqual(popup.window.standardWindowButton(.closeButton)?.isHidden, false)
        XCTAssertFalse(popup.window.isMovable)
        XCTAssertNil(popup.window.toolbar)
        for _ in 0..<100 where !context.store.extensionOpen(action.url) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(context.store.extensionOpen(action.url), "Expected the extension popup to load")

        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                    timestamp: 0, windowNumber: popup.window.windowNumber, context: nil,
                                                    characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                                                    isARepeat: false, keyCode: 53))
        NSApp.sendEvent(escape)
        XCTAssertNil(host.popup)
        XCTAssertFalse(popup.window.isVisible)
        XCTAssertNil(popup.window.parent)
        XCTAssertFalse(context.store.extensionOpen(action.url))

        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(command.action), to: command.target, from: command))
        let reopened = try XCTUnwrap(host.popup)
        XCTAssertTrue(reopened.window.parent === parent)
        try await checkPopup(reopened.window, button: button, size: initialSize)
        let outside = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 18, y: 80),
                                                      modifierFlags: [], timestamp: 0, windowNumber: parent.windowNumber,
                                                      context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        NSApp.sendEvent(outside)
        XCTAssertNil(host.popup)
        XCTAssertFalse(reopened.window.isVisible)
        button.performClick(nil)
        XCTAssertNotNil(host.popup)
        button.performClick(nil)
        XCTAssertNil(host.popup)
        button.performClick(nil)
        XCTAssertNotNil(host.popup)

        model.createProfile("Work")
        XCTAssertNil(host.popup)
        let work = try XCTUnwrap(model.browser?.context)
        let page = try XCTUnwrap(model.browser?.webView)
        for _ in 0..<100 where !page.hasBrowser { try await Task.sleep(for: .milliseconds(20)) }
        let workHost = try XCTUnwrap(work.extensions)
        XCTAssertFalse(work.store.extensionOpen(action.url), "Must not reuse the Default popup")
        workHost.performAction(action.id)
        let workPopup = try XCTUnwrap(workHost.popup)
        for _ in 0..<100 where !work.store.extensionOpen(action.url) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(workHost.popup === workPopup, "The Work popup was dismissed during loading")
        XCTAssertTrue(work.store.extensionOpen(action.url), "Expected Work to load its own popup")
        XCTAssertTrue(host.actions.isEmpty)

        model.activateProfile(.ephemeral)
        XCTAssertNil(workHost.popup)
        XCTAssertFalse(work.store.extensionOpen(action.url))
        XCTAssertTrue(workHost.actions.isEmpty)
        XCTAssertFalse(toolbar.items.contains { $0.itemIdentifier == item.itemIdentifier })
        controller.menuNeedsUpdate(menu)
        XCTAssertNil(menu.item(withTitle: action.name))
        XCTAssertNil(menu.item(withTitle: "Browse Chrome Web Store"))
    }
}
#endif

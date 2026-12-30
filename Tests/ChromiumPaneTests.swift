import AppKit
import Network
import XCTest
@testable import Corpus

@MainActor
final class ChromiumPaneTests: XCTestCase {
    private func waitUntil(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for Chromium", file: file, line: line)
    }

    private func checkViewport(_ view: BrowserView) async throws {
        view.window?.layoutIfNeeded()
        let size = view.bounds.size
        let expected = [Int(size.width), Int(size.height)]
        for _ in 0..<50 {
            let viewport = try await view.evaluateJavaScript("[innerWidth,innerHeight]")
            if viewport as? [Int] == expected { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        let actual = try await view.evaluateJavaScript("[innerWidth,innerHeight]")
        XCTAssertEqual(actual as? [Int], expected)
    }

    func testNamedProfileAttachmentResizesAndKeepsOverlaysOnTop() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); model.shutdown() }
        model.createProfile("Named")
        let page = try XCTUnwrap(model.browser)
        let view = page.webView
        try await waitUntil { view.hasBrowser && !view.isLoading }
        window.layoutIfNeeded()
        let overlay = try XCTUnwrap(view.subviews.first { $0.subviews.contains { $0 is NSButton } })
        func checkHit() {
            let target = view.hitTest(NSPoint(x: view.frame.midX, y: view.frame.midY))
            XCTAssertTrue(target === overlay || target?.isDescendant(of: overlay) == true)
        }
        checkHit()
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/test"))
        page.load(url)
        try await waitUntil { page.finishedGET }
        try await checkViewport(view)
        window.setContentSize(NSSize(width: 1010, height: 690))
        try await checkViewport(view)
        model.split(.right, browser: true)
        let split = try XCTUnwrap(model.browser)
        split.load(url)
        try await waitUntil { split.finishedGET }
        try await checkViewport(split.webView)
        try await checkViewport(view)
        page.load(try XCTUnwrap(URL(string: "http://127.0.0.1:1/error")))
        try await waitUntil { !overlay.isHidden }
        checkHit()
    }

    func testLinkFailureRetriesFailedTargetNotPreviousPage() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        let home = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/home"))
        let target = try XCTUnwrap(URL(string: "http://127.0.0.1:1/unreachable"))
        let page = BrowserSession(url: home)
        defer { page.close() }
        try await waitUntil { page.finishedGET }
        _ = try? await page.webView.evaluateJavaScript("location.href='\(target)'; void 0")
        try await waitUntil { page.retryURL != nil }
        XCTAssertEqual(page.currentURL, target)
        page.reload()
        XCTAssertEqual(page.requestedURL, target)
        try await waitUntil { page.retryURL == target }
        XCTAssertFalse(page.finishedGET)
        page.load(home)
        try await waitUntil { page.finishedGET }
        XCTAssertNil(page.retryURL)
        _ = try? await page.webView.evaluateJavaScript("""
            const f = document.createElement('form'); f.method = 'POST'; f.action = '\(target)';
            document.body.append(f); f.submit();
            """)
        try await waitUntil { !page.finishedGET && !page.webView.isLoading }
        XCTAssertNil(page.retryURL, "Never retry a failed form submission as GET")
        XCTAssertNil(page.currentURL)
        page.reload()
        XCTAssertFalse(page.webView.isLoading)
        XCTAssertTrue(page.webView.canGoBack)
        page.webView.goBack()
        try await waitUntil { page.finishedGET && page.currentURL == home }
    }

    func testBlankNavigationClearsLiveAndSavedURL() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        let model = WorkspaceController(session: Session())
        defer { model.shutdown() }
        let home = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/home"))
        model.newBrowser(home)
        let page = try XCTUnwrap(model.browser)
        try await waitUntil { page.finishedGET }
        let oldPane = try XCTUnwrap(model.session.tab?.current)
        _ = try? await page.webView.evaluateJavaScript("location.href='about:blank'; void 0")
        try await waitUntil { page.currentURL == nil && model.session.tab?.current.content == .browser(nil) }
        XCTAssertNil(model.browserAddress(for: oldPane))
        XCTAssertNil(model.session.tab?.current.title)
        XCTAssertFalse(page.finishedGET)
        XCTAssertEqual(page.address, "")
        XCTAssertNil(page.adaptiveDarkMode.host)
        page.load(home)
        try await waitUntil { page.finishedGET }
    }

    func testTurningOffLocationRevokesExistingGrantsWithoutPersistingABlock() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        let model = WorkspaceController(session: Session())
        defer { model.shutdown() }
        model.createProfile("Location")
        let page = try XCTUnwrap(model.browser)
        let home = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/location"))
        page.load(home)
        try await waitUntil { page.finishedGET }
        let state = "navigator.permissions.query({name:'geolocation'}).then(p=>p.state)"
        // Only exercise site settings, never request the device location.
        page.context.store.seedLocationGrant(home.absoluteString)
        XCTAssertTrue(page.context.store.hasLocationGrant(home.absoluteString))
        var profile = model.profile
        profile.askLocation = false
        try await model.updateProfile(profile)
        XCTAssertFalse(page.context.store.hasLocationGrant(home.absoluteString))
        let revoked = try await page.webView.evaluateJavaScript(state)
        XCTAssertEqual(revoked as? String, "prompt")
        page.context.store.seedLocationGrant(home.absoluteString)
        page.load(home.appendingPathComponent("again"))
        try await waitUntil { page.finishedGET }
        XCTAssertFalse(page.context.store.hasLocationGrant(home.absoluteString))
        let next = try await page.webView.evaluateJavaScript(state)
        XCTAssertEqual(next as? String, "prompt")
    }

    func testTemporaryLocationBlockDoesNotPersistAsSiteDenial() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        var profile = BrowserProfile(id: UUID(), name: "Named", askLocation: false)
        let context = BrowserContext(profile)
        let home = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/location"))
        let page = BrowserSession(url: home, context: context)
        let window = NSWindow(contentRect: page.webView.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.webView
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); page.close() }
        try await waitUntil { page.finishedGET }
        let request = "new Promise(resolve => navigator.geolocation.getCurrentPosition(() => resolve(0), e => resolve(e.code)))"
        let blocked = try await page.webView.evaluateJavaScript(request)
        XCTAssertEqual(blocked as? Int, 1)
        profile.askLocation = true
        try await context.apply(profile)
        page.load(home.appendingPathComponent("again"))
        try await waitUntil { page.finishedGET }
        var prompted = false
        page.webView.requestPermission = { _, access, _, reply in
            prompted = access == .location
            reply(.deny)
        }
        _ = try await page.webView.evaluateJavaScript(request)
        XCTAssertTrue(prompted)
        profile.askLocation = false
        try await context.apply(profile)
        page.load(home)
        try await waitUntil { page.finishedGET }
        let permission = try await page.webView.evaluateJavaScript("navigator.permissions.query({name:'geolocation'}).then(p=>p.state)")
        XCTAssertEqual(permission as? String, "denied", "Preserve explicit site denials")
    }

    private func interact(_ page: BrowserSession, closesItself: Bool = false) async throws {
        let view = page.webView
        let window = try XCTUnwrap(view.window)
        window.layoutIfNeeded()
        _ = window.makeFirstResponder(view)
        let action = closesItself ? "button.onclick = () => window.close()" :
            "window.onbeforeunload = e => { e.preventDefault(); e.returnValue = 'unsaved'; }"
        _ = try await view.evaluateJavaScript("""
            const button = document.createElement('button');
            button.style = 'position:fixed;inset:0';
            document.body.append(button);
            button.addEventListener('click', () => document.body.dataset.clicked = 'yes');
            \(action);
            new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true))));
            """)
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil,
                                                        eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(click)
        }
        // sendEvent returns before the renderer receives the gesture.
        if !closesItself {
            for _ in 0..<100 {
                let clicked = try await view.evaluateJavaScript("document.body.dataset.clicked")
                if clicked as? String == "yes" { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("No user activation for beforeunload")
        }
    }

    func testRendererCloseReplacesPinnedPageAndRemovesOrdinaryPane() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        let home = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/home"))
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); model.shutdown() }
        model.showSelection()
        let pinned = try XCTUnwrap(model.session.tab)
        model.togglePin(pinned.id)
        let page = try XCTUnwrap(model.browser)
        page.load(home)
        try await waitUntil { page.finishedGET }
        try await interact(page, closesItself: true)
        try await waitUntil { model.browser !== page }
        let replacement = try XCTUnwrap(model.browser)
        XCTAssertEqual(model.session.tab?.id, pinned.id)
        XCTAssertEqual(model.session.tab?.isPinned, true)
        XCTAssertTrue(replacement.webView.hasBrowser)
        XCTAssertNil(replacement.currentURL)
        replacement.load(home)
        try await waitUntil { replacement.finishedGET }
        model.openPane(.browser(home), beside: .right)
        let split = try XCTUnwrap(model.browser)
        try await waitUntil { split.finishedGET }
        try await interact(split, closesItself: true)
        try await waitUntil { !model.hasSplit }
        XCTAssertTrue(model.browser === replacement)
        model.newBrowser(home)
        let ordinary = try XCTUnwrap(model.browser)
        let ordinaryID = try XCTUnwrap(model.session.tab?.id)
        try await waitUntil { ordinary.finishedGET }
        try await interact(ordinary, closesItself: true)
        try await waitUntil { model.browser === replacement }
        XCTAssertNil(model.session.tabLocation(ordinaryID))
        XCTAssertFalse(ordinary.webView.hasBrowser)
        XCTAssertTrue(model.session.isValid)
    }

    func testCancelUnloadKeepsBackgroundPageAndQuitCanBeRetried() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        let home = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/home"))
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); model.shutdown() }
        model.showSelection()
        let tab = try XCTUnwrap(model.session.tab)
        let page = try XCTUnwrap(model.browser)
        page.load(home)
        try await waitUntil { page.finishedGET }
        try await interact(page)
        var quit = false
        func cancelSheet(line: UInt = #line) async throws {
            try await waitUntil(line: line) { window.attachedSheet != nil || !model.closing }
            let sheet = try XCTUnwrap(window.attachedSheet, "Page open: \(page.webView.hasBrowser), quit: \(quit)", line: line)
            window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
            try await waitUntil { !model.closing && window.attachedSheet == nil }
            XCTAssertTrue(page.webView.hasBrowser)
            XCTAssertTrue(model.live[tab.focus]?.view === page.webView)
            XCTAssertFalse(model.canReopen)
            XCTAssertFalse(quit)
        }
        model.closeActive()
        try await cancelSheet()
        model.newBrowser()
        let newTab = try XCTUnwrap(model.session.tab)
        XCTAssertNil(page.webView.window)
        model.closeTabs([tab.id, newTab.id])
        try await cancelSheet()
        XCTAssertEqual(model.session.workspace.tabs.count, 2)
        model.deleteWorkspace(model.session.selectedWorkspace) { _ in true }
        try await cancelSheet()
        controller.requestQuit { quit = true }
        try await cancelSheet()
        model.closeTab(tab.id)
        try await waitUntil { window.attachedSheet != nil }
        window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: .alertFirstButtonReturn)
        try await waitUntil { !model.closing && model.live[tab.focus] == nil }
        XCTAssertFalse(page.webView.hasBrowser)
        XCTAssertEqual(model.session.tab?.id, newTab.id)
        XCTAssertTrue(model.canReopen)
        controller.requestQuit { quit = true }
        try await waitUntil { quit }
    }

    func testCloseWhileChoosingDownloadDestinationKeepsTransferAlive() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        let page = try XCTUnwrap(model.browser)
        let downloads = page.context.downloads
        let destination = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        var choosing: CheckedContinuation<URL?, Never>?
        downloads.chooseDestination = { _ in await withCheckedContinuation { choosing = $0 } }
        let home = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/"))
        page.load(home)
        try await waitUntil { page.finishedGET }
        page.load(home.appendingPathComponent("download"))
        try await waitUntil { choosing != nil }
        model.closeActive()
        try await waitUntil { !model.closing }
        XCTAssertFalse(page.webView.hasBrowser)
        XCTAssertTrue(downloads.hasActive)
        choosing?.resume(returning: destination)
        try await waitUntil { !downloads.hasActive }
        XCTAssertEqual(downloads.items.first?.status, .complete)
        XCTAssertEqual(try Data(contentsOf: destination), Data("file payload".utf8))
    }

    func testLaterVetoKeepsLayoutAndRestoresEarlierClosedPane() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        let home = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/"))
        let first = try XCTUnwrap(model.browser)
        let firstTab = try XCTUnwrap(model.session.tab)
        first.load(home)
        try await waitUntil { first.finishedGET }
        try await interact(first)
        model.newBrowser(home)
        let second = try XCTUnwrap(model.browser)
        let secondTab = try XCTUnwrap(model.session.tab)
        try await waitUntil { second.finishedGET }
        try await interact(second)
        model.closeTabs([firstTab.id, secondTab.id])
        try await waitUntil { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        try await waitUntil { window.attachedSheet != nil && window.attachedSheet !== sheet }
        window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: .alertSecondButtonReturn)
        try await waitUntil { !model.closing }
        XCTAssertTrue(model.browser === second)
        XCTAssertTrue(second.webView.hasBrowser)
        XCTAssertFalse(first.webView.hasBrowser)
        XCTAssertFalse(model.canReopen)
        XCTAssertEqual(model.session.workspace.tabs.map(\.id), [firstTab.id, secondTab.id])
        model.selectIndex(0)
        let restored = try XCTUnwrap(model.browser)
        try await waitUntil { restored.finishedGET }
        XCTAssertEqual(restored.currentURL, home)
    }
}

import Network
import XCTest
@testable import Corpus

final class LinkNavigationTests: XCTestCase {
    @MainActor
    func testCommandClickLoadsInBackgroundWithoutMovingFocus() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        defer { window.orderOut(nil); model.shutdown() }
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        model.split(.right, browser: true)
        model.toggleZoom()
        let opener = try XCTUnwrap(model.session.tab)
        let source = try XCTUnwrap(model.browser)
        source.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/opener")))
        try await waitForLoad(source, path: "/opener")
        XCTAssertTrue(window.makeFirstResponder(source.webView))

        func click(_ path: String, flags: NSEvent.ModifierFlags = .command, target: String = "_self") async throws {
            // Chromium only propagates modifiers from native events to the navigation action.
            window.layoutIfNeeded()
            let view = source.webView
            _ = try await view.evaluateJavaScript("""
                document.body.innerHTML = '<a style="position:fixed;inset:0" target="\(target)" href="\(path)">Link</a>';
                new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true))));
                """)
            try clickCenter(of: view, flags: flags)
            for _ in 0..<100 where !model.session.panes.contains(where: { $0.content.pageURL?.path == path }) {
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        try await click("/background")
        XCTAssertEqual(model.session.workspace.tabs.count, 2)
        let child = try XCTUnwrap(model.session.workspace.tabs.last)
        guard case .browser(let background) = model.live[child.focus] else { return XCTFail("Missing live tab") }
        try await waitForLoad(background, path: "/background")
        XCTAssertEqual(model.session.tab?.id, opener.id)
        XCTAssertTrue(model.browser === source)
        XCTAssertTrue(model.zoomed)
        XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: source.webView) == true)
        XCTAssertEqual(source.webView.url?.path, "/opener")

        try await click("/another", target: "_blank")
        XCTAssertTrue(model.browser === source)
        XCTAssertEqual(model.session.workspace.tabs.map { $0.current.content.pageURL?.path },
                       ["/opener", "/another", "/background"])

        // A match must not redirect a background request into focusOpenLink.
        try await click("/background", target: "_blank")
        for _ in 0..<100 where model.session.workspace.tabs.count == 3 && model.browser === source {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.session.workspace.tabs.filter { $0.current.content.pageURL?.path == "/background" }.count, 2)
        XCTAssertTrue(model.browser === source)
        XCTAssertTrue(model.zoomed)

        try await click("/foreground", flags: [.command, .shift])
        XCTAssertEqual(model.browser?.currentURL?.path, "/foreground")
        XCTAssertEqual(model.session.workspace.tabs.count, 5)
        model.select(model.session.selectedWorkspace, tab: opener.id)
        try await click("/beside", flags: [.command, .option])
        XCTAssertEqual(model.session.tab?.id, opener.id)
        XCTAssertEqual(model.browser?.currentURL?.path, "/beside")
        XCTAssertEqual(model.session.workspace.tabs.count, 5)
        XCTAssertTrue(model.session.isValid)
    }

    @MainActor
    func testCommandClickScriptedPopupKeepsOpenerFocused() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        defer { window.orderOut(nil); model.shutdown() }
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        let opener = try XCTUnwrap(model.browser)
        opener.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/opener")))
        try await waitForLoad(opener, path: "/opener")
        window.layoutIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(opener.webView))
        _ = try await opener.webView.evaluateJavaScript("""
            document.body.innerHTML = '<button style="position:fixed;inset:0">Open</button>';
            document.querySelector("button").onclick = () => window.open("/popup");
            new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true))));
            """)
        try clickCenter(of: opener.webView, flags: .command)
        for _ in 0..<100 where model.session.workspace.tabs.count == 1 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let child = try XCTUnwrap(model.session.workspace.tabs.dropFirst().first)
        guard case .browser(let popup) = model.live[child.focus] else { return XCTFail("Missing popup") }
        try await waitForLoad(popup, path: "/popup")
        XCTAssertTrue(popup.isPopup)
        XCTAssertTrue(model.browser === opener)
        XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: opener.webView) == true)
        let connected = try await popup.webView.evaluateJavaScript("!!window.opener")
        XCTAssertEqual(connected as? Bool, true)
    }

    @MainActor
    func testSwitchingTabsKeepsLiveViewportAndScrollPosition() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        defer { window.orderOut(nil); model.shutdown() }
        // Measure tab-induced resizes, not the window manager tiling the test host.
        window.contentMinSize = controller.workspace.frame.size
        window.contentMaxSize = window.contentMinSize
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        model.split(.right, browser: true)
        window.layoutIfNeeded()
        let source = try XCTUnwrap(model.browser)
        source.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/scroll")))
        try await waitForLoad(source, path: "/scroll")
        let view = source.webView
        let scroll = try await view.evaluateJavaScript("""
            document.body.style.height = '5000px';
            window.scrollTo(0, 900);
            window.scrollY;
            """)
        XCTAssertEqual(scroll as? Int, 900)

        // Catch transient changes even if Chromium coalesces the DOM resize events.
        let size = view.frame.size
        view.postsFrameChangedNotifications = true
        let verifyFrame: @MainActor @Sendable () -> Void = { XCTAssertEqual(view.frame.size, size) }
        let observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                                               object: view, queue: nil) { _ in
            MainActor.assumeIsolated { verifyFrame() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        source.onOpen?(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/child")), .backgroundTab)
        let child = try XCTUnwrap(model.session.workspace.tabs.last)
        guard case .browser(let page) = model.live[child.focus] else { return XCTFail("Missing new tab") }
        try await waitForLoad(page, path: "/child")
        let backgroundSize = page.webView.frame.size
        XCTAssertEqual(backgroundSize, controller.workspace.canvas.bounds.size)
        model.selectIndex(1)
        XCTAssertEqual(page.webView.frame.size, backgroundSize)
        model.selectIndex(0)
        XCTAssertTrue(model.browser === source)
        XCTAssertEqual(view.frame.size, size)
        let restored = try await view.evaluateJavaScript("window.scrollY")
        XCTAssertEqual(restored as? Int, 900)
    }

    @MainActor
    func testQuitRestoresLiveRouteBeforeCoalescedUpdateInBackgroundTab() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = try SessionStore(file: file)
        let model = WorkspaceController(session: try store.begin().session, store: store)
        model.showSelection()
        let opener = try XCTUnwrap(model.browser)
        let home = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/"))
        opener.load(home)
        try await waitForLoad(opener, path: "/")

        // Hold back the coalesced address update to exercise a quit in the same turn.
        opener.onChange = nil
        let route = "dots/" + String(repeating: "a", count: 64) + "~" + String(repeating: "b", count: 32)
        let location = home.absoluteString + route + "?mode=one%2Btwo&filter=a#section/3"
        _ = try await opener.webView.evaluateJavaScript("history.pushState(null, '', '\(location)')")
        XCTAssertEqual(opener.webView.url?.absoluteString, location)
        XCTAssertEqual(model.session.tab?.current.content, .browser(home))
        model.newBrowser()
        model.shutdown()

        let startup = try SessionStore(file: file).begin()
        XCTAssertFalse(startup.needsRecovery)
        let restored = WorkspaceController(session: startup.session)
        defer { restored.shutdown() }
        restored.showSelection()
        XCTAssertEqual(restored.live.count, 1)
        restored.selectIndex(0)
        let page = try XCTUnwrap(restored.browser)
        try await waitForLoad(page, path: "/" + route)
        XCTAssertEqual(page.webView.url?.absoluteString, location)
    }

    @MainActor
    private func clickCenter(of view: BrowserView, flags: NSEvent.ModifierFlags) throws {
        let window = try XCTUnwrap(view.window)
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    @MainActor
    private func waitForLoad(_ browser: BrowserSession, path: String) async throws {
        for _ in 0..<200 where !browser.finishedGET { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(browser.finishedGET)
        XCTAssertEqual(browser.webView.url?.path, path)
    }
}

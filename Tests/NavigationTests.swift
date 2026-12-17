import AppKit
import Network
import WebKit
import XCTest
@testable import Corpus

final class NavigationTests: XCTestCase {
    @MainActor
    private func startServer() async throws -> (NWListener, UInt16) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                let download = request.hasPrefix("GET /download ")
                let disposition = download ? "Content-Disposition: attachment; filename=sample.txt\r\n" : ""
                let script = request.hasPrefix("GET /asset ")
                let challenge = request.hasPrefix("GET /auth ")
                let type = script ? "application/javascript" : "text/html"
                let status = challenge ? "401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"Local fixture\"" : "200 OK"
                let body = script ? "window.assetLoaded = true;" : download ? "file payload" : "<title>Local page</title><p>Corpus</p>"
                let headers = "HTTP/1.1 \(status)\r\n\(disposition)Content-Type: \(type)\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((headers + body).utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }
        listener.start(queue: .main)
        // A non-nil .any (port 0) is not a bound listener yet. WebKit
        // rejects requests to restricted ports before they reach the server.
        for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let port = try XCTUnwrap(listener.port?.rawValue)
        guard port != 0 else { throw URLError(.cannotConnectToHost) }
        return (listener, port)
    }

    @MainActor
    func testAddressBarAndLocalhostHistory() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let menu = controller.makeMenu()
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer {
            window.orderOut(nil)
            model.shutdown()
        }
        let browser = try XCTUnwrap(model.browser)
        let field = try XCTUnwrap((window.firstResponder as? NSTextView)?.delegate as? NSTextField)
        field.stringValue = "127.0.0.1:\(port)/first"
        XCTAssertTrue(field.sendAction(field.action, to: field.target))
        try await waitFor(browser.webView, path: "/first")
        XCTAssertEqual(browser.title, "Local page")
        browser.load(try XCTUnwrap(Address.resolve("127.0.0.1:\(port)/second")))
        try await waitFor(browser.webView, path: "/second")
        XCTAssertTrue(browser.webView.canGoBack)
        browser.webView.goBack()
        try await waitFor(browser.webView, path: "/first")
        XCTAssertTrue(browser.webView.canGoForward)

        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: "t", charactersIgnoringModifiers: "t",
                                                 isARepeat: false, keyCode: 17))
        XCTAssertTrue(menu.performKeyEquivalent(with: key))
        XCTAssertEqual(model.session.workspace.tabs.count, 2)
        let cycle = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
                                                   timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                   characters: "\t", charactersIgnoringModifiers: "\t",
                                                   isARepeat: false, keyCode: 48))
        XCTAssertTrue(window.performKeyEquivalent(with: cycle))
        XCTAssertTrue(model.browser === browser)
        XCTAssertTrue(browser.webView.canGoForward)
        XCTAssertFalse(model.library.entries(.history, in: model.profile).isEmpty)

        // Exercise WebKit's related-view protocol, not a second GET to a copied URL.
        _ = try await browser.webView.evaluateJavaScript("""
            window.addEventListener("message", event => {
                if (event.origin === location.origin) window.signInResult = event.data;
            });
            window.open('/popup'); void 0
            """)
        for _ in 0..<100 where model.browser === browser { try await Task.sleep(for: .milliseconds(20)) }
        let popup = try XCTUnwrap(model.browser)
        XCTAssertTrue(popup.isPopup)
        try await waitFor(popup.webView, path: "/popup")
        let hasOpener = try await popup.webView.evaluateJavaScript("!!window.opener")
        XCTAssertEqual(hasOpener as? Bool, true)
        _ = try await popup.webView.evaluateJavaScript("window.opener.postMessage('ok', location.origin); window.close()")
        for _ in 0..<100 where model.browser === popup { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(model.browser === browser)

        let callback = try await browser.webView.evaluateJavaScript("window.signInResult")
        XCTAssertEqual(callback as? String, "ok")

        let destination = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        let downloads = browser.context.downloads
        downloads.chooseDestination = { _ in destination }
        browser.load(try XCTUnwrap(Address.resolve("127.0.0.1:\(port)/download")))
        for _ in 0..<200 where downloads.items.isEmpty || downloads.hasActive {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(downloads.items.first?.status, .complete)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "file payload")
    }

    @MainActor
    func testHistoryDropdownInAddressEditor() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }

        let first = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/first"))
        let second = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/second"))
        model.library.add(first, kind: .history, in: model.profile)
        model.library.add(second, kind: .history, in: model.profile)
        let browser = try XCTUnwrap(model.browser)
        var editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        func typePrefix() {
            editor.insertText("127.0", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }
        func panel() -> AddressSuggestions? {
            window.childWindows?.compactMap { $0 as? AddressSuggestions }.first
        }

        typePrefix()
        XCTAssertEqual(editor.string, "127.0")
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(model.library.suggestions(for: editor.string, in: model.profile), [second, first])
        let popup = try XCTUnwrap(panel())
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertNil(popup.selection)
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(popup.selection, second)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(panel())
        XCTAssertEqual(editor.string, "127.0")
        typePrefix()
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(editor.string, second.absoluteString)
        XCTAssertNil(browser.webView.url)
        XCTAssertNil(panel())

        typePrefix()
        editor.doCommand(by: #selector(NSResponder.moveUp(_:)))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor(browser.webView, path: "/first")
        XCTAssertNil(panel())
        controller.focusAddress()
        editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        typePrefix()
        XCTAssertEqual(editor.string, "127.0")
        let current = try XCTUnwrap(panel())
        let rows = current.contentView?.subviews.compactMap { $0 as? NSButton } ?? []
        let row = try XCTUnwrap(rows.first { $0.title.contains("/second") })
        row.performClick(nil)
        try await waitFor(browser.webView, path: "/second")
        XCTAssertNil(panel())

        // Return with no explicit choice must keep the typed address.
        controller.focusAddress()
        editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        let typed = "127.0.0.1:\(port)/fir"
        editor.insertText(typed, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        XCTAssertEqual(panel()?.completion, first)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor(browser.webView, path: "/fir")
        XCTAssertNil(panel())

        controller.focusAddress()
        editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        typePrefix()
        XCTAssertNotNil(panel())
        model.activateProfile(.ephemeral)
        XCTAssertNil(panel())
        let privateEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
        privateEditor.insertText("127.0", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertNil(panel())
    }

    @MainActor
    func testHibernationKeepsEditsAndRestoresHistory() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        let first = try XCTUnwrap(model.session.tab)
        let released = { [weak initial = model.browser] in initial == nil }
        func load(_ path: String) async throws {
            let browser = try XCTUnwrap(model.browser)
            browser.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(path)")))
            try await waitFor(browser.webView, path: path)
            for _ in 0..<100 where !browser.finishedGET { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(browser.finishedGET)
        }
        try await load("/one")
        try await load("/two")
        model.newBrowser()
        try await load("/draft")
        let editor = try XCTUnwrap(model.browser)
        _ = try await editor.webView.evaluateJavaScript("document.body.innerHTML='<textarea>unsaved</textarea>'; void 0")
        model.newBrowser()
        try await load("/pinned")
        let pin = try XCTUnwrap(model.session.tab)
        model.togglePin(pin.id)
        model.newBrowser()
        try await load("/recent")
        let recent = try XCTUnwrap(model.browser)
        let recentID = try XCTUnwrap(model.session.tab?.focus)
        model.newTerminal()
        let terminal = try XCTUnwrap(model.terminal)
        model.newBrowser()
        await model.hibernateBackgroundPages(keeping: 0)
        XCTAssertEqual(model.sleepingCount, 0)
        model.settings.backgroundLimit = 3
        await model.hibernateBackgroundPages(keeping: 1)
        XCTAssertEqual(model.sleepingCount, 1)
        XCTAssertTrue(model.isSleeping(first))
        XCTAssertNotNil(model.live[recentID])
        recent.receivedInput = true
        await model.hibernateBackgroundPages(keeping: 0)
        XCTAssertEqual(model.sleepingCount, 1)
        XCTAssertTrue(model.isSleeping(first))
        XCTAssertNil(model.live[first.focus])
        XCTAssertTrue(released())
        XCTAssertNotNil(terminal.surface)
        XCTAssertNotNil(model.live[pin.focus])
        model.select(model.session.selectedWorkspace, tab: first.id)
        let restored = try XCTUnwrap(model.browser)
        try await waitFor(restored.webView, path: "/two")
        XCTAssertTrue(restored.webView.canGoBack)
        XCTAssertEqual(model.sleepingCount, 0)
        let value = try await editor.webView.evaluateJavaScript("document.querySelector('textarea').value")
        XCTAssertEqual(value as? String, "unsaved")
    }

    @MainActor
    func testMediaDelegatesAndAuthenticationSheet() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        let browser = try XCTUnwrap(model.browser)
        for selector in [
            "webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:",
            "webView:runOpenPanelWithParameters:initiatedByFrame:completionHandler:",
            "webView:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:"
        ] {
            XCTAssertTrue(browser.responds(to: NSSelectorFromString(selector)), selector)
        }
        browser.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/auth")))
        for _ in 0..<100 where window.attachedSheet == nil {
            try await Task.sleep(for: .milliseconds(30))
        }
        let prompt = try XCTUnwrap(window.attachedSheet)
        window.endSheet(prompt, returnCode: .alertSecondButtonReturn)
        XCTAssertFalse(BrowserPrompts.isLoopback("localhost.example.org"))
    }

    @MainActor
    func testContentRulesAndFind() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        var profile = BrowserProfile.ephemeral
        profile.blocking = true
        profile.blockedDomains = ["127.0.0.1"]
        let context = BrowserContext(profile)
        let browser = BrowserSession(url: nil, context: context)
        let view = browser.webView
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); browser.close() }
        let base = try XCTUnwrap(URL(string: "http://localhost:\(port)/document"))
        for blocked in [true, false] {
            if !blocked {
                profile.blocking = false
                try await context.apply(profile)
            }
            let title = blocked ? "Filtered" : "Unfiltered"
            let html = """
                <title>\(title)</title><p>Search Content</p>
                <script src="http://127.0.0.1:\(port)/asset"></script>
                """
            view.loadHTMLString(html, baseURL: base)
            for _ in 0..<100 where view.title != title || view.isLoading {
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertEqual(view.title, title)
            let loaded = try await view.evaluateJavaScript("window.assetLoaded === true")
            XCTAssertEqual(loaded as? Bool, !blocked)
        }
        let found = await withCheckedContinuation { continuation in
            browser.find("search content") { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(found)
        let absent = await withCheckedContinuation { continuation in
            browser.find("not in page", backwards: true) { continuation.resume(returning: $0) }
        }
        XCTAssertFalse(absent)
        XCTAssertThrowsError(try ContentBlocking.domains("bad.example/path"))
        XCTAssertEqual(try ContentBlocking.domains("Example.org\nexample.org"), ["example.org"])
    }

    @MainActor
    private func waitFor(_ view: WKWebView, path: String) async throws {
        for _ in 0..<200 {
            if !view.isLoading && view.url?.path == path && view.title != nil { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Local page did not load at \(path)")
    }
}

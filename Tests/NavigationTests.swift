import AppKit
import Network
import WebKit
import XCTest
@testable import Corpus

extension XCTestCase {
    @MainActor
    func startServer() async throws -> (NWListener, UInt16) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                let download = request.hasPrefix("GET /download ")
                let cors = request.hasPrefix("POST /cors")
                let corsHeaders = "Access-Control-Allow-Origin: *\r\nAccess-Control-Expose-Headers: X-Fixture\r\n"
                let disposition = download ? "Content-Disposition: attachment; filename=sample.txt\r\n" : cors ? corsHeaders : ""
                let script = request.hasPrefix("GET /asset ")
                let challenge = request.hasPrefix("GET /auth ")
                let api = request.hasPrefix("POST /api")
                let missing = request.hasPrefix("GET /missing")
                let type = api ? "application/json" : script ? "application/javascript" : "text/html"
                let status = challenge ? "401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"Local fixture\"" : missing ? "404 Not Found" : "200 OK"
                let body: String
                if api { body = #"{"result":42}"# }
                else if script { body = "window.assetLoaded = true;" }
                else if download { body = "file payload" }
                else if request.hasPrefix("GET /early ") { body = "<script>fetch('/startup')</script><title>Early</title>" }
                else { body = "<title>Local page</title><p>Corpus</p>" }
                let headers = "HTTP/1.1 \(status)\r\n\(disposition)X-Fixture: local:test\r\nContent-Type: \(type)\r\n"
                    + "Content-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((headers + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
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
}

final class NavigationTests: XCTestCase {
    @MainActor
    func testExternalLinksAtLaunchSkipDormantTerminals() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        var session = Session()
        let work = BrowserProfile(id: UUID(), name: "Work")
        session.savedProfiles = [.standard, work]
        session.workspace.profileID = work.id
        session.workspace.insert(Tab(.terminal(directory: "/tmp")))
        let previous = session.workspace
        session.workspaces.append(Workspace(name: "default"))
        var target = Workspace(name: "Default", profileID: work.id)
        let dormant = Tab(.terminal(directory: "/tmp"))
        target.insert(dormant)
        target.expanded = false
        session.workspaces.append(target)

        let delegate = AppDelegate()
        let first = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/first"))
        let second = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/second?q=a%2Bb#part"))
        delegate.application(NSApp, open: [first])
        delegate.application(NSApp, open: [URL(fileURLWithPath: "/tmp/file.html"), second])

        let model = WorkspaceController(session: session)
        let controller = WorkspaceWindowController(model: model)
        defer { controller.window?.orderOut(nil); model.shutdown() }
        controller.window?.makeKeyAndOrderFront(nil)
        delegate.attach(controller)

        XCTAssertEqual(model.session.workspaces.first, previous)
        XCTAssertEqual(model.profile.id, work.id)
        XCTAssertEqual(model.session.selectedWorkspace, target.id)
        XCTAssertTrue(model.session.workspace.expanded)
        XCTAssertEqual(model.session.workspace.tabs.map { $0.current.content },
                       [dormant.current.content, .browser(first), .browser(second)])
        XCTAssertEqual(model.live.count, 2)
        XCTAssertNil(model.live[dormant.focus])
        let view = try XCTUnwrap(model.browser?.webView)
        try await waitFor(view, path: "/second")
        XCTAssertEqual(view.url, second)
        XCTAssertTrue(model.session.isValid)
    }

    @MainActor
    func testExternalLinksFollowCurrentProfileAndKeepPrivateTabsPrivate() throws {
        let delegate = AppDelegate()
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        defer { controller.window?.orderOut(nil); model.shutdown() }
        let original = model.session.workspace
        delegate.attach(controller)
        XCTAssertEqual(model.session.workspace, original)
        XCTAssertNotNil(model.browser)
        model.addWorkspace("Default")
        let link = try XCTUnwrap(URL(string: "https://127.0.0.1:1/path"))
        model.openLink(link)
        let personal = model.session.workspace
        model.createProfile("Work")
        let project = model.session.workspace
        delegate.application(NSApp, open: [link])
        let target = model.session.workspace
        let workBrowser = try XCTUnwrap(model.browser)
        XCTAssertEqual(target.name, "default")
        XCTAssertEqual(target.tabs.count, 1)
        XCTAssertEqual(target.profileID, project.profileID)
        XCTAssertEqual(model.browser?.requestedURL, link)
        XCTAssertTrue(controller.window?.isVisible == true)

        model.activateProfile(.ephemeral)
        let privateGroup = model.session.workspace
        let rejected = ["javascript:alert(1)", "ssh://example.org", "https://user:pass@example.org"].compactMap { URL(string: $0) }
        delegate.application(NSApp, open: rejected)
        XCTAssertEqual(model.session.workspace, privateGroup)
        delegate.application(NSApp, open: [link])
        XCTAssertTrue(model.profile.isPrivate)
        XCTAssertEqual(model.session.workspace.name, "default")
        XCTAssertEqual(model.session.workspace.tabs.count, 1)
        XCTAssertFalse(model.session.snapshot.workspaces.contains { $0.id == model.session.selectedWorkspace })

        model.select(project.id)
        delegate.application(NSApp, open: [link, link])
        XCTAssertEqual(model.session.selectedWorkspace, target.id)
        XCTAssertEqual(model.session.workspace.tabs.count, 1)
        XCTAssertTrue(model.browser === workBrowser)
        XCTAssertTrue(model.session.workspaces.contains(personal))
        XCTAssertTrue(model.session.workspaces.contains(project))
        XCTAssertTrue(model.session.isValid)
    }

    @MainActor
    func testExternalLinkRestoresOnlyMatchingPaneBesideDormantTerminal() throws {
        let link = try XCTUnwrap(URL(string: "http://127.0.0.1:1/preview"))
        var session = Session()
        var project = Workspace(name: "Project", profileID: BrowserProfile.standard.id)
        var split = Tab(.browser(link))
        let preview = split.focus
        split.split(.right, adding: .terminal(directory: "/tmp"))
        project.insert(split)
        project.insert(Tab(.terminal(directory: "/tmp")))
        project.expanded = false
        session.workspaces.append(project)
        let model = WorkspaceController(session: session)
        defer { model.shutdown() }

        model.openExternalLinks([link, link])
        XCTAssertEqual(model.session.workspaces.count, 2)
        XCTAssertEqual(model.session.selectedWorkspace, project.id)
        XCTAssertTrue(model.session.workspace.expanded)
        XCTAssertEqual(model.session.tab?.id, split.id)
        XCTAssertEqual(model.session.tab?.focus, preview)
        XCTAssertEqual(model.session.tab?.root, split.root)
        XCTAssertEqual(model.browser?.requestedURL, link)
        XCTAssertTrue(model.zoomed)
        XCTAssertEqual(model.live.count, 1)

        model.toggleZoom()
        XCTAssertNotNil(model.live[split.focus])
        XCTAssertEqual(model.visibleTab?.root, split.root)
        XCTAssertEqual(model.live.count, 2)
    }

    @MainActor
    func testPaneLinksOpenAfterTheirTabWithoutSplittingPinnedGroup() throws {
        let model = WorkspaceController(session: Session())
        defer { model.shutdown() }
        let opener = try XCTUnwrap(model.session.tab?.id)
        model.newBrowser()
        let trailing = try XCTUnwrap(model.session.tab?.id)
        model.selectIndex(0)
        let link = try XCTUnwrap(URL(string: "http://127.0.0.1:1/first"))
        model.browser?.onOpen?(link)
        let child = try XCTUnwrap(model.session.tab?.id)
        XCTAssertEqual(model.session.workspace.tabs.map(\.id), [opener, child, trailing])

        model.togglePin(opener)
        model.togglePin(trailing)
        model.selectIndex(0)
        model.split(.right, browser: false)
        let terminal = try XCTUnwrap(model.terminal)
        terminal.onOpen?(try XCTUnwrap(URL(string: "http://127.0.0.1:1/second")))
        let second = try XCTUnwrap(model.session.tab?.id)
        let order = [opener, trailing, second, child]
        XCTAssertEqual(model.session.workspace.tabs.map(\.id), order)
        XCTAssertFalse(try XCTUnwrap(model.session.tab).isPinned)

        model.selectIndex(0)
        terminal.onOpen?(link)
        XCTAssertEqual(model.session.tab?.id, child)
        XCTAssertEqual(model.session.workspace.tabs.map(\.id), order)
        XCTAssertTrue(model.session.isValid)
    }

    @MainActor
    func testLinksReuseLiveSplitPaneAndRouteOnlyNewURLsToDefault() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        defer { controller.window?.orderOut(nil); model.shutdown() }
        controller.window?.makeKeyAndOrderFront(nil)
        model.showSelection()
        let original = model.session.selectedWorkspace
        let page = try XCTUnwrap(model.browser)
        let link = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/doc?q=1#top"))
        page.load(link)
        try await waitFor(page.webView, path: "/doc")
        _ = try await page.webView.evaluateJavaScript("document.body.textContent = 'edited'")

        model.split(.right, browser: true)
        model.toggleZoom()
        model.browser?.onOpen?(link)
        XCTAssertFalse(model.zoomed)
        XCTAssertTrue(model.browser === page)
        model.cyclePane(1)
        model.addWorkspace("Other")
        let other = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/doc?q=1#end"))
        model.openExternalLinks([other, link, other, link])

        XCTAssertEqual(model.session.selectedWorkspace, original)
        XCTAssertTrue(model.browser === page)
        XCTAssertEqual(model.session.workspace.tabs.count, 1)
        let target = try XCTUnwrap(model.session.profileWorkspaces.first { $0.name == "default" })
        XCTAssertEqual(target.tabs.map { $0.current.content }, [.browser(other)])
        let text = try await page.webView.evaluateJavaScript("document.body.textContent")
        XCTAssertEqual(text as? String, "edited")
        XCTAssertTrue(model.session.isValid)
    }

    @MainActor
    func testLiveNetworkCaptureAndCleanup() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        let browser = try XCTUnwrap(model.browser)
        let view = browser.webView
        defer { controller.developerPanel?.close(); window.orderOut(nil); model.shutdown() }
        let root = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))
        browser.load(root.appendingPathComponent("first"))
        try await waitFor(view, path: "/first")
        _ = try await view.callAsyncJavaScript("""
            window.savedFetch = fetch;
            await (await fetch('/plain?token=hidden')).text();
            return true;
            """, arguments: [:], in: nil, contentWorld: .page)
        controller.showDeveloperTools()
        let tools = try XCTUnwrap(controller.developerPanel)
        let log = tools.network
        XCTAssertEqual(tools.section, .overview)
        func wait(_ condition: () -> Bool, line: UInt = #line) async throws {
            for _ in 0..<150 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail(log.notice ?? "Network recorder did not receive expected events", line: line)
        }
        try await wait { log.entries.contains { $0.url.path == "/plain" } }
        let passive = try XCTUnwrap(log.entries.first { $0.url.path == "/plain" })
        XCTAssertEqual(passive.url.query, "token=hidden")
        XCTAssertNil(passive.preview)
        XCTAssertNil(passive.method)
        XCTAssertTrue(passive.missingBody(response: true).contains("predates"))
        XCTAssertEqual(view.configuration.userContentController.userScripts.count, 2)
        let sibling = BrowserSession(url: nil, context: browser.context)
        XCTAssertTrue(sibling.webView.configuration.userContentController.userScripts.isEmpty)
        sibling.close()
        let result = try await view.callAsyncJavaScript("""
            const response = await fetch('/api?key=hidden', {method:'POST',
                headers:{'Content-Type':'application/json','X-Secret':'hidden',
                         'Authorization':'Bearer ' + 'x'.repeat(1024)},body:'{"q":7}'});
            const data = await response.json();
            const xhr = new XMLHttpRequest();
            xhr.open('GET', '/missing');
            xhr.send();
            return data.result;
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(result as? Int, 42)
        try await wait {
            log.entries.contains { $0.url.path == "/api" && $0.preview != nil && $0.timing != nil }
                && log.entries.contains { $0.url.path == "/missing" && $0.preview != nil }
        }
        let api = try XCTUnwrap(log.entries.first { $0.url.path == "/api" })
        XCTAssertEqual(api.status, 200)
        XCTAssertEqual(api.payload, #"{"q":7}"#)
        XCTAssertEqual(api.preview, #"{"result":42}"#)
        XCTAssertEqual(api.requestHeaders["authorization"], "Bearer " + String(repeating: "x", count: 1024))
        XCTAssertEqual(api.requestHeaders["x-secret"], "hidden")
        XCTAssertEqual(api.responseHeaders["x-fixture"], "local:test")
        XCTAssertEqual(api.url.query, "key=hidden")
        XCTAssertTrue(api.matches("POST /api", kind: "Fetch/XHR", errorsOnly: false))
        XCTAssertEqual(log.entries.filter { $0.url.path == "/api" }.count, 1)
        XCTAssertEqual(log.entries.filter { $0.matches("", kind: "All", errorsOnly: true) }.map(\.status), [404])
        controller.showNetwork()
        XCTAssertTrue(controller.developerPanel === tools)
        log.record(false)
        XCTAssertEqual(view.configuration.userContentController.userScripts.count, 1) // Console remains live
        _ = try await view.callAsyncJavaScript("await fetch('/paused'); return true", arguments: [:], in: nil, contentWorld: .page)
        let restored = try await view.evaluateJavaScript("fetch === savedFetch")
        XCTAssertEqual(restored as? Bool, true)
        log.clear()
        log.record(true)
        _ = try await view.callAsyncJavaScript("await fetch('/after'); return true", arguments: [:], in: nil, contentWorld: .page)
        try await wait { log.entries.contains { $0.url.path == "/after" && $0.preview != nil } }
        XCTAssertEqual(log.entries.map(\.url.path), ["/after"])
        log.preserveLog = true
        browser.load(try XCTUnwrap(URL(string: "/next?secret=hidden", relativeTo: root)?.absoluteURL))
        XCTAssertTrue(tools.window === window)
        try await waitFor(view, path: "/next")
        try await wait { log.entries.contains { $0.url.path == "/next" && $0.timing != nil } }
        let doc = try XCTUnwrap(log.entries.first { $0.url.path == "/next" })
        XCTAssertEqual(doc.status, 200)
        XCTAssertEqual(doc.method, "GET")
        XCTAssertEqual(doc.responseHeaders["content-type"], "text/html")
        XCTAssertEqual(doc.url.query, "secret=hidden")
        XCTAssertTrue(doc.missingBody(response: true).contains("browser-managed"))
        XCTAssertTrue(log.entries.contains { $0.url.path == "/after" })
        log.preserveLog = false
        browser.load(root.appendingPathComponent("final"))
        try await waitFor(view, path: "/final")
        XCTAssertEqual(log.entries.map(\.url.path), ["/final"])
        let (other, secondPort) = try await startServer()
        defer { other.cancel() }
        // The script must catch requests made before commit callbacks even on a new origin.
        browser.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(secondPort)/early")))
        try await waitFor(view, path: "/early")
        try await wait { log.entries.contains { $0.url.path == "/startup" && $0.preview != nil } }
        let startup = try XCTUnwrap(log.entries.first { $0.url.path == "/startup" })
        XCTAssertTrue(startup.missingBody(response: false).contains("no payload"))
        XCTAssertEqual(view.configuration.userContentController.userScripts.count, 2)
        XCTAssertTrue(controller.developerPanel === tools)
        XCTAssertTrue(tools.window === window)
        _ = try await view.evaluateJavaScript("window.wrappedFetch = fetch; void 0")
        tools.close()
        XCTAssertTrue(view.configuration.userContentController.userScripts.isEmpty)
        let unwrapped = try await view.evaluateJavaScript("fetch !== wrappedFetch")
        XCTAssertEqual(unwrapped as? Bool, true)
        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertNil(browser.network)
    }

    @MainActor
    func testCompactAddressIconReloadsTheFocusedPage() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.contentMinSize.width = 1200 // Centering and the expanded editor require a wide toolbar.
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        let browser = try XCTUnwrap(model.browser)
        let field = try XCTUnwrap((window.firstResponder as? NSTextView)?.delegate as? NSTextField)
        let tab = try XCTUnwrap(field.superview)
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/long/path/to/a/document?view=full"))
        field.stringValue = url.absoluteString
        XCTAssertTrue(field.sendAction(field.action, to: field.target))
        try await waitFor(browser.webView, path: url.path)
        window.layoutIfNeeded()
        XCTAssertEqual(field.stringValue, url.absoluteString)
        XCTAssertEqual(field.lineBreakMode, .byTruncatingTail)
        XCTAssertLessThanOrEqual(tab.bounds.width, 208)
        XCTAssertEqual(tab.convert(tab.bounds, to: nil).midX, window.frame.width / 2, accuracy: 1)
        let icon = try XCTUnwrap(tab.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "Reload Page" })
        XCTAssertTrue(icon.trackingAreas.contains { $0.owner as? NSView === tab })
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil,
                                                  eventNumber: 0, trackingNumber: 0, userData: nil))
        }
        tab.mouseExited(with: try event(.mouseExited))
        let globe = try XCTUnwrap(icon.image?.tiffRepresentation)
        tab.mouseEntered(with: try event(.mouseEntered))
        XCTAssertNotEqual(icon.image?.tiffRepresentation, globe)
        _ = try await browser.webView.evaluateJavaScript("document.title = 'Edited'")
        icon.performClick(nil)
        try await waitFor(browser.webView, path: url.path)
        XCTAssertEqual(browser.title, "Local page")
        tab.mouseExited(with: try event(.mouseExited))
        XCTAssertEqual(icon.image?.tiffRepresentation, globe)
        controller.focusAddress()
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        window.layoutIfNeeded()
        XCTAssertGreaterThan(field.bounds.width, 400)
        XCTAssertEqual(editor.string, url.absoluteString)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: url.absoluteString.utf16.count))
        editor.insertText("/more", replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
        XCTAssertEqual(editor.string, url.absoluteString + "/more")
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
        XCTAssertEqual(model.session.workspace.selectedIndex, 1)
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
        XCTAssertNotNil(try destination.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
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
        // Finishing a WebKit navigation doesn't mean AppKit has finished
        // laying out the toolbar or installed its shared field editor.
        func focusEditor() async throws -> NSTextView {
            window.layoutIfNeeded()
            controller.focusAddress()
            for _ in 0..<50 {
                if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor { return editor }
                try await Task.sleep(for: .milliseconds(10))
            }
            return try XCTUnwrap(window.firstResponder as? NSTextView)
        }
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
        let field = try XCTUnwrap(editor.delegate as? NSTextField)
        let anchor = window.convertToScreen(field.convert(field.bounds, to: nil))
        XCTAssertEqual(popup.frame.width, max(400, anchor.width), accuracy: 1)
        XCTAssertEqual(popup.frame.midX, anchor.midX, accuracy: 1)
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
        editor = try await focusEditor()
        typePrefix()
        XCTAssertEqual(editor.string, "127.0")
        let current = try XCTUnwrap(panel())
        let rows = current.contentView?.subviews.compactMap { $0 as? NSButton } ?? []
        let row = try XCTUnwrap(rows.first { $0.title.contains("/second") })
        XCTAssertEqual(row.frame.width, current.frame.width - 8, accuracy: 1)
        row.performClick(nil)
        try await waitFor(browser.webView, path: "/second")
        window.layoutIfNeeded()
        XCTAssertLessThanOrEqual(field.bounds.width, 208)
        XCTAssertNil(panel())

        // Return with no explicit choice must keep the typed address.
        editor = try await focusEditor()
        let typed = "127.0.0.1:\(port)/fir"
        editor.insertText(typed, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        XCTAssertEqual(panel()?.completion, first)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor(browser.webView, path: "/fir")
        XCTAssertNil(panel())

        editor = try await focusEditor()
        typePrefix()
        XCTAssertNotNil(panel())
        model.activateProfile(.ephemeral)
        XCTAssertNil(panel())
        let privateEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
        privateEditor.insertText("127.0", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertNil(panel())
    }

    @MainActor @discardableResult
    private func loadPage(_ path: String, port: UInt16, in model: WorkspaceController) async throws -> Tab {
        let browser = try XCTUnwrap(model.browser)
        browser.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(path)")))
        try await waitFor(browser.webView, path: path)
        for _ in 0..<100 where !browser.finishedGET { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(browser.finishedGET)
        return try XCTUnwrap(model.session.tab)
    }

    @MainActor
    func testCollapsedWorkspaceHibernatesOnlyInactivePagesUntilSelected() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }

        let personal = model.session.selectedWorkspace
        let warm = try await loadPage("/warm", port: port, in: model)
        model.newBrowser()
        model.split(.right, browser: true)
        model.addWorkspace("Project")
        let project = model.session.selectedWorkspace
        let fields = """
        document.body.innerHTML = `<input type="hidden" value="metadata"><input type="search"><input type="submit">
            <input type="text" role="combobox" value="is:issue is:open"><textarea hidden></textarea>`; void 0
        """
        let page = try await loadPage("/project", port: port, in: model)
        _ = try await model.browser?.webView.evaluateJavaScript(fields)
        let released = { [weak view = model.browser?.webView] in view == nil }
        model.newBrowser()
        try await loadPage("/draft", port: port, in: model)
        let editor = try XCTUnwrap(model.browser?.webView)
        _ = try await editor.evaluateJavaScript(fields + "; document.querySelector('[type=search]').value='unsaved'; void 0")
        model.newTerminal()
        let shell = try XCTUnwrap(model.terminal)
        model.newBrowser()
        let pinned = try await loadPage("/pinned", port: port, in: model)
        model.togglePin(pinned.id)
        model.newBrowser()
        let visible = try await loadPage("/visible", port: port, in: model)

        model.toggleGroup(project)
        await model.hibernateBackgroundPages(keeping: 0)
        XCTAssertEqual(model.sleepingCount, 0, "Collapse is visual by default")
        model.toggleGroup(project)
        model.settings.hibernateCollapsedWorkspaces = true
        XCTAssertEqual(model.settings.backgroundLimit, 0)
        model.toggleGroup(project)
        XCTAssertFalse(released(), "Allow a quick undo before releasing views")
        for _ in 0..<120 where model.lastHibernationSkips == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(model.isSleeping(page))
        XCTAssertEqual(model.sleepingCount, 1)
        XCTAssertTrue(released(), "The WKWebView itself should be released")
        XCTAssertEqual(model.lastHibernationSkips, [.expanded: 1, .split: 2, .pinned: 1, .active: 1, .controls: 1])
        let draft = try await editor.evaluateJavaScript("document.querySelector('[type=search]').value")
        XCTAssertEqual(draft as? String, "unsaved")
        XCTAssertNotNil(shell.surface)
        XCTAssertNotNil(model.live[pinned.focus])
        XCTAssertNotNil(model.live[warm.focus])
        XCTAssertNotNil(model.live[visible.focus])
        XCTAssertEqual(model.session.tab?.id, visible.id)

        // The visible page becomes eligible only after leaving the workspace.
        // It must not displace a less recent page in the expanded workspace.
        model.select(personal)
        model.settings.backgroundLimit = 3
        await model.hibernateBackgroundPages(keeping: 1)
        XCTAssertTrue(model.isSleeping(visible))
        XCTAssertNotNil(model.live[warm.focus])
        model.toggleGroup(project)
        XCTAssertTrue(model.isSleeping(page))
        XCTAssertNil(model.live[page.focus])
        model.select(project, tab: page.id)
        try await waitFor(try XCTUnwrap(model.browser?.webView), path: "/project")
        XCTAssertFalse(model.isSleeping(page))
        XCTAssertTrue(model.isSleeping(visible))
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
        try await loadPage("/one", port: port, in: model)
        try await loadPage("/two", port: port, in: model)
        model.newBrowser()
        try await loadPage("/draft", port: port, in: model)
        let editor = try XCTUnwrap(model.browser)
        _ = try await editor.webView.evaluateJavaScript("document.body.innerHTML='<textarea>unsaved</textarea>'; void 0")
        model.newBrowser()
        try await loadPage("/pinned", port: port, in: model)
        let pin = try XCTUnwrap(model.session.tab)
        model.togglePin(pin.id)
        model.newBrowser()
        try await loadPage("/recent", port: port, in: model)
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
        XCTAssertEqual(model.lastHibernationSkips, [.active: 1, .input: 1, .pinned: 1, .controls: 1])
        XCTAssertTrue(released())
        XCTAssertNotNil(terminal.surface)
        XCTAssertNotNil(model.live[pin.focus])
        model.openLink(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/two")))
        XCTAssertEqual(model.session.tab?.id, first.id)
        let restored = try XCTUnwrap(model.browser)
        try await waitFor(restored.webView, path: "/two")
        XCTAssertTrue(restored.webView.canGoBack)
        XCTAssertEqual(model.sleepingCount, 0)
        let value = try await editor.webView.evaluateJavaScript("document.querySelector('textarea').value")
        XCTAssertEqual(value as? String, "unsaved")
    }

    @MainActor
    func testAppLinkButtonAndNewWindowLinkRequireConfirmation() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
            window.orderOut(nil)
            model.shutdown()
        }
        let browser = try XCTUnwrap(model.browser)
        let view = browser.webView
        let page = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/signin"))
        let callback = try XCTUnwrap(URL(string: "claude://oauth/callback?code=example%2Bcode&state=123#done"))
        let app = URL(fileURLWithPath: "/Applications/Fixture.app")
        var lookups: [String] = []
        var opened: [URL] = []
        browser.appLinks.applicationForURL = { url in
            lookups.append(url.absoluteString)
            return app
        }
        browser.appLinks.open = { url, application in
            XCTAssertEqual(application, app)
            opened.append(url)
        }
        browser.load(page)
        try await waitFor(view, path: "/signin")
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<button>Open Claude</button>';
            const button = document.querySelector('button');
            button.onclick = () => { location.href = '\(callback.absoluteString)' };
            button.click();
            """)
        // A scripted click alone must not trigger even the app lookup.
        _ = try await view.evaluateJavaScript("document.readyState")
        XCTAssertTrue(lookups.isEmpty)
        XCTAssertNil(window.attachedSheet)

        // Use Return so the real WebKit control activates even when the hosted
        // test window isn't frontmost and would swallow the first mouse click.
        func activateAndRespond(_ response: NSApplication.ModalResponse, line: UInt = #line) async throws {
            XCTAssertTrue(window.makeFirstResponder(view))
            _ = try await view.evaluateJavaScript("document.querySelector('button, a').focus()")
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let key = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
                window.sendEvent(key)
            }
            for _ in 0..<100 where window.attachedSheet == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            let sheet = try XCTUnwrap(window.attachedSheet, line: line)
            XCTAssertTrue(opened.isEmpty)
            window.endSheet(sheet, returnCode: response)
            for _ in 0..<100 where window.attachedSheet != nil {
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        try await activateAndRespond(.alertFirstButtonReturn)
        XCTAssertTrue(opened.isEmpty)
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<a target="_blank">Open Claude</a>';
            document.querySelector('a').href = '\(callback.absoluteString)';
            """)
        try await activateAndRespond(.alertSecondButtonReturn)
        for _ in 0..<100 where opened.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(lookups, ["claude://", "claude://"])
        XCTAssertEqual(opened, [callback])
        XCTAssertEqual(view.url, page)
        XCTAssertEqual(model.session.workspace.tabs.count, 1)
        XCTAssertEqual(model.session.tab?.current.content, .browser(page))
        XCTAssertEqual(model.library.entries(.history, in: model.profile).map(\.url), [page])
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

    private func writeExtensionFixture(at root: URL) throws -> String {
        let manifest = """
        {"manifest_version":3,"name":"Corpus fixture","version":"1.0","description":"Injection test",
         "permissions":["storage"], "optional_permissions":["cookies"],
         "optional_host_permissions":["https://example.org/*"],
         "content_scripts":[{"matches":["http://127.0.0.1/*"],"js":["early.js"],"run_at":"document_start","world":"MAIN"},
                            {"matches":["http://127.0.0.1/*"],"js":["hello.js"],"run_at":"document_end"}],
         "web_accessible_resources":[{"matches":["http://127.0.0.1/*"],"resources":["picker.html"]}]}
        """
        try Data(manifest.utf8).write(to: root.appendingPathComponent("manifest.json"))
        // As with a passkey extension, the page-world script runs first, then
        // an isolated content script puts the extension's picker in a frame.
        let hello = """
        document.documentElement.dataset.corpus = 'injected';
        const frame = document.createElement('iframe');
        frame.src = browser.runtime.getURL('picker.html');
        document.body.appendChild(frame);
        """
        try Data(hello.utf8).write(to: root.appendingPathComponent("hello.js"))
        let early = """
        window.corpusEarly = document.readyState;
        window.corpusPicker = new Promise(resolve => addEventListener('message', event => {
            if (event.data === 'picker-ready') resolve(event.origin);
        }));
        """
        try Data(early.utf8).write(to: root.appendingPathComponent("early.js"))
        try Data("<script src='picker.js'></script>".utf8).write(to: root.appendingPathComponent("picker.html"))
        try Data("parent.postMessage('picker-ready', '*')".utf8).write(to: root.appendingPathComponent("picker.js"))
        return manifest
    }

    @MainActor
    func testExtensionInjectionIsolationUpdateAndRevocation() async throws {
        guard #available(macOS 15.4, *) else { throw XCTSkip("WKWebExtension needs macOS 15.4") }
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = URL.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let manifest = try writeExtensionFixture(at: root)
        let bundle = try await WKWebExtension(resourceBaseURL: root)
        let install = ExtensionInstallation(url: root, identifier: "local.test", team: "A", codeHash: Data([1]), build: "1")
        let fixture = try ExtensionPackage(installation: install, bundle: bundle)
        XCTAssertEqual(fixture.access.sites, ["http://127.0.0.1/*"])
        XCTAssertEqual(fixture.access.permissions, ["storage"])
        let profile = BrowserProfile(id: UUID(), name: "Test")
        let approvals = ExtensionApprovals(profile: profile.id, defaults: defaults)
        let approval = fixture.approval(previous: nil)
        approvals.save(approval)
        let context = BrowserContext(profile, extensionDefaults: defaults)
        let host = try XCTUnwrap(context.extensions as? ExtensionHost)
        let browser = BrowserSession(url: nil, context: context)
        let other = BrowserSession(url: nil, context: BrowserContext(.ephemeral, extensionDefaults: defaults))
        defer {
            browser.close()
            other.close()
            host.shutdown()
        }
        host.focus(browser.webView)
        XCTAssertTrue(host.window.active?.view === browser.webView)
        XCTAssertTrue(browser.webView.configuration.webExtensionController === host.controller)
        XCTAssertNil(other.webView.configuration.webExtensionController)
        XCTAssertTrue(host.controller.configuration.defaultWebsiteDataStore === context.store)
        host.reconcile([fixture], issues: [])
        let loaded = try XCTUnwrap(host.loaded[fixture.id], host.issues.joined())
        XCTAssertFalse(loaded.hasAccessToPrivateData)
        XCTAssertTrue(loaded.hasPermission(.storage))
        XCTAssertFalse(loaded.hasPermission(.cookies))
        XCTAssertEqual(loaded.uniqueIdentifier, "local.test (A)")
        XCTAssertFalse(loaded.hasPermission(.nativeMessaging))
        XCTAssertNotNil(loaded.deniedPermissions[.nativeMessaging])
        XCTAssertTrue(loaded.unsupportedAPIs.contains("browser.runtime.sendNativeMessage"))
        XCTAssertTrue(loaded.unsupportedAPIs.contains("browser.runtime.connectNative"))

        func visit(_ browser: BrowserSession, path: String) async throws -> Bool {
            browser.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(path)")))
            try await waitFor(browser.webView, path: path)
            let value = try await browser.webView.evaluateJavaScript("document.documentElement.dataset.corpus === 'injected'")
            return try XCTUnwrap(value as? Bool)
        }
        let first = try await visit(browser, path: "/permitted")
        XCTAssertTrue(first)
        let early = try await browser.webView.evaluateJavaScript("window.corpusEarly")
        XCTAssertEqual(early as? String, "loading")
        let picker = try await browser.webView.callAsyncJavaScript("""
            return Promise.race([window.corpusPicker, new Promise(resolve => setTimeout(() => resolve('timeout'), 3000))])
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(picker as? String, "webkit-extension://\(approval.origin.uuidString.lowercased())")
        let isolated = try await visit(other, path: "/private")
        XCTAssertFalse(isolated)
        let next = ExtensionInstallation(url: root, identifier: fixture.id, team: "A", codeHash: Data([2]), build: "2")
        let update = try ExtensionPackage(installation: next, bundle: bundle)
        host.reconcile([update], issues: [])
        let replacement = try XCTUnwrap(host.loaded[fixture.id])
        XCTAssertTrue(replacement.isLoaded)
        XCTAssertFalse(loaded.isLoaded)
        XCTAssertEqual(replacement.uniqueIdentifier, loaded.uniqueIdentifier)
        let expanded = manifest.replacingOccurrences(of: "\"permissions\":[\"storage\"]",
                                                     with: "\"permissions\":[\"storage\",\"tabs\"]")
        try Data(expanded.utf8).write(to: root.appendingPathComponent("manifest.json"))
        let expandedBundle = try await WKWebExtension(resourceBaseURL: root)
        let expandedInstall = ExtensionInstallation(url: root, identifier: fixture.id, team: "A", codeHash: Data([3]), build: "3")
        host.reconcile([try ExtensionPackage(installation: expandedInstall, bundle: expandedBundle)], issues: [])
        XCTAssertTrue(host.reviewNeeded.contains(fixture.id))
        XCTAssertFalse(replacement.isLoaded)
        XCTAssertNil(host.loaded[fixture.id])
        let changed = ExtensionInstallation(url: root, identifier: fixture.id, team: "B", codeHash: Data([4]), build: "3")
        host.reconcile([try ExtensionPackage(installation: changed, bundle: bundle)], issues: [])
        XCTAssertTrue(host.reviewNeeded.contains(fixture.id))
        XCTAssertFalse(loaded.isLoaded)
        let paused = try await visit(browser, path: "/paused")
        XCTAssertFalse(paused)
        host.reconcile([update], issues: [])
        XCTAssertEqual(host.loaded[fixture.id]?.uniqueIdentifier, "local.test (A)")
        try host.disable(fixture.id)
        host.reconcile([update], issues: [])
        XCTAssertTrue(host.loaded.isEmpty)
        let disabled = try await visit(browser, path: "/disabled")
        XCTAssertFalse(disabled)
        XCTAssertFalse(ExtensionApprovals(profile: profile.id, defaults: defaults).hasEnabled)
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

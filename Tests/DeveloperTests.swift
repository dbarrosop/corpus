import Network
import SwiftUI
import XCTest
@testable import Corpus

final class DeveloperTests: XCTestCase {
    @MainActor
    func testNetworkLogBoundariesAndHAR() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/path?key=hidden#token"))
        XCTAssertEqual(NetworkEntry.requestURL(url), url)
        XCTAssertNil(NetworkEntry.requestURL(URL(string: "https://user:pass@example.org/")))
        XCTAssertNil(NetworkEntry.requestURL(URL(string: "data:text/plain,hidden")))
        let fields = NetworkEntry.headers(["Set-Cookie": "hidden", "Authorization": "hidden", "Cookie": "hidden",
                                           "X-API-Key": "hidden", "Content-Type": "application/json"])
        XCTAssertEqual(fields, ["set-cookie": "hidden", "authorization": "hidden", "cookie": "hidden",
                                "x-api-key": "hidden", "content-type": "application/json"])
        let browser = BrowserSession(url: nil)
        let log = NetworkRecorder(browser: browser)
        defer { log.close(); browser.close() }
        let sample = try JSONDecoder().decode(ResourceSample.self, from: Data("""
            {"url":"\(url.absoluteString)","type":"fetch","start":1000,"duration":2,"status":401,"transfer":123}
            """.utf8))
        log.receive(Array(repeating: sample, count: 1001))
        XCTAssertEqual(log.entries.count, 1001)
        XCTAssertEqual(Set(log.entries.map(\.id)).count, 1001)
        var row = try XCTUnwrap(log.entries.last)
        row.payload = "hidden input"
        row.preview = "hidden response"
        row.requestHeaders = ["authorization": "hidden"]
        row.responseHeaders = fields
        XCTAssertTrue(row.matches("401 example", kind: "Fetch/XHR", errorsOnly: true))
        XCTAssertTrue(row.matches("key=hidden", kind: "All", errorsOnly: false))
        XCTAssertFalse(row.matches("", kind: "Doc", errorsOnly: false))
        var sensitive = row
        sensitive.failure = "hidden failure detail"
        sensitive.responseHeaders["content-type"] = "application/hidden"
        sensitive.responseHeaders["location"] = "https://example.org/next?hidden=1"
        let sanitized = try NetworkArchive.data([sensitive], sanitized: true)
        let redacted = String(decoding: sanitized, as: UTF8.self)
        XCTAssertFalse(redacted.contains("hidden"))
        XCTAssertFalse(redacted.contains("#token"))
        row.requestHeaders["cookie"] = "sid=abc==; lang=en"
        row.responseHeaders["set-cookie"] = "token=updated; HttpOnly; Secure"
        let data = try NetworkArchive.data([row])
        let archive = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        XCTAssertEqual(archive["log"]?["version"] as? String, "1.2")
        let entries = try XCTUnwrap(archive["log"]?["entries"] as? [[String: Any]])
        let request = try XCTUnwrap(entries.first?["request"] as? [String: Any])
        XCTAssertEqual(request["url"] as? String, url.absoluteString)
        XCTAssertEqual((request["queryString"] as? [[String: String]])?.first?["value"], "hidden")
        XCTAssertEqual((request["postData"] as? [String: String])?["text"], "hidden input")
        XCTAssertEqual((request["cookies"] as? [[String: String]])?.first?["value"], "abc==")
        XCTAssertTrue((request["headers"] as? [[String: String]])?.contains(["name": "authorization", "value": "hidden"]) == true)
        let response = try XCTUnwrap(entries.first?["response"] as? [String: Any])
        XCTAssertEqual((response["content"] as? [String: Any])?["text"] as? String, "hidden response")
        XCTAssertEqual((response["cookies"] as? [[String: Any]])?.first?["value"] as? String, "updated")
        XCTAssertEqual(response["status"] as? Int, 401)
        XCTAssertEqual(response["_transferSize"] as? Int, 123)
        XCTAssertEqual(RequestDetails.format("plain text"), "plain text")
        XCTAssertTrue(RequestDetails.format(#"{"number":42}"#).contains("\n"))
    }

    func testRequestCurl() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/items?tag=a&tag=b"))
        var row = NetworkEntry(url: url, type: "fetch", start: 0)
        row.method = "PATCH"
        row.requestHeaders = ["authorization": "Bearer test", "x-text": "a'b", "@file": "ignored"]
        row.payload = "@don't $(echo run)"
        let curl = TerminalLinks.curl(for: row)
        XCTAssertEqual(curl, #"curl --globoff --request 'PATCH' --header 'authorization: Bearer test'"#
                       + #" --header 'x-text: a'\''b' --data-raw '@don'\''t $(echo run)' -- 'https://example.org/items?tag=a&tag=b'"#)
        row.setPayload(Data([0, 255, 13]))
        XCTAssertTrue(TerminalLinks.curl(for: row).contains("base64 -D | curl"))
        XCTAssertEqual(row.bodyData(response: false), Data([0, 255, 13]))
    }

    @MainActor
    func testNavigationHeadersAndQueryParameters() throws {
        let browser = BrowserSession(url: nil)
        let log = NetworkRecorder(browser: browser)
        defer { browser.close() }
        let url = try XCTUnwrap(URL(string: "https://example.org/items?tag=a%26b&tag=c&empty=#section"))
        var request = URLRequest(url: url)
        request.setValue("session=fixture", forHTTPHeaderField: "Cookie")
        request.setValue("Bearer fixture", forHTTPHeaderField: "Authorization")
        log.willNavigate(request)
        log.started()
        let responseURL = try XCTUnwrap(URL(string: "https://example.org/items?tag=a%26b&tag=c&empty="))
        log.response(try XCTUnwrap(HTTPURLResponse(url: responseURL, statusCode: 200, httpVersion: "HTTP/1.1",
                                                  headerFields: ["Set-Cookie": "session=updated; HttpOnly"])))
        let row = try XCTUnwrap(log.entries.first)
        XCTAssertEqual(row.url, url)
        XCTAssertEqual(row.name, "items?tag=a%26b&tag=c&empty=")
        XCTAssertEqual(row.queryItems.map(\.name), ["tag", "tag", "empty"])
        XCTAssertEqual(row.queryItems.map(\.value), ["a&b", "c", ""])
        XCTAssertFalse(row.matchesURL(try XCTUnwrap(URL(string: "https://example.org/items?tag=other"))))
        XCTAssertEqual(row.requestHeaders["cookie"], "session=fixture")
        XCTAssertEqual(row.requestHeaders["authorization"], "Bearer fixture")
        XCTAssertEqual(row.responseHeaders["set-cookie"], "session=updated; HttpOnly")
    }

    @MainActor
    func testNetworkStatusHighlighting() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/"))
        var row = NetworkEntry(url: url, type: "fetch", start: 0)
        XCTAssertEqual(row.statusColor, .primary) // pending
        row.duration = 1
        XCTAssertEqual(row.statusColor, .primary) // status not exposed
        for code in [100, 199, 200, 204, 299, 300, 302, 304, 399, 400, 503] {
            row.status = code
            XCTAssertEqual(row.statusColor, code < 200 || code >= 300 ? .red : .primary, "HTTP \(code)")
            XCTAssertEqual(row.matches("", kind: "All", errorsOnly: true), code >= 400, "HTTP \(code)")
        }
        row.status = nil
        row.failure = "Fetch failed"
        XCTAssertEqual(row.statusColor, .red)
        XCTAssertTrue(row.failed)
    }

    @MainActor
    func testCrossOriginRequestPreviews() async throws {
        let (page, port) = try await startServer()
        defer { page.cancel() }
        let (api, apiPort) = try await startServer()
        defer { api.cancel() }
        let browser = BrowserSession(url: nil)
        let log = NetworkRecorder(browser: browser)
        defer { browser.close() }
        let view = browser.webView
        browser.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/early")))

        func response(_ path: String) async throws -> NetworkEntry {
            for _ in 0..<150 {
                if let row = log.entries.first(where: { $0.url.path == path }),
                   row.preview != nil || row.previewState == "opaque" { return row }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail(log.notice ?? "Missing preview for \(path)")
            throw URLError(.timedOut)
        }

        // Capture at document start even if the tools were opened on a blank tab.
        _ = try await response("/startup")
        let corsURL = "http://127.0.0.1:\(apiPort)/cors"
        _ = try await view.callAsyncJavaScript("""
            const xhr = new XMLHttpRequest();
            xhr.open('POST', '/api-json?filter=a%26b');
            xhr.setRequestHeader('Authorization', 'Bearer fixture');
            xhr.setRequestHeader('X-Parts', 'one');
            xhr.setRequestHeader('x-parts', 'two');
            xhr.responseType = 'json';
            xhr.send();
            const form = new XMLHttpRequest();
            form.open('POST', url + '-form');
            form.setRequestHeader('Accept', 'text/plain');
            form.send(new URLSearchParams({q: 'a b'}));
            await fetch(url + '?secret=hidden', {method: 'POST',
                headers: {'Content-Type': 'text/plain'}, body: 'cross-origin fetch'});
            await fetch(url + '-opaque', {method: 'POST', mode: 'no-cors', body: 'opaque request'});
            return true;
            """, arguments: ["url": corsURL], in: nil, contentWorld: .page)
        let json = try await response("/api-json")
        XCTAssertEqual(json.preview, #"{"result":42}"#)
        XCTAssertEqual(json.url.query, "filter=a%26b")
        XCTAssertEqual(json.requestHeaders["authorization"], "Bearer fixture")
        XCTAssertEqual(json.requestHeaders["x-parts"], "one, two")
        XCTAssertEqual(json.responseHeaders["x-fixture"], "local:test")
        let cors = try await response("/cors")
        XCTAssertEqual(cors.payload, "cross-origin fetch")
        XCTAssertEqual(cors.requestHeaders, ["content-type": "text/plain"])
        XCTAssertEqual(cors.url.query, "secret=hidden")
        XCTAssertEqual(cors.responseHeaders["x-fixture"], "local:test")
        let form = try await response("/cors-form")
        XCTAssertEqual(form.payload, "q=a+b")
        XCTAssertEqual(form.requestHeaders, ["accept": "text/plain"])
        XCTAssertEqual(form.responseHeaders["x-fixture"], "local:test")
        let opaque = try await response("/cors-opaque")
        XCTAssertEqual(opaque.payload, "opaque request")
        XCTAssertNil(opaque.preview)
    }

    @MainActor
    func testDeveloperScriptsPauseAndClose() async throws {
        let (page, port) = try await startServer()
        defer { page.cancel() }
        let browser = BrowserSession(url: nil)
        let tools = DeveloperTools(browser: browser)
        defer { browser.close() }
        let view = browser.webView
        func load(_ path: String, title: String) async throws {
            browser.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/\(path)")))
            for _ in 0..<150 where view.isLoading || view.title != title {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(view.title, title)
        }
        func checkScripts(network: Bool, console: Bool, line: UInt = #line) async throws {
            let expected = [network, network, console]
            var scripts: [Bool]?
            for _ in 0..<100 {
                scripts = try await view.evaluateJavaScript("""
                    [window.fetch, XMLHttpRequest.prototype.send, console.log].map(
                        fn => !Function.prototype.toString.call(fn).includes('[native code]'))
                    """) as? [Bool]
                if scripts == expected { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(scripts, expected, line: line)
        }
        try await load("early", title: "Early")
        try await checkScripts(network: true, console: true)
        tools.network.record(false)
        try await checkScripts(network: false, console: true)
        try await load("fixture", title: "Local page")
        try await checkScripts(network: false, console: true)
        tools.network.record(true)
        try await checkScripts(network: true, console: true)
        tools.close()
        try await checkScripts(network: false, console: false)
        try await load("early", title: "Early")
        try await checkScripts(network: false, console: false)
    }

    @MainActor
    func testCompleteNetworkBodiesAndBurst() async throws {
        let (page, port) = try await startServer()
        defer { page.cancel() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/fixture"))
        let browser = BrowserSession(url: url)
        defer { browser.close() }
        let view = browser.webView
        for _ in 0..<150 where view.title != "Local page" {
            try await Task.sleep(for: .milliseconds(20))
        }
        // Keep the large fixture in Chromium. The page consumes the original
        // Request and Response; the recorder must read independent copies.
        _ = try await view.evaluateJavaScript("""
            window.fetch = async (input, init) => {
                if (input instanceof Request) return new Response(await input.text());
                return new Response(init?.body || 'ok');
            }; void 0
            """)
        let log = NetworkRecorder(browser: browser)
        let size = try await view.callAsyncJavaScript("""
            const big = '🌍'.repeat(800000) + 'end';
            const req = new Request('/large', {method: 'POST', body: big});
            const text = await (await fetch(req)).text();
            await fetch('/bytes', {method: 'PUT', body: new Uint8Array([0,255,1])});
            const form = new FormData();
            form.append('name', 'test value');
            await fetch('/form', {method: 'POST', body: form});
            await Promise.all(Array.from({length: 100}, (_, i) => fetch('/burst?i=' + i)));
            return text.length;
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(size as? Int, 1_600_003)
        for _ in 0..<300 where log.entries.filter({ $0.preview != nil }).count < 103 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let large = try XCTUnwrap(log.entries.first { $0.url.path == "/large" }, log.notice ?? "")
        XCTAssertEqual(large.payload?.utf8.count, 3_200_003)
        XCTAssertEqual(large.preview?.utf8.count, 3_200_003)
        XCTAssertTrue(large.preview?.hasSuffix("end") == true)
        let bytes = try XCTUnwrap(log.entries.first { $0.url.path == "/bytes" })
        XCTAssertEqual(bytes.bodyData(response: false), Data([0, 255, 1]))
        XCTAssertEqual(bytes.bodyData(response: true), Data([0, 255, 1]))
        let form = try XCTUnwrap(log.entries.first { $0.url.path == "/form" })
        XCTAssertTrue(form.payload?.contains("test value") == true)
        XCTAssertTrue(form.requestHeaders["content-type"]?.contains("boundary=") == true)
        XCTAssertEqual(log.entries.filter { $0.url.path == "/burst" && $0.preview == "ok" }.count, 100)
    }
}

extension DeveloperTests {
    @MainActor
    func testDoubleCommandKOverridesPageShortcut() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let previousMenu = NSApp.mainMenu
        NSApp.mainMenu = controller.makeMenu()
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer {
            controller.commandPalette?.orderOut(nil)
            window.orderOut(nil)
            NSApp.mainMenu = previousMenu
            model.shutdown()
        }
        let page = try XCTUnwrap(model.browser?.webView)
        page.loadHTMLString("""
            <title>Shortcut</title><input id="search" hidden>
            <script>
            const search = document.querySelector("input");
            window.presses = [];
            addEventListener("keydown", event => {
                if (event.metaKey && event.key === "k") {
                    event.preventDefault();
                    window.presses.push("⌘K");
                    search.hidden = false;
                    search.focus();
                } else if (event.key === "Escape" && !event.metaKey && !event.altKey && !event.ctrlKey && !event.shiftKey) {
                    window.presses.push("Escape");
                    search.hidden = true;
                }
            });
            addEventListener("keyup", event => {
                if (event.key === "Escape") window.presses.push("Escape up");
            });
            </script>
            """, baseURL: nil)
        for _ in 0..<100 where page.title != "Shortcut" || page.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(window.makeFirstResponder(page))
        // A newly presented Chromium widget can return shortcuts to the menu
        // without dispatching a DOM event during the initial focus transition.
        // Space the first synthetic keystroke away from that transition.
        try await Task.sleep(for: .seconds(1))
        func press(_ time: TimeInterval, repeatKey: Bool = false) throws {
            let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                     timestamp: time, windowNumber: window.windowNumber, context: nil,
                                                     characters: "k", charactersIgnoringModifiers: "k",
                                                     isARepeat: repeatKey, keyCode: 40))
            // The hosted app need not be frontmost, so target its window.
            XCTAssertTrue(window.performKeyEquivalent(with: key))
        }
        func expectPagePresses(_ expected: [String], line: UInt = #line) async throws {
            // Chromium handles keys asynchronously in the renderer.
            var presses: [String]?
            for _ in 0..<100 {
                presses = try await page.evaluateJavaScript("window.presses") as? [String]
                if presses == expected { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(presses, expected, line: line)
        }

        let start = ProcessInfo.processInfo.systemUptime
        try press(start)
        try await expectPagePresses(["⌘K"])
        XCTAssertNil(controller.commandPalette)
        try press(start + 0.3, repeatKey: true)
        try await expectPagePresses(["⌘K", "⌘K"])
        XCTAssertNil(controller.commandPalette)
        try press(start + 2.2)
        try await expectPagePresses(["⌘K", "⌘K", "⌘K"])
        XCTAssertNil(controller.commandPalette)
        try press(start + 3.8)
        try await expectPagePresses(["⌘K", "⌘K", "⌘K", "Escape", "Escape up"])
        let dismissed = try await page.evaluateJavaScript("document.querySelector('input').hidden") as? Bool
        XCTAssertEqual(dismissed, true)
        let palette = try XCTUnwrap(controller.commandPalette)
        XCTAssertTrue(palette.isVisible)
        XCTAssertTrue(palette.parent === window)

        // The user's own Escape still dismisses Corpus, even immediately afterwards.
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                    timestamp: start + 3.9, windowNumber: palette.windowNumber, context: nil,
                                                    characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                                                    isARepeat: false, keyCode: 53))
        palette.sendEvent(escape)
        XCTAssertFalse(palette.isVisible)
        XCTAssertNil(palette.parent)
    }

    @MainActor
    func testPaletteSwitchAndDispatch() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let oldMenu = NSApp.mainMenu
        let menus = controller.makeMenu()
        NSApp.mainMenu = menus
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer {
            controller.commandPalette?.orderOut(nil)
            window.orderOut(nil)
            NSApp.mainMenu = oldMenu
            model.shutdown()
        }
        let first = try XCTUnwrap(model.session.tab)
        model.renameTab(first.id, name: "Example Docs")
        model.activateProfile(.ephemeral)
        model.renameTab(try XCTUnwrap(model.session.tab?.id), name: "Private Example")
        model.activateProfile(.standard)
        model.newTerminal()
        let terminal = try XCTUnwrap(model.terminal)
        let entries = controller.paletteItems(in: menus)
        XCTAssertEqual(PaletteItem.matches(entries, query: "DOCS personal").map(\.title), ["Example Docs"])
        XCTAssertTrue(PaletteItem.matches(entries, query: "private example").isEmpty)
        XCTAssertFalse(entries.contains { $0.title == "View Page DOM" })
        XCTAssertTrue(entries.contains { $0.title == "Open Selected URL Beside Terminal" })
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: "k", charactersIgnoringModifiers: "k",
                                                 isARepeat: false, keyCode: 40))
        XCTAssertTrue(menus.performKeyEquivalent(with: key))
        let panel = try XCTUnwrap(controller.commandPalette)
        XCTAssertTrue(panel.collectionBehavior.contains([.fullScreenAuxiliary, .moveToActiveSpace]))
        XCTAssertTrue(panel.parent === window)
        panel.contentView?.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
        let table = try XCTUnwrap(scroll.documentView as? NSOutlineView)
        XCTAssertGreaterThan(table.bounds.width, 400)
        XCTAssertGreaterThan(table.tableColumns[0].width, 400)
        let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
        let workspace = try XCTUnwrap(table.item(atRow: 0) as? PaletteItem)
        XCTAssertTrue(table.isItemExpanded(workspace))
        XCTAssertEqual(table.level(forRow: 1), 1)
        XCTAssertEqual(table.level(forRow: 2), 1)
        XCTAssertEqual(table.level(forRow: 3), 0)
        XCTAssertTrue((table.item(atRow: 2) as? PaletteItem)?.current == true)
        editor.doCommand(by: #selector(NSResponder.moveRight(_:)))
        XCTAssertEqual(table.selectedRow, 1)
        editor.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        XCTAssertEqual(table.selectedRow, 0)
        editor.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        XCTAssertFalse(table.isItemExpanded(workspace))
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(table.level(forRow: table.selectedRow), 0)
        editor.doCommand(by: #selector(NSResponder.moveUp(_:)))
        editor.doCommand(by: #selector(NSResponder.moveRight(_:)))
        XCTAssertTrue(table.isItemExpanded(workspace))
        editor.doCommand(by: #selector(NSResponder.moveLeft(_:)))

        // Search expands even a collapsed parent, but Return targets the actual hit.
        editor.insertText("Example Docs", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(table.numberOfRows, 2)
        XCTAssertTrue(table.item(atRow: 0) as? PaletteItem === workspace)
        XCTAssertEqual(table.selectedRow, 1)
        editor.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        XCTAssertEqual(editor.selectedRange().location, "Example Docs".count - 1)
        XCTAssertEqual(table.selectedRow, 1)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(model.session.tab?.id, first.id)
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.parent)
        XCTAssertNotNil(terminal.surface)

        // The same panel can be reopened after the workspace changes Spaces.
        controller.showPalette()
        XCTAssertTrue(controller.commandPalette === panel)
        XCTAssertTrue(panel.parent === window)
        panel.orderOut(nil)
        XCTAssertNil(panel.parent)

        let pin = try XCTUnwrap(controller.paletteItems(in: menus).first { $0.title == "Pin Tab" })
        pin.run()
        XCTAssertTrue(model.session.tab?.isPinned == true)
        XCTAssertTrue(controller.paletteItems(in: menus).contains { $0.title == "Unpin Tab" })
    }

    @MainActor
    func testLiveElementIdentityAndEdits() async throws {
        let browser = BrowserSession(url: nil)
        let inspector = ElementInspector(browser)
        defer { inspector.clear(); browser.close() }
        let view = browser.webView
        view.loadHTMLString("""
            <title>Elements</title><body><script>
            for (let i=0; i<1001; ++i) document.body.append(document.createElement('p'));
            </script><p id="last" style="border-top-left-radius: 17px">\(String(repeating: "x", count: 60_000))</p>
            """, baseURL: nil)
        for _ in 0..<150 where view.isLoading || view.title != "Elements" {
            try await Task.sleep(for: .milliseconds(20))
        }
        func wait(_ condition: () -> Bool, line: UInt = #line) async throws {
            for _ in 0..<100 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail(inspector.summary, line: line)
        }
        inspector.selector = "p"
        inspector.refresh()
        try await wait { inspector.rows.count == 1002 }
        let last = try XCTUnwrap(inspector.rows.last)
        inspector.inspect(last.id)
        try await wait { inspector.markup.count > 60_000 }
        XCTAssertTrue(inspector.styles.contains("border-top-left-radius: 17px"))
        _ = try await view.evaluateJavaScript("document.body.prepend(document.createElement('p')); void 0")
        try await wait { inspector.rows.count == 1003 }
        XCTAssertEqual(inspector.selection, last.id)
        inspector.edit(.css)
        inspector.draft = "color: rgb(1, 2, 3);"
        inspector.apply()
        try await wait { inspector.styles.contains("color: rgb(1, 2, 3)") }
        inspector.edit(.html)
        inspector.draft = "<p id='updated'>Edited</p>"
        inspector.apply()
        try await wait { inspector.markup.contains("Edited") }
        let changed = try await view.evaluateJavaScript("document.querySelector('#updated').textContent")
        XCTAssertEqual(changed as? String, "Edited")
        _ = try await view.evaluateJavaScript("document.querySelector('#updated').textContent = 'New text'")
        try await wait { inspector.markup.contains("New text") }
    }

    @MainActor
    func testDeveloperToolsOnLivePage() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer {
            controller.developerPanel?.close()
            window.orderOut(nil)
            model.shutdown()
        }
        let view = try XCTUnwrap(model.browser?.webView)
        view.loadHTMLString("<title>Tools</title><script>window.example = 41;</script><p>Hi</p>", baseURL: nil)
        for _ in 0..<100 where view.isLoading || view.title != "Tools" {
            try await Task.sleep(for: .milliseconds(20))
        }
        controller.showDeveloperTools()
        let tools = try XCTUnwrap(controller.developerPanel)
        tools.layoutSubtreeIfNeeded()
        XCTAssertTrue(tools.window === window)
        for _ in 0..<100 where !tools.text.contains("Tools") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tools.text.contains("DOM elements"))
        controller.showNetwork()
        XCTAssertTrue(controller.developerPanel === tools)
        XCTAssertEqual(tools.section, .network)
        XCTAssertTrue(model.browser?.network === tools.network)
        tools.layoutSubtreeIfNeeded()
        let network = try XCTUnwrap(tools.contentView.subviews.first { $0 is NSHostingView<NetworkView> })
        XCTAssertGreaterThan(network.frame.height, 200)
        XCTAssertEqual(network.frame.width, tools.contentView.bounds.width)
        XCTAssertGreaterThan(network.frame.width, 400)
        tools.show(.elements)
        tools.elements.selector = "p"
        tools.elements.refresh()
        for _ in 0..<100 where tools.elements.markup.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(tools.elements.markup, "<p>Hi</p>")
        XCTAssertTrue(tools.elements.styles.contains("display: block"))
        tools.elements.selector = "["
        tools.elements.refresh()
        for _ in 0..<100 where !tools.elements.summary.contains("selector") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tools.elements.summary.contains("selector"))
        tools.show(.console)
        tools.layoutSubtreeIfNeeded()
        let stack = tools.contentView
        let row = try XCTUnwrap(stack.arrangedSubviews.last as? NSStackView)
        let editor = try XCTUnwrap(row.arrangedSubviews.first as? NSTextField)
        let run = try XCTUnwrap(row.arrangedSubviews.last as? NSButton)
        XCTAssertGreaterThan(editor.frame.width, 260)
        let scroll = try XCTUnwrap(stack.arrangedSubviews.compactMap { $0 as? NSScrollView }.first)
        XCTAssertGreaterThan(scroll.contentSize.height, 120)
        XCTAssertGreaterThan(scroll.documentView?.frame.width ?? 0, 260)
        editor.stringValue = "window.example + 1"
        run.performClick(nil)
        for _ in 0..<100 where !tools.text.contains("42") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tools.text.contains("42"))
        _ = try await view.evaluateJavaScript("""
            window.getterCalls = 0;
            const obj = {nested: {value: 42}, get sideEffect() { getterCalls++; }};
            obj.self = obj;
            console.log(obj);
            console.warn('fixture log', 42);
            """)
        for _ in 0..<100 where !tools.text.contains("fixture log") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tools.text.contains("[warn] fixture log 42"))
        XCTAssertTrue(tools.text.contains(#""nested": {"value": 42}"#))
        XCTAssertTrue(tools.text.contains("[Circular]"))
        let getterCalls = try await view.evaluateJavaScript("getterCalls")
        XCTAssertEqual(getterCalls as? Int, 0)
        let field = try XCTUnwrap(editor.currentEditor() as? NSTextView)
        field.doCommand(by: #selector(NSResponder.moveUp(_:)))
        XCTAssertEqual(field.string, "window.example + 1")
        view.loadHTMLString("<title>Next</title><script>console.info('early next')</script>", baseURL: nil)
        for _ in 0..<100 where view.isLoading || view.title != "Next" { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tools.window === window)
        for _ in 0..<100 where !tools.text.contains("early next") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tools.text.contains("fixture log"))
        XCTAssertTrue(tools.text.contains("[info] early next"))
        XCTAssertEqual(editor.stringValue, "window.example + 1")
        XCTAssertTrue(tools.elements.rows.isEmpty)
        let previous = try XCTUnwrap(model.browser)
        model.newBrowser()
        XCTAssertNil(tools.window)
        XCTAssertNil(previous.network)
        XCTAssertNil(controller.developerPanel)
    }
}

extension DeveloperTests {
    @MainActor
    func testDeveloperDockLayoutAndControls() throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        // A window manager can grow as well as shrink this window during performClick.
        let minimum = window.contentMinSize
        window.contentMinSize = controller.workspace.frame.size
        window.contentMaxSize = window.contentMinSize
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { controller.developerPanel?.close(); window.orderOut(nil); model.shutdown() }
        let workspace = controller.workspace
        workspace.layoutSubtreeIfNeeded()
        let original = workspace.canvas.frame
        controller.showNetwork()
        let tools = try XCTUnwrap(controller.developerPanel)
        XCTAssertTrue(tools.window === window)
        XCTAssertEqual(tools.frame.minX, original.minX)
        XCTAssertEqual(tools.frame.width, original.width)
        XCTAssertEqual(tools.frame.minY, original.minY)
        XCTAssertEqual(tools.frame.maxY + WorkspaceView.gutter, workspace.canvas.frame.minY)
        let divider = try XCTUnwrap(workspace.subviews.compactMap { $0 as? ResizeHandle }.first { !$0.sideBySide })
        let initialHeight = tools.frame.height
        XCTAssertTrue(divider.accessibilityPerformDecrement())
        let resized = tools.frame
        XCTAssertEqual(resized.height, initialHeight - 24)
        XCTAssertEqual(workspace.canvas.frame.maxY, original.maxY)

        let buttons = tools.subviews.compactMap { $0 as? NSButton }
        let maximize = try XCTUnwrap(buttons.first { $0.toolTip == "Maximize Developer Tools" })
        maximize.performClick(nil)
        XCTAssertEqual(tools.frame, original)
        XCTAssertTrue(workspace.canvas.isHidden)
        XCTAssertTrue(divider.isHidden)
        maximize.performClick(nil)
        XCTAssertEqual(tools.frame, resized)
        XCTAssertFalse(workspace.canvas.isHidden)
        XCTAssertFalse(divider.isHidden)

        window.contentMinSize = minimum
        window.setContentSize(minimum)
        workspace.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(workspace.canvas.frame.height, 110)
        XCTAssertGreaterThan(tools.contentView.frame.height, 100)
        XCTAssertEqual(tools.frame.maxY + WorkspaceView.gutter, workspace.canvas.frame.minY)
        let close = try XCTUnwrap(buttons.first { $0.toolTip == "Close Developer Tools" })
        close.performClick(nil)
        XCTAssertNil(controller.developerPanel)
        XCTAssertNil(tools.window)
        XCTAssertNil(model.browser?.network)
        XCTAssertEqual(workspace.canvas.frame.minY, original.minY)
        XCTAssertTrue(divider.isHidden)
    }

    @MainActor
    func testMinimizedDeveloperToolsKeepCapturing() async throws {
        let (page, port) = try await startServer()
        defer { page.cancel() }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { controller.developerPanel?.close(); window.orderOut(nil); model.shutdown() }
        let browser = try XCTUnwrap(model.browser)
        let view = browser.webView
        controller.showDeveloperTools()
        let tools = try XCTUnwrap(controller.developerPanel)
        let docked = tools.frame
        tools.show(.console)
        let minimize = try XCTUnwrap(tools.subviews.compactMap { $0 as? NSButton }
            .first { $0.toolTip == "Minimize Developer Tools" })
        minimize.performClick(nil)
        XCTAssertEqual(tools.mode, .minimized)
        XCTAssertEqual(tools.frame.height, DeveloperTools.barHeight)
        XCTAssertTrue(tools.contentView.isHidden)
        XCTAssertFalse(controller.workspace.canvas.isHidden)
        XCTAssertTrue(tools.network.recording)
        browser.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/early")))
        for _ in 0..<150 where view.title != "Early" { try await Task.sleep(for: .milliseconds(20)) }
        _ = try await view.callAsyncJavaScript("""
            console.log('while minimized');
            await fetch('/api?minimized=yes', {method:'POST', body:'background'});
            return true;
            """, arguments: [:], in: nil, contentWorld: .page)
        for _ in 0..<150 where !tools.network.entries.contains(where: { $0.url.path == "/api" && $0.preview != nil }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let entry = try XCTUnwrap(tools.network.entries.first { $0.url.path == "/api" })
        XCTAssertEqual(entry.payload, "background")
        XCTAssertEqual(entry.preview, #"{"result":42}"#)
        for _ in 0..<100 where !tools.network.entries.contains(where: { $0.url.path == "/startup" }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(tools.network.entries.contains { $0.url.path == "/startup" })
        XCTAssertEqual(tools.mode, .minimized)
        // The restored dock retains its height but follows the current window width.
        window.setContentSize(NSSize(width: window.contentMinSize.width, height: controller.workspace.bounds.height))
        controller.showDeveloperTools()
        XCTAssertTrue(controller.developerPanel === tools)
        XCTAssertEqual(tools.section, .console)
        XCTAssertEqual(tools.frame.height, docked.height)
        XCTAssertEqual(tools.frame.minY, docked.minY)
        XCTAssertEqual(tools.frame.width, controller.workspace.canvas.frame.width)
        XCTAssertEqual(tools.frame.minX, controller.workspace.canvas.frame.minX)
        for _ in 0..<100 where !tools.text.contains("while minimized") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tools.text.contains("while minimized"))
        tools.minimize()
        let focused = try XCTUnwrap(window.firstResponder as? NSView)
        XCTAssertTrue(focused === view || focused.isDescendant(of: view))
        controller.showNetwork()
        XCTAssertTrue(window.firstResponder === focused)
        XCTAssertEqual(tools.mode, .docked)
        XCTAssertEqual(tools.section, .network)
        XCTAssertTrue(tools.network.entries.contains { $0.id == entry.id })
        tools.minimize()
        model.newBrowser()
        XCTAssertNil(browser.network)
        XCTAssertNil(controller.developerPanel)
        XCTAssertFalse(tools.network.recording)
        XCTAssertTrue(tools.network.entries.isEmpty)
    }
}

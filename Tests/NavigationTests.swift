import AppKit
import Network
import WebKit
import XCTest
@testable import Corpus

final class NavigationTests: XCTestCase {
    @MainActor
    func testAddressBarAndLocalhostHistory() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                let body = "<title>Local page</title><p>Corpus</p>"
                let headers = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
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
        guard port != 0 else { return XCTFail("No loopback port was bound") }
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

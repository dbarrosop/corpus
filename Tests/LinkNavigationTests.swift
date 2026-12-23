import Network
import WebKit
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
            // WebKit only propagates modifiers from native events to the navigation action.
            window.layoutIfNeeded()
            let view = source.webView
            _ = try await view.evaluateJavaScript("""
                document.body.innerHTML = '<a style="position:fixed;inset:0" target="\(target)" href="\(path)">Link</a>';
                document.body.offsetWidth;
                """)
            let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
            }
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
        XCTAssertTrue(window.firstResponder === source.webView)
        XCTAssertEqual(source.webView.url?.path, "/opener")

        try await click("/another", target: "_blank")
        XCTAssertTrue(model.browser === source)
        XCTAssertEqual(model.session.workspace.tabs.map { $0.current.content.pageURL?.path },
                       ["/opener", "/another", "/background"])

        try await click("/foreground", flags: [.command, .shift])
        XCTAssertEqual(model.browser?.currentURL?.path, "/foreground")
        XCTAssertEqual(model.session.workspace.tabs.count, 4)
        model.select(model.session.selectedWorkspace, tab: opener.id)
        try await click("/beside", flags: [.command, .option])
        XCTAssertEqual(model.session.tab?.id, opener.id)
        XCTAssertEqual(model.browser?.currentURL?.path, "/beside")
        XCTAssertEqual(model.session.workspace.tabs.count, 4)
        XCTAssertTrue(model.session.isValid)
    }

    @MainActor
    private func waitForLoad(_ browser: BrowserSession, path: String) async throws {
        for _ in 0..<200 where !browser.finishedGET { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(browser.finishedGET)
        XCTAssertEqual(browser.webView.url?.path, path)
    }
}

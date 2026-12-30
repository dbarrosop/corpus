import XCTest
@testable import Corpus

final class HibernationTests: XCTestCase {
    @MainActor
    private func waitForGET(_ browser: BrowserSession, at url: URL) async throws {
        for _ in 0..<200 {
            if browser.webView.url == url, browser.finishedGET, !browser.webView.isLoading { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Expected a completed GET at \(url.path)")
    }

    @MainActor
    func testRestoredBackThenPushStateDiscardsSyntheticForward() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let pages = try ["one", "two", "three", "four"].map { path in
            try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/\(path)"))
        }
        let original = BrowserSession(url: nil)
        defer { original.close() }
        for url in pages.prefix(3) {
            original.load(url)
            try await waitForGET(original, at: url)
        }
        let state = try XCTUnwrap(original.webView.saveHistory(scroll: .zero))
        XCTAssertEqual(state.earlier, Array(pages.prefix(2)))
        original.close()

        let restored = BrowserSession(url: nil)
        defer { restored.close() }
        let view = restored.webView
        view.restore(state)
        restored.load(state.url)
        try await waitForGET(restored, at: pages[2])
        view.goBack()
        try await waitForGET(restored, at: pages[1])
        let middle = try XCTUnwrap(view.saveHistory(scroll: .zero))
        XCTAssertEqual(middle.earlier, [pages[0]])
        XCTAssertEqual(middle.later, [pages[2]])
        XCTAssertTrue(view.canGoForward)
        try await view.evaluateJavaScript("history.pushState({}, '', '/four')")
        for _ in 0..<100 where view.url != pages[3] { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(view.url, pages[3])
        XCTAssertFalse(view.canGoForward)
        XCTAssertTrue(view.canGoBack)
        XCTAssertNil(view.saveHistory(scroll: .zero))
        XCTAssertEqual(view.historyBlock, .historyState)
    }

    @MainActor
    func testStoppingRestoredBackDoesNotConsumeHistory() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let one = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/one"))
        let two = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/two"))
        let browser = BrowserSession(url: nil)
        defer { browser.close() }
        let view = browser.webView
        view.restore(.init(url: two, earlier: [one], later: [], scroll: .zero))
        browser.load(two)
        try await waitForGET(browser, at: two)
        view.goBack()
        XCTAssertTrue(view.canGoBack)
        XCTAssertFalse(view.canGoForward)
        view.stopLoading()
        XCTAssertEqual(view.saveHistory(scroll: .zero)?.earlier, [one])
        XCTAssertFalse(view.canGoForward)
        view.goBack()
        try await waitForGET(browser, at: one)
        view.goForward()
        try await waitForGET(browser, at: two)
        XCTAssertTrue(view.canGoBack)
        XCTAssertFalse(view.canGoForward)
    }

    @MainActor
    func testRestoredBackDoesNotReplayReplacedAddress() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let one = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/one"))
        let two = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/two"))
        let browser = BrowserSession(url: nil)
        defer { browser.close() }
        let view = browser.webView
        view.restore(.init(url: two, earlier: [one], later: [], scroll: .zero))
        browser.load(two)
        try await waitForGET(browser, at: two)
        try await view.evaluateJavaScript("history.replaceState({}, '', '/search?q=draft')")
        XCTAssertTrue(view.canGoBack)
        view.goBack()
        try await waitForGET(browser, at: one)
        XCTAssertFalse(view.canGoForward)
    }

    @MainActor
    func testUnsafeEarlierAddressHasDistinctReason() async throws {
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let model = WorkspaceController(session: Session())
        defer { model.shutdown() }
        model.showSelection()
        let browser = try XCTUnwrap(model.browser)
        for path in ["search?q=test", "ordinary"] {
            let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/\(path)"))
            browser.load(url)
            try await waitForGET(browser, at: url)
        }
        XCTAssertNil(browser.hibernationBlock)
        model.newBrowser()
        model.settings.backgroundLimit = 3
        await model.hibernateBackgroundPages(keeping: 0)
        XCTAssertEqual(browser.webView.historyBlock, .historyAddress)
        XCTAssertEqual(model.sleepingCount, 0)
        XCTAssertEqual(model.lastHibernationSkips, [.active: 1, .historyAddress: 1])
    }

    @MainActor
    func testScrollRoundTripOnSameDocumentAddress() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.test/tall"))
        let html = "<body style='width:5000px;height:5000px'>Scrollable</body>"
        let original = BrowserSession(url: nil)
        defer { original.close() }
        original.webView.loadHTMLString(html, baseURL: url)
        try await waitForGET(original, at: url)
        try await original.webView.evaluateJavaScript("scrollTo(100, 800)")
        let block = await original.checkPageForHibernation(collapsed: false)
        XCTAssertNil(block)
        let state = try XCTUnwrap(original.webView.saveHistory(scroll: original.hibernationScroll))
        XCTAssertEqual(state.scroll, CGPoint(x: 100, y: 800))
        original.close()

        let restored = BrowserSession(url: nil)
        defer { restored.close() }
        restored.webView.restore(state)
        restored.webView.loadHTMLString(html, baseURL: url)
        try await waitForGET(restored, at: url)
        for _ in 0..<100 {
            let coordinates = try await restored.webView.evaluateJavaScript("[scrollX, scrollY]")
            if coordinates as? [Int] == [100, 800] { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The restored document did not receive its scroll position")
    }

    @MainActor
    func testShadowAndDetachedPlayingVideoStayLive() async throws {
        let browser = BrowserSession(url: nil)
        defer { browser.close() }
        let url = try XCTUnwrap(URL(string: "https://example.test/media"))
        browser.webView.loadHTMLString("<div id='host'></div>", baseURL: url)
        try await waitForGET(browser, at: url)
        let playing = try await browser.webView.evaluateJavaScript("""
            (async () => {
                const canvas = document.createElement('canvas');
                const video = window.player = document.createElement('video');
                video.muted = true;
                video.srcObject = canvas.captureStream(10);
                canvas.getContext('2d').fillRect(0, 0, 10, 10);
                await video.play();
                return !video.paused;
            })()
            """)
        XCTAssertEqual(playing as? Bool, true)
        let detached = await browser.checkPageForHibernation(collapsed: true)
        XCTAssertEqual(detached, .player)
        try await browser.webView.evaluateJavaScript("document.getElementById('host').attachShadow({mode:'open'}).append(player)")
        let shadow = await browser.checkPageForHibernation(collapsed: true)
        XCTAssertEqual(shadow, .media)
    }

    @MainActor
    func testWebAudioWithoutMediaElementStaysLive() async throws {
        let browser = BrowserSession(url: nil)
        defer { browser.close() }
        let url = try XCTUnwrap(URL(string: "https://example.test/audio"))
        browser.webView.loadHTMLString("<p>Audio</p>", baseURL: url)
        try await waitForGET(browser, at: url)
        try await browser.webView.evaluateJavaScript("window.audio = new AudioContext(); void 0")
        let block = await browser.checkPageForHibernation(collapsed: false)
        XCTAssertEqual(block, .webAudio)
    }
}

import AppKit
import WebKit
import XCTest
@testable import Corpus

final class WorkspaceTests: XCTestCase {
    @MainActor
    func testLibraryAndFindCommands() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer {
            controller.sourcePanel?.close()
            controller.libraryPanel?.close()
            window.orderOut(nil)
            model.shutdown()
        }

        let browser = try XCTUnwrap(model.browser)
        browser.webView.loadHTMLString("<title>Page</title><p>Live document</p>", baseURL: nil)
        for _ in 0..<100 where browser.webView.title != "Page" {
            try await Task.sleep(for: .milliseconds(20))
        }
        let menu = controller.makeMenu()
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                   timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                   characters: "f", charactersIgnoringModifiers: "f",
                                                   isARepeat: false, keyCode: 3))
        XCTAssertTrue(menu.performKeyEquivalent(with: event))
        XCTAssertFalse(controller.workspace.findBar.isHidden)
        XCTAssertTrue(window.firstResponder is NSTextView)
        model.newBrowser()
        XCTAssertTrue(controller.workspace.findBar.isHidden)
        model.cycle(-1)
        controller.showDOM()
        for _ in 0..<100 where controller.sourcePanel == nil { try await Task.sleep(for: .milliseconds(20)) }
        let scroll = try XCTUnwrap(controller.sourcePanel?.contentView as? NSScrollView)
        let source = try XCTUnwrap(scroll.documentView as? NSTextView)
        XCTAssertTrue(source.string.contains("<p>Live document</p>"))
        XCTAssertFalse(source.isEditable)
        for section in LibrarySection.allCases {
            controller.showLibrary(section)
            let panel = try XCTUnwrap(controller.libraryPanel)
            panel.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(panel.isVisible)
        }
    }

    @MainActor
    func testCollapsedWorkspaceDistinguishesDefaultFiltersFromEdits() async throws {
        let browser = BrowserSession(url: nil)
        defer { browser.close() }
        let view = browser.webView
        // Repository and issue-list filters are text comboboxes, not type=search.
        view.loadHTMLString("""
            <input id="jump" type="text" role="combobox">
            <input id="filter" type="text" role="combobox" value="is:issue is:open">
            <input id="task" type="checkbox" checked>
            <select id="sort"><option>Recent</option><option>Oldest</option></select>
            <dialog><textarea id="feedback"></textarea></dialog>
            <div id="comment" contenteditable="true" role="textbox"><br></div>
            <div contenteditable="false">Read only</div>
            """, baseURL: URL(string: "https://example.test/issues"))
        for _ in 0..<100 where !browser.finishedGET { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(browser.hibernationBlock)
        let regular = await browser.checkPageForHibernation(collapsed: false)
        XCTAssertEqual(regular, .controls)
        let untouched = await browser.checkPageForHibernation(collapsed: true)
        XCTAssertNil(untouched)

        _ = try await view.evaluateJavaScript("window.initial = document.body.innerHTML; void 0")
        for change in [
            "jump.value = 'draft'", "filter.value = ''", "task.checked = false", "sort.selectedIndex = 1",
            "feedback.value = 'unsent'", "comment.textContent = 'review'", "comment.innerHTML = '<img>'"
        ] {
            _ = try await view.evaluateJavaScript("document.body.innerHTML = window.initial; " + change + "; void 0")
            let block = await browser.checkPageForHibernation(collapsed: true)
            XCTAssertEqual(block, .controls, change)
        }
    }

    @MainActor
    func testSwitchPreservesMixedLayout() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let original = model.session.selectedWorkspace
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer {
            window.orderOut(nil)
            model.shutdown()
        }

        let web = try XCTUnwrap(model.browser)
        let webID = try XCTUnwrap(model.session.tab?.focus)
        let tab = try XCTUnwrap(model.session.tab?.id)
        web.webView.loadHTMLString("<title>Live</title><textarea>initial</textarea>", baseURL: nil)
        for _ in 0..<100 where web.webView.title != "Live" {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(web.title, "Live")
        _ = try await web.webView.evaluateJavaScript("document.querySelector('textarea').value = 'edited'")
        model.split(.right, browser: false)
        guard case let .terminal(terminal) = model.active else { return XCTFail("Missing terminal") }
        let surface = try XCTUnwrap(terminal.surface)
        let terminalID = try XCTUnwrap(model.session.tab?.focus)
        XCTAssertTrue(window.firstResponder === terminal)
        model.split(.below, browser: true)
        XCTAssertEqual(model.session.tab?.root.panes.count, 3)
        model.closeActive()
        XCTAssertEqual(model.session.tab?.focus, terminalID)
        model.renameTab(tab, name: "Code")
        model.addWorkspace("Other")
        XCTAssertNil(terminal.window)
        XCTAssertNil(web.webView.window)
        model.select(original)
        XCTAssertTrue(window.firstResponder === terminal)
        XCTAssertEqual(terminal.surface, surface)
        XCTAssertGreaterThan(terminal.frame.width, 100)
        XCTAssertGreaterThan(web.webView.frame.width, 100)
        model.focus(webID)
        XCTAssertTrue(model.browser === web)
        let text = try await web.webView.evaluateJavaScript("document.querySelector('textarea').value")
        XCTAssertEqual(text as? String, "edited")
        XCTAssertEqual(model.session.tab?.name, "Code")
        model.newBrowser()
        XCTAssertEqual(model.session.workspace.tabs.count, 2)
        model.cycle(-1)
        XCTAssertTrue(model.browser === web)
        model.cycle(1)
        let closed = model.session.tab
        model.closeActive()
        XCTAssertTrue(model.browser === web)
        model.reopen()
        XCTAssertEqual(model.session.tab, closed)
        model.toggleSidebar()
        XCTAssertTrue(model.session.sidebarHidden)
    }
}

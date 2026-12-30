import AppKit
import XCTest
@testable import Corpus

final class DeveloperTests: XCTestCase {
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
        XCTAssertFalse(model.browser?.webView.hasDevTools == true)
        XCTAssertEqual(workspace.canvas.frame.minY, original.minY)
        XCTAssertTrue(divider.isHidden)
    }
}

extension DeveloperTests {
    @MainActor
    private func press(_ code: CGKeyCode, _ flags: CGEventFlags) throws {
        // Let AppKit derive the shifted characters, as on a physical keypress.
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
        event.flags = flags
        let menu = try XCTUnwrap(NSApp.mainMenu)
        XCTAssertTrue(menu.performKeyEquivalent(with: try XCTUnwrap(NSEvent(cgEvent: event))))
    }

    @MainActor
    func testDevToolsInNativeFullScreen() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let previous = NSApp.mainMenu
        NSApp.mainMenu = controller.makeMenu()
        defer {
            controller.developerPanel?.close()
            window.orderOut(nil)
            model.shutdown()
            NSApp.mainMenu = previous
        }
        window.makeKeyAndOrderFront(nil)
        model.showSelection()

        // Maximizing the workspace doesn't exercise AppKit's full-screen Space.
        let entered = expectation(forNotification: NSWindow.didEnterFullScreenNotification, object: window)
        window.toggleFullScreen(nil)
        let entry = await XCTWaiter.fulfillment(of: [entered], timeout: 8)
        XCTAssertEqual(entry, .completed)
        XCTAssertTrue(window.styleMask.contains(.fullScreen))

        try press(34, [.maskAlternate, .maskCommand]) // ⌥⌘I
        let tools = try XCTUnwrap(controller.developerPanel)
        let child = try XCTUnwrap(tools.inspector)
        let content = tools.contentView
        func checkDock(line: UInt = #line) {
            XCTAssertTrue(child.parent === window, line: line)
            XCTAssertTrue(child.isVisible, line: line)
            XCTAssertEqual(child.isOnActiveSpace, window.isOnActiveSpace, line: line)
            XCTAssertFalse(child.styleMask.contains(.titled), line: line)
            XCTAssertEqual(child.frame, window.convertToScreen(content.convert(content.bounds, to: nil)), line: line)
        }
        checkDock()
        tools.minimize()
        tools.reveal()
        checkDock()

        // The inspector now has focus. The shortcut must still exit the workspace.
        let exited = expectation(forNotification: NSWindow.didExitFullScreenNotification, object: window)
        try press(3, [.maskControl, .maskCommand]) // ⌃⌘F
        let exit = await XCTWaiter.fulfillment(of: [exited], timeout: 8)
        XCTAssertEqual(exit, .completed)
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
        checkDock()
    }

    @MainActor
    func testWorkspaceCommandsReturnFocusFromMaximizedDevTools() throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let previous = NSApp.mainMenu
        NSApp.mainMenu = controller.makeMenu()
        defer {
            controller.developerPanel?.close()
            window.orderOut(nil)
            model.shutdown()
            NSApp.mainMenu = previous
        }
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        controller.showDeveloperTools()
        let tools = try XCTUnwrap(controller.developerPanel)
        let inspector = try XCTUnwrap(tools.inspector)
        tools.maximize()
        inspector.makeKey()
        try press(3, .maskCommand) // ⌘F
        XCTAssertEqual(tools.mode, .docked)
        XCTAssertFalse(controller.workspace.findBar.isHidden)
        let find = try XCTUnwrap((window.firstResponder as? NSTextView)?.delegate as? NSSearchField)
        XCTAssertTrue(find.isDescendant(of: controller.workspace.findBar))
        if NSApp.isActive { XCTAssertTrue(window.isKeyWindow) }
        tools.maximize()
        inspector.makeKey()
        try press(37, .maskCommand) // ⌘L
        XCTAssertEqual(tools.mode, .docked)
        let field = try XCTUnwrap((window.firstResponder as? NSTextView)?.delegate as? NSTextField)
        XCTAssertFalse(field === find)
        XCTAssertTrue(field.window === window)
        if NSApp.isActive { XCTAssertTrue(window.isKeyWindow) }
    }

    @MainActor
    func testDevToolsShortcutsAndSplitTargets() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let previous = NSApp.mainMenu
        NSApp.mainMenu = controller.makeMenu()
        defer { NSApp.mainMenu = previous }
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { controller.developerPanel?.close(); window.orderOut(nil); model.shutdown() }
        let left = try XCTUnwrap(model.browser?.webView)
        let leftID = try XCTUnwrap(model.session.tab?.focus)
        model.split(.right, browser: true)
        let right = try XCTUnwrap(model.browser?.webView)
        try press(38, [.maskShift, .maskCommand]) // ⇧⌘J
        let first = try XCTUnwrap(controller.developerPanel)
        let child = try XCTUnwrap(first.inspector)
        XCTAssertTrue(right.hasDevTools)
        XCTAssertFalse(left.hasDevTools)
        first.minimize()
        try press(14, [.maskShift, .maskCommand]) // ⇧⌘E
        XCTAssertEqual(first.mode, .docked)
        XCTAssertTrue(first.inspector === child)
        window.setContentSize(NSSize(width: 940, height: 610))
        controller.workspace.layoutSubtreeIfNeeded()
        XCTAssertEqual(child.frame, window.convertToScreen(first.contentView.convert(first.contentView.bounds, to: nil)))
        model.focus(leftID)
        XCTAssertFalse(right.hasDevTools)
        XCTAssertFalse(child.isVisible)
        XCTAssertNil(controller.developerPanel)
        try press(34, [.maskAlternate, .maskCommand]) // ⌥⌘I
        XCTAssertTrue(left.hasDevTools)
        XCTAssertFalse(right.hasDevTools)
        let second = try XCTUnwrap(controller.developerPanel)
        XCTAssertFalse(first === second)
        // Simulate Chromium closing its own frontend, not the dock button.
        left.closeDevTools()
        for _ in 0..<150 where controller.developerPanel != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(controller.developerPanel)
        XCTAssertNil(second.inspector)
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(left.hasBrowser && right.hasBrowser)
    }

    @MainActor
    func testDockedChromiumDevTools() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { controller.developerPanel?.close(); window.orderOut(nil); model.shutdown() }
        let page = try XCTUnwrap(model.browser?.webView)
        page.loadHTMLString("<title>Inspected</title><p>Inspector fixture</p>", baseURL: nil)
        for _ in 0..<150 where page.title != "Inspected" { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(page.title, "Inspected")
        _ = try await page.evaluateJavaScript("window.savedFetch = fetch; window.savedLog = console.log; void 0")
        controller.showNetwork()
        let tools = try XCTUnwrap(controller.developerPanel)
        let child = try XCTUnwrap(tools.inspector)
        let frontend = tools.contentView
        func checkDock(line: UInt = #line) {
            XCTAssertTrue(child.parent === window, line: line)
            XCTAssertTrue(child.isVisible, line: line)
            XCTAssertFalse(child.styleMask.contains(.titled), line: line)
            XCTAssertEqual(child.frame, window.convertToScreen(frontend.convert(frontend.bounds, to: nil)), line: line)
            XCTAssertEqual(child.contentView?.bounds.size, frontend.bounds.size, line: line)
            XCTAssertTrue(page.hasDevTools, line: line)
        }
        checkDock()
        let selected = """
        (() => {
          const roots = [document];
          for (const root of roots) for (const element of root.querySelectorAll('*')) {
            if (element.shadowRoot) roots.push(element.shadowRoot);
            if (element.id === 'tab-network' && element.getAttribute('aria-selected') === 'true') return true;
          }
          return false;
        })()
        """
        for _ in 0..<160 {
            if (try? await frontend.evaluateJavaScript(selected)) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let network = try await frontend.evaluateJavaScript(selected)
        XCTAssertEqual(network as? Bool, true, "Network should be selected even on first open")
        let scheme = try await frontend.evaluateJavaScript("location.protocol")
        XCTAssertEqual(scheme as? String, "devtools:")
        let pageUnmodified = try await page.evaluateJavaScript("fetch === savedFetch && console.log === savedLog")
        XCTAssertEqual(pageUnmodified as? Bool, true)
        checkDock()
        tools.maximize()
        checkDock()
        tools.maximize()
        checkDock()
        tools.minimize()
        XCTAssertTrue(frontend.isHidden)
        XCTAssertFalse(child.isVisible)
        XCTAssertTrue(page.hasDevTools)
        let (server, port) = try await startServer()
        defer { server.cancel() }
        model.browser?.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/early")))
        for _ in 0..<150 where page.title != "Early" { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(page.title, "Early")
        XCTAssertTrue(controller.developerPanel === tools)
        XCTAssertFalse(child.isVisible)
        controller.showDeveloperTools()
        checkDock()
        XCTAssertEqual(tools.mode, .docked)
        XCTAssertTrue(tools.inspector === child)
        // Read the bundled DevTools network model, not the inspected page’s
        // performance entries. The inline fetch happened while hidden.
        let recorded = try await frontend.evaluateJavaScript("""
            (async () => {
                const logs = await import('./models/logs/logs.js');
                const log = logs.NetworkLog.NetworkLog.instance();
                for (let attempt = 0; attempt < 100; ++attempt) {
                    if (log.requests().some(r => r.url() === 'http://127.0.0.1:\(port)/startup')) return true;
                    await new Promise(resolve => setTimeout(resolve, 25));
                }
                return false;
            })()
            """)
        XCTAssertEqual(recorded as? Bool, true)
        let resized = try XCTUnwrap(controller.workspace.subviews.compactMap { $0 as? ResizeHandle }.first { !$0.sideBySide })
        XCTAssertTrue(resized.accessibilityPerformDecrement())
        checkDock()
        controller.toggleInspection()
        XCTAssertNil(controller.developerPanel)
        XCTAssertFalse(child.isVisible)
        XCTAssertNil(child.parent)
        XCTAssertFalse(page.hasDevTools)
        XCTAssertTrue(window.isVisible)
        controller.toggleInspection()
        let second = try XCTUnwrap(controller.developerPanel)
        for _ in 0..<150 where second.inspector == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(second.inspector)
        XCTAssertTrue(page.hasDevTools)
        model.newBrowser()
        XCTAssertFalse(page.hasDevTools)
        XCTAssertNil(second.inspector)
        XCTAssertNil(controller.developerPanel)
    }
}

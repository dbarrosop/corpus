import AppKit
import XCTest
@testable import Corpus

final class CompactNavigationTests: XCTestCase {
    func testCompactLayoutKeepsSelectionAndOffersOverflow() {
        for width: CGFloat in [180, 260, 468, 782, 1400] {
            for count in [1, 2, 4, 17, 100] {
                for selection in [0, count / 2, count - 1] {
                    let layout = CompactTabLayout(width: width, count: count, selected: selection)
                    XCTAssertTrue(layout.visible.contains(selection))
                    XCTAssertEqual(layout.overflow, layout.visible.count != count)
                    XCTAssertGreaterThanOrEqual(layout.activeWidth, min(184, width - 56))
                    XCTAssertLessThanOrEqual(layout.activeWidth, 264)
                    XCTAssertLessThanOrEqual(layout.siblingWidth, 152)
                    XCTAssertGreaterThanOrEqual(layout.startX, 0)
                    XCTAssertLessThanOrEqual(layout.controlsX + (layout.overflow ? 56 : 28), width)
                }
            }
        }
        XCTAssertTrue(CompactTabLayout(width: 720, count: 0, selected: 0).visible.isEmpty)
        for count in 1...4 {
            let layout = CompactTabLayout(width: 1000, count: count, selected: 0, center: 420)
            XCTAssertEqual((layout.startX + layout.controlsX) / 2, 420)
            XCTAssertEqual(layout.activeWidth, 264)
        }
    }

    @MainActor
    func testWorkspacePickerWithBothSidebarStatesAndNarrowToolbar() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let toolbar = try XCTUnwrap(window.toolbar)
        let strip = try XCTUnwrap(toolbar.items.compactMap { $0.view as? CompactTabStrip }.first)
        let item = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "Workspace" })
        let picker = try XCTUnwrap(item.view as? NSPopUpButton)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        window.layoutIfNeeded()
        XCTAssertTrue(item.isVisible)
        XCTAssertEqual(picker.titleOfSelectedItem, model.session.workspace.name)
        let initial = model.session.selectedWorkspace
        let browser = model.browser
        model.addWorkspace("Personal")
        model.toggleSidebar()
        window.layoutIfNeeded()
        XCTAssertTrue(item.isVisible)
        XCTAssertEqual(picker.numberOfItems, 2)
        XCTAssertEqual(picker.indexOfSelectedItem, 1)
        XCTAssertEqual(picker.titleOfSelectedItem, "Personal")
        picker.selectItem(at: 0)
        XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
        XCTAssertEqual(model.session.selectedWorkspace, initial)
        XCTAssertTrue(model.browser === browser)
        XCTAssertTrue(model.session.sidebarHidden)
        let name = String(repeating: "Large workspace ", count: 8)
        model.renameWorkspace(initial, name: name)
        XCTAssertEqual(picker.titleOfSelectedItem, name)
        model.newBrowser()
        window.setContentSize(NSSize(width: 720, height: 480))
        window.layoutIfNeeded()
        strip.layoutSubtreeIfNeeded()
        XCTAssertTrue(item.isVisible)
        XCTAssertGreaterThan(picker.bounds.width, 40)
        XCTAssertLessThanOrEqual(picker.alignmentRect(forFrame: picker.frame).width, 136)
        XCTAssertTrue(strip.window === window)
        XCTAssertGreaterThanOrEqual(strip.bounds.width, 220)
        model.toggleSidebar()
        window.layoutIfNeeded()
        XCTAssertTrue(item.isVisible)
        XCTAssertEqual(picker.titleOfSelectedItem, name)
        picker.selectItem(at: 1)
        XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
        XCTAssertEqual(model.session.workspace.name, "Personal")
        XCTAssertFalse(model.session.sidebarHidden)
    }

    @MainActor
    func testEditorFloatsOverStableTabsAndSurvivesResize() throws {
        var state = Session()
        for _ in 0..<12 { state.workspace.insert(Tab(.browser(nil))) }
        let model = WorkspaceController(session: state)
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let strip = try XCTUnwrap(window.toolbar?.items.compactMap { $0.view as? CompactTabStrip }.first)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        window.layoutIfNeeded()
        strip.layoutSubtreeIfNeeded()
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        let field = try XCTUnwrap(editor.delegate as? NSTextField)
        let overlay = try XCTUnwrap(field.superview as? AddressEditor)
        let icon = try XCTUnwrap(strip.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
            .first { $0.toolTip == "Edit Address (⌘L)" })
        let tab = try XCTUnwrap(icon.superview)
        func frames() -> [NSRect] {
            strip.subviews.filter { $0 !== overlay && !$0.isHidden }.map(\.frame)
        }
        let stable = frames()
        let expanded = field.bounds.width
        XCTAssertGreaterThan(expanded, 320)
        XCTAssertGreaterThan(editor.visibleRect.width, 310)
        XCTAssertEqual(strip.tabsMenu().items.count, 13)

        // Leaving without typing doesn't necessarily send a text change.
        window.makeFirstResponder(model.browser?.webView)
        strip.layoutSubtreeIfNeeded()
        XCTAssertNil(field.currentEditor())
        XCTAssertTrue(overlay.isHidden)
        XCTAssertLessThanOrEqual(tab.bounds.width, 264)
        XCTAssertEqual(frames(), stable)
        controller.focusAddress()
        strip.layoutSubtreeIfNeeded()
        XCTAssertEqual(field.bounds.width, expanded)
        let focused = try XCTUnwrap(field.currentEditor() as? NSTextView)
        let query = "how to set a custom tmux title over SSH"
        focused.insertText(query, replacementRange: NSRange(location: NSNotFound, length: 0))
        let originalSize = window.contentRect(forFrameRect: window.frame).size
        window.setContentSize(NSSize(width: 720, height: 480))
        window.layoutIfNeeded()
        strip.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(overlay.frame.maxX, strip.bounds.maxX)
        XCTAssertFalse(overlay.isHidden)
        XCTAssertTrue(window.firstResponder === focused)
        XCTAssertEqual(focused.string, query)
        window.setContentSize(originalSize)
        window.layoutIfNeeded()
        strip.layoutSubtreeIfNeeded()
        XCTAssertEqual(field.bounds.width, expanded)
        XCTAssertEqual(focused.string, query)
        focused.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        strip.layoutSubtreeIfNeeded()
        XCTAssertTrue(overlay.isHidden)
        XCTAssertEqual(frames(), stable)
        XCTAssertEqual(field.stringValue, "")

        let point = tab.convert(NSPoint(x: tab.bounds.midX, y: tab.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { tab.mouseDown(with: click) } else { tab.mouseUp(with: click) }
        }
        strip.layoutSubtreeIfNeeded()
        XCTAssertNotNil(field.currentEditor())
        XCTAssertEqual(field.bounds.width, expanded)
        XCTAssertEqual(model.live.count, 1)
    }

    @MainActor
    private func hoverEvent(_ window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    }

    @MainActor
    func testCloseLastTabAndReopenAddressField() async throws {
        var session = Session()
        session.sidebarHidden = true
        let model = WorkspaceController(session: session)
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let toolbar = try XCTUnwrap(window.toolbar)
        let strip = try XCTUnwrap(toolbar.items.compactMap { $0.view as? CompactTabStrip }.first)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        window.layoutIfNeeded()
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        let field = try XCTUnwrap(editor.delegate as? NSTextField)
        let buttons = strip.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
        let close = try XCTUnwrap(buttons.first { $0.toolTip == "Close Tab" })
        let tab = try XCTUnwrap(model.session.tab)
        window.makeFirstResponder(model.browser?.webView)
        let cell = try XCTUnwrap(close.superview)
        XCTAssertTrue(close.isHidden)
        cell.mouseEntered(with: try hoverEvent(window))
        model.togglePin(tab.id)
        strip.layoutSubtreeIfNeeded()
        XCTAssertTrue(close.isHidden)
        model.togglePin(tab.id)
        strip.layoutSubtreeIfNeeded()
        XCTAssertFalse(close.isHidden)
        close.performClick(nil)
        strip.layoutSubtreeIfNeeded()
        XCTAssertTrue(model.session.workspace.tabs.isEmpty)
        XCTAssertTrue(field.isHiddenOrHasHiddenAncestor)
        model.newBrowser()
        XCTAssertFalse(field.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue((window.firstResponder as? NSTextView)?.delegate === field)
    }

    @MainActor
    func testToolbarDragPreservesSelectionAndAddressDraft() async throws {
        var state = Session()
        let first = try XCTUnwrap(state.tab?.id)
        state.workspace.insert(Tab(.browser(nil)))
        let middle = try XCTUnwrap(state.tab?.id)
        state.workspace.insert(Tab(.browser(nil)))
        let last = try XCTUnwrap(state.tab?.id)
        state.workspace.selection = middle
        let model = WorkspaceController(session: state)
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let strip = try XCTUnwrap(window.toolbar?.items.compactMap { $0.view as? CompactTabStrip }.first)
        defer { window.orderOut(nil); model.shutdown() }
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        model.renameTab(first, name: "First")
        model.renameTab(last, name: "Last")
        window.layoutIfNeeded()
        window.makeFirstResponder(model.browser?.webView)
        strip.layoutSubtreeIfNeeded()
        let buttons = strip.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
        let source = try XCTUnwrap(buttons.first { $0.toolTip == "First" })
        let target = try XCTUnwrap(buttons.first { $0.toolTip == "Last" })
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        // A hosted test needn't be the foreground app. Deliver the sequence
        // to the actual hit view without activating or moving the mouse.
        let container = try XCTUnwrap(strip.superview)
        func drag(_ button: NSButton, over target: NSButton) throws {
            let start = button.convert(NSPoint(x: 12, y: 12), to: nil)
            let right = button.convert(NSPoint.zero, to: strip).x < target.convert(NSPoint.zero, to: strip).x
            let end = target.convert(NSPoint(x: right ? target.bounds.maxX - 10 : 10, y: 12), to: nil)
            let hit = try XCTUnwrap(strip.hitTest(container.convert(start, from: nil)))
            XCTAssertTrue(hit === button.superview)
            guard hit === button.superview else { return }
            hit.mouseDown(with: try mouse(.leftMouseDown, start))
            hit.mouseDragged(with: try mouse(.leftMouseDragged, end))
            hit.mouseUp(with: try mouse(.leftMouseUp, end))
            strip.layoutSubtreeIfNeeded()
        }
        try drag(source, over: target)
        XCTAssertEqual(model.session.workspace.tabs.map(\.id), [middle, last, first])
        XCTAssertEqual(model.session.tab?.id, middle)
        let icon = try XCTUnwrap(buttons.first { $0.toolTip == "Edit Address (⌘L)" })
        let close = try XCTUnwrap(buttons.first { $0.superview === icon.superview && $0.toolTip == "Close Tab" })
        icon.superview?.mouseEntered(with: try hoverEvent(window))
        strip.layoutSubtreeIfNeeded()
        XCTAssertTrue(strip.hitTest(close.convert(NSPoint(x: 10, y: 10), to: container)) === close)
        try drag(icon, over: source)
        XCTAssertEqual(model.session.workspace.tabs.map(\.id), [last, first, middle])
        model.togglePin(first)
        strip.layoutSubtreeIfNeeded()
        try drag(source, over: target)
        XCTAssertEqual(model.session.workspace.tabs.map(\.id), [first, last, middle])
        try drag(icon, over: source)
        XCTAssertEqual(model.session.workspace.tabs.map(\.id), [first, middle, last])

        // While the overlay owns text selection, sidebar reordering must
        // still preserve the draft and the same field editor.
        controller.focusAddress()
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(model.moveTab(last, to: state.selectedWorkspace, relativeTo: middle))
        strip.layoutSubtreeIfNeeded()
        XCTAssertEqual(model.session.workspace.tabs.map(\.id), [first, last, middle])
        XCTAssertEqual(model.session.tab?.id, middle)
        XCTAssertEqual(model.live.count, 1)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.string, "draft")
    }

}

extension CompactNavigationTests {
    @MainActor
    func testTerminalAlertsUpdateLiveTabsWithoutDisruptingAddressEditing() throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let strip = try XCTUnwrap(window.toolbar?.items.compactMap { $0.view as? CompactTabStrip }.first)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); model.shutdown() }
        model.newTerminal()
        let terminal = try XCTUnwrap(model.terminal)
        let tab = try XCTUnwrap(model.session.tab)
        model.renameTab(tab.id, name: "Build")
        model.selectIndex(0)
        window.layoutIfNeeded()
        controller.focusAddress()
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("draft", replacementRange: NSRange(location: NSNotFound, length: 0))

        func badges() -> [NSImageView] {
            strip.layoutSubtreeIfNeeded()
            return strip.subviews.filter { !($0 is AddressEditor) }.flatMap(\.subviews)
                .compactMap { $0 as? NSImageView }.filter { !$0.isHidden }
        }
        XCTAssertTrue(badges().isEmpty)
        terminal.onCommandFinished?(0, 10_000_000_000)
        XCTAssertEqual(badges().first?.contentTintColor, .systemGreen)
        terminal.onNotification?()
        terminal.onCommandFinished?(1, 15_000_000_000)
        XCTAssertEqual(model.alert(for: tab.current), .notification)
        XCTAssertEqual(model.alert(in: model.session.workspace, excluding: 0..<1), .notification)
        XCTAssertNil(model.alert(in: model.session.workspace, excluding: 1..<2))
        let badge = try XCTUnwrap(badges().first)
        XCTAssertEqual(badge.contentTintColor, .systemOrange)
        XCTAssertNotNil(badge.image)
        XCTAssertEqual(badge.toolTip, "Terminal notification")
        XCTAssertEqual(strip.tabsMenu().items.last?.subtitle, badge.toolTip)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.string, "draft")

        model.selectPane(tab.focus)
        XCTAssertTrue(badges().isEmpty)
        model.settings.notifyCompletion = false
        terminal.onNotification?()
        XCTAssertEqual(badges().count, 1)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                characters: "t", charactersIgnoringModifiers: "t",
                                                isARepeat: false, keyCode: 17))
        window.sendEvent(key)
        XCTAssertTrue(badges().isEmpty)
        model.selectIndex(0)
        terminal.onCommandFinished?(1, 15_000_000_000)
        XCTAssertNil(model.alert(in: tab))
    }

    @MainActor
    func testCompactTabsFollowSelectionAndEdits() async throws {
        var session = Session()
        let first = try XCTUnwrap(session.tab?.id)
        session.workspace.insert(Tab(.browser(nil)))
        let middle = try XCTUnwrap(session.tab?.id)
        session.workspace.insert(Tab(.browser(nil)))
        let last = try XCTUnwrap(session.tab?.id)
        session.workspace.selection = middle
        let model = WorkspaceController(session: session)
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let toolbar = try XCTUnwrap(window.toolbar)
        let strip = try XCTUnwrap(toolbar.items.compactMap { $0.view as? CompactTabStrip }.first)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        model.renameTab(first, name: "Documentation")
        model.renameTab(last, name: "Project Dashboard")
        window.layoutIfNeeded()
        controller.focusAddress()
        strip.layoutSubtreeIfNeeded()
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        let field = try XCTUnwrap(editor.delegate as? NSTextField)
        XCTAssertTrue(field.isDescendant(of: strip))
        XCTAssertEqual(field.alignment, .left)
        XCTAssertTrue(field.superview is AddressEditor)
        editor.insertText("https://example.org/doc", replacementRange: NSRange(location: 0, length: 0))
        model.togglePin(first)
        strip.layoutSubtreeIfNeeded()
        XCTAssertEqual(editor.string, "https://example.org/doc")
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertGreaterThan(strip.bounds.width, 500)
        XCTAssertTrue(toolbar.items.allSatisfy(\.isVisible))

        let buttons = strip.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
        let docs = try XCTUnwrap(buttons.first { $0.toolTip == "Documentation" })
        let dashboard = try XCTUnwrap(buttons.first { $0.toolTip == "Project Dashboard" })
        let active = try XCTUnwrap(buttons.first { $0.toolTip == "Edit Address (⌘L)" }?.superview)
        XCTAssertLessThan(docs.convert(NSPoint.zero, to: strip).x, active.frame.minX)
        XCTAssertGreaterThan(dashboard.convert(NSPoint.zero, to: strip).x, active.frame.maxX)
        XCTAssertEqual(model.live.count, 1)
        docs.performClick(nil)
        XCTAssertEqual(model.session.tab?.id, first)
        XCTAssertEqual(model.live.count, 2)
        model.closeTab(last)
        strip.layoutSubtreeIfNeeded()
        XCTAssertNil(dashboard.window)
        let menu = strip.tabsMenu()
        XCTAssertEqual(menu.items.count, 2)
        XCTAssertEqual(menu.items.first?.state, .on)
        menu.performActionForItem(at: 1)
        XCTAssertEqual(model.session.tab?.id, middle)
        let add = try XCTUnwrap(strip.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip?.contains("New Tab") == true })
        add.performClick(nil)
        XCTAssertEqual(model.session.workspace.tabs.count, 3)
        XCTAssertTrue((window.firstResponder as? NSTextView)?.delegate === field)
    }
}

extension CompactNavigationTests {
    @MainActor
    func testHoldingCommandSwapsTabIconsWithoutDisturbingAddressDraft() throws {
        var session = Session()
        var shell = Tab(.terminal(directory: "/tmp"))
        shell.name = "Build"
        session.workspace.insert(shell)
        session.workspace.insert(Tab(.browser(nil)))
        let model = WorkspaceController(session: session)
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        let strip = try XCTUnwrap(window.toolbar?.items.compactMap { $0.view as? CompactTabStrip }.first)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        window.layoutIfNeeded()
        controller.focusAddress()
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        strip.layoutSubtreeIfNeeded()

        func flags(_ flags: NSEvent.ModifierFlags) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55))
            window.sendEvent(event)
            strip.layoutSubtreeIfNeeded()
        }
        let buttons = strip.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
        let terminal = try XCTUnwrap(buttons.first { $0.toolTip == "Build" })
        let address = try XCTUnwrap(buttons.first { $0.toolTip == "Edit Address (⌘L)" })
        let terminalIcon = try XCTUnwrap(terminal.image?.tiffRepresentation)
        let addressIcon = try XCTUnwrap(address.image?.tiffRepresentation)
        try flags(.command)
        func hint(_ number: Int) throws -> Data {
            try XCTUnwrap(NSImage(systemSymbolName: "\(number).square.fill", accessibilityDescription: nil)?.tiffRepresentation)
        }
        XCTAssertEqual(terminal.image?.tiffRepresentation, try hint(2))
        XCTAssertEqual(address.image?.tiffRepresentation, try hint(3))
        try flags([])
        XCTAssertEqual(terminal.image?.tiffRepresentation, terminalIcon)
        XCTAssertEqual(address.image?.tiffRepresentation, addressIcon)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.string, "draft")
        XCTAssertEqual(model.live.count, 1)

        try flags(.command)
        let two = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "2",
            charactersIgnoringModifiers: "2", isARepeat: false, keyCode: 19))
        XCTAssertTrue(controller.makeMenu().performKeyEquivalent(with: two))
        XCTAssertEqual(model.session.tab?.id, shell.id)
        strip.layoutSubtreeIfNeeded()
        XCTAssertEqual(address.image?.tiffRepresentation, try hint(2))
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        strip.layoutSubtreeIfNeeded()
        XCTAssertEqual(address.image?.tiffRepresentation, terminalIcon)
    }

    @MainActor
    func testCommandHintsMatchWorkspaceShortcutsAfterReordering() {
        var session = Session()
        var split = Tab(.browser(nil))
        split.split(.right, adding: .terminal(directory: "/tmp"))
        session.workspace.insert(split)
        for _ in 3...10 { session.workspace.insert(Tab(.browser(nil))) }
        var other = Workspace(name: "Other")
        let foreign = Tab(.browser(nil))
        other.insert(foreign)
        session.workspaces.append(other)
        let model = WorkspaceController(session: session)
        defer { model.shutdown() }

        XCTAssertNil(model.tabShortcutSymbol(for: split))
        model.showsTabShortcuts = true
        XCTAssertEqual(model.tabShortcutSymbol(for: split), "2.square.fill")
        model.togglePin(split.id)
        let tabs = model.session.workspace.tabs
        XCTAssertEqual(tabs.first?.id, split.id)
        for (index, tab) in tabs.prefix(9).enumerated() {
            XCTAssertEqual(model.tabShortcutSymbol(for: tab), "\(index + 1).square.fill")
        }
        XCTAssertNil(model.tabShortcutSymbol(for: tabs[9]))
        XCTAssertNil(model.tabShortcutSymbol(for: foreign))
        model.select(other.id)
        XCTAssertEqual(model.tabShortcutSymbol(for: foreign), "1.square.fill")
        XCTAssertNil(model.tabShortcutSymbol(for: split))
    }
}

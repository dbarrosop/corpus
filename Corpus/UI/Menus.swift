import AppKit

extension WorkspaceController {
    static let tabShortcutNumbers = 1...9

    // Use the same positions as the menu, not the toolbar's visible slice
    // or the sidebar's rows (which also include panes and other workspaces).
    func tabShortcutSymbol(for tab: Tab) -> String? {
        guard showsTabShortcuts,
              let index = session.workspace.tabs.prefix(Self.tabShortcutNumbers.count)
                .firstIndex(where: { $0.id == tab.id }) else { return nil }
        return "\(index + 1).square.fill"
    }
}

extension WorkspaceWindowController: NSMenuItemValidation {
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let child = NSMenu(title: title)
            item.submenu = child
            return child
        }
        func command(_ menu: NSMenu, _ title: String, _ key: String, _ selector: Selector,
                     _ modifiers: NSEvent.ModifierFlags = .command) {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
        }

        let app = submenu("CorpusLab")
        app.addItem(withTitle: "About CorpusLab", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        command(app, "Settings…", ",", #selector(showSettings))
        app.addItem(.separator())
        app.addItem(withTitle: "Hide CorpusLab", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit CorpusLab", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu("File")
        command(file, "New Browser Tab", "t", #selector(newBrowser))
        command(file, "New Terminal Tab", "t", #selector(newTerminal), [.command, .option])
        command(file, "New Workspace…", "", #selector(newWorkspace))
        command(file, "Delete Workspace…", "", #selector(deleteWorkspace))
        command(file, "Open Project Folder…", "o", #selector(openProjectFolder))
        command(file, "Reveal Workspace Folder", "", #selector(revealWorkspace))
        file.addItem(.separator())
        command(file, "Pin Tab", "", #selector(togglePin))
        command(file, "Rename Tab…", "", #selector(renameTab))
        command(file, "Reopen Closed Tab", "t", #selector(reopen), [.command, .shift])
        command(file, "Close Pane or Tab", "w", #selector(closeActive))

        let edit = submenu("Edit")
        for (title, key, action) in [("Undo", "z", "undo:"), ("Redo", "Z", "redo:"),
                                     ("Cut", "x", "cut:"), ("Copy", "c", "copy:"),
                                     ("Paste", "v", "paste:"), ("Select All", "a", "selectAll:")] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }

        command(edit, "Copy Page URL", "c", #selector(copyPageURL), [.command, .shift])
        edit.addItem(.separator())
        command(edit, "Find in Page…", "f", #selector(findInPage))
        command(edit, "Find Next", "g", #selector(findNext))
        command(edit, "Find Previous", "g", #selector(findPrevious), [.command, .shift])

        let browser = submenu("Browser")
        command(browser, "Explain in ChatGPT", "", #selector(explainInChatGPT))
        browser.addItem(.separator())
        command(browser, "Add or Remove Bookmark…", "b", #selector(toggleBookmark))
        command(browser, "Bookmarks", "b", #selector(showBookmarks), [.command, .shift])
        command(browser, "History", "y", #selector(showHistory))
        command(browser, "Downloads", "j", #selector(showDownloads), [.command, .option])
        command(browser, "Profiles and Website Settings…", "", #selector(showProfiles))
        command(browser, "Private Browsing", "n", #selector(showPrivate), [.command, .shift])

        let extensions = submenu("Extensions")
        extensions.delegate = self

        let develop = submenu("Develop")
        command(develop, "Show Chromium DevTools", "j", #selector(showDeveloperTools), [.command, .shift])
        command(develop, "Show Network…", "e", #selector(showNetwork), [.command, .shift])
        command(develop, "Reload from Origin", "r", #selector(reloadOrigin), [.command, .option])
        command(develop, "Toggle Chromium DevTools", "i", #selector(toggleInspection), [.command, .option])
        command(develop, "View Page DOM", "u", #selector(showDOM), [.command, .option])
        command(develop, "Copy Page URL as cURL", "", #selector(copyAsCurl))
        develop.addItem(.separator())
        command(develop, "Open Local Server Beside Terminal…", "", #selector(openLocalServer))
        command(develop, "Open Selected URL Beside Terminal", "", #selector(openSelectionBeside))

        let view = submenu("View")
        command(view, "Command Palette…", "k", #selector(showPalette))
        command(view, "Open Location", "l", #selector(location))
        command(view, "Reload", "r", #selector(reload))
        if AdaptiveDarkMode.isSupported {
            command(view, "Adaptive Dark Mode for This Site", "l", #selector(toggleAdaptiveDarkMode), [.command, .shift])
        }
        command(view, "Toggle Sidebar", "s", #selector(sidebar), [.command, .shift])
        view.addItem(.separator())
        command(view, "Split Right with Browser", "d", #selector(browserRight))
        command(view, "Split Below with Browser", "d", #selector(browserBelow), [.command, .shift])
        command(view, "Split Right with Terminal", "d", #selector(terminalRight), [.command, .option])
        command(view, "Split Below with Terminal", "d", #selector(terminalBelow), [.command, .option, .shift])
        view.addItem(.separator())
        command(view, "Next Pane", "]", #selector(nextPane), [.command, .option])
        command(view, "Previous Pane", "[", #selector(previousPane), [.command, .option])
        command(view, "Zoom Pane", "z", #selector(zoomPane), [.command, .option])
        command(view, "Rotate Split", "", #selector(rotateSplit))
        command(view, "Swap Sides", "", #selector(swapSides))
        command(view, "Balance All Splits", "", #selector(balanceSplits))
        command(view, "Move Pane to New Tab", "", #selector(detachPane))
        let fullscreen = view.addItem(withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        // Toggle the workspace even when the docked inspector is key.
        fullscreen.target = window
        fullscreen.keyEquivalentModifierMask = [.control, .command]

        let tabs = submenu("Tabs")
        command(tabs, "Duplicate Tab", "", #selector(duplicateTab))
        tabs.addItem(.separator())
        command(tabs, "Next Tab", "\t", #selector(nextTab), .control)
        command(tabs, "Previous Tab", "\t", #selector(previousTab), [.control, .shift])
        command(tabs, "Move Tab Up", "", #selector(moveUpInSidebar))
        command(tabs, "Move Tab Down", "", #selector(moveDownInSidebar))
        tabs.addItem(.separator())
        for number in WorkspaceController.tabShortcutNumbers {
            command(tabs, "Select Tab \(number)", String(number), #selector(numberedTab(_:)))
            tabs.items.last?.tag = number - 1
        }

        let windows = submenu("Window")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windows
        return menu
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(openProjectFolder): return !model.profile.isPrivate
        case #selector(revealWorkspace): return model.session.workspace.directory != nil
        case #selector(reopen): return model.canReopen
        case #selector(copyPageURL), #selector(explainInChatGPT): return model.browser?.currentURL?.isWebAddress == true
        case #selector(copyAsCurl): return model.browser?.webView.url?.isWebAddress == true
        case #selector(openSelectionBeside), #selector(openLocalServer): return model.terminal != nil
        case #selector(toggleAdaptiveDarkMode):
            let mode = model.browser?.adaptiveDarkMode
            item.state = mode?.canToggle == true && mode?.isEnabled == true ? .on : .off
            return mode?.canToggle == true
        case #selector(toggleInspection):
            item.state = developerPanel == nil ? .off : .on
            return model.browser != nil
        case #selector(toggleBookmark): return model.browser?.webView.url?.isWebAddress == true && !model.profile.isPrivate
        case #selector(reload), #selector(findInPage), #selector(findNext), #selector(findPrevious),
             #selector(showDOM), #selector(showDeveloperTools), #selector(showNetwork), #selector(reloadOrigin): return model.browser != nil
        case #selector(moveUpInSidebar): return model.neighboringTab(-1) != nil
        case #selector(moveDownInSidebar): return model.neighboringTab(1) != nil
        case #selector(numberedTab(_:)): return model.session.workspace.tabs.indices.contains(item.tag)
        case #selector(togglePin):
            item.title = model.session.tab?.isPinned == true ? "Unpin Tab" : "Pin Tab"
            return model.session.tab != nil
        case #selector(zoomPane):
            item.title = model.zoomed ? "Restore Split Layout" : "Zoom Pane"
            return model.hasSplit
        case #selector(nextPane), #selector(previousPane), #selector(rotateSplit), #selector(swapSides),
             #selector(balanceSplits), #selector(detachPane): return model.hasSplit
        case #selector(closeActive):
            return NSApp.keyWindow !== window || model.hasSplit || model.session.tab?.isPinned == false
        case #selector(renameTab), #selector(duplicateTab), #selector(browserRight), #selector(browserBelow),
             #selector(terminalRight), #selector(terminalBelow): return model.session.tab != nil
        default: return true
        }
    }

    @objc private func duplicateTab() {
        guard let id = model.session.tab?.id else { return }
        Task { [model] in await model.duplicateTabs([id]) }
    }

    @objc private func togglePin() {
        if let id = model.session.tab?.id { model.togglePin(id) }
    }
    @objc private func nextPane() { model.cyclePane(1) }
    @objc private func previousPane() { model.cyclePane(-1) }
    @objc private func zoomPane() { model.toggleZoom() }
    @objc private func rotateSplit() { model.editLayout(.rotate) }
    @objc private func swapSides() { model.editLayout(.swap) }
    @objc private func balanceSplits() { model.editLayout(.balance) }
    @objc private func detachPane() { model.detachPane() }
    @objc private func newBrowser() { model.newBrowser() }
    @objc private func newTerminal() { model.newTerminal() }
    @objc private func newWorkspace() {
        if let name = NamePrompt.ask("New Workspace", value: "", accept: "Create"), !name.isEmpty {
            model.addWorkspace(name)
        }
    }
    @objc private func deleteWorkspace() { model.deleteWorkspace(model.session.selectedWorkspace) }
    @objc private func renameTab() {
        guard let tab = model.session.tab, let name = NamePrompt.ask("Rename Tab", value: model.title(for: tab)) else { return }
        model.renameTab(tab.id, name: name)
    }
    @objc private func reopen() { model.reopen() }
    @objc private func closeActive() {
        if let key = NSApp.keyWindow, key !== window { key.performClose(nil) }
        else { model.closeActive() }
    }
    @objc private func location() { focusAddress() }
    @objc private func copyPageURL() {
        guard let url = model.browser?.currentURL, url.isWebAddress else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }
    @objc private func explainInChatGPT() {
        if let id = model.session.tab?.focus { model.explainInChatGPT(id) }
    }
    @objc private func reload() { model.browser?.reload() }
    @objc private func toggleAdaptiveDarkMode() { model.browser?.toggleAdaptiveDarkMode() }
    @objc private func sidebar() { model.toggleSidebar() }
    @objc private func browserRight() { model.split(.right, browser: true) }
    @objc private func browserBelow() { model.split(.below, browser: true) }
    @objc private func terminalRight() { model.split(.right, browser: false) }
    @objc private func terminalBelow() { model.split(.below, browser: false) }
    @objc private func moveUpInSidebar() { model.reorderTab(-1) }
    @objc private func moveDownInSidebar() { model.reorderTab(1) }
    @objc private func numberedTab(_ item: NSMenuItem) { model.selectIndex(item.tag) }
    @objc private func nextTab() { model.cycle(1) }
    @objc private func previousTab() { model.cycle(-1) }
}

import AppKit
import WebKit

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

        let app = submenu("Corpus")
        app.addItem(withTitle: "About Corpus", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Corpus", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Corpus", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu("File")
        command(file, "New Browser Tab", "t", #selector(newBrowser))
        command(file, "New Terminal Tab", "t", #selector(newTerminal), [.command, .option])
        command(file, "New Workspace…", "", #selector(newWorkspace))
        file.addItem(.separator())
        command(file, "Rename Tab…", "", #selector(renameTab))
        command(file, "Reopen Closed Tab", "t", #selector(reopen), [.command, .shift])
        command(file, "Close Pane or Tab", "w", #selector(closeActive))

        let edit = submenu("Edit")
        for (title, key, action) in [("Undo", "z", "undo:"), ("Redo", "Z", "redo:"),
                                     ("Cut", "x", "cut:"), ("Copy", "c", "copy:"),
                                     ("Paste", "v", "paste:"), ("Select All", "a", "selectAll:")] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }

        edit.addItem(.separator())
        command(edit, "Find in Page…", "f", #selector(findInPage))
        command(edit, "Find Next", "g", #selector(findNext))
        command(edit, "Find Previous", "g", #selector(findPrevious), [.command, .shift])

        let browser = submenu("Browser")
        command(browser, "Add or Remove Bookmark…", "b", #selector(toggleBookmark))
        command(browser, "Bookmarks", "b", #selector(showBookmarks), [.command, .shift])
        command(browser, "History", "y", #selector(showHistory))
        command(browser, "Downloads", "j", #selector(showDownloads), [.command, .option])
        command(browser, "Profiles and Website Settings…", ",", #selector(showProfiles))
        command(browser, "Private Browsing", "n", #selector(showPrivate), [.command, .shift])

        let develop = submenu("Develop")
        command(develop, "Allow Web Inspector for This Page", "i", #selector(toggleInspection), [.command, .option])
        command(develop, "View Page DOM", "u", #selector(showDOM), [.command, .option])

        let view = submenu("View")
        command(view, "Open Location", "l", #selector(location))
        command(view, "Reload", "r", #selector(reload))
        command(view, "Toggle Sidebar", "s", #selector(sidebar), [.command, .shift])
        view.addItem(.separator())
        command(view, "Split Right", "d", #selector(splitRight))
        command(view, "Split Below", "d", #selector(splitBelow), [.command, .shift])
        command(view, "Split Right with Terminal", "", #selector(terminalRight))
        command(view, "Split Below with Terminal", "", #selector(terminalBelow))
        let fullscreen = view.addItem(withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullscreen.keyEquivalentModifierMask = [.control, .command]

        let tabs = submenu("Tabs")
        command(tabs, "Next Tab", "\t", #selector(nextTab), .control)
        command(tabs, "Previous Tab", "\t", #selector(previousTab), [.control, .shift])
        tabs.addItem(.separator())
        for number in 1...9 {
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
        case #selector(reopen): return model.canReopen
        case #selector(toggleInspection):
            item.state = model.browser?.webView.isInspectable == true ? .on : .off
            return model.browser != nil
        case #selector(toggleBookmark): return model.browser?.webView.url?.isWebAddress == true && !model.profile.isPrivate
        case #selector(reload), #selector(findInPage), #selector(findNext), #selector(findPrevious),
             #selector(showDOM): return model.browser != nil
        case #selector(numberedTab(_:)): return model.session.workspace.tabs.indices.contains(item.tag)
        case #selector(closeActive), #selector(renameTab), #selector(splitRight), #selector(splitBelow),
             #selector(terminalRight), #selector(terminalBelow): return model.session.tab != nil
        default: return true
        }
    }

    @objc private func newBrowser() { model.newBrowser() }
    @objc private func newTerminal() { model.newTerminal() }
    @objc private func newWorkspace() {
        if let name = NamePrompt.ask("New Workspace", value: "", accept: "Create"), !name.isEmpty {
            model.addWorkspace(name)
        }
    }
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
    @objc private func reload() { model.browser?.reload() }
    @objc private func sidebar() { model.toggleSidebar() }
    @objc private func splitRight() { model.split(.right) }
    @objc private func splitBelow() { model.split(.below) }
    @objc private func terminalRight() { model.split(.right, browser: false) }
    @objc private func terminalBelow() { model.split(.below, browser: false) }
    @objc private func numberedTab(_ item: NSMenuItem) { model.selectIndex(item.tag) }
    @objc private func nextTab() { model.cycle(1) }
    @objc private func previousTab() { model.cycle(-1) }
}

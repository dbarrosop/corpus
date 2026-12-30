import AppKit

final class WorkspaceWindow: NSWindow {
    var onPane: ((UUID) -> Void)?
    var onCycle: ((Int) -> Void)?
    var onCommandChange: ((Bool) -> Void)?
    var onInput: ((UUID, NSEvent) -> Void)?
    var onPalette: (() -> Void)?
    var onAddressReturn: ((NSEvent.ModifierFlags) -> Bool)?
    var onMouseDown: ((NSPoint) -> Void)?
    private(set) weak var pageEscape: NSEvent?
    private weak var shortcutPage: BrowserView?
    private var shortcutTime: TimeInterval = 0

    override func resignKey() {
        shortcutPage = nil
        super.resignKey()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged {
            onCommandChange?(event.modifierFlags.contains(.command))
        } else if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
            shortcutPage = nil
            onMouseDown?(event.locationInWindow)
            trackPane(contentView?.hitTest(event.locationInWindow), input: event)
        } else if event.type == .keyDown,
                  !event.modifierFlags.contains(.command) || event.charactersIgnoringModifiers == "v" {
            // Chromium can use a child view as first responder. Record input
            // without re-selecting the pane on every character.
            shortcutPage = nil
            trackPane(firstResponder as? NSView, input: event, focus: false)
        }
        super.sendEvent(event)
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let changed = super.makeFirstResponder(responder)
        // Wait until AppKit has finished switching responders before asking
        // CEF to focus its renderer child; doing this in becomeFirstResponder
        // lets the wrapper swallow the first key after a pane switch.
        if changed, let page = responder as? BrowserView { page.focus() }
        if changed { trackPane(firstResponder as? NSView) }
        return changed
    }

    private func trackPane(_ view: NSView?, input: NSEvent? = nil, focus: Bool = true) {
        var current = view
        while let child = current {
            if let frame = child as? PaneFrame {
                if let input { onInput?(frame.id, input) }
                if focus { onPane?(frame.id) }
                break
            }
            current = child.superview
        }
    }

    private func handlePaletteShortcut(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        guard event.type == .keyDown else { return false }
        guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "k",
              let view = firstResponder as? NSView,
              let page = sequence(first: view, next: { $0.superview }).first(where: { $0 is BrowserView }) as? BrowserView
        else {
            shortcutPage = nil
            return false
        }

        // Chromium can send unhandled events back with the original timestamp.
        // Leave the first press on the normal Chromium → menu path, and take
        // only a distinct second press on the same page.
        let elapsed = event.timestamp - shortcutTime
        if !event.isARepeat, shortcutPage === page, elapsed > 0, elapsed <= 2, let onPalette {
            shortcutPage = nil
            sendEscape(to: page, at: event.timestamp)
            onPalette()
            return true
        }
        if !event.isARepeat {
            shortcutPage = page
            shortcutTime = event.timestamp
        }
        page.unhandledPalette = { [weak self, weak page] in
            guard let self, let page, shortcutPage === page, page.window === self else { return }
            shortcutPage = nil
            onPalette?()
        }
        firstResponder?.keyDown(with: event)
        return true
    }

    private func sendEscape(to page: BrowserView, at timestamp: TimeInterval) {
        // Send the pair directly to Chromium before the palette takes keyboard focus.
        func escape(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                             timestamp: timestamp, windowNumber: windowNumber, context: nil,
                             characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                             isARepeat: false, keyCode: 53)
        }
        guard let down = escape(.keyDown), let up = escape(.keyUp) else { return }
        pageEscape = down
        firstResponder?.keyDown(with: down)
        firstResponder?.keyUp(with: up)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if handlePaletteShortcut(event, flags: flags) { return true }
        // Modified Return can be handled by the menu system before the
        // text view gets a chance to interpret the editor command.
        if event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
           flags == .command || flags == .option, onAddressReturn?(flags) == true { return true }
        // AppKit field editors can otherwise consume Control-Tab as focus
        // traversal. No other Control sequences are reserved by the host.
        if event.keyCode == 48, flags == [.control] || flags == [.control, .shift], let onCycle {
            onCycle(flags.contains(.shift) ? -1 : 1)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate {
    let model: WorkspaceController
    let workspace: WorkspaceView
    let settingsNavigation = SettingsNavigation()
    var settingsPanel: NSPanel?
    var libraryPanel: NSPanel?
    var sourcePanel: NSPanel?
    var commandPalette: CommandPalette?
    var developerPanel: DeveloperTools? { workspace.developerTools }
    private let navigation: NavigationToolbar
    private var reportedError = false

    init(model: WorkspaceController, developerTools: DeveloperToolsSetup = DeveloperToolsSetup()) {
        self.model = model
        workspace = WorkspaceView(model: model)
        navigation = NavigationToolbar(model: model)
        let window = WorkspaceWindow(contentRect: workspace.frame,
                                     styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                     backing: .buffered, defer: false)
        super.init(window: window)
        window.contentView = workspace
        window.contentMinSize = NSSize(width: 720, height: 420)
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.acceptsMouseMovedEvents = true
        window.delegate = self
        model.closeWindow = window
        window.center()
        navigation.attach(to: window)
        navigation.onBookmark = { [weak self] in self?.toggleBookmark() }
        navigation.openLibrary = { [weak self] section in self?.showLibrary(section) }
        navigation.onExtension = { [weak self] id in self?.openExtension(id) }
        model.onNavigation = { [weak self] in
            guard let self else { return }
            self.sourcePanel?.close()
            self.sourcePanel = nil
        }
        model.onDownload = { [weak self] in self?.showLibrary(.downloads, focus: false) }
        model.onExtensionReview = { [weak self] id in
            guard let self else { return }
            settingsNavigation.storeRequest = id
            settingsNavigation.page = .extensions
            showSettings()
        }
        model.onTerminalOpened = { [weak self] in
            guard let self, let terminal = self.model.terminal, self.model.settings.beginDeveloperToolsSetup() else { return }
            Task { [weak self, weak terminal] in
                guard await developerTools.needsApproval(), let self, let terminal,
                      self.model.terminal === terminal else { return }
                workspace.showDeveloperToolsTip { [weak self] in
                    guard !developerTools.openSettings() else { return }
                    self?.settingsNavigation.page = .permissions
                    self?.showSettings()
                }
            }
        }
        window.onPane = { [weak model] in model?.focus($0) }
        window.onInput = { [weak model] id, event in
            if case .browser(let browser) = model?.live[id] {
                browser.recordInput(event)
            } else { model?.acknowledgeAlert(id) }
        }
        window.onCycle = { [weak model] in model?.cycle($0) }
        window.onCommandChange = { [weak navigation] in navigation?.showTabShortcuts($0) }
        window.onPalette = { [weak self] in self?.showPalette() }
        window.onAddressReturn = { [weak navigation] in navigation?.handleReturn($0) ?? false }
        window.onMouseDown = { [weak navigation] in navigation?.dismissIfOutside($0) }
        model.backgroundTabSize = { [weak workspace] in workspace?.canvas.bounds.size ?? .zero }
        model.onUpdate = { [weak self] in self?.update($0) }
        model.onSaveError = { [weak self] in self?.report($0) }
    }
    required init?(coder: NSCoder) { nil }

    func start() {
        window?.setFrameAutosaveName("Corpus.Main")
        NSApp.mainMenu = makeMenu()
        showWindow(nil)
    }

    private func update(_ change: WorkspaceController.Update) {
        guard let window else { return }
        if change == .focus || change == .layout {
            commandPalette?.orderOut(nil)
            workspace.findBar.dismiss()
            workspace.dismissDeveloperToolsTip()
            closePageTools()
        }
        switch change {
        case .layout:
            window.makeFirstResponder(nil)
            workspace.canvas.show(model.visibleTab, live: model.live)
            if let view = model.active?.view { window.makeFirstResponder(view) }
        case .sidebar:
            workspace.needsLayout = true
        case .focus:
            workspace.canvas.highlight(model.session.tab?.focus)
        case .status:
            break
        }
        if change == .layout || change == .sidebar { navigation.updateWorkspacePicker() }
        navigation.update(forceAddress: change == .focus || change == .layout)
        let title = model.session.tab.map(model.title(for:)) ?? model.session.workspace.name
        window.title = title
        if change == .layout, model.browser?.address == "", model.browser?.isPopup == false { navigation.focusAddress() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        navigation.showTabShortcuts(NSEvent.modifierFlags.contains(.command))
        if let terminal = model.terminal, window?.firstResponder === terminal, let id = model.session.tab?.focus {
            model.acknowledgeAlert(id)
        }
        navigation.update()
    }
    func windowDidResignKey(_ notification: Notification) {
        navigation.showTabShortcuts(false)
        navigation.dismissSuggestions()
    }
    func windowDidResize(_ notification: Notification) { navigation.repositionSuggestions() }

    func windowDidChangeScreen(_ notification: Notification) {
        for pane in model.session.tab?.root.panes ?? [] {
            if case let .terminal(view) = model.live[pane.id] { view.updateSize() }
        }
    }

    private func closePageTools() {
        sourcePanel?.close()
        sourcePanel = nil
        developerPanel?.close()
    }

    func windowWillClose(_ notification: Notification) {
        navigation.dismissSuggestions()
        commandPalette?.orderOut(nil)
        settingsPanel?.close()
        libraryPanel?.close()
        closePageTools()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // The application owns this single workspace window. Use exactly
        // the same deferred quit path as Cmd-Q, even with DevTools open.
        NSApp.terminate(self)
        return false
    }

    func requestQuit(_ commit: @escaping () -> Void) {
        guard !model.closing, confirmQuit() else { return }
        model.requestQuit(commit)
    }

    private func confirmQuit() -> Bool {
        guard model.confirmClose() else { return false }
        if !model.hasActiveDownloads { return true }
        let alert = NSAlert()
        alert.messageText = "Cancel active downloads and quit?"
        alert.addButton(withTitle: "Keep Downloading")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func report(_ error: Error) {
        guard !reportedError else { return }
        reportedError = true
        let alert = NSAlert(error: error)
        alert.messageText = "Could not save your Corpus session"
        alert.runModal()
    }

    func focusWorkspaceForCommand() {
        // Restoring the dock can make Chromium's separate window key. Give
        // focus back to the workspace before AppKit starts field editing.
        if developerPanel?.mode == .maximized { developerPanel?.restore() }
        window?.makeKeyAndOrderFront(nil)
    }

    func focusAddress() {
        focusWorkspaceForCommand()
        // A terminal can open a URL beside itself without creating an
        // intermediate blank tab. Escape leaves the terminal untouched.
        navigation.focusAddress()
    }
}

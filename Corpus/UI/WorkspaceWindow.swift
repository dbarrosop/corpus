import AppKit
import WebKit

final class WorkspaceWindow: NSWindow {
    var onPane: ((UUID) -> Void)?
    var onCycle: ((Int) -> Void)?
    var onInput: ((UUID) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            trackPane(contentView?.hitTest(event.locationInWindow), input: true)
        } else if event.type == .keyDown, !(firstResponder is TerminalView),
                  !event.modifierFlags.contains(.command) || event.charactersIgnoringModifiers == "v" {
            // WebKit can use a child view as first responder. Record input
            // without re-selecting the pane on every character.
            trackPane(firstResponder as? NSView, input: true, focus: false)
        }
        super.sendEvent(event)
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let changed = super.makeFirstResponder(responder)
        if changed { trackPane(firstResponder as? NSView) }
        return changed
    }

    private func trackPane(_ view: NSView?, input: Bool = false, focus: Bool = true) {
        var current = view
        while let child = current {
            if let frame = child as? PaneFrame {
                if input { onInput?(frame.id) }
                if focus { onPane?(frame.id) }
                break
            }
            current = child.superview
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // AppKit field editors can otherwise consume Control-Tab as focus
        // traversal. No other Control sequences are reserved by the host.
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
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
    var developerPanel: DeveloperTools?
    private let navigation: NavigationToolbar
    private var acceptedClose = false
    private var reportedError = false

    init(model: WorkspaceController) {
        self.model = model
        workspace = WorkspaceView(model: model)
        navigation = NavigationToolbar(model: model)
        let window = WorkspaceWindow(contentRect: workspace.frame,
                                     styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                     backing: .buffered, defer: false)
        super.init(window: window)
        window.contentView = workspace
        window.contentMinSize = NSSize(width: 720, height: 420)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.acceptsMouseMovedEvents = true
        window.delegate = self
        window.center()
        navigation.attach(to: window)
        navigation.onBookmark = { [weak self] in self?.toggleBookmark() }
        navigation.openLibrary = { [weak self] section in self?.showLibrary(section) }
        model.onNavigation = { [weak self] in
            guard let self else { return }
            self.sourcePanel?.close()
            self.sourcePanel = nil
            // A navigation within this pane is exactly what Network needs to
            // observe. A terminated web process has already lost its recorder.
            if self.model.browser?.network == nil { self.closePageTools() }
        }
        model.onDownload = { [weak self] in self?.showLibrary(.downloads, focus: false) }
        window.onPane = { [weak model] in model?.focus($0) }
        window.onInput = { [weak model] id in
            if case .browser(let browser) = model?.live[id] { browser.receivedInput = true }
        }
        window.onCycle = { [weak model] in model?.cycle($0) }
        model.onUpdate = { [weak self] in self?.update($0) }
        model.onSaveError = { [weak self] in self?.report($0) }
    }
    required init?(coder: NSCoder) { nil }

    func start() {
        window?.setFrameAutosaveName("Corpus.Main")
        NSApp.mainMenu = makeMenu()
        showWindow(nil)
        model.showSelection()
    }

    private func update(_ change: WorkspaceController.Update) {
        guard let window else { return }
        if change == .focus || change == .layout {
            commandPalette?.orderOut(nil)
            workspace.findBar.dismiss()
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
        navigation.update(forceAddress: change == .focus || change == .layout)
        let title = model.session.tab.map(model.title(for:)) ?? model.session.workspace.name
        window.title = title
        if change == .layout, model.browser?.address == "", model.browser?.isPopup == false { navigation.focusAddress() }
    }

    func windowDidBecomeKey(_ notification: Notification) { navigation.update() }
    func windowDidResignKey(_ notification: Notification) { navigation.dismissSuggestions() }
    func windowWillStartLiveResize(_ notification: Notification) { navigation.dismissSuggestions() }

    func windowDidChangeScreen(_ notification: Notification) {
        for pane in model.session.tab?.root.panes ?? [] {
            if case let .terminal(view) = model.live[pane.id] { view.updateSize() }
        }
    }

    private func closePageTools() {
        sourcePanel?.close()
        sourcePanel = nil
        developerPanel?.close()
        developerPanel = nil
    }

    func windowWillClose(_ notification: Notification) {
        navigation.dismissSuggestions()
        commandPalette?.orderOut(nil)
        settingsPanel?.close()
        libraryPanel?.close()
        closePageTools()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        acceptedClose = confirmQuit()
        return acceptedClose
    }

    func shouldTerminate() -> Bool { acceptedClose || confirmQuit() }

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

    func focusAddress() {
        if model.browser == nil { model.newBrowser() }
        navigation.focusAddress()
    }
}

import AppKit
import Observation

enum TerminalAlert: Equatable {
    case notification
    case command(Int16)

    // When several panes share one badge, prefer an explicit notification
    // over a command result, and a failure over a successful completion.
    fileprivate var priority: Int {
        switch self {
        case .notification: 2
        case .command(let exit): exit > 0 ? 1 : 0
        }
    }
}

@MainActor @Observable
final class WorkspaceController {
    enum Update { case layout, focus, status, sidebar }

    private(set) var session: Session {
        didSet { scheduleSave() }
    }
    private var titles: [UUID: String] = [:]
    private var tmuxTitles: [UUID: String] = [:]
    @ObservationIgnored private var terminalMonitor: Task<Void, Never>?
    @ObservationIgnored private var lastFocus: UUID?
    private var terminalAlerts: [UUID: TerminalAlert] = [:]

    func alert(for pane: Pane) -> TerminalAlert? { terminalAlerts[pane.id] }

    func alert(in tab: Tab) -> TerminalAlert? {
        guard !terminalAlerts.isEmpty else { return nil }
        return tab.root.panes.compactMap { terminalAlerts[$0.id] }.max { $0.priority < $1.priority }
    }

    func alert(in group: Workspace, excluding visible: Range<Int> = 0..<0) -> TerminalAlert? {
        guard !terminalAlerts.isEmpty else { return nil }
        return group.tabs.indices.compactMap { index in
            visible.contains(index) ? nil : alert(in: group.tabs[index])
        }.max { $0.priority < $1.priority }
    }

    private func mark(_ id: UUID, with alert: TerminalAlert) {
        guard terminalAlerts[id] != alert, terminalAlerts[id] != .notification else { return }
        terminalAlerts[id] = alert
        onUpdate?(.status)
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    func acknowledgeAlert(_ id: UUID) {
        guard terminalAlerts[id] != nil else { return }
        terminalAlerts[id] = nil
        onUpdate?(.status)
    }

    var terminal: TerminalView? {
        if case .terminal(let terminal) = active { return terminal }
        return nil
    }
    var showsTabShortcuts = false
    private(set) var zoomed = false
    var visibleTab: Tab? {
        guard zoomed, var tab = session.tab else { return session.tab }
        tab.root = .leaf(tab.current)
        return tab
    }
    @ObservationIgnored private(set) var live: [UUID: LivePane] = [:]
    let settings: AppSettings
    private let extensionDefaults: UserDefaults?
    let library: BrowserLibrary
    @ObservationIgnored private var contexts: [UUID: BrowserContext] = [:]
    @ObservationIgnored private var appearanceObservation: NSKeyValueObservation?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var trimTask: Task<Void, Never>?
    @ObservationIgnored private var pressure: DispatchSourceMemoryPressure?
    // Opaque, possibly sensitive BrowserView state never enters Session or SQLite.
    private var sleeping: [UUID: BrowserView.Restorable] = [:]
    private(set) var lastHibernationSkips: [HibernationBlock: Int]?
    var sleepingCount: Int { sleeping.count }
    func isSleeping(_ tab: Tab) -> Bool { sleeping[tab.focus] != nil }
    @ObservationIgnored private let store: SessionStore?
    let tmux: Tmux?
    @ObservationIgnored var onUpdate: ((Update) -> Void)?
    @ObservationIgnored var backgroundTabSize: (() -> NSSize)?
    @ObservationIgnored weak var closeWindow: NSWindow?
    @ObservationIgnored private(set) var closing = false
    @ObservationIgnored var onDownload: (() -> Void)?
    @ObservationIgnored var onExtensionReview: ((String) -> Void)?
    @ObservationIgnored var onTerminalOpened: (() -> Void)?
    @ObservationIgnored var onNavigation: (() -> Void)?
    @ObservationIgnored var onSaveError: ((Error) -> Void)?

    init(session: Session, store: SessionStore? = nil, settings: AppSettings = AppSettings(),
         extensionDefaults: UserDefaults? = nil, tmux: Tmux? = .installed) {
        self.tmux = tmux
        self.extensionDefaults = extensionDefaults
        self.settings = settings
        self.session = session
        self.store = store
        library = BrowserLibrary(store: store)
        library.onError = { [weak self] in self?.onSaveError?($0) }
        settings.onMemoryPolicyChange = { [weak self] in self?.configureMemoryPolicy() }
        settings.onSSHRestoreChange = { [weak self] in
            guard let self else { return }
            if self.settings.sshRestore == .off {
                for terminal in self.regularTerminals.values { terminal.sshWatch = nil }
            } else {
                self.monitorTerminals()
            }
        }
        configureMemoryPolicy()
        settings.onAdaptiveDarkModeChange = { [weak self] in self?.updateAdaptiveDarkMode() }
        // Covers both the appearance picker and automatic macOS appearance changes.
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateAdaptiveDarkMode() }
        }
        settings.onZoomChange = { [weak self] in
            guard let self else { return }
            for case let .browser(browser) in self.live.values {
                browser.webView.pageZoom = Double(self.settings.pageZoom) / 100
            }
        }
    }

    private var adaptiveDarkModeDefault: Bool {
        settings.adaptiveDarkMode && NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func updateAdaptiveDarkMode() {
        let enabled = adaptiveDarkModeDefault
        for case let .browser(browser) in live.values {
            browser.adaptiveDarkMode.defaultEnabled = enabled
        }
        onUpdate?(.status)
    }

    var profile: BrowserProfile { session.profile(for: session.workspace) }

    func context(for profile: BrowserProfile) -> BrowserContext {
        if let context = contexts[profile.id] { return context }
        let context = BrowserContext(profile, extensionDefaults: extensionDefaults)
        contexts[profile.id] = context
        return context
    }

    func refreshExtensions() {
        for context in contexts.values { context.extensions?.refreshIfEnabled() }
    }

    private func focusExtensions() {
        let view = browser?.webView
        for context in contexts.values {
            context.extensions?.focus(context.profile.id == profile.id ? view : nil)
        }
    }

    func updateProfile(_ value: BrowserProfile) async throws {
        guard let index = session.profiles.firstIndex(where: { $0.id == value.id }) else { return }
        let context = context(for: session.profiles[index])
        try await context.apply(value)
        var profiles = session.profiles
        profiles[index] = value
        session.savedProfiles = profiles
        for case let .browser(browser) in live.values where browser.context === context {
            if !value.askLocation, let url = browser.webView.url {
                context.store.revokeLocationGrant(url.absoluteString)
            }
            browser.stopCapture(camera: !value.askCamera, microphone: !value.askMicrophone)
        }
        onUpdate?(.sidebar)
    }

    func createProfile(_ name: String) {
        let profile = BrowserProfile(id: UUID(), name: name)
        session.savedProfiles = session.profiles + [profile]
        addWorkspace(name, using: profile)
    }

    func activateProfile(_ profile: BrowserProfile) {
        if let group = session.workspaces.first(where: { session.profile(for: $0).id == profile.id }) {
            select(group.id)
        } else {
            addWorkspace(profile.name, using: profile)
        }
    }

    var active: LivePane? { session.tab.flatMap { live[$0.focus] } }
    var browser: BrowserSession? {
        if case let .browser(browser) = active { return browser }
        return nil
    }
    var canReopen: Bool { session.closedTabs?.isEmpty == false }

    func title(for tab: Tab) -> String {
        if let name = tab.name ?? tmuxTitles[tab.focus] ?? titles[tab.focus] ?? tab.current.title { return name }
        switch tab.current.content {
        case .browser(let url): return url?.host ?? "New Tab"
        case .terminal: return "Terminal"
        }
    }

    func paneTitle(_ pane: Pane) -> String {
        if let title = tmuxTitles[pane.id] ?? titles[pane.id] ?? pane.title { return title }
        switch pane.content {
        case .browser(let url): return url?.host ?? "New Tab"
        case .terminal(let path):
            let folder = URL(fileURLWithPath: path).lastPathComponent
            return folder.isEmpty ? "Terminal" : folder
        }
    }

    func selectPane(_ id: UUID, zoomed: Bool = false) {
        guard let (group, tab) = session.location(of: id) else { return }
        session.workspaces[group].tabs[tab].focus = id
        select(session.workspaces[group].id, tab: session.workspaces[group].tabs[tab].id, zoomed: zoomed)
    }

    func togglePanes(_ id: UUID) {
        guard let (group, index) = session.tabLocation(id) else { return }
        let tab = session.workspaces[group].tabs[index]
        guard tab.isSplit else { return }
        session.workspaces[group].tabs[index].panesCollapsed = tab.showsPanes ? true : nil
    }

    // Lazily materialize restored or hibernated panes. Layout changes keep
    // existing native views, and terminals are never memory eviction targets.
    func showSelection(zoomed: Bool = false) {
        self.zoomed = zoomed
        if let focus = session.tab?.focus { terminalAlerts[focus] = nil }
        for pane in visibleTab?.root.panes ?? [] {
            if live[pane.id] == nil { live[pane.id] = makeLive(pane) }
            if case .browser(let browser) = live[pane.id] { browser.lastVisible = .now }
        }
        trackSelection()
        focusExtensions()
        onUpdate?(.layout)
        scheduleHibernation()
    }

    @discardableResult
    private func insertBrowserTab(_ url: URL?, inBackground: Bool, popup: Bool = false) -> BrowserView? {
        let opener = session.tab?.id
        let tab = Tab(.browser(url))
        session.workspace.insertAfterSelection(tab, select: !inBackground)
        let instance = makeLive(tab.current, popup: popup)
        if popup, case .browser(let child) = instance { child.openerTabID = opener }
        live[tab.focus] = instance
        if inBackground {
            // A background page needs a real viewport before its first layout,
            // even when a narrow split opened it. Don't mount it or change focus.
            if let size = backgroundTabSize?() { instance.view.setFrameSize(size) }
            onUpdate?(.sidebar)
            scheduleHibernation()
        } else {
            showSelection()
        }
        return instance.view as? BrowserView
    }

    private func makeLive(_ pane: Pane, popup: Bool = false,
                          startup: TerminalStartup? = nil) -> LivePane {
        let id = pane.id
        let open: (URL, BrowserSession.LinkTarget) -> Void = { [weak self] url, target in
            guard let self, self.session.tab?.root.pane(id) != nil else { return }
            if target == .beside {
                self.focus(id)
                self.openPane(.browser(url), beside: .right)
                return
            }
            if target == .foregroundTab, self.focusOpenLink(url) { return }
            self.insertBrowserTab(url, inBackground: target == .backgroundTab)
        }
        switch pane.content {
        case let .browser(url):
            let context = context(for: profile)
            let state = sleeping.removeValue(forKey: id)
            let browser = BrowserSession(url: state == nil ? url : nil, context: context, popup: popup,
                                         adaptiveDarkModeEnabled: adaptiveDarkModeDefault)
            browser.webView.pageZoom = Double(settings.pageZoom) / 100
            browser.onPopup = { [weak self] inBackground in
                guard let self, self.session.tab?.root.pane(id) != nil else { return nil }
                if case .browser(let parent) = self.live[id] { parent.openedPopup = true }
                return self.insertBrowserTab(nil, inBackground: inBackground, popup: true)
            }
            browser.onSiteClose = { [weak self, weak browser] in
                DispatchQueue.main.async {
                    guard let self, let browser, self.live[id]?.view === browser.webView,
                          let (group, index) = self.session.location(of: id) else { return }
                    let tab = self.session.workspaces[group].tabs[index]
                    if tab.isPinned && !tab.isSplit && !browser.isPopup {
                        self.release(id)
                        self.session.update(id, content: .browser(nil))
                        self.session.update(id, title: nil)
                        if tab.id == self.session.tab?.id { self.showSelection() }
                        else { self.onUpdate?(.sidebar) }
                    } else {
                        self.removePane(id)
                    }
                }
            }
            browser.onDownload = { [weak self] in self?.onDownload?() }
            browser.onExtensionReview = { [weak self, weak browser] item in
                guard let self, let browser, self.browser === browser else { return }
                self.onExtensionReview?(item)
            }
            browser.onNavigation = { [weak self] in
                if self?.session.tab?.focus == id { self?.onNavigation?() }
            }
            browser.onVisit = { [weak self] url in
                guard let self else { return }
                self.library.add(url, kind: .history, in: context.profile)
                if self.settings.hibernationEnabled, self.session.tab?.root.pane(id) == nil {
                    self.scheduleHibernation()
                }
            }
            browser.onOpen = open
            var lastURL = url
            browser.onChange = { [weak self, weak browser] in
                guard let self, let browser else { return }
                let address = browser.currentURL
                if address != lastURL {
                    lastURL = address
                    self.session.update(id, content: .browser(address))
                    self.session.update(id, title: nil)
                }
                self.setTitle(browser.title, for: id, persist: browser.retryURL == nil && browser.webView.title?.isEmpty == false)
                if self.session.tab?.focus == id { self.onUpdate?(.status) }
            }
            if let state {
                browser.webView.restore(state)
                browser.load(state.url)
            }
            return .browser(browser)
        case let .terminal(directory):
            let start = startup ?? restoredTerminal(id)
            let terminal = TerminalView(directory: directory, reattach: start.reattach, tmux: tmux, ssh: start.ssh)
            terminal.onOpen = { open($0, .foregroundTab) }
            bind(terminal, to: id, directory: directory)
            return .terminal(terminal)
        }
    }

    private func bind(_ terminal: TerminalView, to id: UUID, directory: String) {
        if !profile.isPrivate { monitorTerminals() }
        terminal.onFocus = { [weak self] in self?.focus(id) }
        terminal.onTitle = { [weak self] title in
            self?.setTitle(title, for: id)
            if self?.session.tab?.focus == id { self?.onUpdate?(.status) }
        }
        var lastDirectory = directory
        terminal.onDirectory = { [weak self] path in
            guard path != lastDirectory, let directory = TerminalView.validDirectory(path) else { return }
            lastDirectory = directory
            self?.session.update(id, content: .terminal(directory: directory))
        }
        terminal.onNotification = { [weak self] in self?.mark(id, with: .notification) }
        terminal.onCommandFinished = { [weak self, weak terminal] status, nanoseconds in
            guard let self, let terminal, self.settings.notifyCompletion, nanoseconds >= 10_000_000_000 else { return }
            if terminal.window?.isKeyWindow == true, terminal.window?.firstResponder === terminal { return }
            self.mark(id, with: .command(status))
        }
        terminal.onClose = { [weak self, weak terminal] alive in
            guard let self, let terminal else { return }
            if !alive, let shell = terminal.localShell, shell.surface != nil {
                self.replace(terminal, with: shell, in: id)
            } else {
                self.closePane(id, confirm: alive)
            }
        }
    }

    private func replace(_ previous: TerminalView, with next: TerminalView, in id: UUID) {
        guard case let .terminal(directory) = session.pane(id)?.content else { return }
        next.onOpen = previous.onOpen
        previous.localShell = nil
        if next.localShell === previous {
            previous.setVisible(false)
            previous.unbind()
            previous.onClose = { [weak previous] _ in previous?.close() }
        } else {
            previous.close()
        }
        bind(next, to: id, directory: directory)
        live[id] = .terminal(next)
        titles[id] = nil
        tmuxTitles[id] = nil
        if session.tab?.root.pane(id) != nil { onUpdate?(.layout) }
    }

    private func trackSelection() {
        let focus = session.tab?.focus
        guard lastFocus != focus else { return }
        lastFocus = focus
        retrySSHOnActivation()
    }

    func retrySSHOnActivation() {
        guard let terminal, terminal.sshWatch != nil else { return }
        // Focus may be changing from inside AppKit's responder or mouse
        // callbacks. Don't replace a view until the gesture has finished.
        DispatchQueue.main.async { [weak self, weak terminal] in
            guard let self, let terminal, self.terminal === terminal,
                  self.settings.sshRestore != .off, !self.profile.isPrivate,
                  let pane = self.session.tab?.current, case let .terminal(directory) = pane.content,
                  let ssh = terminal.takeDisconnectedSSH() else { return }
            let next = TerminalView(directory: directory, ssh: self.settings.sshRestore.startup(for: ssh))
            next.localShell = terminal.launchedSSH == nil ? terminal : terminal.localShell
            self.replace(terminal, with: next, in: pane.id)
        }
    }

    private func setTitle(_ title: String, for id: UUID, persist: Bool = false) {
        let text = String(title.prefix(256)).trimmingCharacters(in: .whitespacesAndNewlines)
        let value = text.isEmpty ? nil : text
        // Terminal titles may contain command text, so they stay in memory.
        if persist, let value, session.pane(id)?.title != value {
            session.update(id, title: value)
        }
        if titles[id] != value {
            titles[id] = value
            // The compact strip also shows titles from inactive tabs.
            if session.tab?.focus != id { onUpdate?(.status) }
        }
    }

    func select(_ workspaceID: UUID, tab tabID: UUID? = nil, zoomed: Bool = false) {
        guard let group = session.workspaces.first(where: { $0.id == workspaceID }),
              tabID == nil || group.tabs.contains(where: { $0.id == tabID }) else { return }
        session.selectedWorkspace = workspaceID
        session.workspace.expanded = true
        session.workspace.selection = tabID ?? group.selection
        showSelection(zoomed: zoomed)
    }

    func selectIndex(_ index: Int) {
        let group = session.workspace
        guard group.tabs.indices.contains(index) else { return }
        select(group.id, tab: group.tabs[index].id)
    }

    func cycle(_ delta: Int) {
        let group = session.workspace
        guard let index = group.selectedIndex else { return }
        selectIndex((index + delta + group.tabs.count) % group.tabs.count)
    }

    func focus(_ id: UUID) {
        guard let tab = session.tab else { return }
        if tab.focus == id { acknowledgeAlert(id); return }
        guard tab.root.panes.contains(where: { $0.id == id }) else { return }
        session.editTab { $0.focus = id }
        terminalAlerts[id] = nil
        trackSelection()
        focusExtensions()
        onUpdate?(.focus)
    }

    func newBrowser(_ url: URL? = nil) {
        openPane(.browser(url))
    }

    func openLink(_ url: URL, beside direction: SplitDirection? = nil) {
        if direction == nil, focusOpenLink(url) { return }
        openPane(.browser(url), beside: direction)
    }

    // Live navigation can get ahead of the coalesced session update.
    // Restored and hibernated panes only have their session address.
    func browserAddress(for pane: Pane) -> URL? {
        if case .browser(let browser) = live[pane.id] { return browser.currentURL }
        return pane.content.pageURL
    }

    func focusBrowserPane(_ id: UUID) {
        guard let (group, index) = session.location(of: id) else { return }
        let workspace = session.workspaces[group]
        let tab = workspace.tabs[index]
        guard workspace.effectiveProfileID == profile.id, tab.root.pane(id)?.content.isBrowser == true else { return }
        // Switching to a browser result mustn't launch an adjacent saved shell or SSH session.
        let dormantTerminal = tab.root.panes.contains { !$0.content.isBrowser && live[$0.id] == nil }
        selectPane(id, zoomed: dormantTerminal)
    }

    private func focusOpenLink(_ url: URL) -> Bool {
        let target = Address.linkKey(url)
        func matches(_ pane: Pane) -> Bool {
            browserAddress(for: pane).map(Address.linkKey) == target
        }

        func focusMatch(in tab: Tab) -> Bool {
            let panes = tab.root.panes
            guard let id = matches(tab.current) ? tab.focus : panes.first(where: matches)?.id else { return false }
            if session.tab?.focus == id, live[id] != nil { return true }
            focusBrowserPane(id)
            return true
        }

        // If duplicates already exist, stay as close to the current pane as possible.
        if let tab = session.tab, focusMatch(in: tab) { return true }
        let current = session.workspace
        let others = session.profileWorkspaces.filter { $0.id != current.id }
        for group in [current] + others {
            for tab in group.tabs where tab.id != current.selection {
                if focusMatch(in: tab) { return true }
            }
        }
        return false
    }

    // Only links delivered by macOS fall back to the default workspace.
    func openExternalLinks(_ urls: [URL]) {
        let name = "default"
        for url in urls {
            if focusOpenLink(url) { continue }
            // Don't show the workspace's previous selection, which may be a terminal.
            if let target = session.profileWorkspaces.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                session.selectedWorkspace = target.id
            } else {
                let group = Workspace(name: name, profileID: profile.id)
                session.workspaces.append(group)
                session.selectedWorkspace = group.id
            }
            newBrowser(url)
        }
    }

    func newTerminal() {
        openPane(.terminal(directory: session.workspace.directory ?? NSHomeDirectory()))
    }

    func openPane(_ content: PaneContent, beside direction: SplitDirection? = nil) {
        if let direction, session.tab != nil {
            session.editTab { $0.split(direction, adding: content) }
        } else {
            session.workspace.insert(Tab(content))
        }
        showSelection()
        // Restoring or revisiting a terminal goes through showSelection alone.
        if case .terminal = content, !profile.isPrivate { onTerminalOpened?() }
    }

    func duplicateTabs(_ ids: Set<UUID>, only paneID: UUID? = nil) async {
        let sources = session.tabs(matching: ids)
        guard let first = sources.first else { return }
        let active = session.tab?.id
        var terminalSources: [UUID: UUID] = [:]
        func copyPane(_ pane: Pane) -> Pane {
            if pane.content.isBrowser {
                let url = browserAddress(for: pane)
                return Pane(.browser(url?.isWebAddress == true ? url : nil))
            }
            let copy = Pane(pane.content)
            terminalSources[copy.id] = pane.id
            return copy
        }
        let copies: [Tab]
        if let paneID {
            guard sources.count == 1, let pane = first.root.pane(paneID) else { return }
            let copy = copyPane(pane)
            copies = [Tab(root: .leaf(copy), focus: copy.id)]
        } else {
            copies = sources.map { $0.duplicate(makePane: copyPane) }
        }
        guard let starts = await duplicateTerminals(Set(terminalSources.values)), !Task.isCancelled,
              session.tab?.id == active, session.insertDuplicates(copies, of: sources) else { return }
        // Only the copies get new views; even a dormant original stays asleep.
        for pane in copies.flatMap({ $0.root.panes }) {
            let startup = terminalSources[pane.id].flatMap { starts[$0] }
            live[pane.id] = makeLive(pane, startup: startup)
        }
        showSelection()
        if terminal != nil, !profile.isPrivate { onTerminalOpened?() }
    }

    func openBrowserSplits(_ urls: [UUID: URL]) {
        let active = session.tab?.id
        for (id, url) in urls {
            guard let (group, index) = session.tabLocation(id),
                  session.workspaces[group].effectiveProfileID == profile.id else { continue }
            session.workspaces[group].tabs[index].split(.right, adding: .browser(url))
            // Start the new page, not every restored pane in a background tab.
            let pane = session.workspaces[group].tabs[index].current
            live[pane.id] = makeLive(pane)
        }
        if let active, urls[active] != nil { showSelection() }
        else { onUpdate?(.status) }
    }

    func addProject(_ project: Project) {
        session.workspaces.append(project.workspace)
        select(project.workspace.id)
    }

    func split(_ direction: SplitDirection, browser: Bool? = nil) {
        guard let tab = session.tab else { return }
        let directory: String
        if case let .terminal(path) = tab.current.content { directory = path }
        else { directory = session.workspace.directory ?? NSHomeDirectory() }
        let web = browser ?? tab.current.content.isBrowser
        openPane(web ? .browser(nil) : .terminal(directory: directory), beside: direction)
    }

    func neighboringTab(_ direction: Int) -> UUID? {
        let group = session.workspace
        guard let i = group.selectedIndex, group.tabs.indices.contains(i + direction),
              group.tabs[i + direction].isPinned == group.tabs[i].isPinned else { return nil }
        return group.tabs[i + direction].id
    }

    func reorderTab(_ direction: Int) {
        guard let current = session.tab, let neighbor = neighboringTab(direction) else { return }
        moveTab(current.id, to: session.selectedWorkspace, relativeTo: neighbor, after: direction > 0)
    }

    func togglePin(_ id: UUID) {
        session.togglePin(id)
        onUpdate?(.status)
    }

    func setPinned(_ pinned: Bool, for ids: Set<UUID>) {
        let tabs = session.tabs(matching: ids)
        // Unpinning inserts at the front of the ordinary tabs.
        for tab in pinned ? tabs : tabs.reversed() where tab.isPinned != pinned {
            session.togglePin(tab.id)
        }
        onUpdate?(.status)
    }

    @discardableResult
    func moveTabs(_ ids: Set<UUID>, to destination: TabMoveTarget) -> Bool {
        let active = session.tab?.id
        guard session.moveTabs(ids, to: destination) else { return false }
        // Refresh the workspace picker without replacing or refocusing live panes.
        if active == session.tab?.id { onUpdate?(.sidebar) }
        else { showSelection() }
        return true
    }

    @discardableResult
    func moveTab(_ id: UUID, to workspace: UUID, relativeTo anchor: UUID? = nil, after: Bool = false) -> Bool {
        move(.tab(id), to: .insert(workspace: workspace, anchor: anchor, after: after))
    }

    @discardableResult
    func move(_ item: LayoutItem, to destination: LayoutDestination) -> Bool {
        let old = session.tab?.id
        guard session.move(item, to: destination) else { return false }
        if case .tab = item, case .insert = destination, old == session.tab?.id {
            onUpdate?(.sidebar)
            return true
        }
        showSelection()
        return true
    }

    var hasSplit: Bool { session.tab?.isSplit == true }

    func editLayout(_ edit: LayoutNode.Edit) {
        guard hasSplit else { return }
        session.editTab { $0.root = $0.root.editing(edit, around: $0.focus) }
        showSelection()
    }

    func toggleZoom() {
        guard hasSplit else { return }
        showSelection(zoomed: !zoomed)
    }

    func cyclePane(_ delta: Int) {
        guard let tab = session.tab, hasSplit else { return }
        let panes = tab.root.panes
        guard let current = panes.firstIndex(where: { $0.id == tab.focus }) else { return }
        let id = panes[(current + delta + panes.count) % panes.count].id
        session.editTab { $0.focus = id }
        showSelection(zoomed: zoomed)
    }

    func detachPane() {
        guard let tab = session.tab else { return }
        detachPane(tab.focus)
    }

    func detachPane(_ id: UUID) {
        guard let (group, index) = session.location(of: id) else { return }
        let workspace = session.workspaces[group]
        let tab = workspace.tabs[index]
        move(.pane(tab: tab.id, id: id), to: .insert(workspace: workspace.id, anchor: tab.id, after: true))
    }

    func closeChildPane(_ id: UUID) {
        guard let (group, index) = session.location(of: id), session.workspaces[group].tabs[index].isSplit else { return }
        closePane(id)
    }

    func joinTab(_ id: UUID, direction: SplitDirection) {
        guard let active = session.tab else { return }
        move(.tab(id), to: .join(tab: active.id, direction: direction))
    }

    func resize(_ id: UUID, fraction: Double) {
        session.editTab { $0.root = $0.root.resizing(id, to: fraction) }
    }

    func closeActive() {
        guard let tab = session.tab, !tab.isPinned || hasSplit else { return }
        closePane(tab.focus)
    }

    private func closePane(_ id: UUID, confirm: Bool = true) {
        guard !closing, !confirm || confirmClose([id]), let (group, tab) = session.location(of: id) else { return }
        let tabID = session.workspaces[group].tabs[tab].id
        requestClose([id], valid: { model in
            guard let (group, index) = model.session.location(of: id) else { return false }
            return model.session.workspaces[group].tabs[index].id == tabID
        }) { $0.removePane(id) }
    }

    private func removePane(_ id: UUID) {
        guard let (group, tab) = session.location(of: id) else { return }
        if !session.workspaces[group].tabs[tab].removePane(id) {
            removeTabs([session.workspaces[group].tabs[tab].id])
        } else {
            release(id)
            if session.tab?.id == session.workspaces[group].tabs[tab].id { showSelection() }
            else { onUpdate?(.status) }
        }
    }

    func closeTab(_ id: UUID) { closeTabs([id]) }

    @discardableResult
    func closeTabs(_ ids: Set<UUID>, confirm: (([UUID]) -> Bool)? = nil) -> Bool {
        let tabs = session.tabs(matching: ids)
        let panes = tabs.map { $0.root.panes.map(\.id) }
        guard !closing, !tabs.isEmpty, (confirm ?? confirmClose)(panes.flatMap { $0 }) else { return false }
        let tabIDs = tabs.map(\.id)
        return requestClose(panes.flatMap { $0 }, valid: { model in
            let current = model.session.tabs(matching: ids)
            return tabIDs == current.map(\.id) && panes == current.map { $0.root.panes.map(\.id) }
        }) { $0.removeTabs(tabIDs) }
    }

    private func removeTabs(_ ids: [UUID]) {
        let active = session.tab?.id
        // Descending order preserves reopen positions. Only show the final
        // selection, never a dormant shell that is itself about to close.
        for id in ids.reversed() {
            if let (group, tab) = session.tabLocation(id) { removeTab(group, tab) }
        }
        if active != session.tab?.id { showSelection() }
        else { onUpdate?(.sidebar) }
    }

    private func removeTab(_ group: Int, _ index: Int) {
        let wasSelected = session.tab?.id == session.workspaces[group].tabs[index].id
        let tab = session.workspaces[group].remove(at: index)
        let workspace = session.workspaces[group]
        let wasPopup: Bool
        if case .browser(let browser) = live[tab.focus] {
            wasPopup = browser.isPopup
            if wasSelected, let opener = browser.openerTabID, workspace.tabs.contains(where: { $0.id == opener }) {
                session.workspaces[group].selection = opener
            }
        } else { wasPopup = false }
        tab.root.panes.forEach { release($0.id) }
        if session.profile(for: workspace).isPrivate {
            if workspace.tabs.isEmpty { removeWorkspace(at: group) }
        } else if !wasPopup {
            let item = ClosedTab(workspace: workspace.id, index: index, tab: tab)
            session.closedTabs = Array(((session.closedTabs ?? []) + [item]).suffix(20))
        }
    }

    func reopen() {
        guard let last = session.closedTabs?.popLast() else { return }
        session.selectedWorkspace = last.workspace
        session.workspace.insert(last.tab, at: last.index)
        showSelection()
    }

    private func release(_ id: UUID) {
        if session.tmuxSessions?[id.uuidString] != nil { session.tmuxSessions?[id.uuidString] = nil }
        if session.sshDestinations?[id.uuidString] != nil { session.sshDestinations?[id.uuidString] = nil }
        sleeping[id] = nil
        live.removeValue(forKey: id)?.close()
        titles[id] = nil
        tmuxTitles[id] = nil
        terminalAlerts[id] = nil
    }

    func toggleSidebar() {
        session.sidebarHidden.toggle()
        onUpdate?(.sidebar)
    }

    func resizeSidebar(_ width: Double) { session.sidebarWidth = width }

    func toggleGroup(_ id: UUID) {
        guard let index = session.workspaces.firstIndex(where: { $0.id == id }) else { return }
        session.workspaces[index].expanded.toggle()
        if settings.hibernateCollapsedWorkspaces { scheduleHibernation() }
    }

    func addWorkspace(_ name: String, using chosen: BrowserProfile? = nil) {
        let target = chosen ?? (profile.isPrivate ? .standard : profile)
        var group = Workspace(name: name, profileID: target.id)
        group.insert(Tab(.browser(nil)))
        session.workspaces.append(group)
        select(group.id)
    }

    func moveWorkspace(_ id: UUID, relativeTo anchor: UUID, after: Bool) {
        if session.moveWorkspace(id, relativeTo: anchor, after: after) { onUpdate?(.sidebar) }
    }

    func deleteWorkspace(_ id: UUID, confirm: @MainActor (Workspace) -> Bool = WorkspaceController.confirmDeletion) {
        // A modal alert runs a nested event loop. Don't close a new pane
        // that wasn't present when the user was asked to confirm.
        guard !closing, let group = session.workspaces.first(where: { $0.id == id }), confirm(group) else { return }
        let panes = group.paneIDs
        requestClose(panes, valid: { model in
            model.session.workspaces.first { $0.id == id }?.paneIDs == panes
        }) { model in
            guard let index = model.session.workspaces.firstIndex(where: { $0.id == id }) else { return }
            let selected = model.session.selectedWorkspace == id
            model.removeWorkspace(at: index)
            if selected { model.showSelection() }
            else { model.onUpdate?(.sidebar) }
        }
    }

    private func removeWorkspace(at index: Int) {
        let removed = session.removeWorkspace(at: index)
        removed.paneIDs.forEach { release($0) }
        if session.profile(for: removed).isPrivate,
           !session.workspaces.contains(where: { session.profile(for: $0).isPrivate }) {
            contexts.removeValue(forKey: BrowserProfile.ephemeral.id)?.downloads.cancelAll()
        }
    }

    func renameWorkspace(_ id: UUID, name: String) {
        guard let index = session.workspaces.firstIndex(where: { $0.id == id }) else { return }
        session.workspaces[index].name = name
        onUpdate?(.sidebar)
    }

    func renameTab(_ id: UUID, name: String) {
        for (index, group) in session.workspaces.enumerated() {
            if let tab = group.tabs.firstIndex(where: { $0.id == id }) {
                session.workspaces[index].tabs[tab].name = name.isEmpty ? nil : name
                onUpdate?(.status)
                return
            }
        }
    }

    private func scheduleSave() {
        // A continuous divider drag must not postpone recovery indefinitely.
        guard store != nil, saveTask == nil else { return }
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.checkpoint()
        }
    }

    // A same-document navigation can update Chromium's URL just before quit,
    // before the coalesced onChange runs. Leave dormant panes untouched.
    private var sessionForSaving: Session {
        var copy = session
        for pane in session.panes where pane.content.isBrowser {
            guard case .browser(let browser) = live[pane.id], !browser.context.profile.isPrivate,
                  browser.currentURL != pane.content.pageURL else { continue }
            copy.update(pane.id, content: .browser(browser.currentURL))
            copy.update(pane.id, title: nil)
        }
        return copy
    }

    func checkpoint() {
        saveTask?.cancel()
        saveTask = nil
        store?.schedule(sessionForSaving, prepare: prepareCheckpoint()) { [weak self] error in self?.onSaveError?(error) }
    }

    // Share one discovery pass across regular panes. Inspect process arguments
    // off the UI thread, only for opted-in SSH connections without a watch.
    private func monitorTerminals() {
        guard terminalMonitor == nil, tmux != nil || settings.sshRestore != .off else { return }
        terminalMonitor = Task { [weak self, tmux] in
            defer { self?.terminalMonitor = nil }
            while let panes = self?.regularTerminals, !panes.isEmpty {
                let observeSSH = self?.settings.sshRestore != .off
                guard tmux != nil || observeSSH else { return }
                let groups = panes.compactMapValues(\.foregroundGroup)
                var probes: [UUID: (pid_t, SSHDestination?)] = [:]
                if observeSSH {
                    for (id, group) in groups {
                        guard let terminal = panes[id] else { continue }
                        if let watch = terminal.sshWatch, watch.group == group || watch.shellGroup == group { continue }
                        terminal.sshWatch = nil
                        probes[id] = (group, terminal.launchedSSH)
                    }
                }
                let (watches, names) = await Task.detached(priority: .utility) { [probes] in
                    let watches = probes.compactMapValues { SSHExitWatch.observe(group: $0.0, launched: $0.1) }
                    return (watches, tmux?.titles(foregroundGroups: Array(groups.values)) ?? [:])
                }.value
                guard !Task.isCancelled else { return }
                if self?.settings.sshRestore != .off {
                    for (id, watch) in watches {
                        guard let terminal = panes[id], self?.live[id]?.view === terminal,
                              terminal.foregroundGroup == watch.group else { continue }
                        terminal.sshWatch = watch
                    }
                }
                let current = panes.compactMapValues { $0.ttyName.flatMap { names[$0] } }
                if self?.tmuxTitles != current {
                    self?.tmuxTitles = current
                    self?.onUpdate?(.status)
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    var hasActiveDownloads: Bool { contexts.values.contains { $0.downloads.hasActive } }

    func requestQuit(_ commit: @escaping () -> Void) {
        let panes = session.panes.map(\.id)
        let downloads = hasActiveDownloads
        requestClose(panes, valid: { model in
            (downloads || !model.hasActiveDownloads) && model.session.panes.map(\.id) == panes
        }) { _ in commit() }
    }

    func shutdown() {
        pressure?.cancel()
        trimTask?.cancel()
        terminalMonitor?.cancel()
        sleeping.removeAll()
        saveTask?.cancel()
        for context in contexts.values { context.downloads.cancelAll() }
        do { try store?.flush(sessionForSaving, prepare: prepareCheckpoint()) } catch { onSaveError?(error) }
        for pane in live.values { pane.close() }
        live.removeAll()
        for context in contexts.values { context.extensions?.shutdown() }
    }
}

extension WorkspaceController {
    // CEF resolves closes individually. Run unload prompts serially, holding
    // the layout, terminal sessions and reopen history until the last approval.
    private struct ClosePlan {
        let browsers: [UUID]
        let valid: (WorkspaceController) -> Bool
        let commit: (WorkspaceController) -> Void
    }

    @discardableResult
    private func requestClose(_ ids: [UUID], valid: @escaping (WorkspaceController) -> Bool,
                              commit: @escaping (WorkspaceController) -> Void) -> Bool {
        guard !closing, valid(self) else { return false }
        closing = true
        // Ask pages with user interaction first: Chromium requires activation
        // to show a beforeunload dialog. Always let Chromium decide.
        var interacted: [UUID] = [], others: [UUID] = []
        for id in ids {
            guard case .browser(let browser) = live[id] else { continue }
            if browser.receivedInput { interacted.append(id) } else { others.append(id) }
        }
        let instances = ids.map { live[$0].map { ObjectIdentifier($0.view) } }
        let plan = ClosePlan(browsers: interacted + others, valid: { model in
            valid(model) && instances == ids.map { model.live[$0].map { ObjectIdentifier($0.view) } }
        }, commit: commit)
        advanceClose(plan, from: 0)
        return true
    }

    private func advanceClose(_ plan: ClosePlan, from start: Int) {
        for index in start..<plan.browsers.count {
            let id = plan.browsers[index]
            guard case .browser(let browser) = live[id] else { continue }
            let ready = browser.tryClose(in: closeWindow) { [weak self, weak browser] approved in
                guard let self else { return }
                if approved { browser?.close() }
                guard approved, plan.valid(self) else {
                    self.cancelClose(plan, count: approved ? index + 1 : index)
                    return
                }
                self.advanceClose(plan, from: index + 1)
            }
            guard ready else { return }
            browser.close()
        }
        closing = false
        plan.commit(self)
    }

    private func cancelClose(_ plan: ClosePlan, count: Int) {
        closing = false
        // DoClose is mandatory, even if a later page vetoes the batch. Drop
        // only already-closed instances; restore them lazily like dormant tabs.
        var refresh = false
        for id in plan.browsers.prefix(count) {
            guard case .browser(let page) = live[id], !page.webView.hasBrowser else { continue }
            live.removeValue(forKey: id)?.close()
            if visibleTab?.root.pane(id) != nil { refresh = true }
        }
        if refresh { showSelection(zoomed: zoomed) }
    }
}

extension WorkspaceController {
    private func configureMemoryPolicy() {
        pressure?.cancel()
        pressure = nil
        if settings.backgroundLimit > 0 {
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
            source.setEventHandler { [weak self] in self?.scheduleHibernation(immediately: true) }
            source.resume()
            pressure = source
        }
        scheduleHibernation()
    }

    func scheduleHibernation(immediately: Bool = false) {
        trimTask?.cancel()
        guard settings.hibernationEnabled,
              immediately || settings.backgroundLimit > 0 || session.workspaces.contains(where: { !$0.expanded }) else {
            lastHibernationSkips = nil
            return
        }
        trimTask = Task { [weak self] in
            if !immediately {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            await self.hibernateBackgroundPages(keeping: immediately ? 0 : self.settings.backgroundLimit)
        }
    }

    private func inactiveBrowser(_ id: UUID, requiresCollapse: Bool) -> BrowserSession? {
        guard case .browser(let browser) = live[id], !browser.context.profile.isPrivate,
              let location = session.location(of: id) else { return nil }
        let group = session.workspaces[location.workspace]
        if requiresCollapse {
            guard settings.hibernateCollapsedWorkspaces, !group.expanded else { return nil }
        } else if settings.backgroundLimit == 0 { return nil }
        let tab = group.tabs[location.tab]
        guard tab.id != session.tab?.id, !tab.isPinned, case .leaf = tab.root else { return nil }
        return browser
    }

    private struct HibernationCandidate {
        let id: UUID
        let lastVisible: ContinuousClock.Instant
        let collapsed: Bool
    }

    private func hibernationCandidates(kept: inout [HibernationBlock: Int]) -> [HibernationCandidate] {
        let activeID = session.tab?.id
        var candidates: [HibernationCandidate] = []
        for group in session.workspaces where group.effectiveProfileID != BrowserProfile.ephemeral.id {
            let collapsed = settings.hibernateCollapsedWorkspaces && !group.expanded
            for tab in group.tabs {
                guard case .leaf = tab.root else {
                    for pane in tab.root.panes {
                        if case .browser = live[pane.id] { kept[.split, default: 0] += 1 }
                    }
                    continue
                }
                guard case .browser(let browser) = live[tab.focus] else { continue }
                if tab.id == activeID { kept[.active, default: 0] += 1 }
                else if tab.isPinned { kept[.pinned, default: 0] += 1 }
                else if !collapsed && settings.backgroundLimit == 0 { kept[.expanded, default: 0] += 1 }
                else { candidates.append(.init(id: tab.focus, lastVisible: browser.lastVisible, collapsed: collapsed)) }
            }
        }
        return candidates
    }

    private func hibernate(_ candidate: HibernationCandidate) async -> HibernationBlock? {
        let id = candidate.id
        guard !hasActiveDownloads else { return .download }
        guard case .browser(let browser) = live[id] else { return nil }
        if let block = await browser.checkPageForHibernation(collapsed: candidate.collapsed) { return block }
        // The user can expand, switch, pin, close or merge tabs during IPC.
        guard !closing, !Task.isCancelled, inactiveBrowser(id, requiresCollapse: candidate.collapsed) === browser,
              browser.lastVisible == candidate.lastVisible else { return nil }
        if let block = browser.hibernationBlock { return block }
        guard !hasActiveDownloads else { return .download }
        guard let state = browser.webView.saveHistory(scroll: browser.hibernationScroll) else {
            return browser.webView.historyBlock
        }
        sleeping[id] = state
        live.removeValue(forKey: id)?.close()
        return nil
    }

    func hibernateBackgroundPages(keeping limit: Int) async {
        guard !closing, settings.hibernationEnabled else { return }
        var kept: [HibernationBlock: Int] = [:]
        var candidates = hibernationCandidates(kept: &kept)
        // Collapsed workspaces don't use up slots reserved for recent pages.
        var remaining = limit
        if remaining > 0 { candidates.sort { $0.lastVisible > $1.lastVisible } }
        for candidate in candidates {
            guard !Task.isCancelled else { return }
            if !candidate.collapsed && remaining > 0 {
                remaining -= 1
                kept[.recent, default: 0] += 1
            } else if let reason = await hibernate(candidate) {
                kept[reason, default: 0] += 1
            }
        }
        if !Task.isCancelled { lastHibernationSkips = kept }
    }
}

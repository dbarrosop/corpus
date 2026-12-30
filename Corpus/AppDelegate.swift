import AppKit

@MainActor
final class AppDelegate: NSObject, ChromiumDelegate {
    private var main: WorkspaceWindowController?
    private var control: ControlServer?
    private var pendingLinks: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        let links = urls.filter(\.isWebAddress)
        guard !links.isEmpty else { return }
        // Launch Services can deliver URLs before the session has loaded,
        // including while the recovery dialog is running.
        guard let main else {
            pendingLinks.append(contentsOf: links)
            return
        }
        main.model.openExternalLinks(links)
        main.window?.makeKeyAndOrderFront(nil)
        application.activate()
    }

    private var quitting = false

    func launch() {
        guard !quitting, main == nil else { return }
        let settings = AppSettings(defaults: AppSettings.sharedDefaults)
        settings.onAppearanceChange = { [weak settings] in
            NSApp.appearance = switch settings?.appearance {
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            default: nil
            }
        }
        settings.onAppearanceChange?()
        var model: WorkspaceController
        do {
            let store = try SessionStore.openShared()
            let startup = try store.begin()
            var session = startup.session
            if startup.needsRecovery {
                let alert = NSAlert()
                alert.messageText = "Recover your last Corpus session?"
                let safeFirst = startup.repeatedInterruption || settings.blankOnLaunch
                let reason = startup.repeatedInterruption ? "Multiple launches ended unexpectedly." : "Corpus didn’t shut down cleanly or recovered a backup."
                alert.informativeText = "\(reason) A blank tab keeps your saved tabs without opening their pages or starting shells."
                alert.addButton(withTitle: safeFirst ? "Start with Blank Tab" : "Restore")
                alert.addButton(withTitle: safeFirst ? "Restore" : "Start with Blank Tab")
                if let earlier = startup.earlier {
                    let count = earlier.workspaces.reduce(0) { $0 + $1.tabs.count }
                    alert.addButton(withTitle: "Restore Earlier Layout (\(count) tabs)")
                }
                let response = alert.runModal()
                if response == .alertThirdButtonReturn, let earlier = startup.earlier {
                    session = earlier
                } else if response == (safeFirst ? .alertFirstButtonReturn : .alertSecondButtonReturn), pendingLinks.isEmpty {
                    session.startBlank()
                }
            } else if settings.blankOnLaunch, pendingLinks.isEmpty {
                session.startBlank()
            }
            model = WorkspaceController(session: session, store: store, settings: settings, extensionDefaults: .standard)
            try model.library.load()
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Cannot open the shared Corpus session"
            alert.runModal()
            requestQuit()
            return
        }
        let controller = WorkspaceWindowController(model: model)
        controller.start()
        attach(controller)
        do {
            control = try ControlServer { [weak main] request in
                guard let main else { throw WorkspaceError("Corpus is closing.") }
                return try main.handle(request)
            }
        } catch { NSLog("Corpus CLI unavailable: %@", error.localizedDescription) }
        NSApp.activate()
        // Only a successful interactive launch asks for macOS permissions.
        // Session restoration, XCTest and the lifecycle probe don't own consent.
        Task { [weak controller] in await controller?.requestStartupPermissions() }
    }

    func attach(_ controller: WorkspaceWindowController) {
        main = controller
        if pendingLinks.isEmpty {
            controller.model.showSelection()
        } else {
            controller.model.openExternalLinks(pendingLinks)
            pendingLinks.removeAll()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        GhosttyRuntime.shared.setActive(true)
        main?.model.refreshExtensions()
        if let main, main.workspace.developerToolsTip != nil, SystemPermission.developerTools.status == .allowed {
            main.workspace.dismissDeveloperToolsTip()
        }
        if let main, let terminal = main.model.terminal, main.window?.firstResponder === terminal {
            main.model.retrySSHOnActivation()
        }
    }
    func applicationDidResignActive(_ notification: Notification) {
        GhosttyRuntime.shared.setActive(false)
        main?.model.checkpoint()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { main != nil }

    func requestQuit() {
        guard !quitting else { return }
        guard let main else { return finishQuit() }
        main.requestQuit { [weak self] in self?.finishQuit() }
    }

    private func finishQuit() {
        quitting = true
        control = nil
        main?.window?.close()
        main?.model.shutdown()
        main = nil
        GhosttyRuntime.shared.stop()
        ChromiumQuit()
    }
}

import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var main: WorkspaceWindowController?
    private var control: ControlServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hosted tests construct independent workspaces and never touch the user's session.
        guard NSClassFromString("XCTestCase") == nil else { return }
        let settings = AppSettings(defaults: .standard)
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
            let store = try SessionStore.open()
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
                } else if response == (safeFirst ? .alertFirstButtonReturn : .alertSecondButtonReturn) {
                    session.startBlank()
                }
            } else if settings.blankOnLaunch {
                session.startBlank()
            }
            model = WorkspaceController(session: session, store: store, settings: settings, extensionDefaults: .standard)
            try model.library.load()
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Session unavailable. Changes will not be saved."
            alert.runModal()
            model = WorkspaceController(session: Session(), settings: settings)
        }
        main = WorkspaceWindowController(model: model)
        main?.start()
        do {
            control = try ControlServer { [weak main] request in
                guard let main else { throw WorkspaceError("Corpus is closing.") }
                return try main.handle(request)
            }
        } catch { NSLog("Corpus CLI unavailable: %@", error.localizedDescription) }
        NSApp.activate()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        GhosttyRuntime.shared.setActive(true)
        main?.model.refreshExtensions()
    }
    func applicationDidResignActive(_ notification: Notification) {
        GhosttyRuntime.shared.setActive(false)
        main?.model.checkpoint()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { main != nil }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        main?.shouldTerminate() == false ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        control = nil
        main?.model.shutdown()
        GhosttyRuntime.shared.stop()
    }
}

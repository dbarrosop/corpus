import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var main: WorkspaceWindowController?
    private var control: ControlServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hosted tests construct independent workspaces and never touch the user's session.
        guard NSClassFromString("XCTestCase") == nil else { return }
        var model: WorkspaceController
        do {
            let store = try SessionStore.open()
            let startup = try store.begin()
            var session = startup.session
            if startup.needsRecovery {
                let alert = NSAlert()
                alert.messageText = "Recover your last Corpus session?"
                alert.informativeText = "Corpus did not shut down cleanly or recovered an earlier snapshot. Start with a blank tab to keep the previous tabs without loading them yet."
                alert.addButton(withTitle: "Restore")
                alert.addButton(withTitle: "Start with Blank Tab")
                if alert.runModal() == .alertSecondButtonReturn { session.workspace.insert(Tab(.browser(nil))) }
            }
            model = WorkspaceController(session: session, store: store)
            try model.library.load()
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Session unavailable. Changes will not be saved."
            alert.runModal()
            model = WorkspaceController(session: Session())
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

    func applicationDidBecomeActive(_ notification: Notification) { GhosttyRuntime.shared.setActive(true) }
    func applicationDidResignActive(_ notification: Notification) { GhosttyRuntime.shared.setActive(false) }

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

import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var main: WorkspaceWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hosted tests construct independent workspaces and never touch the user's session.
        guard NSClassFromString("XCTestCase") == nil else { return }
        var model: WorkspaceController
        do {
            let store = try SessionStore.open()
            model = WorkspaceController(session: try store.load(), store: store)
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Session unavailable. Changes will not be saved."
            alert.runModal()
            model = WorkspaceController(session: Session())
        }
        main = WorkspaceWindowController(model: model)
        main?.start()
        NSApp.activate()
    }

    func applicationDidBecomeActive(_ notification: Notification) { GhosttyRuntime.shared.setActive(true) }
    func applicationDidResignActive(_ notification: Notification) { GhosttyRuntime.shared.setActive(false) }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { main != nil }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        main?.shouldTerminate() == false ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        main?.model.shutdown()
        GhosttyRuntime.shared.stop()
    }
}

import XCTest
@testable import Corpus

final class TmuxTests: XCTestCase {
    func testOnlyNumericSessionIdentitiesForOpenRegularTerminalsPersist() throws {
        let sessions = Tmux.parseClients("""
            /dev/ttys012 $0 123 456
            /dev/ttys013 $5 123 789
            /dev/ttys014 not-a-target 123 456
            /dev/ttys015 $7 0 456
            /dev/ttys016 $7 123 456 extra
            """)
        let first = TmuxSession(id: 0, serverPID: 123, created: 456)
        XCTAssertEqual(sessions, ["/dev/ttys012": first, "/dev/ttys013": TmuxSession(id: 5, serverPID: 123, created: 789)])

        var state = Session()
        let browser = try XCTUnwrap(state.tab?.focus)
        state.editTab { $0.split(.right, adding: .terminal(directory: "/tmp")) }
        let terminal = try XCTUnwrap(state.tab?.focus)
        let closed = Tab(.terminal(directory: "/tmp"))
        state.closedTabs = [ClosedTab(workspace: state.selectedWorkspace, index: 1, tab: closed)]
        var ephemeral = Workspace(name: "Private", profileID: BrowserProfile.ephemeral.id)
        ephemeral.insert(Tab(.terminal(directory: "/tmp")))
        state.workspaces.append(ephemeral)
        let hidden = try XCTUnwrap(ephemeral.tabs.first?.focus)
        state.tmuxSessions = [terminal.uuidString: first, browser.uuidString: first,
                              closed.focus.uuidString: first, hidden.uuidString: first]
        XCTAssertEqual(state.snapshot.tmuxSessions, [terminal.uuidString: first])
    }

    @MainActor
    func testOptOutAndClosingDormantTabsForgetBindings() throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = try SessionStore(file: file)
        var state = Session()
        let tab = Tab(.terminal(directory: "/tmp"))
        state.workspace.insert(tab)
        state.tmuxSessions = [tab.focus.uuidString: TmuxSession(id: 1, serverPID: 2, created: 3)]
        state.startBlank()
        let disabled = WorkspaceController(session: state, store: store)
        disabled.shutdown()
        XCTAssertNil(try store.load().tmuxSessions)

        let model = WorkspaceController(session: state)
        model.settings.restoreTmux = true
        model.closeTab(tab.id)
        XCTAssertNil(model.session.tmuxSessions?[tab.focus.uuidString])
        XCTAssertTrue(model.canReopen)
        model.shutdown()
    }

    @MainActor
    func testRestoreCurrentSessionAfterSwitchAndRelaunch() async throws {
        guard let installed = Tmux.installed else { throw XCTSkip("Requires tmux") }
        // Never consult or modify the user's server, configuration or sessions.
        let tmux = Tmux(executable: installed.executable, socketName: "corpus-test-" + UUID().uuidString)
        @discardableResult
        func run(_ arguments: String...) throws -> String {
            let process = Process()
            process.executableURL = tmux.executable
            process.arguments = ["-L", tmux.socketName, "-f", "/dev/null"] + arguments
            process.environment = ["SHELL": "/bin/sh", "TERM": "xterm-256color", "PATH": "/bin:/usr/bin"]
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            return String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        }
        func start(_ name: String) throws -> TmuxSession {
            let output = try run("new-session", "-dP", "-F", "/dev/test #{session_id} #{pid} #{session_created}",
                                 "-s", name, "/bin/cat")
            return try XCTUnwrap(Tmux.parseClients(output)["/dev/test"])
        }
        func waitForTTY(_ model: WorkspaceController) async throws -> String {
            for _ in 0..<100 where model.terminal?.ttyName == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            return try XCTUnwrap(model.terminal?.ttyName)
        }
        func waitForClients(_ clients: [String: TmuxSession]) async throws {
            for _ in 0..<100 {
                if tmux.clients() == clients { return }
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertEqual(tmux.clients(), clients)
        }

        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = try SessionStore(file: file)
        let settings = AppSettings()
        settings.restoreTmux = true
        defer { _ = try? run("kill-server") }
        let original = try start("first session")
        let switched = try start("second session")
        var state = Session()
        let tab = Tab(.terminal(directory: "/tmp"))
        state.workspace.insert(tab)
        state.tmuxSessions = [tab.focus.uuidString: original]
        do {
            let model = WorkspaceController(session: state, store: store, settings: settings, tmux: tmux)
            defer { model.shutdown() }
            model.showSelection()
            let tty = try await waitForTTY(model)
            try await waitForClients([tty: original])
            try run("switch-client", "-c", tty, "-t", "$\(switched.id)")
            model.checkpoint()
            for _ in 0..<100 {
                if try store.load().tmuxSessions?[tab.focus.uuidString] == switched { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(try store.load().tmuxSessions, [tab.focus.uuidString: switched])
        }
        try await waitForClients([:])

        var saved = try store.load()
        XCTAssertEqual(saved.tmuxSessions, [tab.focus.uuidString: switched])
        try run("rename-session", "-t", "$\(switched.id)", "renamed 'session'")
        saved.startBlank()
        let dormant = WorkspaceController(session: saved, store: store, settings: settings, tmux: tmux)
        dormant.shutdown()
        do {
            let restored = WorkspaceController(session: try store.load(), store: store, settings: settings, tmux: tmux)
            defer { restored.shutdown() }
            restored.selectPane(tab.focus)
            let newTTY = try await waitForTTY(restored)
            try await waitForClients([newTTY: switched])
            try run("detach-client", "-t", newTTY)
        }
        XCTAssertNil(try store.load().tmuxSessions)
    }
}

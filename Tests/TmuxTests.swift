import AppKit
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
            /dev/ttys017 $8 123 456 0:456 @9
            /dev/ttys018 $9 123 456 0:456 @bad
            /dev/ttys019 $10 123 456 bogus:456 @3
            """)
        let first = TmuxSession(id: 0, serverPID: 123, created: 456)
        let peer = TmuxSession(id: 0, serverPID: 123, created: 456, windowID: 9)
        XCTAssertEqual(sessions, ["/dev/ttys012": first, "/dev/ttys013": TmuxSession(id: 5, serverPID: 123, created: 789),
                                  "/dev/ttys017": peer])
        XCTAssertEqual(try JSONDecoder().decode(TmuxSession.self, from: Data(#"{"id":0,"serverPID":123,"created":456}"#.utf8)), first)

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

    // Never consult or modify the user's server, configuration or sessions.
    private struct TestServer {
        let tmux: Tmux

        init() throws {
            guard let installed = Tmux.installed else { throw XCTSkip("Requires tmux") }
            tmux = Tmux(executable: installed.executable, socketName: "corpus-test-" + UUID().uuidString)
        }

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

        func assertIndependentClients(_ count: Int, previous: [String: String] = [:],
                                      file: StaticString = #filePath, line: UInt = #line) throws {
            // Only the source we manually switched should have a last session.
            // A clone remembering its parent can rejoin it with switch-client -l.
            let format = "#{client_tty} #{session_attached}:#{client_last_session}"
            let rows = try run("list-clients", "-F", format).split(separator: "\n")
            XCTAssertEqual(rows.count, count, file: file, line: line)
            for row in rows {
                let fields = row.split(separator: " ")
                let tty = try XCTUnwrap(fields.first)
                XCTAssertEqual(fields.last.map(String.init), "1:" + (previous[String(tty)] ?? ""), file: file, line: line)
            }
        }

        func start(_ name: String) throws -> TmuxSession {
            let output = try run("new-session", "-dP", "-F", "/dev/test #{session_id} #{pid} #{session_created}",
                                 "-s", name, "/bin/cat")
            return try XCTUnwrap(Tmux.parseClients(output)["/dev/test"])
        }
    }

    // A hosted test isn't necessarily the foreground macOS app. Simulate
    // window activation without taking keyboard focus from the developer.
    private final class ClipboardWindow: NSWindow {
        var active = true
        override var isKeyWindow: Bool { active }
    }

    @MainActor
    func testSetBufferWritesFocusedTerminalClipboard() async throws {
        let server = try TestServer()
        let session = try server.start("clipboard")
        defer { _ = try? server.run("kill-server") }
        try server.run("set", "-s", "set-clipboard", "on")
        try server.run("set", "-as", "terminal-features", ",xterm-ghostty:clipboard")

        let terminal = TerminalView(directory: "/tmp", reattach: session, tmux: server.tmux)
        let board = NSPasteboard.withUniqueName()
        terminal.pasteboard = board
        let window = ClipboardWindow(contentRect: terminal.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = terminal
        window.makeFirstResponder(terminal)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            terminal.close()
            board.releaseGlobally()
        }
        for _ in 0..<100 {
            if let tty = terminal.ttyName, server.tmux.clients()[tty] == session { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let tty = try XCTUnwrap(terminal.ttyName)
        XCTAssertEqual(server.tmux.clients()[tty], session)
        XCTAssertTrue(window.firstResponder === terminal)
        let message = "https://example.test/clipboard\nCorpus ✓"
        try server.run("set-buffer", "-w", "-t", tty, "--", message)
        for _ in 0..<100 where board.string(forType: .string) != message {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(board.string(forType: .string), message)

        window.active = false
        terminal.writeClipboard("inactive", confirm: false)
        XCTAssertEqual(board.string(forType: .string), message)
        window.active = true
        window.makeFirstResponder(nil)
        terminal.writeClipboard("unfocused", confirm: false)
        XCTAssertEqual(board.string(forType: .string), message)
    }

    @MainActor
    func testTmuxPassesNotificationsAndBellsToGhostty() async throws {
        let server = try TestServer()
        let session = try server.start("alerts")
        defer { _ = try? server.run("kill-server") }
        try server.run("set", "-g", "allow-passthrough", "on")
        try server.run("set", "-g", "bell-action", "any")
        let terminal = TerminalView(directory: "/tmp", reattach: session, tmux: server.tmux)
        defer { terminal.close() }
        var alerts = 0
        terminal.onNotification = { alerts += 1 }
        for _ in 0..<100 {
            if let tty = terminal.ttyName, server.tmux.clients()[tty] == session { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let tty = try XCTUnwrap(terminal.ttyName)
        XCTAssertEqual(server.tmux.clients()[tty], session)

        // Write output to the isolated cat pane, not input to a user's shell.
        let path = try server.run("display-message", "-p", "#{pane_tty}").trimmingCharacters(in: .newlines)
        let output = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        defer { try? output.close() }
        let esc = "\u{1B}"
        let message = "\(esc)Ptmux;\(esc)\(esc)]777;notify;Corpus;Ready\(esc)\(esc)\\\(esc)\\"
        try output.write(contentsOf: Data(message.utf8))
        for _ in 0..<100 where alerts == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(alerts, 1)
        try output.write(contentsOf: Data([7]))
        for _ in 0..<100 where alerts == 1 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(alerts, 2)
    }

    @MainActor
    func testTmuxCanSendTitlesThroughTheTerminalWithoutClientDiscovery() async throws {
        let server = try TestServer()
        let session = try server.start("remote")
        defer { _ = try? server.run("kill-server") }
        try server.run("set", "-as", "terminal-features", ",xterm-ghostty:title")
        try server.run("set", "-g", "set-titles", "on")
        try server.run("set", "-g", "set-titles-string", "#S · #W")
        try server.run("rename-window", "editor")

        // Only use the terminal stream, as with tmux on the other end of SSH.
        let terminal = TerminalView(directory: "/tmp", reattach: session, tmux: server.tmux)
        defer { terminal.close() }
        var title: String?
        terminal.onTitle = { title = $0 }
        for _ in 0..<100 where title != "remote · editor" {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(title, "remote · editor")
    }

    @MainActor
    func testLiveTitlesFollowTmuxWithoutReplacingManualNamesOrSavingLabels() async throws {
        let server = try TestServer()
        let original = try server.start("first session")
        defer { _ = try? server.run("kill-server") }
        let other = try server.start("other")
        try server.run("rename-window", "-t", "$\(original.id):", "editor")
        try server.run("rename-window", "-t", "$\(other.id):", "build logs")
        var state = Session()
        let tab = Tab(.terminal(directory: "/tmp"))
        state.workspace.insert(tab)
        state.tmuxSessions = [tab.focus.uuidString: original]
        let model = WorkspaceController(session: state, tmux: server.tmux)
        defer { model.shutdown() }
        model.settings.restoreTmux = true
        model.showSelection()
        model.settings.restoreTmux = false
        let terminal = try XCTUnwrap(model.terminal)
        func expectTitle(_ title: String) async throws {
            for _ in 0..<80 where model.paneTitle(tab.current) != title {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(model.paneTitle(tab.current), title)
        }

        try await expectTitle("first session · editor")
        XCTAssertEqual(model.title(for: tab), "first session · editor")
        let tty = try XCTUnwrap(terminal.ttyName)
        model.renameTab(tab.id, name: "My label")
        try server.run("switch-client", "-c", tty, "-t", "$\(other.id)")
        try await expectTitle("other · build logs")
        XCTAssertEqual(model.title(for: try XCTUnwrap(model.session.tab)), "My label")
        model.renameTab(tab.id, name: "")
        model.newBrowser()
        try server.run("rename-session", "-t", "$\(other.id)", "renamed 'session'")
        try server.run("new-window", "-t", "$\(other.id):", "-n", "tests", "/bin/cat")
        try await expectTitle("renamed 'session' · tests")
        XCTAssertEqual(model.title(for: tab), "renamed 'session' · tests")
        let saved = try JSONEncoder().encode(model.session.snapshot)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("renamed 'session'"))

        try server.run("detach-client", "-t", tty)
        for _ in 0..<80 where model.title(for: tab) == "renamed 'session' · tests" {
            try await Task.sleep(for: .milliseconds(50))
        }
        terminal.onTitle?("Local shell")
        XCTAssertEqual(model.title(for: tab), "Local shell")
    }

    @MainActor
    func testDuplicateFollowsLiveTmuxPaneWithoutRestoreOrDetachingSource() async throws {
        let server = try TestServer()
        let old = try server.start("previous")
        defer { _ = try? server.run("kill-server") }
        let current = try server.start("current")
        let target = "$\(current.id)"
        try server.run("new-window", "-t", target + ":", "-n", "second", "/bin/cat")
        let pane = try server.run("split-window", "-t", target + ":", "-P", "-F", "#{pane_id}", "/bin/cat")
            .trimmingCharacters(in: .newlines)
        var state = Session()
        let tab = Tab(.terminal(directory: "/tmp"))
        state.workspace.insert(tab)
        state.tmuxSessions = [tab.focus.uuidString: old]
        let model = WorkspaceController(session: state, tmux: server.tmux)
        defer { model.shutdown() }
        model.settings.restoreTmux = true
        model.showSelection()
        model.settings.restoreTmux = false
        func client(_ view: TerminalView, in session: TmuxSession) async throws -> String {
            for _ in 0..<100 {
                if let tty = view.ttyName, server.tmux.clients()[tty] == session { return tty }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw WorkspaceError("Terminal didn't attach to the expected tmux session")
        }
        let source = try XCTUnwrap(model.terminal)
        let tty = try await client(source, in: old)
        try server.run("switch-client", "-c", tty, "-t", target)
        await model.duplicateTabs([tab.id])
        let copy = try XCTUnwrap(model.terminal)
        XCTAssertFalse(copy === source)
        let grouped = try server.run("display-message", "-p", "#{>=:#{version},3.2}") == "1\n"
        var binding = current
        if grouped {
            let window = try server.run("display-message", "-pt", target, "#{window_id}").trimmingCharacters(in: .newlines)
            binding.windowID = try XCTUnwrap(UInt32(window.dropFirst()))
        }
        let other = try await client(copy, in: binding)
        XCTAssertNotEqual(tty, other)
        let clients = try server.run("list-clients", "-F", "#{client_tty} #{pane_id}")
        XCTAssertEqual(Set(clients.components(separatedBy: .newlines).filter { !$0.isEmpty }),
                       ["\(tty) \(pane)", "\(other) \(pane)"])
        XCTAssertNil(model.prepareCheckpoint()(model.session).tmuxSessions)
        if grouped {
            try server.assertIndependentClients(2, previous: [tty: "previous"])
            try server.run("select-window", "-t", target + ":0")
            // Duplicating the copy follows its window rather than its parent.
            let copyID = try XCTUnwrap(model.session.tab?.id)
            await model.duplicateTabs([copyID])
            let third = try await client(XCTUnwrap(model.terminal), in: binding)
            try server.assertIndependentClients(3, previous: [tty: "previous"])
            let rows = try server.run("list-clients", "-F", "#{client_tty} #{pane_id}")
            XCTAssertTrue(rows.contains("\(third) \(pane)\n"))
            XCTAssertTrue(rows.contains("\(other) \(pane)\n"))
            XCTAssertFalse(rows.contains("\(tty) \(pane)\n"))
            model.settings.restoreTmux = true
            let checkpoint = model.prepareCheckpoint()(model.session)
            let saved = try XCTUnwrap(checkpoint.tmuxSessions?[XCTUnwrap(model.session.tab?.focus).uuidString])
            XCTAssertEqual(saved, binding)
            try server.run("detach-client", "-t", third)
            try server.run("detach-client", "-t", other)
            try server.run("detach-client", "-t", tty)
            XCTAssertEqual(try server.run("list-sessions", "-F", "#{session_id}").split(separator: "\n").count, 2)

            // Open the copy before the parent. Its temporary session is gone.
            let restored = TerminalView(directory: "/tmp", reattach: saved, tmux: server.tmux)
            defer { restored.close() }
            let reopened = try await client(restored, in: binding)
            XCTAssertEqual(try server.run("display-message", "-pt", target, "#{window_index}"), "0\n")
            XCTAssertEqual(server.tmux.clients(), [reopened: binding])
            try server.run("kill-session", "-t", target)
            let survivor = try XCTUnwrap(server.tmux.clients()[reopened])
            XCTAssertNotEqual(survivor.id, current.id)
            XCTAssertNil(survivor.windowID, "A surviving client must not keep pointing at a deleted session")
        } else {
            try server.run("detach-client", "-t", other)
            XCTAssertEqual(server.tmux.clients(), [tty: current])
        }
    }

    @MainActor
    func testRemoteRestoreAndDuplicateStartOnSamePaneButSwitchWindowsIndependently() async throws {
        let server = try TestServer()
        let original = try server.start("project")
        defer { _ = try? server.run("kill-server") }
        guard try server.run("display-message", "-p", "#{>=:#{version},3.2}") == "1\n" else {
            throw XCTSkip("Requires tmux 3.2 or newer")
        }
        try server.run("new-window", "-n", "second", "/bin/cat")

        // Use the generated SSH payload and a real Ghostty PTY, substituting
        // a local shell and the isolated socket for the network connection.
        func connect(_ name: String? = nil, duplicating terminal: TerminalView? = nil) throws -> TerminalView {
            let ssh = SSHDestination(destination: "work", port: nil, tmuxSession: name)
            let prefix = "/usr/bin/env /usr/bin/ssh -t -- work '"
            let command: String
            if let terminal {
                let probe = TerminalProbe(terminal, checkTmux: false, checkSSH: true)
                guard case .connect(_, let copy) = probe.duplicate(clients: [:], tryTmux: true).ssh else {
                    throw WorkspaceError("Missing duplicate SSH command")
                }
                command = copy
            } else {
                command = try XCTUnwrap(ssh.command(tryTmux: true))
            }
            guard command.hasPrefix(prefix) else { throw WorkspaceError("Unexpected SSH command") }
            let executable = server.tmux.executable.path.replacingOccurrences(of: "'", with: "'\\''")
            let local = #"/usr/bin/env -u TMUX -u TMUX_PANE /bin/sh -c 'bin=$1; socket=$2; tmux() { "$bin" -f /dev/null -L "$socket" "$@"; }; "#
                + command.dropFirst(prefix.count) + " sh '\(executable)' '\(server.tmux.socketName)'"
            return TerminalView(directory: "/tmp", ssh: .connect(ssh, command: local))
        }
        func binding(_ view: TerminalView, excluding: TmuxSession? = nil) async throws -> TmuxSession {
            for _ in 0..<100 {
                if view.remoteTmuxClient != nil, let tty = view.ttyName,
                   let session = server.tmux.clients()[tty], session != excluding {
                    return session
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw WorkspaceError("No independent tmux client attached")
        }
        let first = try connect()
        defer { first.close() }
        let initial = try await binding(first)
        XCTAssertEqual(initial, original)
        let second = try connect()
        defer { second.close() }
        let peer = try await binding(second, excluding: original)
        try server.assertIndependentClients(2)
        let base = "$\(original.id)"
        let group = "$\(peer.id)"
        XCTAssertEqual(try server.run("list-windows", "-t", base, "-F", "#{window_id}"),
                       try server.run("list-windows", "-t", group, "-F", "#{window_id}"))
        try server.run("select-window", "-t", "\(group):1")
        try server.run("select-window", "-t", "\(base):0")
        XCTAssertEqual(try server.run("display-message", "-p", "-t", group, "#{window_index}"), "1\n")
        XCTAssertEqual(try server.run("display-message", "-p", "-t", base, "#{window_index}"), "0\n")

        // The base session is on window 0, the source group is on 1, and
        // there is an unattached decoy. Neither a saved name nor tmux's
        // default choice can identify the window in the second tab.
        let other = try server.start("other")
        let selection = try server.run("split-window", "-t", "\(group):1", "-P", "-F", "#{window_id} #{pane_id}", "/bin/cat")
        XCTAssertEqual(second.remoteTmuxClient?.tty, try XCTUnwrap(second.ttyName))
        // A later title, even one imitating the handshake, can't redirect a duplicate.
        second.receiveTitle(RemoteTmuxClient.marker + (try XCTUnwrap(first.ttyName)))
        XCTAssertEqual(second.remoteTmuxClient?.tty, second.ttyName)
        let duplicate = try connect(duplicating: second)
        defer { duplicate.close() }
        let clone = try await binding(duplicate, excluding: peer)
        XCTAssertNotEqual(clone, original)
        XCTAssertNotEqual(clone, other)
        try server.assertIndependentClients(3)
        let copy = "$\(clone.id)"
        func selected(_ session: String) throws -> String {
            try server.run("display-message", "-p", "-t", session, "#{window_id} #{pane_id}")
        }
        XCTAssertEqual(try selected(copy), selection)
        XCTAssertEqual(try selected(group), selection)
        XCTAssertNotEqual(try selected(base), selection)
        try server.run("select-window", "-t", "\(copy):0")
        XCTAssertEqual(try selected(copy), try selected(base))
        XCTAssertEqual(try selected(group), selection)
        try server.run("detach-client", "-t", XCTUnwrap(duplicate.ttyName))
        try server.run("detach-client", "-t", XCTUnwrap(second.ttyName))
        let remaining = try server.run("list-sessions", "-F", "#{session_id}")
        XCTAssertEqual(Set(remaining.split(separator: "\n").map(String.init)), ["$\(other.id)", base])
        XCTAssertEqual(server.tmux.clients(), [try XCTUnwrap(first.ttyName): original])

        // A named attachment must still share the requested project's windows,
        // not an unrelated unattached session that tmux would otherwise prefer.
        let named = try connect("project")
        defer { named.close() }
        let linked = try await binding(named, excluding: original)
        XCTAssertNotEqual(linked, other)
        XCTAssertEqual(try server.run("list-windows", "-t", "$\(linked.id)", "-F", "#{window_id}"),
                       try server.run("list-windows", "-t", base, "-F", "#{window_id}"))

        // Reconnecting multiple copies to the same named destination must
        // neither move an existing client nor leave the parent in its history.
        try server.run("select-window", "-t", "$\(linked.id):1")
        let retry = try connect("project")
        defer { retry.close() }
        let reconnected = try await binding(retry, excluding: original)
        try server.assertIndependentClients(3)
        XCTAssertEqual(try selected("$\(linked.id)"), selection)
        XCTAssertEqual(try selected("$\(reconnected.id)"), try selected(base))
        let idle = try connect()
        defer { idle.close() }
        let chosen = try await binding(idle)
        XCTAssertEqual(chosen, other, "An unspecified attach must still prefer a detached session")
    }

    @MainActor
    func testRestoreCurrentSessionAfterSwitchAndRelaunch() async throws {
        let server = try TestServer()
        let tmux = server.tmux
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
        defer { _ = try? server.run("kill-server") }
        let original = try server.start("first session")
        let switched = try server.start("second session")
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
            try server.run("switch-client", "-c", tty, "-t", "$\(switched.id)")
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
        try server.run("rename-session", "-t", "$\(switched.id)", "renamed 'session'")
        saved.startBlank()
        let dormant = WorkspaceController(session: saved, store: store, settings: settings, tmux: tmux)
        dormant.shutdown()
        do {
            let restored = WorkspaceController(session: try store.load(), store: store, settings: settings, tmux: tmux)
            defer { restored.shutdown() }
            restored.selectPane(tab.focus)
            let newTTY = try await waitForTTY(restored)
            try await waitForClients([newTTY: switched])
            try server.run("detach-client", "-t", newTTY)
        }
        XCTAssertNil(try store.load().tmuxSessions)
    }
}

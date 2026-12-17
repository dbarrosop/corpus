import AppKit
import XCTest
@testable import Corpus

final class SSHTests: XCTestCase {
    func testReadInteractiveOpenSSHDestinationWithoutConnecting() throws {
        // Suspend at exec, before OpenSSH can load configuration or connect.
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return XCTFail() }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_START_SUSPENDED)) == 0 else { return XCTFail() }
        let arguments: [String] = ["ssh", "-p", "2202", "user@sample.invalid"]
        var argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = -1
        guard posix_spawn(&pid, "/usr/bin/ssh", nil, &attributes, &argv, nil) == 0 else { return XCTFail() }
        defer { kill(pid, SIGKILL); waitpid(pid, nil, 0) }
        let destination = try XCTUnwrap(SSHDestination.foreground(pid))
        XCTAssertEqual(destination, SSHDestination(destination: "user@sample.invalid", port: 2202))
        XCTAssertNil(SSHDestination.foreground(getpid()))
        XCTAssertEqual(destination.command(), "/usr/bin/env /usr/bin/ssh -p 2202 -- user@sample.invalid")
        XCTAssertEqual(SSHRestoreMode.off.startup(for: destination), .local)
        XCTAssertEqual(SSHRestoreMode.ask.startup(for: destination), .ask(destination))
        XCTAssertEqual(SSHRestoreMode.automatic.startup(for: destination),
                       .connect(destination, command: "/usr/bin/env /usr/bin/ssh -p 2202 -- user@sample.invalid"))
        let attach = #"/usr/bin/env /usr/bin/ssh -p 2202 -t -- user@sample.invalid 'tmux attach-session || exec "$SHELL" -l'"#
        XCTAssertEqual(SSHRestoreMode.tmux.startup(for: destination), .connect(destination, command: attach))
    }

    func testRemoteTmuxRestoresExactTargetOrLetsTmuxChoose() throws {
        let named = try XCTUnwrap(SSHDestination.parse(["-t", "work", "tmux", "attach", "-t", "build-1"]))
        XCTAssertEqual(named.tmuxSession, "build-1")
        XCTAssertEqual(SSHDestination.parse(["-tt", "work", "tmux attach-session -t =build-1"]), named)
        let command = #"/usr/bin/env /usr/bin/ssh -t -- work 'tmux attach-session -t "=build-1" || exec "$SHELL" -l'"#
        XCTAssertEqual(SSHRestoreMode.automatic.startup(for: named), .connect(named, command: command))
        XCTAssertEqual(SSHRestoreMode.tmux.startup(for: named), .connect(named, command: command))

        let unspecified = try XCTUnwrap(SSHDestination.parse(["-t", "work", "tmux a"]))
        XCTAssertEqual(unspecified.tmuxSession, "")
        let legacy = try JSONDecoder().decode(SSHDestination.self, from: Data(#"{"destination":"work"}"#.utf8))
        XCTAssertNil(legacy.tmuxSession)
        XCTAssertEqual(unspecified.command(), legacy.command(tryTmux: true))
        XCTAssertNotEqual(unspecified.command(), legacy.command())
        for remote in ["tmux new -s build", "tmux attach -d", "tmux attach -t", "tmux a -t ==name",
                       "tmux a -t $(other)", "tmux attach; echo x", "tmux attach -t build && exit"] {
            XCTAssertNil(SSHDestination.parse(["-t", "work", remote]))
        }
    }

    @MainActor
    func testAutomaticStartupDoesNotPromptAndRetainsTargetBeforePTYIsReady() throws {
        let ssh = SSHDestination(destination: "work", port: 2222, tmuxSession: "build")
        // Exercise the real startup path without running ssh or loading SSH config.
        let terminal = TerminalView(directory: "/tmp", ssh: .connect(ssh, command: "/bin/cat"))
        defer { terminal.close() }
        XCTAssertNil(terminal.pendingSSH)
        XCTAssertNotNil(terminal.surface)
        XCTAssertEqual(terminal.sshProcess?.destination, ssh)
    }

    @MainActor
    func testAutomaticModeKeepsDormantPaneChoicesUntilDisabled() throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = try SessionStore(file: file)
        var session = Session()
        var choices: [String: SSHDestination] = [:]
        for name: String? in [nil, "", "build"] {
            let tab = Tab(.terminal(directory: "/tmp"))
            session.workspace.insert(tab)
            choices[tab.focus.uuidString] = SSHDestination(destination: "work", port: 2202, tmuxSession: name)
        }
        session.sshDestinations = choices
        session.startBlank()
        let settings = AppSettings()
        settings.sshRestore = .automatic
        let model = WorkspaceController(session: session, store: store, settings: settings)
        model.showSelection()
        XCTAssertTrue(model.live.keys.allSatisfy { choices[$0.uuidString] == nil })
        model.shutdown()
        let saved = try store.load()
        XCTAssertEqual(saved.sshDestinations, choices)
        settings.sshRestore = .off
        WorkspaceController(session: saved, store: store, settings: settings).shutdown()
        XCTAssertNil(try store.load().sshDestinations)
    }

    func testOnlySimpleDestinationsAndSafeSessionNames() throws {
        let alias = try XCTUnwrap(SSHDestination.parse(["work-box"]))
        XCTAssertEqual(alias.destination, "work-box")
        XCTAssertEqual(SSHDestination.parse(["-tt", "-p2022", "-l", "user", "--", "::1"]),
                       SSHDestination(destination: "user@::1", port: 2022))
        for args in [["-p", "0", "example"], ["-p", "65536", "example"], ["-L", "1234:a:80", "host"],
                     ["host", "custom-command"], ["-o", "ProxyCommand=foo", "host"], ["-i", "key", "host"],
                     ["-F", "custom", "host"], ["-l", "user", "other@host"], ["-N", "host"]] {
            XCTAssertNil(SSHDestination.parse(args))
        }
        for value in ["-option", "one two", "one;two", "$(other)", "a\nb", "a'", "*", "a\0b"] {
            XCTAssertNil(SSHDestination(destination: value, port: nil).command())
            let invalid = SSHDestination(destination: alias.destination, port: nil, tmuxSession: value)
            XCTAssertNil(invalid.command())
            XCTAssertEqual(SSHRestoreMode.automatic.startup(for: invalid), .local)
            XCTAssertEqual(SSHRestoreMode.tmux.startup(for: invalid), .local)
        }
    }

    @MainActor
    func testRestoreRequiresAChoiceBeforeStartingTerminal() async throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = try SessionStore(file: file)
        let settings = AppSettings()
        settings.sshRestore = .ask
        var session = Session()
        let tab = Tab(.terminal(directory: "/tmp"))
        session.workspace.insert(tab)
        let destination = SSHDestination(destination: "dev@example.invalid", port: nil, tmuxSession: "dev")
        session.sshDestinations = [tab.focus.uuidString: destination]
        try store.flush(session)
        do {
            let model = WorkspaceController(session: try store.load(), store: store, settings: settings)
            defer { model.shutdown() }
            model.showSelection()
            let terminal = try XCTUnwrap(model.terminal)
            XCTAssertEqual(terminal.pendingSSH, destination)
            XCTAssertFalse(terminal.registeredDraggedTypes.contains(.fileURL))
            XCTAssertNil(terminal.surface)
            XCTAssertFalse(terminal.needsConfirmation)
            terminal.resolveSSH(.tmux("unsafe;name"))
            XCTAssertNil(terminal.surface)
        }
        XCTAssertEqual(try store.load().sshDestinations, session.sshDestinations)
        do {
            let model = WorkspaceController(session: try store.load(), store: store, settings: settings)
            defer { model.shutdown() }
            let controller = WorkspaceWindowController(model: model)
            let window = try XCTUnwrap(controller.window)
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            model.showSelection()
            let terminal = try XCTUnwrap(model.terminal)
            XCTAssertNil(terminal.surface)
            terminal.resolveSSH(.local)
            XCTAssertNil(terminal.pendingSSH)
            XCTAssertNotNil(terminal.surface)
            XCTAssertTrue(terminal.registeredDraggedTypes.contains(.fileURL))
            XCTAssertTrue(window.firstResponder === terminal)
            // Quit immediately, before the new PTY is necessarily ready.
        }
        XCTAssertNil(try store.load().sshDestinations)
    }

    func testExcludePrivateClosedAndNonterminalDestinations() throws {
        var session = Session()
        let browser = try XCTUnwrap(session.tab?.focus)
        var group = Workspace(name: "Private", profileID: BrowserProfile.ephemeral.id)
        let hidden = Tab(.terminal(directory: "/tmp"))
        group.insert(hidden)
        session.workspaces.append(group)
        let closed = Tab(.terminal(directory: "/tmp"))
        session.closedTabs = [ClosedTab(workspace: session.selectedWorkspace, index: 1, tab: closed)]
        let destination = SSHDestination(destination: "work", port: nil, tmuxSession: "build")
        let local = Tab(.terminal(directory: "/tmp"))
        session.workspace.insert(local)
        session.tmuxSessions = [local.focus.uuidString: TmuxSession(id: 1, serverPID: 2, created: 3)]
        session.sshDestinations = [browser.uuidString: destination, hidden.focus.uuidString: destination,
                                   closed.focus.uuidString: destination, local.focus.uuidString: destination]
        XCTAssertNil(session.snapshot.sshDestinations)
    }
}

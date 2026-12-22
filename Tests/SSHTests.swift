import AppKit
import XCTest
@testable import Corpus

final class SSHTests: XCTestCase {
    func testReadInteractiveOpenSSHDestinationWithoutConnecting() throws {
        // Suspend at exec, before OpenSSH can load configuration or connect.
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return XCTFail() }
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = Int16(POSIX_SPAWN_START_SUSPENDED) | Int16(POSIX_SPAWN_SETPGROUP)
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0 else { return XCTFail() }
        let arguments: [String] = ["ssh", "-p", "2202", "user@sample.invalid"]
        var argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = -1
        guard posix_spawn(&pid, "/usr/bin/ssh", nil, &attributes, &argv, nil) == 0 else { return XCTFail() }
        defer { kill(pid, SIGKILL); waitpid(pid, nil, 0) }
        let destination = try XCTUnwrap(SSHDestination.foreground(pid))
        XCTAssertEqual(destination, SSHDestination(destination: "user@sample.invalid", port: 2202))
        let watch = try XCTUnwrap(SSHExitWatch.observe(group: pid, launched: nil))
        XCTAssertEqual(watch.destination, destination)
        XCTAssertEqual(watch.shellGroup, getpgrp())
        XCTAssertNil(watch.takeFailure())
        XCTAssertNil(SSHDestination.foreground(getpid()))
        XCTAssertEqual(destination.command(), "/usr/bin/env /usr/bin/ssh -p 2202 -- user@sample.invalid")
        XCTAssertEqual(SSHRestoreMode.off.startup(for: destination), .local)
        XCTAssertEqual(SSHRestoreMode.ask.startup(for: destination), .ask(destination))
        XCTAssertEqual(SSHRestoreMode.automatic.startup(for: destination),
                       .connect(destination, command: "/usr/bin/env /usr/bin/ssh -p 2202 -- user@sample.invalid"))
        let attach = try XCTUnwrap(destination.command(tryTmux: true))
        XCTAssertTrue(attach.hasPrefix("/usr/bin/env /usr/bin/ssh -p 2202 -t -- user@sample.invalid '"))
        XCTAssertTrue(attach.contains(#""attach-session""#))
        XCTAssertTrue(attach.contains("new-session -t #{session_id}"))
        XCTAssertTrue(attach.hasSuffix(#" || exec "$SHELL" -l'"#))
        XCTAssertEqual(SSHRestoreMode.tmux.startup(for: destination), .connect(destination, command: attach))
    }

    func testRemoteTmuxRestoresExactTargetOrLetsTmuxChoose() throws {
        let named = try XCTUnwrap(SSHDestination.parse(["-t", "work", "tmux", "attach", "-t", "build-1"]))
        XCTAssertEqual(named.tmuxSession, "build-1")
        XCTAssertEqual(SSHDestination.parse(["-tt", "work", "tmux attach-session -t =build-1"]), named)
        let command = try XCTUnwrap(named.command())
        XCTAssertTrue(command.hasPrefix("/usr/bin/env /usr/bin/ssh -t -- work '"))
        XCTAssertTrue(command.contains(#""attach-session -t =build-1""#))
        XCTAssertTrue(command.contains("run-shell -C -t =build-1:"))
        XCTAssertTrue(command.hasSuffix(#" || exec "$SHELL" -l'"#))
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

    func testOnlyValidatedRemotePTYNamesCanReachTmuxLookup() throws {
        for tty in ["/dev/pts/12", "/dev/ttys012"] {
            let remote = try XCTUnwrap(RemoteTmuxClient(title: RemoteTmuxClient.marker + tty))
            let ssh = SSHDestination(destination: "dev@work", port: nil)
            let command = try XCTUnwrap(ssh.command(duplicating: remote))
            XCTAssertTrue(command.contains("#{==:#{client_tty},\(tty)}"))
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(ssh), as: UTF8.self).contains(tty))
        }
        for tty in ["", "not-a-tty", "/dev/pts/2;sh", "/dev/$(id)", "/dev/\n", "/dev/#{host}", "/dev/a,b",
                    "/dev/../bad", "/dev/\"x", "/dev/'x", "/dev/" + String(repeating: "a", count: 300)] {
            XCTAssertNil(RemoteTmuxClient(title: RemoteTmuxClient.marker + tty))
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
        terminal.receiveTitle(RemoteTmuxClient.marker + "/dev/pts/1")
        XCTAssertNil(terminal.remoteTmuxClient, "A login without the generated tmux handshake must ignore markers")
    }

    @MainActor
    func testDuplicateSSHRebuildsLoginAndRetainsNamedTmuxTarget() throws {
        // Use cat in the PTY. Duplicate must rebuild an allowlisted login,
        // never reuse whatever command text created the original terminal.
        let login = SSHDestination(destination: "dev@work", port: 2202)
        let named = SSHDestination(destination: "dev@work", port: 2202, tmuxSession: "build")
        func duplicate(_ ssh: SSHDestination) -> SSHRestoreMode.Startup {
            let terminal = TerminalView(directory: "/tmp", ssh: .connect(ssh, command: "/bin/cat"))
            defer { terminal.close() }
            let probe = TerminalProbe(terminal, checkTmux: false, checkSSH: true)
            return probe.duplicate(clients: [:], tryTmux: false).ssh
        }
        XCTAssertEqual(duplicate(login), .connect(login, command: "/usr/bin/env /usr/bin/ssh -p 2202 -- dev@work"))
        XCTAssertEqual(duplicate(named), .connect(named, command: try XCTUnwrap(named.command())))
        XCTAssertEqual(duplicate(SSHDestination(destination: "bad;name", port: nil)), .local)
    }

    @MainActor
    func testLaunchedSSHObservesCommandRatherThanLoginWrapper() async throws {
        // Use the real Ghostty PTY, with a failing child instead of a network connection.
        let ssh = SSHDestination(destination: "work", port: 2202, tmuxSession: "build")
        let command = "/usr/bin/env /bin/sh -c 'sleep 1; exit 255'"
        let terminal = TerminalView(directory: "/tmp", ssh: .connect(ssh, command: command))
        defer { terminal.close() }
        for _ in 0..<100 where terminal.sshWatch == nil {
            if let group = terminal.foregroundGroup {
                terminal.sshWatch = SSHExitWatch.observe(group: group, launched: terminal.launchedSSH)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(terminal.sshWatch)
        XCTAssertNil(terminal.takeDisconnectedSSH())
        for _ in 0..<150 where terminal.sshProcess != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(terminal.takeDisconnectedSSH(), ssh)
        XCTAssertNil(terminal.takeDisconnectedSSH())
    }

    // Feed the watcher real kernel exit events without opening a network connection.
    private func exitedWatch(_ status: Int, shell: pid_t) throws -> SSHExitWatch {
        let process = Process()
        let input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "read line; exit \(status)"]
        process.standardInput = input
        try process.run()
        defer { input.fileHandleForWriting.closeFile(); process.waitUntilExit() }
        let pid = process.processIdentifier
        let ssh = SSHDestination(destination: "work", port: 2202, tmuxSession: "build")
        let watch = try XCTUnwrap(SSHExitWatch(pid: pid, group: pid, shellGroup: shell, destination: ssh))
        XCTAssertNil(watch.takeFailure())
        return watch
    }

    @MainActor
    private func waitForShell(_ terminal: TerminalView) async throws -> pid_t {
        // Before exec the PTY can report a fork of Corpus, then login and
        // shell startup jobs. Only arm the watcher for a stable shell group.
        let loginShell = try XCTUnwrap(getpwuid(getuid())?.pointee.pw_shell)
        let shells = [String(cString: loginShell), ProcessInfo.processInfo.environment["SHELL"]]
            .compactMap { $0 }.map { URL(fileURLWithPath: $0).lastPathComponent }
        var previous: pid_t?
        for _ in 0..<150 {
            let group = terminal.foregroundGroup
            if let group, group == previous {
                var name = [UInt8](repeating: 0, count: 64)
                let size = proc_name(group, &name, UInt32(name.count))
                if size > 0, shells.contains(String(decoding: name.prefix(Int(size)), as: UTF8.self)) { return group }
            }
            previous = group
            try await Task.sleep(for: .milliseconds(20))
        }
        throw XCTSkip("No interactive job-control shell")
    }

    @MainActor
    func testSSHFailureWaitsForPaneActivationAndPreservesShell() async throws {
        let model = WorkspaceController(session: Session(), tmux: nil)
        model.settings.sshRestore = .ask
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); model.shutdown() }
        model.newTerminal()
        let shell = try XCTUnwrap(model.terminal)
        let pane = try XCTUnwrap(model.session.tab?.focus)
        let group = try await waitForShell(shell)
        let original = try XCTUnwrap(shell.surface)
        model.split(.right)
        let sibling = try XCTUnwrap(model.terminal)
        let failed = try exitedWatch(255, shell: group)
        shell.sshWatch = failed
        model.showSelection()
        await Task.yield()
        XCTAssertTrue(model.terminal === sibling)
        XCTAssertTrue(model.live[pane]?.view === shell)

        model.focus(pane)
        for _ in 0..<50 where model.terminal === shell { try await Task.sleep(for: .milliseconds(10)) }
        let prompt = try XCTUnwrap(model.terminal)
        XCTAssertEqual(prompt.pendingSSH, failed.destination)
        XCTAssertNil(prompt.surface)
        XCTAssertTrue(prompt.window === window)
        XCTAssertNil(shell.window)
        XCTAssertEqual(shell.surface, original)
        prompt.resolveSSH(.local)
        XCTAssertTrue(model.terminal === shell)
        XCTAssertEqual(shell.surface, original)
        XCTAssertTrue(window.firstResponder === shell)
        XCTAssertNil(shell.sshWatch)
        XCTAssertNotNil(sibling.surface)
    }

    @MainActor
    func testSSHRetryOnTabReturnSkipsLogoutInputAndOptOut() async throws {
        let model = WorkspaceController(session: Session(), tmux: nil)
        defer { model.shutdown() }
        model.settings.sshRestore = .ask
        model.newTerminal()
        let tab = try XCTUnwrap(model.session.tab)
        let shell = try XCTUnwrap(model.terminal)
        let group = try await waitForShell(shell)
        for status in [0, 1] {
            shell.sshWatch = try exitedWatch(status, shell: group)
            XCTAssertNil(shell.takeDisconnectedSSH())
            XCTAssertNil(shell.sshWatch)
        }
        shell.sshWatch = try exitedWatch(255, shell: group + 1)
        XCTAssertNil(shell.takeDisconnectedSSH(), "The original shell must own the TTY again")
        shell.sshWatch = try exitedWatch(255, shell: group)
        shell.noteTerminalInput()
        XCTAssertNil(shell.sshWatch)
        shell.sshWatch = try exitedWatch(255, shell: group)
        model.settings.sshRestore = .off
        XCTAssertNil(shell.sshWatch)

        model.settings.sshRestore = .ask
        model.newBrowser()
        shell.sshWatch = try exitedWatch(255, shell: group)
        model.select(model.session.selectedWorkspace, tab: tab.id)
        for _ in 0..<50 where model.terminal === shell { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.terminal?.pendingSSH?.tmuxSession, "build")
        model.closeTab(tab.id)
        XCTAssertNil(shell.surface)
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

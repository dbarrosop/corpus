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
        XCTAssertEqual(destination.command(tmuxSession: ""),
                       "/usr/bin/env /usr/bin/ssh -p 2202 -t -- user@sample.invalid tmux attach-session")
        XCTAssertEqual(destination.command(tmuxSession: "build-1"),
                       #"/usr/bin/env /usr/bin/ssh -p 2202 -t -- user@sample.invalid "tmux attach-session -t '=build-1'""#)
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
            XCTAssertNil(alias.command(tmuxSession: value))
        }
    }

    @MainActor
    func testRestoreRequiresAChoiceBeforeStartingTerminal() async throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = try SessionStore(file: file)
        let settings = AppSettings()
        settings.restoreSSH = true
        var session = Session()
        let tab = Tab(.terminal(directory: "/tmp"))
        session.workspace.insert(tab)
        let destination = SSHDestination(destination: "dev@example.invalid", port: nil)
        session.sshDestinations = [tab.focus.uuidString: destination]
        try store.flush(session)
        do {
            let model = WorkspaceController(session: try store.load(), store: store, settings: settings)
            defer { model.shutdown() }
            model.showSelection()
            let terminal = try XCTUnwrap(model.terminal)
            XCTAssertEqual(terminal.pendingSSH, destination)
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
        let destination = SSHDestination(destination: "work", port: nil)
        session.sshDestinations = [browser.uuidString: destination, hidden.focus.uuidString: destination,
                                   closed.focus.uuidString: destination]
        XCTAssertNil(session.snapshot.sshDestinations)
    }
}

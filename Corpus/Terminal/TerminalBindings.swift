import Foundation

/// Capture only live PTY identifiers on the main actor. Both checkpoints and
/// Duplicate resolve process arguments and query tmux off the main thread.
struct TerminalProbe: Equatable, Sendable {
    let tty: String?
    let ssh: SSHDestination.Source?
    let pending: SSHDestination?
    let remoteClient: RemoteTmuxClient?

    @MainActor
    init(_ terminal: TerminalView, checkTmux: Bool, checkSSH: Bool) {
        tty = checkTmux ? terminal.ttyName : nil
        ssh = checkSSH ? terminal.sshProcess : nil
        pending = checkSSH ? terminal.pendingSSH : nil
        remoteClient = checkSSH ? terminal.remoteTmuxClient : nil
    }

    func duplicate(clients: [String: TmuxSession], tryTmux: Bool) -> TerminalStartup {
        if let pending { return TerminalStartup(ssh: .ask(pending)) }
        if let tty, let session = clients[tty] { return TerminalStartup(reattach: session) }
        guard let target = ssh?.destination,
              let command = target.command(tryTmux: tryTmux, duplicating: remoteClient) else {
            return TerminalStartup()
        }
        return TerminalStartup(ssh: .connect(target, command: command))
    }
}

struct TerminalStartup: Equatable, Sendable {
    var reattach: TmuxSession?
    var ssh: SSHRestoreMode.Startup = .local
}

extension WorkspaceController {
    func restoredTerminal(_ id: UUID) -> TerminalStartup {
        guard !profile.isPrivate else { return TerminalStartup() }
        if settings.restoreTmux, let saved = session.tmuxSessions?[id.uuidString] {
            return TerminalStartup(reattach: saved)
        }
        return TerminalStartup(ssh: settings.sshRestore.startup(for: session.sshDestinations?[id.uuidString]))
    }

    // An explicit Duplicate is a one-shot lookup, not an opt-in to monitoring
    // or saving destinations. Never consult a stale restore record for a live PTY.
    func duplicateTerminals(_ ids: Set<UUID>) async -> [UUID: TerminalStartup]? {
        guard !profile.isPrivate, !ids.isEmpty else { return [:] }
        var starts: [UUID: TerminalStartup] = [:]
        var probes: [UUID: TerminalProbe] = [:]
        for id in ids {
            if case .terminal(let terminal) = live[id] {
                probes[id] = TerminalProbe(terminal, checkTmux: tmux != nil, checkSSH: true)
            } else {
                starts[id] = restoredTerminal(id)
            }
        }
        guard !probes.isEmpty else { return starts }
        let tryTmux = settings.sshRestore == .tmux
        let resolved = await Task.detached(priority: .userInitiated) { [probes, tmux] in
            let clients = probes.values.contains { $0.tty != nil } ? tmux?.clients() ?? [:] : [:]
            return probes.mapValues { $0.duplicate(clients: clients, tryTmux: tryTmux) }
        }.value
        for (id, start) in resolved {
            // Don't open a connection if the user logged out or replaced
            // the terminal while the server was responding.
            guard case .terminal(let terminal) = live[id], let original = probes[id] else { return nil }
            let current = TerminalProbe(terminal, checkTmux: tmux != nil, checkSSH: true)
            if start.reattach != nil, current != original { return nil }
            if start.ssh != .local, current.ssh != original.ssh || current.pending != original.pending { return nil }
            starts[id] = start
        }
        return starts
    }

    var regularTerminals: [UUID: TerminalView] {
        let excluded = Set(session.workspaces.filter { $0.profileID == BrowserProfile.ephemeral.id }.flatMap(\.paneIDs))
        var terminals: [UUID: TerminalView] = [:]
        for (id, pane) in live where !excluded.contains(id) {
            if case .terminal(let terminal) = pane { terminals[id] = terminal }
        }
        return terminals
    }

    // Only read Ghostty on the main actor. Resolve all live TTYs together on
    // the writer, keeping the previous bindings of not-yet-opened tabs.
    func prepareCheckpoint() -> @Sendable (Session) -> Session {
        let server = settings.restoreTmux ? tmux : nil
        let rememberSSH = settings.sshRestore != .off
        var terminals: [String: TerminalProbe] = [:]
        if server != nil || rememberSSH {
            for (id, terminal) in regularTerminals {
                terminals[id.uuidString] = TerminalProbe(terminal, checkTmux: server != nil, checkSSH: rememberSSH)
            }
        }
        return { [terminals] state in
            var copy = state
            var bindings = server == nil ? [:] : state.tmuxSessions ?? [:]
            var destinations = rememberSSH ? state.sshDestinations ?? [:] : [:]
            let clients = terminals.isEmpty ? [:] : server?.clients() ?? [:]
            for (id, terminal) in terminals {
                // Ghostty opens its PTY asynchronously. Don't forget an
                // existing tmux session before there's a TTY to check.
                if let tty = terminal.tty { bindings[id] = clients[tty] }
                destinations[id] = bindings[id] == nil ? terminal.pending ?? terminal.ssh?.destination : nil
            }
            copy.tmuxSessions = bindings.isEmpty ? nil : bindings
            copy.sshDestinations = destinations.isEmpty ? nil : destinations
            return copy
        }
    }
}

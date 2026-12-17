import Foundation

/// Session IDs survive renames but are reused when the server restarts.
/// Never put a session name, command, socket path or TTY in the snapshot.
struct TmuxSession: Codable, Equatable, Sendable {
    let id: UInt32
    let serverPID: UInt32
    let created: UInt64
}

struct Tmux: Sendable {
    let executable: URL
    let socketName: String

    // Finder launches don't normally have the user's shell PATH. Never look
    // for an executable relative to a terminal's (possibly imported) folder.
    static let installed: Tmux? = {
        let directories = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin",
                           NSHomeDirectory() + "/.nix-profile/bin", "/etc/profiles/per-user/\(NSUserName())/bin",
                           "/run/current-system/sw/bin"]
        for directory in directories {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("tmux")
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return Tmux(executable: url, socketName: "default")
            }
        }
        return nil
    }()

    func clients() -> [String: TmuxSession] {
        Self.parseClients(listClients(format: "#{client_tty} #{session_id} #{pid} #{session_created}"))
    }

    // Don't launch a subprocess for ordinary shells. On reattachment the
    // foreground group can be led by the shell that waits for tmux to exit.
    private static func containsTmux(_ group: pid_t) -> Bool {
        guard group > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: 16)
        let count = proc_listpgrppids(group, &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard count > 0 else { return false }
        return pids.prefix(Int(count)).contains { pid in
            var name = [UInt8](repeating: 0, count: 64)
            let size = proc_name(pid, &name, UInt32(name.count))
            return size == 4 && name.prefix(4).elementsEqual("tmux".utf8)
        }
    }

    // Display text is deliberately separate from the numeric restore query.
    // Ask once for all clients, never for a pane's command or screen contents.
    func titles(foregroundGroups: [pid_t]) -> [String: String] {
        guard foregroundGroups.contains(where: Self.containsTmux) else { return [:] }
        let output = listClients(format: "#{client_tty}\t#{=96:session_name}\t#{=96:window_name}")
        var result: [String: String] = [:]
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, fields[0].hasPrefix("/dev/") else { continue }
            let names = fields.dropFirst().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let title = names.filter { !$0.isEmpty }.joined(separator: " · ")
            if !title.isEmpty { result[String(fields[0])] = title }
        }
        return result
    }

    /// Checkpoints run on the store writer; even a wedged tmux server must
    /// not hold up the final flush.
    private func listClients(format: String) -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-N", "-L", socketName, "list-clients", "-F", format]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return "" }
        // Stay below the 350 ms checkpoint interval so a hung server
        // cannot build up a backlog of probes during continuous edits.
        guard done.wait(timeout: .now() + .milliseconds(250)) == .success else {
            process.terminate()
            return ""
        }
        guard process.terminationStatus == 0, let data = try? pipe.fileHandleForReading.readToEnd() else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func parseClients(_ output: String) -> [String: TmuxSession] {
        var result: [String: TmuxSession] = [:]
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: " ")
            guard fields.count == 4, fields[0].hasPrefix("/dev/"), fields[1].first == "$",
                  let id = UInt32(fields[1].dropFirst()), let pid = UInt32(fields[2]), pid > 0,
                  let created = UInt64(fields[3]), created > 0 else { continue }
            result[String(fields[0])] = TmuxSession(id: id, serverPID: pid, created: created)
        }
        return result
    }

    /// Ghostty takes a shell command, not argv. Pass only fixed arguments and
    /// numeric identifiers. Check identity and attach on the same connection;
    /// -N never starts a server, and attach without -d leaves other clients alone.
    func attachCommand(_ session: TmuxSession) -> String {
        let target = "$\(session.id)"
        let matches = "#{&&:#{==:#{pid},\(session.serverPID)},#{==:#{session_created},\(session.created)}}"
        // If the server/session disappeared, or the user later detaches, leave
        // a login shell in the pane. Never type into a running terminal.
        let arguments = ["/usr/bin/env", "-u", "TMUX", "-u", "TMUX_PANE", "/bin/sh", "-c",
                         #""$@"; exec "${SHELL:-/bin/zsh}" -l"#, "sh",
                         executable.path, "-N", "-L", socketName, "if-shell", "-Ft", target, matches,
                         "attach-session -Et '\(target)'"]
        return arguments.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    }
}

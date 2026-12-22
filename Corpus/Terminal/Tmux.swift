import Foundation

/// Session IDs survive renames but are reused when the server restarts.
/// Never put a session name, command, socket path or TTY in the snapshot.
struct TmuxSession: Codable, Equatable, Sendable {
    let id: UInt32
    let serverPID: UInt32
    let created: UInt64
    // A temporary peer disappears on detach. Recreate it from its durable
    // parent and the linked window's ID (unchanged by renumbering).
    var windowID: UInt32?
}

/// Choose the session before attaching the new client. Attaching first and
/// switching afterwards leaves the parent in client_last_session; switch-client
/// -l then silently puts the client back under the parent's window selection.
enum TmuxAttachment {
    static let parentOption = "@corpus-tmux-parent"

    // Targets are exact safe names or numeric IDs. Only the SSH caller uses
    // a shell variable, populated by the server's numeric session_id format.
    static func arguments(target: String?, busy: String, local: TmuxSession? = nil) -> [String] {
        let scope = target.map { " -t \($0):" } ?? ""
        let cleanup = "#{?#{>=:#{version},3.4},keep-last,on}"
        var group = "new-session -t #{session_id} ; set-option destroy-unattached \(cleanup)"
        if let local {
            group += " ; set-option \(parentOption) \(local.id):\(local.created)"
        }
        // Expand in the source session before new-session selects its first
        // window. The active pane of a linked window is already shared.
        let selection = local?.windowID.map { "@\($0)" } ?? "#{window_index}"
        group += " ; select-window -t :\(selection)"
        let create = "run-shell -C\(scope) \"\(group)\""
        let attach = "attach-session" + (local == nil ? "" : " -E") + (target.map { " -t \($0)" } ?? "")
        // if-shell and run-shell have separate target resolution. Scope both
        // so an unrelated, more recently used session can't become the source.
        let options = target.map { ["-t", "\($0):"] } ?? []
        return ["if-shell", "-F"] + options + ["#{&&:\(busy),#{>=:#{version},3.2}}", create, attach]
    }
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
        // A user can kill the original session while keeping peers alive.
        // Fall back to the live session if the recorded parent no longer exists.
        let parent = TmuxAttachment.parentOption
        let exists = "#{m:*|$#{\(parent)}|*,#{S:|#{session_id}:#{session_created}|}}"
        let peer = "#{?\(parent),#{?\(exists), #{\(parent)} #{window_id},},}"
        return Self.parseClients(listClients(format: "#{client_tty} #{session_id} #{pid} #{session_created}\(peer)"))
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
            guard fields.count == 4 || fields.count == 6, fields[0].hasPrefix("/dev/"), fields[1].first == "$",
                  let id = UInt32(fields[1].dropFirst()), let pid = UInt32(fields[2]), pid > 0,
                  let created = UInt64(fields[3]), created > 0 else { continue }
            var session = TmuxSession(id: id, serverPID: pid, created: created)
            if fields.count == 6 {
                let parent = fields[4].split(separator: ":", omittingEmptySubsequences: false)
                guard parent.count == 2, let base = UInt32(parent[0]), let birth = UInt64(parent[1]), birth > 0,
                      fields[5].first == "@", let window = UInt32(fields[5].dropFirst()) else { continue }
                session = TmuxSession(id: base, serverPID: pid, created: birth, windowID: window)
            }
            result[String(fields[0])] = session
        }
        return result
    }

    /// Ghostty takes a shell command, not argv. Pass only fixed arguments and
    /// numeric identifiers. Check identity and attach on the same connection;
    /// -N never starts a server, and attach without -d leaves other clients alone.
    func attachCommand(_ session: TmuxSession) -> String {
        let target = "$\(session.id)"
        let identity = "#{&&:#{==:#{pid},\(session.serverPID)},#{==:#{session_created},\(session.created)}}"
        // if-shell can fall back to the current session on a missing target.
        let matches = "#{&&:#{==:#{session_id},\(target)},\(identity)}"
        let busy = session.windowID == nil ? "#{session_attached}" : "1"
        let choose = TmuxAttachment.arguments(target: target, busy: busy, local: session)
            .map { "'\($0)'" }.joined(separator: " ")
        // If the server/session disappeared, or the user later detaches, leave
        // a login shell in the pane. Never type into a running terminal.
        let arguments = ["/usr/bin/env", "-u", "TMUX", "-u", "TMUX_PANE", "/bin/sh", "-c",
                         #""$@"; exec "${SHELL:-/bin/zsh}" -l"#, "sh",
                         executable.path, "-N", "-L", socketName, "if-shell", "-Ft", target + ":", matches, choose]
        return arguments.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    }
}

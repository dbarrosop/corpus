import Foundation

enum SSHRestoreMode: String, Sendable {
    case off, ask, automatic, tmux

    var description: String {
        switch self {
        case .off: "SSH destinations aren’t saved. Both restore options exclude private workspaces."
        case .ask: "Saves the SSH destination, port and any chosen tmux session. Asks before connecting."
        case .automatic: "Connects when you open the tab, using the saved SSH destination, port and any chosen tmux session."
        case .tmux: "Attaches to the saved session or lets remote tmux choose. On tmux 3.2+, busy sessions share windows but switch independently. Falls back to a remote shell."
        }
    }

    enum Startup: Equatable {
        case local, ask(SSHDestination), connect(SSHDestination, command: String)
    }

    func startup(for ssh: SSHDestination?) -> Startup {
        guard self != .off, let ssh, ssh.isValid else { return .local }
        if self == .ask { return .ask(ssh) }
        guard let command = ssh.command(tryTmux: self == .tmux) else { return .local }
        return .connect(ssh, command: command)
    }
}

/// The only SSH metadata retained across launches. Never replay a command
/// line: even a local ssh option can specify a program to run.
struct SSHDestination: Codable, Equatable, Sendable {
    let destination: String
    let port: UInt16?
    // nil = ordinary login, "" = let remote tmux choose, otherwise an exact name.
    var tmuxSession: String?

    var isValid: Bool {
        guard destination.utf8.count <= 320, port != 0 else { return false }
        if let tmuxSession, !tmuxSession.isEmpty, !Self.isName(tmuxSession) { return false }
        let parts = destination.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2, let host = parts.last else { return false }
        if parts.count == 2, !Self.isName(String(parts[0])) { return false }
        if host.contains(":") {
            var address = in6_addr()
            return !host.utf8.contains(0) && inet_pton(AF_INET6, String(host), &address) == 1
        }
        return Self.isName(String(host))
    }

    static func isName(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 255 && !value.hasPrefix("-") && value.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0))
        }
    }

    // Only interactive logins and explicit tmux attachments. Ignore forwards,
    // custom configuration and other invocations we can't reproduce.
    static func parse(_ arguments: [String]) -> SSHDestination? {
        var args = arguments[...]
        var user: String?
        var port: UInt16?
        while let option = args.first, option.hasPrefix("-") {
            args.removeFirst()
            if option == "--" { break }
            if option == "-t" || option == "-tt" { continue }
            guard option.hasPrefix("-p") || option.hasPrefix("-l"),
                  let value = option.count > 2 ? String(option.dropFirst(2)) : args.popFirst() else { return nil }
            if option.hasPrefix("-p") {
                guard port == nil, let number = UInt16(value), number > 0 else { return nil }
                port = number
            } else {
                guard user == nil, isName(value) else { return nil }
                user = value
            }
        }
        guard let host = args.popFirst() else { return nil }
        var result = SSHDestination(destination: (user.map { $0 + "@" } ?? "") + host, port: port)
        if !args.isEmpty {
            // OpenSSH joins the trailing arguments with spaces. Recognize only
            // this small grammar; don't interpret quotes, options or operators.
            let words = args.joined(separator: " ").split(separator: " ")
            guard words.count == 2 || words.count == 4, words[0] == "tmux",
                  ["a", "attach", "attach-session"].contains(words[1]) else { return nil }
            result.tmuxSession = ""
            if words.count == 4 {
                guard words[2] == "-t" else { return nil }
                let name = String(words[3].dropFirst(words[3].hasPrefix("=") ? 1 : 0))
                guard isName(name) else { return nil }
                result.tmuxSession = name
            }
        }
        return result.isValid ? result : nil
    }

    // Resolve foreground PIDs on the checkpoint writer, never on the UI thread.
    enum Source: Sendable {
        case launched(SSHDestination), foreground(pid_t)

        var destination: SSHDestination? {
            switch self {
            case .launched(let ssh): ssh
            case .foreground(let pid): SSHDestination.foreground(pid)
            }
        }
    }

    /// Only inspect the foreground process of an opted-in, nonprivate pane,
    /// and only request arguments after identifying the executable as ssh.
    static func foreground(_ pid: pid_t) -> SSHDestination? {
        guard pid > 0 else { return nil }
        var path = [UInt8](repeating: 0, count: 4096)
        let size = proc_pidpath(pid, &path, UInt32(path.count))
        guard size > 0, path.prefix(Int(size)).suffix(4).elementsEqual("/ssh".utf8) else { return nil }
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var length = 0
        guard sysctl(&mib, 3, nil, &length, nil, 0) == 0, (5...262144).contains(length) else { return nil }
        var bytes = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 3, &bytes, &length, nil, 0) == 0 else { return nil }
        // macOS returns argc, executable path, padding, argv, then environment.
        // Decode just the counted arguments, never the trailing environment.
        let count = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var data = bytes.prefix(length).dropFirst(4)
        guard (2...13).contains(count), let end = data.firstIndex(of: 0),
              data[..<end].suffix(4).elementsEqual("/ssh".utf8) else { return nil }
        data = data[end...].drop(while: { $0 == 0 })
        var arguments: [String] = []
        for _ in 0..<count {
            guard let end = data.firstIndex(of: 0), let value = String(bytes: data[..<end], encoding: .utf8) else { return nil }
            arguments.append(value)
            data = data[(end + 1)...]
        }
        return parse(Array(arguments.dropFirst()))
    }

    /// OpenSSH handles configuration, host keys and authentication. Only the
    /// local command is shell-quoted here; ssh passes the payload to a second
    /// shell on the server. Never expand $SHELL on the Mac.
    func command(tryTmux: Bool = false) -> String? {
        guard isValid else { return nil }
        var args = ["/usr/bin/env", "/usr/bin/ssh"]
        if let port { args += ["-p", String(port)] }
        let attach = tryTmux || tmuxSession != nil
        if attach { args.append("-t") }
        args += ["--", destination]
        if attach {
            var remote = "tmux attach-session"
            if let tmuxSession, !tmuxSession.isEmpty {
                // Quote the exact target remotely too (zsh expands leading '=').
                remote += #" -t "=\#(tmuxSession)""#
            }
            // Let tmux choose an unattached session first. If this client
            // landed on a busy one, give it an independent current window.
            // run-shell -C (3.2+) expands the numeric ID inside tmux, never
            // a session name in a shell. Only the new session gets cleanup.
            let shared = "#{&&:#{session_many_attached},#{>=:#{version},3.2}}"
            let cleanup = "#{?#{>=:#{version},3.4},keep-last,on}"
            let group = "new-session -t #{session_id} ; set-option destroy-unattached \(cleanup)"
            remote += #" \; if-shell -F "\#(shared)" "run-shell -C \"\#(group)\"""#
            args.append(#"'\#(remote) || exec "$SHELL" -l'"#)
        }
        return args.joined(separator: " ")
    }
}

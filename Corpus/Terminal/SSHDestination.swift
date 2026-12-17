import Foundation

/// The only SSH metadata retained across launches. Never replay a command
/// line: even a local ssh option can specify a program to run.
struct SSHDestination: Codable, Equatable, Sendable {
    let destination: String
    let port: UInt16?

    var isValid: Bool {
        guard destination.utf8.count <= 320, port != 0 else { return false }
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

    // Only interactive logins. Ignore port forwards, remote commands, custom
    // config files, identity files and other invocations we can't reproduce.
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
        guard args.count == 1, let host = args.first else { return nil }
        let result = SSHDestination(destination: (user.map { $0 + "@" } ?? "") + host, port: port)
        return result.isValid ? result : nil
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
        guard (2...9).contains(count), let end = data.firstIndex(of: 0),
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

    /// Called only on confirmation. OpenSSH handles configuration, host keys
    /// and authentication. The remote shell also interprets the tmux arguments.
    func command(tmuxSession: String? = nil) -> String? {
        guard isValid else { return nil }
        var args = ["/usr/bin/env", "/usr/bin/ssh"]
        if let port { args += ["-p", String(port)] }
        if tmuxSession != nil { args.append("-t") }
        args += ["--", destination]
        if let tmuxSession {
            if tmuxSession.isEmpty {
                args.append("tmux attach-session")
            } else {
                guard Self.isName(tmuxSession) else { return nil }
                // Quote the exact-match '=' target for the remote shell too
                // (notably zsh, which otherwise expands leading equals signs).
                args.append("\"tmux attach-session -t '=\(tmuxSession)'\"")
            }
        }
        return args.joined(separator: " ")
    }
}

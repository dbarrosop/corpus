import Foundation

/// Watch the actual foreground SSH process. On macOS Ghostty reports the
/// status of /usr/bin/login, which can be zero even when SSH exited with 255.
/// Reading this one-shot event neither waits for nor reaps the shell's child.
final class SSHExitWatch: Sendable {
    let destination: SSHDestination
    let group: pid_t
    let shellGroup: pid_t?
    private let queue: Int32

    init?(pid: pid_t, group: pid_t, shellGroup: pid_t?, destination: SSHDestination) {
        guard pid > 0, destination.isValid else { return nil }
        let descriptor = kqueue()
        guard descriptor >= 0 else { return nil }
        var event = kevent64_s(ident: UInt64(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                               fflags: UInt32(NOTE_EXIT) | UInt32(NOTE_EXITSTATUS), data: 0, udata: 0, ext: (0, 0))
        guard kevent64(descriptor, &event, 1, nil, 0, 0, nil) == 0 else {
            close(descriptor)
            return nil
        }
        self.queue = descriptor
        self.destination = destination
        self.group = group
        self.shellGroup = shellGroup
    }

    deinit { close(queue) }

    /// nil while still connected. OpenSSH reserves 255 for errors. Don't
    /// reconnect after signals, successful logouts or a remote command exit.
    func takeFailure() -> Bool? {
        var event = kevent64_s()
        var timeout = timespec()
        guard kevent64(queue, nil, 0, &event, 1, 0, &timeout) == 1 else { return nil }
        return event.fflags & UInt32(NOTE_EXITSTATUS) != 0 && event.data & 0xffff == 255 << 8
    }

    static func observe(group: pid_t, launched: SSHDestination?) -> SSHExitWatch? {
        guard group > 0 else { return nil }
        if let launched {
            // Corpus execs its generated command as login's direct child.
            // Never follow a ProxyCommand or another descendant instead.
            var pids = [pid_t](repeating: 0, count: 16)
            let count = proc_listpgrppids(group, &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
            guard count > 0, let child = pids.prefix(Int(count)).first(where: { parent(of: $0) == group }) else { return nil }
            return SSHExitWatch(pid: child, group: group, shellGroup: nil, destination: launched)
        }
        // For an interactive shell, require the same narrow SSH grammar as
        // restart restoration and remember which job should regain the TTY.
        guard let ssh = SSHDestination.foreground(group), let parent = parent(of: group) else { return nil }
        let shell = getpgid(parent)
        guard shell > 0, shell != group else { return nil }
        return SSHExitWatch(pid: group, group: group, shellGroup: shell, destination: ssh)
    }

    private static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(exactly: info.pbi_ppid)
    }
}

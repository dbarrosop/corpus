import Foundation

struct CLIRequest: Codable, Sendable {
    let arguments: [String]
    let directory: String
}

struct CLIReply: Codable, Sendable {
    var success = true
    var message = ""
}

/// One request per connection. Never register a URL scheme or a TCP listener.
struct LocalControl: Sendable {
    let path: String

    init(name: String = "dev.corpus.chromium.sock") {
        path = FileManager.default.temporaryDirectory.appendingPathComponent(name).path
    }

    private func endpoint(listening: Bool) throws -> FileHandle {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let size = socklen_t(address.sun_len)
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                listening ? Darwin.bind(fd, $0, size) : Darwin.connect(fd, $0, size)
            }
        }
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return handle
    }

    func listen() throws -> FileHandle {
        // Only clean up a stale socket in the user's private temporary directory.
        let directory = (path as NSString).deletingLastPathComponent
        let info = try FileManager.default.attributesOfItem(atPath: directory)
        guard (info[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let mode = info[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0
        else { throw POSIXError(.EACCES) }
        if let old = try? FileManager.default.attributesOfItem(atPath: path) {
            guard old[.type] as? FileAttributeType == .typeSocket else { throw POSIXError(.EEXIST) }
            do {
                _ = try endpoint(listening: false)
                throw POSIXError(.EADDRINUSE)
            } catch let error as POSIXError where error.code == .ECONNREFUSED {
                try FileManager.default.removeItem(atPath: path)
            }
        }
        let handle = try endpoint(listening: true)
        let fd = handle.fileDescriptor
        guard chmod(path, 0o600) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              Darwin.listen(fd, 8) == 0 else { throw POSIXError(.EIO) }
        return handle
    }

    func connect() throws -> FileHandle {
        let handle = try endpoint(listening: false)
        try Self.configure(handle, timeout: 120)
        return handle
    }

    static func configure(_ handle: FileHandle, timeout: Int) throws {
        let fd = handle.fileDescriptor
        var uid = uid_t(), gid = gid_t()
        var one: Int32 = 1
        var limit = timeval(tv_sec: timeout, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, 0) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, size) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, size) == 0 else { throw POSIXError(.EACCES) }
    }

    static func send(_ value: some Encodable, to handle: FileHandle) throws {
        let data = try JSONEncoder().encode(value)
        guard data.count <= 65_536 else { throw POSIXError(.EMSGSIZE) }
        try handle.write(contentsOf: data)
        shutdown(handle.fileDescriptor, SHUT_WR)
    }

    static func receive<T: Decodable>(_ type: T.Type, from handle: FileHandle) throws -> T {
        var data = Data()
        while let chunk = try handle.read(upToCount: 4096), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= 65_536 else { throw POSIXError(.EMSGSIZE) }
        }
        return try JSONDecoder().decode(type, from: data)
    }
}

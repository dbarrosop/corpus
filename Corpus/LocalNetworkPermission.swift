import Darwin
import Dispatch

/// Apple TN3179: macOS has no general Local Network preflight or request API.
/// Connecting (not sending) a UDP socket can trigger the system alert. macOS
/// owns the decision; neither success nor failure tells us the user's choice.
enum LocalNetworkPermission {
    static func request() {
        DispatchQueue.global(qos: .utility).async {
            var interfaces: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&interfaces) == 0, let first = interfaces else { return }
            defer { freeifaddrs(first) }
            for item in sequence(first: first, next: { $0.pointee.ifa_next }) {
                let interface = item.pointee
                guard let address = interface.ifa_addr, address.pointee.sa_family == AF_INET6,
                      address.pointee.sa_len >= MemoryLayout<sockaddr_in6>.size else { continue }
                let source = UnsafeRawPointer(address).load(as: sockaddr_in6.self)
                // Try two random host IDs per eligible link as recommended in TN3179.
                for _ in 0..<2 {
                    guard var target = destination(for: source, flags: interface.ifa_flags) else { break }
                    let fd = socket(AF_INET6, SOCK_DGRAM, 0)
                    guard fd >= 0 else { return }
                    defer { close(fd) }
                    withUnsafePointer(to: &target) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            _ = connect(fd, $0, socklen_t($0.pointee.sa_len))
                        }
                    }
                }
            }
        }
    }

    static func destination(for source: sockaddr_in6, flags: UInt32) -> sockaddr_in6? {
        let required = UInt32(IFF_UP | IFF_BROADCAST)
        guard flags & required == required else { return nil }
        var target = source
        // Only fe80::/10. Preserve the link's scope and replace the host half.
        let linkLocal = withUnsafeMutableBytes(of: &target.sin6_addr) { bytes in
            guard bytes[0] == 0xfe, bytes[1] & 0xc0 == 0x80 else { return false }
            for index in 8..<16 { bytes[index] = UInt8.random(in: .min ... .max) }
            return true
        }
        guard linkLocal else { return nil }
        target.sin6_port = UInt16(9).bigEndian // discard
        return target
    }
}

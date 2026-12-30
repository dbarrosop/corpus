import Darwin
import Dispatch
import Foundation
import Network

/// Apple TN3179: macOS has no general Local Network preflight or request API.
/// Connecting (not sending) a UDP socket can trigger the system alert. macOS
/// owns the decision; neither success nor failure tells us the user's choice.
enum LocalNetworkPermission {
    @MainActor private(set) static var requested = false

    @MainActor static func request() {
        requested = true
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
            bytes[8...].copyBytes(from: randomHostID())
            return true
        }
        guard linkLocal else { return nil }
        target.sin6_port = UInt16(9).bigEndian // discard
        return target
    }

    private static func randomHostID() -> [UInt8] {
        (0..<8).map { _ in UInt8.random(in: .min ... .max) }
    }

    enum Route: Equatable {
        case available, blocked, inconclusive

        // A ready UDP path isn't proof of a privacy grant. Conversely, an
        // unreachable network isn't evidence the user turned off access.
        init(ready: Bool, status: NWPath.Status?, reason: NWPath.UnsatisfiedReason?) {
            if status == .unsatisfied && reason == .localNetworkDenied { self = .blocked }
            else if ready && status == .satisfied { self = .available }
            else { self = .inconclusive }
        }
    }

    /// Check the running process, not another installation with the same name.
    /// Use a numeric, interface-scoped link-local endpoint. No DNS or payload.
    static func checkRoute() async -> Route {
        let monitor = NWPathMonitor()
        defer { monitor.cancel() }
        var paths = monitor.makeAsyncIterator()
        guard let path = await paths.next(), !Task.isCancelled,
              let interface = path.availableInterfaces.first(where: {
                  ($0.type == .wifi || $0.type == .wiredEthernet) && path.usesInterfaceType($0.type)
              }) else { return .inconclusive }
        let bytes = Data([0xfe, 0x80, 0, 0, 0, 0, 0, 0] + randomHostID())
        guard let address = IPv6Address(bytes, interface) else { return .inconclusive }
        let connection = NWConnection(host: .ipv6(address), port: 9, using: .udp)
        let (events, updates) = AsyncStream<Route>.makeStream()
        connection.stateUpdateHandler = { [weak connection] state in
            switch state {
            case .ready, .waiting, .failed:
                let path = connection?.currentPath
                updates.yield(Route(ready: state == .ready, status: path?.status, reason: path?.unsatisfiedReason))
                updates.finish()
            case .cancelled: updates.finish()
            default: break
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(2))
            updates.finish()
        }
        defer {
            timeout.cancel()
            connection.cancel()
        }
        connection.start(queue: .global(qos: .utility))
        for await result in events { return result }
        return .inconclusive
    }
}

import Foundation
import Darwin

public enum LocalNetworkAddress {
    public struct InterfaceAddress: Equatable, Sendable {
        public let interface: String
        public let ip: String
        public init(interface: String, ip: String) {
            self.interface = interface
            self.ip = ip
        }
    }

    public static func isUsableLANIPv4(_ ip: String, interface: String) -> Bool {
        guard !ip.isEmpty,
              !ip.hasPrefix("127."),
              !ip.hasPrefix("169.254."),
              !ip.hasPrefix("0.") else { return false }
        let ignoredPrefixes = ["lo", "utun", "awdl", "llw", "anpi", "ap", "bridge", "gif", "stf"]
        if ignoredPrefixes.contains(where: { interface.hasPrefix($0) }) { return false }
        return true
    }

    public static func lanIPv4Addresses() -> [String] {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(first) }
        var found: [InterfaceAddress] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: current.pointee.ifa_name)
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard isUsableLANIPv4(ip, interface: name) else { continue }
            found.append(InterfaceAddress(interface: name, ip: ip))
        }
        return prioritizedIPs(from: found)
    }

    public static func prioritizedIPs(from entries: [InterfaceAddress]) -> [String] {
        let sorted = entries.sorted { lhs, rhs in
            let lPrimary = lhs.interface.hasPrefix("en") ? 0 : 1
            let rPrimary = rhs.interface.hasPrefix("en") ? 0 : 1
            if lPrimary != rPrimary { return lPrimary < rPrimary }
            if lhs.interface != rhs.interface { return lhs.interface < rhs.interface }
            return lhs.ip < rhs.ip
        }
        var seen: Set<String> = []
        return sorted.map(\.ip).filter { seen.insert($0).inserted }
    }
}

import Foundation
import Darwin
import SystemConfiguration

public enum LANShareLinkFormat: String, CaseIterable, Identifiable, Sendable {
    case shadowrocket
    case socks5
    case surge
    case http

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .shadowrocket: return L10n.t("lan.format.shadowrocket")
        case .socks5: return L10n.t("lan.format.socks5")
        case .surge: return L10n.t("lan.format.surge")
        case .http: return L10n.t("lan.format.http")
        }
    }

    public var shortLabel: String {
        switch self {
        case .shadowrocket: return L10n.t("lan.format.shadowrocket.short")
        case .socks5: return L10n.t("lan.format.socks5.short")
        case .surge: return "Surge"
        case .http: return "HTTP"
        }
    }

    public var supportsQRCode: Bool { self != .surge }
}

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

    public static func normalizedIP(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let zone = value.firstIndex(of: "%") {
            value = String(value[..<zone])
        }
        guard !value.isEmpty else { return "" }
        var v4 = in_addr()
        if inet_pton(AF_INET, value, &v4) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            if inet_ntop(AF_INET, &v4, &buffer, socklen_t(buffer.count)) != nil {
                return CString.decodeUTF8(buffer)
            }
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, value, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0) }
            let isIPv4Mapped = bytes.count == 16
                && bytes[0..<10].allSatisfy { $0 == 0 }
                && bytes[10] == 0xff && bytes[11] == 0xff
            if isIPv4Mapped {
                var mapped = in_addr()
                withUnsafeMutableBytes(of: &mapped) { dst in
                    dst.copyBytes(from: bytes[12..<16])
                }
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &mapped, &buffer, socklen_t(buffer.count)) != nil {
                    return CString.decodeUTF8(buffer)
                }
            }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if inet_ntop(AF_INET6, &v6, &buffer, socklen_t(buffer.count)) != nil {
                return CString.decodeUTF8(buffer).lowercased()
            }
        }
        return value
    }

    public static func localIPAddresses() -> Set<String> {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(first) }
        var addresses: Set<String> = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  let addr = current.pointee.ifa_addr else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = normalizedIP(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
            if (flags & IFF_LOOPBACK) != 0 && ip.hasPrefix("fe80:") { continue }
            if !ip.isEmpty { addresses.insert(ip) }
        }
        return addresses
    }

    public static func isLocalIP(_ raw: String, localAddresses: Set<String>) -> Bool {
        let ip = normalizedIP(raw)
        guard !ip.isEmpty else { return true }
        if ip == "::1" || ip == "::" || ip == "0.0.0.0" || ip.hasPrefix("127.") { return true }
        return localAddresses.contains(ip)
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

    public static func localHostname() -> String? {
        guard let raw = SCDynamicStoreCopyLocalHostName(nil) as String? else { return nil }
        return normalizedLocalHostname(raw)
    }

    public static func normalizedLocalHostname(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasSuffix(".") { name.removeLast() }
        if name.lowercased().hasSuffix(".local") {
            name = String(name.dropLast(6))
        }
        guard !name.isEmpty,
              !name.contains("/"),
              !name.contains("@"),
              !name.contains(":"),
              !name.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return "\(name).local"
    }

    public static func shareLink(
        format: LANShareLinkFormat,
        host: String,
        port: Int,
        username: String,
        password: String,
        remarks: String = "LumaRoute"
    ) -> String? {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRemarks = remarks.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmedRemarks.isEmpty ? "LumaRoute" : trimmedRemarks
        let hasControlChars: (String) -> Bool = { text in
            text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
        }
        guard !trimmedHost.isEmpty,
              (1...65535).contains(port),
              !trimmedUser.isEmpty,
              !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !hasControlChars(trimmedHost),
              !hasControlChars(trimmedUser),
              !hasControlChars(password),
              !hasControlChars(label) else { return nil }
        let formattedHost = trimmedHost.contains(":") && !trimmedHost.hasPrefix("[") ? "[\(trimmedHost)]" : trimmedHost
        let allowedUserInfo = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encodedRemark = label.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "LumaRoute"
        switch format {
        case .shadowrocket:
            guard !trimmedUser.contains(":"), !trimmedUser.contains("@"),
                  !password.contains(":"), !password.contains("@") else { return nil }
            let payload = "\(trimmedUser):\(password)@\(formattedHost):\(port)"
            let encoded = Data(payload.utf8).base64EncodedString()
            return "socks://\(encoded)#\(encodedRemark)"
        case .socks5, .http:
            guard let user = trimmedUser.addingPercentEncoding(withAllowedCharacters: allowedUserInfo),
                  let pass = password.addingPercentEncoding(withAllowedCharacters: allowedUserInfo) else { return nil }
            let scheme = format == .socks5 ? "socks5" : "http"
            return "\(scheme)://\(user):\(pass)@\(formattedHost):\(port)#\(encodedRemark)"
        case .surge:
            let surgeInvalid = CharacterSet(charactersIn: ",=")
            guard trimmedUser.rangeOfCharacter(from: surgeInvalid) == nil,
                  password.rangeOfCharacter(from: surgeInvalid) == nil,
                  label.rangeOfCharacter(from: surgeInvalid) == nil else { return nil }
            return "\(label) = socks5, \(trimmedHost), \(port), \(trimmedUser), \(password)"
        }
    }
}

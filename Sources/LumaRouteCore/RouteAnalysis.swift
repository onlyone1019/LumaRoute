import Foundation
import Darwin

public enum RouteAnalysis {
    public enum Match: Equatable { case yes, no, unknown }

    public static func match(_ rule: CustomRule, host: String, process: String) -> Match {
        guard rule.enabled else { return .no }
        let value = rule.payload.lowercased()
        let host = host.trimmingCharacters(in:.whitespacesAndNewlines)
        let process = process.trimmingCharacters(in:.whitespacesAndNewlines)
        if rule.type.hasPrefix("DOMAIN") && host.isEmpty { return .unknown }
        if rule.type.hasPrefix("DOMAIN") && CompositionRouting.isAddress(host) { return .no }
        let domain = host.lowercased().trimmingCharacters(in:CharacterSet(charactersIn:"."))
        switch rule.type {
        case "DOMAIN": return domain == value ? .yes : .no
        case "DOMAIN-SUFFIX": return domain == value || domain.hasSuffix("."+value) ? .yes : .no
        case "DOMAIN-KEYWORD": return domain.contains(value) ? .yes : .no
        case "PROCESS-NAME":
            guard !process.isEmpty else { return .unknown }
            return (process as NSString).lastPathComponent.caseInsensitiveCompare(rule.payload) == .orderedSame ? .yes : .no
        case "PROCESS-PATH":
            guard process.hasPrefix("/") else { return .unknown }
            return process.caseInsensitiveCompare(rule.payload) == .orderedSame ? .yes : .no
        case "IP-CIDR", "IP-CIDR6":
            let family = rule.type == "IP-CIDR" ? AF_INET : AF_INET6
            let parts = value.components(separatedBy:"/")
            var lhs = [UInt8](repeating:0,count:16), rhs = lhs
            guard parts.count == 2, let bits = Int(parts[1]), (0...(family == AF_INET ? 32 : 128)).contains(bits),
                  inet_pton(family,parts[0],&lhs) == 1 else { return .unknown }
            guard inet_pton(family,host,&rhs) == 1 else { return CompositionRouting.isAddress(host) ? .no : .unknown }
            for bit in 0..<bits where ((lhs[bit/8] ^ rhs[bit/8]) & (128 >> (bit%8))) != 0 { return .no }
            return .yes
        default: return .unknown
        }
    }

    public static func shadowed(_ rules: [CustomRule]) -> [UUID:Int] {
        var first = [String:Int](), result = [UUID:Int]()
        for (index,rule) in rules.enumerated() where rule.enabled {
            let payload = rule.type.hasPrefix("DOMAIN") ? rule.payload.lowercased() : rule.payload
            let key = CompositionRouting.matchKey(type:rule.type,payload:payload)
            var position = first[key]
            if rule.type == "DOMAIN" || rule.type == "DOMAIN-SUFFIX" {
                var suffix = payload[...]
                while !suffix.isEmpty {
                    if let prior = first["DOMAIN-SUFFIX:" + suffix] { position = min(position ?? prior,prior) }
                    guard let dot = suffix.firstIndex(of:".") else { break }
                    suffix = suffix[suffix.index(after:dot)...]
                }
            }
            if let position { result[rule.id] = position+1 }
            else { first[key] = index }
        }
        return result
    }
}

public struct StableExit: Sendable {
    public private(set) var current: String
    public private(set) var failures = 0
    private static let threshold = 3
    private var changed: Date
    public func shouldProbeBackups(after status: ServiceCheck.Status, now: Date = Date()) -> Bool {
        (status == .network || status == .restricted) && failures + 1 >= Self.threshold &&
            now.timeIntervalSince(changed) >= 300
    }
    public init(_ name: String, now: Date = Date()) { current = name; changed = now }
    /// Persist the observation even if installing the proposed exit later fails.
    public mutating func record(_ status: ServiceCheck.Status, backup: String?, now: Date = Date()) -> StableExit? {
        guard status == .network || status == .restricted else { failures = 0; return nil }
        let ready = shouldProbeBackups(after:status,now:now)
        failures += 1
        guard ready,let backup,backup != current else { return nil }
        return StableExit(backup,now:now)
    }
}

public struct ExitInfo: Decodable, Sendable {
    public let ip: String
    public let country: String?
    public let org: String?
    public static func lookup(_ endpoint: ProbeEndpoint) async throws -> Self {
        let response = try await ProbeHTTP.get(URL(string:"https://ipinfo.io/json")!,via:endpoint)
        guard response.status == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Self.self,from:Data(response.body.utf8))
    }
}

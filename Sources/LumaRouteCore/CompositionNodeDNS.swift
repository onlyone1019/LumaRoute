import Foundation

/// Keep the base's client DNS, but resolve each member's statically declared
/// node servers using that member's explicit bootstrap DNS configuration.
enum CompositionNodeDNS {
    static let policyOrderKey = "_lumaroute_dns_policy_order"

    private final class DomainTrieNode {
        var children: [String: DomainTrieNode] = [:]
        var data: [String]?

        func insert(labels: [String], value: [String]) {
            var current = self
            for label in labels {
                if let next = current.children[label] {
                    current = next
                } else {
                    let next = DomainTrieNode()
                    current.children[label] = next
                    current = next
                }
            }
            current.data = value
        }

        func search(_ reversedLabels: [String], index: Int = 0) -> [String]? {
            if index == reversedLabels.count {
                return data
            }
            if let exact = children[reversedLabels[index]],
               let found = exact.search(reversedLabels, index: index + 1) {
                return found
            }
            if let single = children["*"],
               let found = single.search(reversedLabels, index: index + 1) {
                return found
            }
            if let multi = children["+"], let found = multi.data {
                return found
            }
            return nil
        }
    }

    static func host(_ value: String) -> String? {
        try? CompositionRouting.normalizedDomain(value)
    }

    static func policies(nodes: [[String:Any]], dns: [String:Any], policyOrder: [String] = []) -> [String:[String]] {
        let defaults = servers(dns["proxy-server-nameserver"])
        let overrides = dns["proxy-server-nameserver-policy"] as? [String:Any] ?? [:]
        guard (defaults?.isEmpty == false) || !overrides.isEmpty else { return [:] }

        // Preserve YAML document order (retaining first position on duplicate keys
        // to match Mihomo OrderedMap + config.go + component/trie/domain.go).
        var orderedKeys: [String] = []
        var seen: Set<String> = []
        for rawKey in policyOrder where overrides[rawKey] != nil {
            if seen.insert(rawKey).inserted { orderedKeys.append(rawKey) }
        }
        for key in overrides.keys.sorted() where seen.insert(key).inserted {
            orderedKeys.append(key)
        }

        let trie = DomainTrieNode()
        for rawKey in orderedKeys {
            guard let resolved = servers(overrides[rawKey]) else { continue }
            // In Mihomo config.go, keys starting with rule-set: or geosite: treat
            // the entire comma-separated list as rule-set/geosite names, never domains.
            let trimmedKey = rawKey.trimmingCharacters(in: .whitespaces).lowercased()
            guard !trimmedKey.hasPrefix("rule-set:"), !trimmedKey.hasPrefix("geosite:") else { continue }
            for rawEntry in rawKey.split(separator: ",") {
                let pattern = rawEntry.trimmingCharacters(in: .whitespaces).lowercased()
                guard !pattern.isEmpty, !pattern.hasPrefix("rule-set:"), !pattern.hasPrefix("geosite:") else { continue }
                insertPattern(pattern, value: resolved, into: trie)
            }
        }

        var result: [String:[String]] = [:]
        for node in nodes {
            guard let server = node["server"] as? String, let domain = host(server) else { continue }
            let reversedLabels = domain.split(separator: ".").reversed().map(String.init)
            if let resolved = trie.search(reversedLabels) ?? defaults {
                result[domain] = resolved
            }
        }
        return result
    }

    private static func insertPattern(_ pattern: String, value: [String], into trie: DomainTrieNode) {
        guard !pattern.isEmpty else { return }
        if pattern.hasPrefix("+.") {
            guard let parts = validLabels(String(pattern.dropFirst(2))) else { return }
            let reversed = Array(parts.reversed())
            trie.insert(labels: reversed, value: value)
            trie.insert(labels: reversed + ["+"], value: value)
        } else if pattern.hasPrefix(".") {
            guard let parts = validLabels(String(pattern.dropFirst(1))) else { return }
            trie.insert(labels: Array(parts.reversed()) + ["+"], value: value)
        } else {
            guard let parts = validLabels(pattern) else { return }
            trie.insert(labels: Array(parts.reversed()), value: value)
        }
    }

    private static func validLabels(_ domain: String) -> [String]? {
        let parts = domain.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty,
              parts.allSatisfy({ !$0.isEmpty && ($0 == "*" || (!$0.contains("*") && !$0.contains("+"))) }) else {
            return nil
        }
        return parts
    }

    static func servers(_ value: Any?) -> [String]? {
        if let values = value as? [String] { return values.isEmpty ? nil : values }
        if let value = value as? String, !value.isEmpty { return [value] }
        return nil
    }
}

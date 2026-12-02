import Foundation
import Yams

public enum SingleGroupComposer {
    public static let group = SubscriptionComposition.aggregateGroup
    static let manifestKey = "_lumaroute_single_group"
    static let missingChainsKey = "_lumaroute_missing_chains"

    public static func choiceKey(_ profileID: UUID) -> String {
        "single-group/"+profileID.uuidString
    }

    // The provider loader expands providers in their original subscription before
    // this step. The source dictionaries go through the same deduplication path.
    static func compose(
        _ composition: SubscriptionComposition, profiles: [Profile],
        documents: [UUID:[String:Any]], chains: [ProxyChain], selected: String?
    ) throws -> String {
        try composition.validate(profiles:profiles)
        let aliases = composition.aliases(profiles:profiles)
        var nodes: [[String:Any]] = []
        var namesByID: [String:String] = [:]
        var nodesByName: [String:[String:Any]] = [:]
        var names: Set<String> = [group]

        func add(_ node: [String:Any], identity: String, label: String) -> String {
            if let name = namesByID[identity] { return name }
            var name = label
            var suffix = 2
            while !names.insert(name).inserted {
                name = "\(label) (\(suffix))"
                suffix += 1
            }
            var named = node
            named["name"] = name
            nodes.append(named)
            namesByID[identity] = name
            nodesByName[name] = named
            return name
        }

        for id in composition.profileIDs {
            let sourceNodes = documents[id]?["proxies"] as? [[String:Any]] ?? []
            let candidates = sourceNodes.filter { node in
                guard let type = (node["type"] as? String)?.lowercased() else { return false }
                return !["direct","reject","reject-drop","pass","pass-rule","passrule","compatible","dns"].contains(type)
            }
            let byName = Dictionary(grouping:candidates) { $0["name"] as? String ?? "" }
            var resolved: [String:(identity:String,name:String)] = [:]

            func resolve(_ candidate: [String:Any], visiting: Set<String>) throws -> (identity:String,name:String) {
                guard let original = candidate["name"] as? String,!original.isEmpty,!visiting.contains(original) else {
                    throw LumaError.message("单组模式中的节点名称缺失或前置代理存在循环")
                }
                if byName[original]?.count == 1,let prior = resolved[original] { return prior }
                var config = candidate
                var dialerID: String?
                if let dialer = config["dialer-proxy"] as? String,!dialer.isEmpty,dialer != "DIRECT" {
                    guard let matches = byName[dialer],matches.count == 1,let upstream = matches.first else {
                        throw LumaError.message("节点 \(original) 的前置代理不是唯一的具体节点，请改用规则分流或修正节点配置")
                    }
                    let dependency = try resolve(upstream,visiting:visiting.union([original]))
                    config["dialer-proxy"] = dependency.name
                    dialerID = dependency.identity
                }
                let identity = try connectionID(config,dialerID:dialerID)
                let label = "[\(aliases[id] ?? "订阅")] "+original
                let name = add(config,identity:identity,label:label)
                if byName[original]?.count == 1 { resolved[original] = (identity,name) }
                return (identity,name)
            }

            for candidate in candidates { _ = try resolve(candidate,visiting:[]) }
        }

        let ordinaryNames = Set(nodesByName.keys)
        let ordinaryIDs = namesByID
        let idsByName = Dictionary(uniqueKeysWithValues:ordinaryIDs.map { ($0.value,$0.key) })
        var missing: [String] = []
        guard chains.count <= 32,Set(chains.map(\.id)).count == chains.count,
              Set(chains.map(\.groupName)).count == chains.count else {
            throw LumaError.message("链路名称不能重复，每个配置最多保存 32 条链路")
        }
        for chain in chains where chain.enabled {
            try chain.validate()
            let upstream = chain.upstreamIdentity.map { ordinaryIDs[$0] } ?? chain.upstream
            let landing = chain.landingIdentity.map { ordinaryIDs[$0] } ?? chain.landing
            guard let upstream,let landing,upstream != landing,
                  ordinaryNames.contains(upstream),let dialerID = idsByName[upstream],
                  ordinaryNames.contains(landing),let node = nodesByName[landing] else {
                missing.append(chain.id.uuidString)
                continue
            }
            let outlet = try ProxyChainComposer.chainedLanding(node,name:chain.groupName,dialer:upstream)
            let connection = try connectionID(outlet,dialerID:dialerID)
            let identity = CoreUpdates.digest(Data(("chain/"+chain.id.uuidString+"/"+connection).utf8))
            _ = add(outlet,identity:identity,label:chain.groupName)
        }

        var config = composition.baseProfileID.flatMap { documents[$0] } ?? [:]
        if let dns = config["dns"] as? [String:Any] { config["dns"] = independentDNS(dns) }
        if let hosts = config["hosts"] as? [String:Any] {
            config["hosts"] = hosts.filter { !isRuleSetReference($0.key) }
        }
        if var sniffer = config["sniffer"] as? [String:Any] {
            for key in ["force-domain","skip-domain","skip-src-address","skip-dst-address"] {
                if let entries = sniffer[key] as? [String] {
                    sniffer[key] = entries.filter { !isRuleSetReference($0) }
                }
            }
            config["sniffer"] = sniffer
        }
        for key in ["proxy-providers","rule-providers","sub-rules","_lumaroute_raw_provider","_lumaroute_raw_providers"] {
            config.removeValue(forKey:key)
        }
        config["proxies"] = nodes
        // Mihomo falls back to the first selector member if its requested default
        // is missing. Only the chosen outlet can accept traffic in this mode.
        config["proxy-groups"] = [[
            "name":group, "type":"select", "proxies":["REJECT"]+nodes.compactMap { $0["name"] as? String },
            "default-selected":selected.flatMap { namesByID[$0] } ?? "REJECT", "empty-fallback":"REJECT"
        ]]
        config["rules"] = ["MATCH,"+group]
        config[manifestKey] = Dictionary(uniqueKeysWithValues:namesByID.map { ($0.value,$0.key) })
        config[missingChainsKey] = missing
        let yaml = try Yams.dump(object:config,allowUnicode:true,sortKeys:true)
        guard yaml.utf8.count <= 8*1024*1024 else { throw LumaError.message("组合配置超过 8 MB，请减少参与的订阅") }
        return yaml
    }

    private static func connectionID(_ node: [String:Any],dialerID: String?) throws -> String {
        var fields = node
        fields.removeValue(forKey:"name")
        if let type = (fields["type"] as? String)?.lowercased() {
            fields["type"] = type
            if type == "http" || type == "socks5" {
                for key in ["username","password"] where fields[key] as? String == "" { fields.removeValue(forKey:key) }
                // For these two protocols, certificate verification is only used on a TLS socket.
                if fields["tls"] == nil || fields["tls"] as? Bool == false {
                    fields.removeValue(forKey:"tls")
                    fields.removeValue(forKey:"skip-cert-verify")
                }
            }
        }
        if let server = fields["server"] as? String { fields["server"] = server.lowercased() }
        if let port = fields["port"] as? String,let number = Int(port) { fields["port"] = number }
        if let dialerID { fields["dialer-proxy"] = dialerID }
        let canonical = try Yams.dump(object:fields,allowUnicode:true,sortKeys:true)
        return CoreUpdates.digest(Data(canonical.utf8))
    }

    private static func isRuleSetReference(_ text: String) -> Bool {
        text.trimmingCharacters(in:.whitespaces).lowercased().hasPrefix("rule-set:")
    }

    private static func independentDNS(_ dns: [String:Any]) -> [String:Any] {
        func clean(_ value: Any) -> Any? {
            if let text = value as? String {
                if let fragment = text.split(separator:"#",maxSplits:1,omittingEmptySubsequences:false).dropFirst().first,
                   (fragment.removingPercentEncoding ?? String(fragment)).split(separator:"&").contains(where:{ !$0.contains("=") }) { return nil }
                let scheme = text.split(separator:":",maxSplits:1).first?.lowercased()
                if ["ts","tailscale","et","easytier"].contains(scheme) { return nil }
            }
            if let list = value as? [Any] {
                let remaining = list.compactMap(clean)
                return remaining.isEmpty ? nil:remaining
            }
            if let map = value as? [String:Any] {
                var output: [String:Any] = [:]
                for (key,value) in map.sorted(by:{$0.key < $1.key}) {
                    guard key.lowercased() != "respect-rules",!isRuleSetReference(key) else { continue }
                    let independent = key.split(separator:",").filter {
                        !isRuleSetReference(String($0))
                    }.joined(separator:",")
                    guard !independent.isEmpty,independent == key || map[independent] == nil else { continue }
                    output[independent] = clean(value)
                }
                return output
            }
            return value
        }
        var result = clean(dns) as? [String:Any] ?? [:]
        if let entries = dns["fake-ip-filter"] as? [String] {
            // Preserve an explicit empty list so Mihomo does not restore its defaults.
            result["fake-ip-filter"] = entries.filter { entry in
                let type = entry.split(separator:",",maxSplits:1).first?.trimmingCharacters(in:.whitespaces).uppercased()
                return !isRuleSetReference(entry) && type != "RULE-SET"
            }
        }
        return result
    }
}

import Foundation
import Yams

/// Unified minimal composition composer:
/// - Expands & deduplicates all member subscription nodes without importing airport groups/rules.
/// - Exposes a single visible main selector (`主代理`) backed by hidden auto-fallback and url-test pools.
/// - Generates named chained landing nodes (`链式 · XXX`) with zero-maintenance auto-fallback upstreams
///   (excluding landing subscriptions and announcement/info junk nodes) directly targetable by rules.
/// - Preserves member private node DNS policies over clean default DNS and emits built-in CN direct rules.
public enum CompositionComposer {
    public static let manifestKey = "_lumaroute_composition_nodes"
    public static let missingChainsKey = "_lumaroute_missing_chains"

    public static func compose(
        _ composition: SubscriptionComposition,
        profiles: [Profile],
        contents: [UUID:String],
        chains: [ProxyChain] = [],
        settings: NetworkSettings = NetworkSettings()
    ) throws -> String {
        var documents: [UUID:[String:Any]] = [:]
        for id in composition.profileIDs {
            guard let source = contents[id] else { throw LumaError.message("组合中的订阅缓存不存在，请先更新订阅") }
            documents[id] = try ConfigComposer.parse(source)
        }
        return try compose(composition, profiles: profiles, documents: documents, chains: chains, settings: settings)
    }

    public static func compose(
        _ composition: SubscriptionComposition,
        profiles: [Profile],
        documents: [UUID:[String:Any]],
        chains: [ProxyChain] = [],
        settings: NetworkSettings = NetworkSettings()
    ) throws -> String {
        try composition.validate(profiles: profiles)
        let aliases = composition.aliases(profiles: profiles)
        var ordinaryNodes: [[String:Any]] = []
        var namesByID: [String:String] = [:]
        var nodesByName: [String:[String:Any]] = [:]
        var profileIDsByNode: [String:Set<UUID>] = [:]
        var infoNodeNames: Set<String> = []
        var names: Set<String> = [
            SubscriptionComposition.mainGroup,
            SubscriptionComposition.fallbackGroup,
            SubscriptionComposition.automaticGroup,
            ProxyChain.sharedAutoUpstreamGroup
        ]
        var memberNodeDNS: [String:[String]] = [:]

        func addOrdinary(_ node: [String:Any], identity: String, label: String, originalName: String, profileID: UUID) -> String {
            let isInfo = NodeFilter.isInfoNode(originalName)
            if let existing = namesByID[identity] {
                profileIDsByNode[existing, default: []].insert(profileID)
                if !isInfo { infoNodeNames.remove(existing) }
                return existing
            }
            var name = label
            var suffix = 2
            while !names.insert(name).inserted {
                name = "\(label) (\(suffix))"
                suffix += 1
            }
            var named = node
            named["name"] = name
            ordinaryNodes.append(named)
            namesByID[identity] = name
            nodesByName[name] = named
            profileIDsByNode[name] = [profileID]
            if isInfo { infoNodeNames.insert(name) }
            return name
        }

        for id in composition.profileIDs {
            guard let document = documents[id] else { throw LumaError.message("组合中的订阅缓存不存在，请先更新订阅") }
            let sourceNodes = document["proxies"] as? [[String:Any]] ?? []
            if let dns = document["dns"] as? [String:Any] {
                let cleaned = independentDNS(dns)
                let policyOrder = document[CompositionNodeDNS.policyOrderKey] as? [String] ?? []
                let policies = CompositionNodeDNS.policies(nodes: sourceNodes, dns: cleaned, policyOrder: policyOrder)
                for (domain, servers) in policies where memberNodeDNS[domain] == nil {
                    memberNodeDNS[domain] = servers
                }
            }
            let candidates = sourceNodes.filter { node in
                guard let type = (node["type"] as? String)?.lowercased() else { return false }
                return !["direct","reject","reject-drop","pass","pass-rule","passrule","compatible","dns"].contains(type)
            }
            let byName = Dictionary(grouping: candidates) { $0["name"] as? String ?? "" }
            var resolved: [String:(identity:String, name:String)] = [:]

            func resolve(_ candidate: [String:Any], visiting: Set<String>) throws -> (identity:String, name:String) {
                guard let original = candidate["name"] as? String, !original.isEmpty, !visiting.contains(original) else {
                    throw LumaError.message("组合中的节点名称缺失或前置代理存在循环")
                }
                if byName[original]?.count == 1, let prior = resolved[original] { return prior }
                var config = candidate
                var dialerID: String?
                if let dialer = config["dialer-proxy"] as? String, !dialer.isEmpty, dialer != "DIRECT" {
                    guard let matches = byName[dialer], matches.count == 1, let upstream = matches.first else {
                        throw LumaError.message("节点 \(original) 的前置代理不是唯一的具体节点，请修正节点配置")
                    }
                    let dependency = try resolve(upstream, visiting: visiting.union([original]))
                    config["dialer-proxy"] = dependency.name
                    dialerID = dependency.identity
                }
                let identity = try connectionID(config, dialerID: dialerID)
                let label = "[\(aliases[id] ?? "订阅")] " + original
                let name = addOrdinary(config, identity: identity, label: label, originalName: original, profileID: id)
                if byName[original]?.count == 1 { resolved[original] = (identity, name) }
                return (identity, name)
            }

            for candidate in candidates { _ = try resolve(candidate, visiting: []) }
        }

        // Classify real vs announcement/info nodes strictly by original node name.
        let realOrdinaryNodes = ordinaryNodes.filter { !infoNodeNames.contains($0["name"] as? String ?? "") }
        let infoOrdinaryNodes = ordinaryNodes.filter { infoNodeNames.contains($0["name"] as? String ?? "") }
        let realOrdinaryNames = realOrdinaryNodes.compactMap { $0["name"] as? String }
        let infoOrdinaryNames = infoOrdinaryNodes.compactMap { $0["name"] as? String }
        let ordinaryNames = Set(realOrdinaryNames + infoOrdinaryNames)
        let ordinaryIDs = namesByID
        let idsByName = Dictionary(uniqueKeysWithValues: ordinaryIDs.map { ($0.value, $0.key) })

        guard chains.count <= 32, Set(chains.map(\.id)).count == chains.count,
              Set(chains.map(\.groupName)).count == chains.count else {
            throw LumaError.message("链路名称不能重复，每个配置最多保存 32 条链路")
        }
        let activeChains = chains.filter(\.enabled)
        for chain in activeChains { try chain.validate() }
        // Ensure chain names and generated upstream group names never collide with reserved/ordinary/other chain names.
        for chain in activeChains {
            guard names.insert(chain.groupName).inserted else {
                throw LumaError.message("链路名称与已有策略组或节点重名，请更换名称：" + chain.name)
            }
            if chain.upstreamMode == .subscription {
                guard names.insert(chain.autoUpstreamGroupName).inserted else {
                    throw LumaError.message("链路前置组名称冲突，请重新保存链路：" + chain.name)
                }
            }
        }

        // Resolve landings first so chain auto-fallback pools can exclude landing subscriptions.
        // Only fall back to matching by name when no identity was ever recorded.
        var resolvedLandings: [UUID:String] = [:]
        var landingNodeNames: Set<String> = []
        var landingProfileIDs: Set<UUID> = []
        for chain in activeChains {
            let landing: String? = chain.landingIdentity.map { ordinaryIDs[$0] } ?? chain.landing
            if let landing, ordinaryNames.contains(landing) {
                resolvedLandings[chain.id] = landing
                landingNodeNames.insert(landing)
                landingProfileIDs.formUnion(profileIDsByNode[landing] ?? [])
            }
        }

        func realChainAutoCandidates(excludingProfiles: Set<UUID>, onlyProfile: UUID? = nil, excludingNodes: Set<String>) -> [String] {
            let scoped = realOrdinaryNames.filter { name in
                guard !excludingNodes.contains(name) else { return false }
                let owners = profileIDsByNode[name] ?? []
                if let onlyProfile { return owners.contains(onlyProfile) }
                return !owners.subtracting(excludingProfiles).isEmpty
            }
            if !scoped.isEmpty { return scoped }
            if onlyProfile != nil { return [] }
            return realOrdinaryNames.filter { !excludingNodes.contains($0) }
        }

        // Main auto pools independently use all real ordinary nodes (never shrunk by chain landings, never include info nodes).
        let mainAutoPool = realOrdinaryNames
        let sharedChainAutoPool = realChainAutoCandidates(excludingProfiles: landingProfileIDs, excludingNodes: landingNodeNames)

        var hiddenGroups: [[String:Any]] = []
        if !mainAutoPool.isEmpty {
            hiddenGroups.append(ProxyChainComposer.fallbackGroup(name: SubscriptionComposition.fallbackGroup, proxies: mainAutoPool, settings: settings))
            hiddenGroups.append([
                "name": SubscriptionComposition.automaticGroup,
                "type": "url-test",
                "hidden": true,
                "proxies": mainAutoPool,
                "url": settings.testURL,
                "interval": 300,
                "timeout": settings.testTimeout,
                "tolerance": 50,
                "lazy": true,
                "empty-fallback": "REJECT",
                "exclude-type": "Direct|Reject|Pass"
            ])
        }

        let needsSharedChainAuto = activeChains.contains { $0.upstreamMode == .autoFallback && resolvedLandings[$0.id] != nil }
        if needsSharedChainAuto, !sharedChainAutoPool.isEmpty {
            hiddenGroups.append(ProxyChainComposer.fallbackGroup(name: ProxyChain.sharedAutoUpstreamGroup, proxies: sharedChainAutoPool, settings: settings))
        }

        var chainNodes: [[String:Any]] = []
        var allChainNames: [String] = []
        var missing: [String] = []
        for chain in activeChains {
            let stableChainIdentity = "chain/" + chain.id.uuidString
            guard let landing = resolvedLandings[chain.id], let landingNode = nodesByName[landing] else {
                missing.append(chain.id.uuidString)
                // Keep a hidden fail-closed placeholder selectable by rules and by main group choice restoration.
                hiddenGroups.append(["name": chain.groupName, "type": "select", "hidden": true, "proxies": ["REJECT"], "empty-fallback": "REJECT"])
                allChainNames.append(chain.groupName)
                namesByID[stableChainIdentity] = chain.groupName
                continue
            }
            let dialer: String?
            switch chain.upstreamMode {
            case .autoFallback:
                dialer = sharedChainAutoPool.isEmpty ? nil : ProxyChain.sharedAutoUpstreamGroup
            case .subscription:
                if let subID = chain.upstreamProfileID, composition.profileIDs.contains(subID) {
                    let pool = realChainAutoCandidates(excludingProfiles: [], onlyProfile: subID, excludingNodes: landingNodeNames)
                    if !pool.isEmpty {
                        hiddenGroups.append(ProxyChainComposer.fallbackGroup(name: chain.autoUpstreamGroupName, proxies: pool, settings: settings))
                        dialer = chain.autoUpstreamGroupName
                    } else {
                        dialer = nil
                    }
                } else {
                    dialer = nil
                }
            case .manual:
                // Only fall back to matching by name when no upstream identity was recorded.
                let resolvedUpstream: String? = chain.upstreamIdentity.map { ordinaryIDs[$0] } ?? chain.upstream
                if let resolvedUpstream, resolvedUpstream != landing, ordinaryNames.contains(resolvedUpstream), idsByName[resolvedUpstream] != nil {
                    dialer = resolvedUpstream
                } else if let resolvedUpstream, !mainAutoPool.isEmpty && (resolvedUpstream == SubscriptionComposition.fallbackGroup || resolvedUpstream == SubscriptionComposition.automaticGroup) {
                    dialer = resolvedUpstream
                } else {
                    dialer = nil
                }
            }
            guard let dialer else {
                missing.append(chain.id.uuidString)
                hiddenGroups.append(["name": chain.groupName, "type": "select", "hidden": true, "proxies": ["REJECT"], "empty-fallback": "REJECT"])
                allChainNames.append(chain.groupName)
                namesByID[stableChainIdentity] = chain.groupName
                continue
            }
            let outlet = try ProxyChainComposer.chainedLanding(landingNode, name: chain.groupName, dialer: dialer)
            chainNodes.append(outlet)
            allChainNames.append(chain.groupName)
            namesByID[stableChainIdentity] = chain.groupName
        }

        // Manual list order: auto options -> real ordinary nodes -> chain outlets -> announcement/info nodes.
        // When no real nodes or chains exist, prepend REJECT so Mihomo never defaults to an announcement node.
        var mainMembers: [String] = []
        if !mainAutoPool.isEmpty {
            mainMembers.append(SubscriptionComposition.fallbackGroup)
            mainMembers.append(SubscriptionComposition.automaticGroup)
        }
        mainMembers += realOrdinaryNames
        mainMembers += allChainNames
        if mainMembers.isEmpty { mainMembers.append("REJECT") }
        mainMembers += infoOrdinaryNames

        var groups: [[String:Any]] = [[
            "name": SubscriptionComposition.mainGroup,
            "type": "select",
            "proxies": mainMembers,
            "empty-fallback": "REJECT"
        ]]
        groups.append([
            "name": "GLOBAL",
            "type": "select",
            "proxies": [SubscriptionComposition.mainGroup],
            "hidden": true
        ])
        groups += hiddenGroups

        var dns: [String:Any] = [
            "enable": true,
            "ipv6": settings.ipv6,
            "enhanced-mode": settings.fakeIP ? "fake-ip" : "redir-host",
            "nameserver": ["https://dns.alidns.com/dns-query", "https://doh.pub/dns-query"],
            "proxy-server-nameserver": ["https://dns.alidns.com/dns-query", "https://doh.pub/dns-query"]
        ]
        if !memberNodeDNS.isEmpty {
            dns["proxy-server-nameserver-policy"] = memberNodeDNS
        }

        let config: [String:Any] = [
            "proxies": realOrdinaryNodes + chainNodes + infoOrdinaryNodes,
            "proxy-groups": groups,
            "dns": dns,
            "rules": [
                "GEOIP,LAN,DIRECT,no-resolve",
                "GEOSITE,cn,DIRECT",
                "GEOIP,CN,DIRECT,no-resolve",
                "MATCH," + SubscriptionComposition.mainGroup
            ],
            manifestKey: Dictionary(uniqueKeysWithValues: namesByID.map { ($0.value, $0.key) }),
            missingChainsKey: missing
        ]
        let yaml = try Yams.dump(object: config, allowUnicode: true, sortKeys: true)
        guard yaml.utf8.count <= 8 * 1024 * 1024 else { throw LumaError.message("组合配置超过 8 MB，请减少参与的订阅") }
        return yaml
    }

    private static func connectionID(_ node: [String:Any], dialerID: String?) throws -> String {
        var fields = node
        fields.removeValue(forKey: "name")
        if let type = (fields["type"] as? String)?.lowercased() {
            fields["type"] = type
            if type == "http" || type == "socks5" {
                for key in ["username","password"] where fields[key] as? String == "" { fields.removeValue(forKey: key) }
                if fields["tls"] == nil || fields["tls"] as? Bool == false {
                    fields.removeValue(forKey: "tls")
                    fields.removeValue(forKey: "skip-cert-verify")
                }
            }
        }
        if let server = fields["server"] as? String { fields["server"] = server.lowercased() }
        if let port = fields["port"] as? String, let number = Int(port) { fields["port"] = number }
        if let dialerID { fields["dialer-proxy"] = dialerID }
        let canonical = try Yams.dump(object: fields, allowUnicode: true, sortKeys: true)
        return CoreUpdates.digest(Data(canonical.utf8))
    }

    private static func independentDNS(_ dns: [String:Any]) -> [String:Any] {
        func clean(_ value: Any) -> Any? {
            if let text = value as? String {
                if let fragment = text.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first,
                   (fragment.removingPercentEncoding ?? String(fragment)).split(separator: "&").contains(where: { !$0.contains("=") }) { return nil }
                let scheme = text.split(separator: ":", maxSplits: 1).first?.lowercased()
                if ["ts","tailscale","et","easytier"].contains(scheme) { return nil }
            }
            if let list = value as? [Any] {
                let remaining = list.compactMap(clean)
                return remaining.isEmpty ? nil : remaining
            }
            if let map = value as? [String:Any] {
                var output: [String:Any] = [:]
                for (key, value) in map {
                    guard key.lowercased() != "respect-rules" else { continue }
                    output[key] = clean(value)
                }
                return output
            }
            return value
        }
        return clean(dns) as? [String:Any] ?? [:]
    }
}

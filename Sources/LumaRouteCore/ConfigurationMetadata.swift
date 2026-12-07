import Foundation

public struct ProxyNodeEndpoint: Equatable, Sendable {
    public let server: String?
    public let dialerProxy: String?

    public init(server: String? = nil, dialerProxy: String? = nil) {
        self.server = server
        self.dialerProxy = dialerProxy
    }
}

/// Small, transferable UI metadata derived before the composed document is serialized.
public struct ConfigurationMetadata: Sendable {
    public let nodeCount: Int
    public let groupOrder: [String]
    public let ruleTargetGroups: [String]
    public let nodeIdentities: [String:String]
    public let missingChains: [String]
    public let isComposition: Bool
    public let nodeEndpoints: [String:ProxyNodeEndpoint]
    private let groups: [GroupSelection]

    init(
        nodeCount: Int,
        configuration: [String:Any],
        nodeIdentities: [String:String] = [:],
        missingChains: [String] = [],
        isComposition: Bool = false,
        rawProvider: String? = nil,
        rawProviders: [String:String]? = nil
    ) {
        self.nodeCount = nodeCount
        self.nodeIdentities = nodeIdentities
        self.missingChains = missingChains
        self.isComposition = isComposition
        var endpoints: [String:ProxyNodeEndpoint] = [:]
        func collectEndpoints(from proxiesList: [[String:Any]], inheritedDialer: String? = nil) {
            for proxy in proxiesList {
                guard let name = proxy["name"] as? String, !name.isEmpty, endpoints[name] == nil else { continue }
                let server = (proxy["server"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let dialer = ((proxy["dialer-proxy"] as? String) ?? inheritedDialer)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if (server?.isEmpty == false) || (dialer?.isEmpty == false) {
                    endpoints[name] = ProxyNodeEndpoint(
                        server: server?.isEmpty == false ? server : nil,
                        dialerProxy: dialer?.isEmpty == false ? dialer : nil
                    )
                }
            }
        }
        collectEndpoints(from: configuration["proxies"] as? [[String:Any]] ?? [])
        let providerDefs = configuration["proxy-providers"] as? [String:[String:Any]] ?? [:]
        for (providerName, provider) in providerDefs {
            let overrideDialer = (provider["override"] as? [String:Any])?["dialer-proxy"] as? String
            if let payload = provider["payload"] as? [[String:Any]] {
                collectEndpoints(from: payload, inheritedDialer: overrideDialer)
            }
            if let yaml = rawProviders?[providerName], let parsed = try? ConfigComposer.parse(yaml) {
                collectEndpoints(from: parsed["proxies"] as? [[String:Any]] ?? [], inheritedDialer: overrideDialer)
            }
        }
        if let rawProvider, let parsed = try? ConfigComposer.parse(rawProvider) {
            let defaultOverride = (providerDefs["订阅节点"]?["override"] as? [String:Any])?["dialer-proxy"] as? String
            collectEndpoints(from: parsed["proxies"] as? [[String:Any]] ?? [], inheritedDialer: defaultOverride)
        }
        self.nodeEndpoints = endpoints
        let allDefinitions = configuration["proxy-groups"] as? [[String:Any]] ?? []
        let nonGlobalDefinitions = allDefinitions.filter { $0["name"] as? String != "GLOBAL" }
        let visibleDefinitions = nonGlobalDefinitions.filter { $0["hidden"] as? Bool != true }
        groupOrder = visibleDefinitions.compactMap { $0["name"] as? String }
        if isComposition {
            ruleTargetGroups = visibleDefinitions.compactMap { $0["name"] as? String }
        } else {
            // Preserve hidden and explicit GLOBAL airport groups as valid rule targets on single-subscription profiles.
            ruleTargetGroups = allDefinitions.compactMap { $0["name"] as? String }
        }
        let kinds = ["select":"Selector","url-test":"URLTest","fallback":"Fallback"]
        groups = visibleDefinitions.compactMap { group in
            guard let name = group["name"] as? String,let type = group["type"] as? String,let kind = kinds[type] else { return nil }
            return GroupSelection(group:name,kind:kind,node:nil)
        }
    }

    public func selections(savedChoices: [String:String],profileID: UUID? = nil) -> [GroupSelection] {
        if isComposition,let profileID {
            let mainStored = savedChoices[SubscriptionComposition.choiceKey(profileID)]
            let resolvedMain = SubscriptionComposition.decodeChoice(mainStored,identities:nodeIdentities)
            var result = groups.map {
                let target = $0.group == SubscriptionComposition.mainGroup ? resolvedMain : nil
                return GroupSelection(group:$0.group,kind:$0.kind,node:target)
            }
            if !result.contains(where:{ $0.group == "GLOBAL" }) {
                result.append(GroupSelection(group:"GLOBAL",kind:"Selector",node:SubscriptionComposition.mainGroup))
            }
            return result
        }
        return groups.map { GroupSelection(group:$0.group,kind:$0.kind,node:savedChoices[$0.group]) }
    }
}

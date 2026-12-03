import Foundation

/// Small, transferable UI metadata derived before the composed document is serialized.
public struct ConfigurationMetadata: Sendable {
    public let nodeCount: Int
    public let groupOrder: [String]
    public let ruleTargetGroups: [String]
    public let nodeIdentities: [String:String]
    public let missingChains: [String]
    public let isComposition: Bool
    private let groups: [GroupSelection]

    init(nodeCount: Int,configuration: [String:Any],nodeIdentities: [String:String] = [:],missingChains: [String] = [],isComposition: Bool = false) {
        self.nodeCount = nodeCount
        self.nodeIdentities = nodeIdentities
        self.missingChains = missingChains
        self.isComposition = isComposition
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
